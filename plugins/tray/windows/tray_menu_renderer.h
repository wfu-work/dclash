#ifndef FLUTTER_PLUGIN_TRAY_MENU_RENDERER_H_
#define FLUTTER_PLUGIN_TRAY_MENU_RENDERER_H_

#include <windows.h>

#include <cstdint>
#include <memory>
#include <string>
#include <unordered_map>
#include <vector>

namespace tray {

// Keep native HMENUs for keyboard navigation, focus, placement and selection.
// Only the contents of rows owned by this plugin are owner-drawn.
class TrayMenuRenderer {
 public:
  struct Row {
    std::wstring label;
    std::wstring detail;
    std::string icon;
    std::string tone;
    bool root = false;
    bool submenu = false;
    bool toggle = false;
    bool separator = false;
  };

  TrayMenuRenderer() = default;
  ~TrayMenuRenderer();
  TrayMenuRenderer(const TrayMenuRenderer&) = delete;
  TrayMenuRenderer& operator=(const TrayMenuRenderer&) = delete;

  void Reset();
  void Configure(const std::string& theme, int accent);
  void SetMask(const std::string& key, const std::vector<uint8_t>& mask);
  void Attach(HMENU menu, Row row);
  void Prepare(HMENU menu, UINT dpi);
  bool Measure(MEASUREITEMSTRUCT* item) const;
  bool Draw(const DRAWITEMSTRUCT* item) const;

 private:
  int Px(int value) const { return ::MulDiv(value, dpi_, 96); }
  void DrawIcon(HDC dc, const std::string& key, int x, int y, COLORREF ink,
                COLORREF paper) const;

  std::unordered_map<ULONG_PTR, std::unique_ptr<Row>> rows_;
  std::unordered_map<std::string, std::vector<uint8_t>> masks_;
  std::string theme_;
  COLORREF accent_ = 0;
  COLORREF background_ = 0;
  COLORREF foreground_ = 0;
  COLORREF tint_ = 0;
  bool contrast_ = false;
  int dpi_ = 96;
  HBRUSH brush_ = nullptr;
  HDC measure_dc_ = nullptr;
  HFONT font_ = nullptr;
  HFONT header_ = nullptr;
};

}  // namespace tray

#endif
