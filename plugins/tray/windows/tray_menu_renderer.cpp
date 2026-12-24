#include "tray_menu_renderer.h"

#include <algorithm>
#include <array>
#include <utility>

namespace tray {
namespace {

constexpr int kIconSide = 48;

bool AppsUseDarkTheme() {
  DWORD light = 1;
  DWORD size = sizeof(light);
  return ::RegGetValueW(HKEY_CURRENT_USER,
                        L"Software\\Microsoft\\Windows\\CurrentVersion\\Themes"
                        L"\\Personalize",
                        L"AppsUseLightTheme", RRF_RT_REG_DWORD, nullptr, &light,
                        &size) == ERROR_SUCCESS &&
         light == 0;
}

COLORREF Mix(COLORREF base, COLORREF ink, int alpha) {
  const auto channel = [alpha](int a, int b) {
    return a + ::MulDiv(b - a, alpha, 255);
  };
  return RGB(channel(GetRValue(base), GetRValue(ink)),
             channel(GetGValue(base), GetGValue(ink)),
             channel(GetBValue(base), GetBValue(ink)));
}

void Fill(HDC dc, RECT rect, COLORREF color, int radius = 0) {
  ::SetDCBrushColor(dc, color);
  if (radius > 0) {
    ::RoundRect(dc, rect.left, rect.top, rect.right + 1, rect.bottom + 1,
                radius * 2, radius * 2);
  } else {
    ::FillRect(dc, &rect, static_cast<HBRUSH>(::GetStockObject(DC_BRUSH)));
  }
}

int TextWidth(HDC dc, const std::wstring& text) {
  SIZE size{};
  ::GetTextExtentPoint32W(dc, text.c_str(), static_cast<int>(text.size()),
                          &size);
  return size.cx;
}

}  // namespace

TrayMenuRenderer::~TrayMenuRenderer() { Reset(); }

void TrayMenuRenderer::Reset() {
  rows_.clear();
  masks_.clear();
  if (brush_) ::DeleteObject(brush_);
  if (measure_dc_) ::DeleteDC(measure_dc_);
  measure_dc_ = nullptr;
  if (font_) ::DeleteObject(font_);
  if (header_) ::DeleteObject(header_);
  brush_ = nullptr;
  font_ = nullptr;
  header_ = nullptr;
}

void TrayMenuRenderer::Configure(const std::string& theme, int accent) {
  rows_.clear();
  masks_.clear();
  theme_ = theme;
  accent_ = RGB(accent >> 16, accent >> 8, accent);
}

void TrayMenuRenderer::SetMask(const std::string& key,
                               const std::vector<uint8_t>& mask) {
  if (mask.size() == kIconSide * kIconSide) masks_[key] = mask;
}

void TrayMenuRenderer::Attach(HMENU menu, Row row) {
  // Leave the original string and checked state on the HMENU for accessibility.
  // The row address is only a lookup key, never dereference foreign message
  // data.
  const int index = ::GetMenuItemCount(menu) - 1;
  if (index < 0) return;
  MENUITEMINFOW info{};
  info.cbSize = sizeof(info);
  info.fMask = MIIM_FTYPE;
  if (!::GetMenuItemInfoW(menu, index, TRUE, &info)) return;
  auto data = std::make_unique<Row>(std::move(row));
  const auto key = reinterpret_cast<ULONG_PTR>(data.get());
  rows_.emplace(key, std::move(data));
  info.fMask |= MIIM_DATA;
  info.fType |= MFT_OWNERDRAW;
  info.dwItemData = key;
  ::SetMenuItemInfoW(menu, index, TRUE, &info);
}

void TrayMenuRenderer::Prepare(HMENU menu, UINT dpi) {
  // Re-read the OS preference at open time, even if Flutter is hidden.
  const bool dark =
      theme_ == "dark" || (theme_ == "system" && AppsUseDarkTheme());
  HIGHCONTRASTW contrast{};
  contrast.cbSize = sizeof(contrast);
  contrast_ = ::SystemParametersInfoW(SPI_GETHIGHCONTRAST, sizeof(contrast),
                                      &contrast, 0) &&
              (contrast.dwFlags & HCF_HIGHCONTRASTON) != 0;
  background_ = contrast_ ? ::GetSysColor(COLOR_MENU)
                : dark    ? RGB(39, 40, 44)
                          : RGB(250, 251, 253);
  foreground_ = contrast_ ? ::GetSysColor(COLOR_MENUTEXT)
                : dark    ? RGB(241, 241, 242)
                          : RGB(38, 39, 41);
  tint_ = contrast_ ? foreground_
          : dark    ? Mix(accent_, RGB(255, 255, 255), 82)
                    : accent_;

  MENUINFO info{};
  info.cbSize = sizeof(info);
  info.fMask = MIM_BACKGROUND | MIM_STYLE | MIM_APPLYTOSUBMENUS;
  info.dwStyle = MNS_NOCHECK;
  info.hbrBack = ::CreateSolidBrush(background_);
  if (::SetMenuInfo(menu, &info)) {
    if (brush_) ::DeleteObject(brush_);
    brush_ = info.hbrBack;
  } else {
    ::DeleteObject(info.hbrBack);
  }

  // Large selectors can measure thousands of rows in a single popup.
  if (!measure_dc_) measure_dc_ = ::CreateCompatibleDC(nullptr);
  dpi_ = dpi == 0 ? 96 : static_cast<int>(dpi);
  NONCLIENTMETRICSW metrics{};
  metrics.cbSize = sizeof(metrics);
  if (::SystemParametersInfoForDpi(SPI_GETNONCLIENTMETRICS, sizeof(metrics),
                                   &metrics, 0, dpi_)) {
    if (font_) ::DeleteObject(font_);
    if (header_) ::DeleteObject(header_);
    font_ = ::CreateFontIndirectW(&metrics.lfMenuFont);
    metrics.lfMenuFont.lfWeight = FW_SEMIBOLD;
    header_ = ::CreateFontIndirectW(&metrics.lfMenuFont);
  }
}

bool TrayMenuRenderer::Measure(MEASUREITEMSTRUCT* item) const {
  if (!item || item->CtlType != ODT_MENU) return false;
  const auto found = rows_.find(item->itemData);
  if (found == rows_.end()) return false;
  const Row& row = *found->second;
  if (row.separator) {
    item->itemWidth = 1;
    item->itemHeight = Px(9);
    return true;
  }
  const bool header = !row.tone.empty();
  if (!measure_dc_) return false;
  const HDC dc = measure_dc_;
  const auto previous = ::SelectObject(dc, header ? header_ : font_);
  int width = Px(row.root ? 56 : 44) + TextWidth(dc, row.label);
  if (!row.detail.empty()) width += Px(24) + TextWidth(dc, row.detail);
  if (row.toggle) width += Px(42);
  TEXTMETRICW metrics{};
  ::GetTextMetricsW(dc, &metrics);
  ::SelectObject(dc, previous);
  item->itemWidth = std::clamp(width, Px(row.root ? 266 : 150), Px(360));
  item->itemHeight = (std::max)(Px(header     ? 42
                                   : row.root ? 32
                                              : 29),
                                static_cast<int>(metrics.tmHeight) + Px(8));
  return true;
}

void TrayMenuRenderer::DrawIcon(HDC dc, const std::string& key, int x, int y,
                                COLORREF ink, COLORREF paper) const {
  const auto found = masks_.find(key);
  if (found == masks_.end()) return;
  std::array<DWORD, kIconSide * kIconSide> pixels{};
  for (size_t i = 0; i < pixels.size(); ++i) {
    const auto color = Mix(paper, ink, found->second[i]);
    pixels[i] = RGB(GetBValue(color), GetGValue(color), GetRValue(color));
  }
  BITMAPINFO info{};
  info.bmiHeader.biSize = sizeof(BITMAPINFOHEADER);
  info.bmiHeader.biWidth = kIconSide;
  info.bmiHeader.biHeight = -kIconSide;
  info.bmiHeader.biPlanes = 1;
  info.bmiHeader.biBitCount = 32;
  ::SetStretchBltMode(dc, HALFTONE);
  ::SetBrushOrgEx(dc, 0, 0, nullptr);
  ::StretchDIBits(dc, x, y, Px(17), Px(17), 0, 0, kIconSide, kIconSide,
                  pixels.data(), &info, DIB_RGB_COLORS, SRCCOPY);
}

bool TrayMenuRenderer::Draw(const DRAWITEMSTRUCT* item) const {
  if (!item || item->CtlType != ODT_MENU) return false;
  const auto found = rows_.find(item->itemData);
  if (found == rows_.end()) return false;
  const Row& row = *found->second;
  const HDC dc = item->hDC;
  const auto saved = ::SaveDC(dc);
  const RECT rect = item->rcItem;
  const int mid = (rect.top + rect.bottom) / 2;
  ::SelectObject(dc, ::GetStockObject(NULL_PEN));
  ::SelectObject(dc, ::GetStockObject(DC_BRUSH));
  Fill(dc, rect, background_);
  if (row.separator) {
    Fill(dc, {rect.left + Px(12), mid, rect.right - Px(12), mid + 1},
         contrast_ ? foreground_ : Mix(background_, foreground_, 38));
    ::RestoreDC(dc, saved);
    return true;
  }

  const bool header = !row.tone.empty();
  const bool disabled =
      !header && (item->itemState & (ODS_DISABLED | ODS_GRAYED));
  const bool selected = !disabled && (item->itemState & ODS_SELECTED);
  const bool checked = (item->itemState & ODS_CHECKED) != 0;
  const bool inverted = contrast_ && selected;
  const COLORREF paper = !selected  ? background_
                         : inverted ? ::GetSysColor(COLOR_HIGHLIGHT)
                                    : Mix(background_, tint_, 40);
  if (selected) {
    RECT highlight = rect;
    ::InflateRect(&highlight, -Px(5), -Px(1));
    Fill(dc, highlight, paper, Px(6));
  }
  const COLORREF ink = inverted    ? ::GetSysColor(COLOR_HIGHLIGHTTEXT)
                       : !disabled ? foreground_
                       : contrast_ ? ::GetSysColor(COLOR_GRAYTEXT)
                                   : Mix(paper, foreground_, 104);
  const COLORREF secondary = contrast_ || disabled ? ink : Mix(paper, ink, 175);
  const COLORREF accent = disabled || inverted ? ink : tint_;
  ::SetBkMode(dc, TRANSPARENT);
  ::SelectObject(dc, header ? header_ : font_);
  ::SetTextColor(dc, ink);
  RECT title = rect;
  title.left += Px(row.root ? 42 : 34);
  title.right -= Px(row.submenu ? 32 : 17);
  constexpr UINT flags =
      DT_VCENTER | DT_SINGLELINE | DT_NOPREFIX | DT_END_ELLIPSIS;
  if (!row.icon.empty()) {
    DrawIcon(dc, row.icon, title.left - Px(27), mid - Px(8),
             header || selected ? accent : secondary, paper);
  } else if (checked && !row.toggle) {
    RECT check = {rect.left, rect.top, title.left, rect.bottom};
    ::SetTextColor(dc, accent);
    ::DrawTextW(dc, L"\u2713", 1, &check, DT_CENTER | flags);
  }
  if (row.toggle) {
    const int end = title.right;
    const int knob = end - Px(checked ? 14 : 26);
    const auto track = checked ? accent : Mix(paper, ink, contrast_ ? 150 : 88);
    Fill(dc, {end - Px(28), mid - Px(8), end, mid + Px(8)}, track, Px(8));
    Fill(dc, {knob, mid - Px(6), knob + Px(12), mid + Px(6)},
         contrast_ ? paper : RGB(255, 255, 255), Px(6));
    title.right -= Px(40);
  } else if (!row.detail.empty()) {
    RECT detail = title;
    detail.left =
        (std::max)(title.right - TextWidth(dc, row.detail),
                   title.left + (title.right - title.left) * 45 / 100);
    ::SetTextColor(dc, secondary);
    ::DrawTextW(dc, row.detail.c_str(), -1, &detail, DT_RIGHT | flags);
    title.right = detail.left - Px(14);
    if (header) {
      const auto dot = contrast_               ? ink
                       : row.tone == "success" ? RGB(34, 176, 102)
                       : row.tone == "busy"    ? RGB(231, 149, 38)
                       : row.tone == "error"   ? RGB(223, 78, 76)
                                               : secondary;
      Fill(dc, {title.right, mid - Px(4), title.right + Px(8), mid + Px(4)},
           dot, Px(4));
      title.right -= Px(10);
    }
  }
  ::SetTextColor(dc, ink);
  ::DrawTextW(dc, row.label.c_str(), -1, &title, flags);
  ::RestoreDC(dc, saved);
  return true;
}

}  // namespace tray
