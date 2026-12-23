"""Generate dclash's 2F origami paper crane ("轻翼掠云") brand and platform icons.

All assets are rendered deterministically from exact flat-vector SVG geometry
(preferring `rsvg-convert`, with a supersampled Pillow fallback when available)
so every platform — Flutter UI, macOS Dock (light/dark + ICNS), macOS Retina
template menu bar, Windows app/tray ICO, Linux tray PNG, and Android launcher /
adaptive vector drawables — stays pixel-crisp and unified.
"""

from __future__ import annotations

import math
import shutil
import struct
import subprocess
import tempfile
import zlib
from io import BytesIO
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SIZE = 1024

# Exact 2F "轻翼掠云" origami crane vertices on a 512x512 optical coordinate grid.
# Every adjacent fold shares exact vertex coordinates so flat facets join seamlessly.
_V = {
    "tail_tip": (97.3, 256.9),
    "tail_in": (192.7, 308.9),
    "tail_low": (171.9, 350.5),
    "belly": (258.6, 366.1),
    "back": (248.2, 267.3),
    "chest": (328.0, 293.3),
    "neck_bot": (293.3, 329.7),
    "neck_out": (334.9, 319.3),
    "head_top": (381.8, 217.0),
    "head_in": (366.1, 244.7),
    "beak": (414.7, 251.7),
    "w_far_tip": (272.5, 145.9),
    "w_near_tip": (152.8, 182.3),
    "w_near_bot": (284.6, 302.0),
}

# Back-to-front facet paint order.
_FACETS: tuple[tuple[str, tuple[str, ...]], ...] = (
    ("far_wing", ("back", "w_far_tip", "chest")),
    ("tail_top", ("tail_tip", "tail_in", "tail_low")),
    ("tail_bot", ("tail_low", "tail_in", "belly")),
    ("body", ("tail_in", "back", "chest", "belly")),
    ("near_low", ("tail_in", "w_near_tip", "w_near_bot")),
    ("near_top", ("w_near_tip", "back", "w_near_bot")),
    ("neck", ("neck_bot", "chest", "head_top", "neck_out")),
    ("head", ("head_top", "beak", "head_in")),
)

LIGHT_PALETTE: dict[str, str] = {
    "far_wing": "#38BDF8",
    "tail_top": "#1D4ED8",
    "tail_bot": "#1E3A8A",
    "body": "#0F172A",
    "near_low": "#2563EB",
    "near_top": "#60A5FA",
    "neck": "#1D4ED8",
    "head": "#0F172A",
}

# Luminous dark-mode facet hierarchy calibrated for dark slate tiles / cards.
DARK_PALETTE: dict[str, str] = {
    "far_wing": "#7DD3FC",
    "tail_top": "#3B82F6",
    "tail_bot": "#1D4ED8",
    "body": "#1E3A8A",
    "near_low": "#60A5FA",
    "near_top": "#BAE6FD",
    "neck": "#3B82F6",
    "head": "#E0F2FE",
}

# High-contrast full-color palette for Windows/Linux system tray icons so every
# facet remains clearly legible on both light and dark taskbars.
TRAY_COLOR_PALETTE: dict[str, str] = {
    **LIGHT_PALETTE,
    "body": "#1E3A8A",
    "head": "#1D4ED8",
}

TEMPLATE_PALETTE: dict[str, str] = {name: "#000000" for name, _ in _FACETS}

# Primary interior origami fold seams carved transparently into the macOS
# monochrome template tray icon so each wing, tail, body, neck, and beak reads
# crisply at 20pt.
_TEMPLATE_SEAMS: tuple[tuple[str, str, float, float], ...] = (
    ("back", "chest", 0.0, 2.0),
    ("back", "w_near_bot", 0.0, 2.0),
    ("tail_in", "w_near_bot", 2.0, 2.0),
    ("tail_in", "belly", 2.0, 3.0),
    ("neck_bot", "chest", 3.0, 2.0),
    ("head_top", "head_in", 3.0, 3.0),
)


def _crane_bounds() -> tuple[float, float, float, float]:
    xs = [pt[0] for pt in _V.values()]
    ys = [pt[1] for pt in _V.values()]
    return min(xs), min(ys), max(xs), max(ys)


def _transform_params(
    canvas_w: float,
    margin_ratio: float,
    canvas_h: float | None = None,
) -> tuple[float, float, float]:
    height = canvas_w if canvas_h is None else canvas_h
    min_x, min_y, max_x, max_y = _crane_bounds()
    bw, bh = max_x - min_x, max_y - min_y
    target_w = canvas_w * (1.0 - 2.0 * margin_ratio)
    target_h = height * (1.0 - 2.0 * margin_ratio)
    scale = min(target_w / bw, target_h / bh)
    tx = (canvas_w - bw * scale) / 2.0 - min_x * scale
    ty = (height - bh * scale) / 2.0 - min_y * scale
    return scale, tx, ty


def _extend_segment(
    p1: tuple[float, float],
    p2: tuple[float, float],
    d1: float,
    d2: float,
) -> tuple[tuple[float, float], tuple[float, float]]:
    dx, dy = p2[0] - p1[0], p2[1] - p1[1]
    length = math.hypot(dx, dy)
    if length < 1e-6:
        return p1, p2
    ux, uy = dx / length, dy / length
    return (p1[0] - ux * d1, p1[1] - uy * d1), (p2[0] + ux * d2, p2[1] + uy * d2)


def _build_svg(
    palette: dict[str, str],
    *,
    margin_ratio: float = 0.14,
    tile_fill: str | None = None,
    tile_radius: float = 232.0,
    template_seam_width: float = 0.0,
    canvas_w: int = SIZE,
    canvas_h: int = SIZE,
) -> str:
    scale, tx, ty = _transform_params(canvas_w, margin_ratio, canvas_h)

    def tr(pt: tuple[float, float]) -> tuple[float, float]:
        return pt[0] * scale + tx, pt[1] * scale + ty

    lines = [
        f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {canvas_w} {canvas_h}" '
        f'width="{canvas_w}" height="{canvas_h}">',
    ]

    if template_seam_width > 0:
        lines.append("  <defs>")
        lines.append('    <mask id="origami-seams">')
        lines.append(
            f'      <rect width="{canvas_w}" height="{canvas_h}" fill="#FFFFFF"/>'
        )
        for k1, k2, d1, d2 in _TEMPLATE_SEAMS:
            q1, q2 = _extend_segment(_V[k1], _V[k2], d1, d2)
            x1, y1 = tr(q1)
            x2, y2 = tr(q2)
            lines.append(
                f'      <line x1="{x1:.2f}" y1="{y1:.2f}" x2="{x2:.2f}" '
                f'y2="{y2:.2f}" stroke="#000000" '
                f'stroke-width="{template_seam_width:.2f}" stroke-linecap="butt"/>'
            )
        lines.append("    </mask>")
        lines.append("  </defs>")

    if tile_fill is not None:
        lines.append(
            f'  <rect x="0" y="0" width="{canvas_w}" height="{canvas_h}" '
            f'rx="{tile_radius:.1f}" ry="{tile_radius:.1f}" fill="{tile_fill}"/>'
        )

    if template_seam_width > 0:
        lines.append('  <g mask="url(#origami-seams)">')

    indent = "    " if template_seam_width > 0 else "  "
    for name, keys in _FACETS:
        pts = " ".join(f"{tr(_V[k])[0]:.2f},{tr(_V[k])[1]:.2f}" for k in keys)
        lines.append(f'{indent}<polygon points="{pts}" fill="{palette[name]}"/>')

    if template_seam_width > 0:
        lines.append("  </g>")

    lines.append("</svg>\n")
    return "\n".join(lines)


def _find_rsvg_convert() -> str | None:
    for candidate in (
        shutil.which("rsvg-convert"),
        "/opt/homebrew/bin/rsvg-convert",
        "/usr/local/bin/rsvg-convert",
    ):
        if candidate and Path(candidate).is_file():
            return candidate
    return None


def _render_svg_png(
    svg: str,
    width: int,
    rsvg: str | None,
    height: int | None = None,
) -> bytes:
    out_h = width if height is None else height
    if rsvg is not None:
        proc = subprocess.run(
            [rsvg, "-w", str(width), "-h", str(out_h), "-f", "png"],
            input=svg.encode("utf-8"),
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            check=True,
        )
        return proc.stdout

    # Fallback: supersampled Pillow polygon rasterizer (for platforms without librsvg).
    from PIL import Image, ImageDraw  # type: ignore[import-not-found]

    raise_err = None
    try:
        import xml.etree.ElementTree as ET

        super_scale = 4
        render_w = width * super_scale
        render_h = out_h * super_scale
        root = ET.fromstring(svg)
        vb = [float(v) for v in root.attrib.get("viewBox", f"0 0 {SIZE} {SIZE}").split()]
        ratio_x = render_w / vb[2]
        ratio_y = render_h / vb[3]
        img = Image.new("RGBA", (render_w, render_h), (0, 0, 0, 0))
        draw = ImageDraw.Draw(img)

        def parse_hex(color: str) -> tuple[int, int, int, int]:
            c = color.lstrip("#")
            return (int(c[0:2], 16), int(c[2:4], 16), int(c[4:6], 16), 255)

        for elem in root.iter():
            tag = elem.tag.rsplit("}", 1)[-1]
            if tag == "rect" and elem.attrib.get("rx"):
                rx = float(elem.attrib["rx"]) * min(ratio_x, ratio_y)
                draw.rounded_rectangle(
                    (0, 0, render_w - 1, render_h - 1),
                    radius=rx,
                    fill=parse_hex(elem.attrib["fill"]),
                )
            elif tag == "polygon":
                coords = []
                for pair in elem.attrib["points"].split():
                    x_s, y_s = pair.split(",")
                    coords.append((float(x_s) * ratio_x, float(y_s) * ratio_y))
                draw.polygon(coords, fill=parse_hex(elem.attrib["fill"]))

        out = BytesIO()
        img.resize((width, out_h), Image.Resampling.LANCZOS).save(out, format="PNG")
        return out.getvalue()
    except Exception as exc:  # pragma: no cover
        raise_err = exc
    raise RuntimeError(f"Unable to render SVG without rsvg-convert: {raise_err}")


def _decode_png_rgba(png_bytes: bytes) -> tuple[int, int, bytes]:
    """Decode an 8-bit non-interlaced RGBA/RGB PNG using only stdlib zlib/struct."""
    if png_bytes[:8] != b"\x89PNG\r\n\x1a\n":
        raise ValueError("Invalid PNG header")
    pos = 8
    width = height = bit_depth = color_type = 0
    idat = bytearray()
    while pos < len(png_bytes):
        length = struct.unpack(">I", png_bytes[pos : pos + 4])[0]
        ctype = png_bytes[pos + 4 : pos + 8]
        chunk = png_bytes[pos + 8 : pos + 8 + length]
        pos += 12 + length
        if ctype == b"IHDR":
            width, height, bit_depth, color_type, _, _, interlace = struct.unpack(
                ">IIBBBBB", chunk
            )
            if bit_depth != 8 or interlace != 0 or color_type not in (2, 6):
                raise ValueError(
                    f"Unsupported PNG format: depth={bit_depth} type={color_type}"
                )
        elif ctype == b"IDAT":
            idat.extend(chunk)
        elif ctype == b"IEND":
            break

    bpp = 4 if color_type == 6 else 3
    stride = width * bpp
    raw = zlib.decompress(bytes(idat))
    recon = bytearray(height * stride)

    def paeth(a: int, b: int, c: int) -> int:
        p = a + b - c
        pa, pb, pc = abs(p - a), abs(p - b), abs(p - c)
        if pa <= pb and pa <= pc:
            return a
        return b if pb <= pc else c

    src = 0
    for y in range(height):
        flt = raw[src]
        src += 1
        row_start = y * stride
        prev_start = (y - 1) * stride
        for x in range(stride):
            v = raw[src + x]
            left = recon[row_start + x - bpp] if x >= bpp else 0
            up = recon[prev_start + x] if y > 0 else 0
            up_left = recon[prev_start + x - bpp] if (y > 0 and x >= bpp) else 0
            if flt == 0:
                out_v = v
            elif flt == 1:
                out_v = (v + left) & 0xFF
            elif flt == 2:
                out_v = (v + up) & 0xFF
            elif flt == 3:
                out_v = (v + ((left + up) >> 1)) & 0xFF
            elif flt == 4:
                out_v = (v + paeth(left, up, up_left)) & 0xFF
            else:
                raise ValueError(f"Unsupported PNG filter {flt}")
            recon[row_start + x] = out_v
        src += stride

    if bpp == 4:
        return width, height, bytes(recon)

    rgba = bytearray(width * height * 4)
    for i in range(width * height):
        rgba[i * 4 : i * 4 + 3] = recon[i * 3 : i * 3 + 3]
        rgba[i * 4 + 3] = 255
    return width, height, bytes(rgba)


def _ico_bmp_entry(png_bytes: bytes) -> bytes:
    """Convert PNG bytes into a 32-bit BGRA BMP DIB + AND mask for Windows ICO."""
    w, h, rgba = _decode_png_rgba(png_bytes)
    xor_rows = bytearray()
    and_stride = ((w + 31) // 32) * 4
    and_rows = bytearray()
    for y in range(h - 1, -1, -1):
        row = y * w * 4
        mask_row = bytearray(and_stride)
        for x in range(w):
            r, g, b, a = rgba[row + x * 4 : row + x * 4 + 4]
            xor_rows.extend((b, g, r, a))
            if a == 0:
                mask_row[x // 8] |= 0x80 >> (x % 8)
        and_rows.extend(mask_row)

    bih = struct.pack(
        "<IIIHHIIIIII",
        40,  # biSize
        w,  # biWidth
        h * 2,  # biHeight (XOR + AND)
        1,  # biPlanes
        32,  # biBitCount
        0,  # BI_RGB
        len(xor_rows) + len(and_rows),
        0,
        0,
        0,
        0,
    )
    return bih + bytes(xor_rows) + bytes(and_rows)


def _write_ico(path: Path, png_by_size: list[tuple[int, bytes]]) -> None:
    """Write a Windows ICO (BMP DIB for <=48px, PNG for >=64px)."""
    path.parent.mkdir(parents=True, exist_ok=True)
    header = struct.pack("<HHH", 0, 1, len(png_by_size))
    entries = []
    payloads = []
    offset = 6 + 16 * len(png_by_size)
    for size, png_bytes in png_by_size:
        data = _ico_bmp_entry(png_bytes) if size <= 48 else png_bytes
        dim = 0 if size >= 256 else size
        entries.append(
            struct.pack("<BBBBHHII", dim, dim, 0, 0, 1, 32, len(data), offset)
        )
        payloads.append(data)
        offset += len(data)
    path.write_bytes(header + b"".join(entries) + b"".join(payloads))


def _write_icns(path: Path, svg: str, rsvg: str | None) -> None:
    """Write a PNG-backed ICNS bundle icon for macOS Finder / Spotlight / Dock."""
    path.parent.mkdir(parents=True, exist_ok=True)
    cache: dict[int, bytes] = {}
    entries = []
    for kind, size in (
        ("icp4", 16),
        ("icp5", 32),
        ("icp6", 64),
        ("ic07", 128),
        ("ic08", 256),
        ("ic09", 512),
        ("ic10", 1024),
        ("ic11", 32),
        ("ic12", 64),
        ("ic13", 256),
        ("ic14", 512),
    ):
        payload = cache.setdefault(size, _render_svg_png(svg, size, rsvg))
        entries.append(
            kind.encode("ascii") + (8 + len(payload)).to_bytes(4, "big") + payload
        )
    body = b"".join(entries)
    path.write_bytes(b"icns" + (8 + len(body)).to_bytes(4, "big") + body)


def _write_android_vector(path: Path, palette: dict[str, str]) -> None:
    """Generate Android API 26+ adaptive icon foreground VectorDrawable (108dp)."""
    # Adaptive icon safe zone is centered 66dp inside 108dp (~20% margin on each side).
    scale, tx, ty = _transform_params(108.0, 0.21)

    def tr(pt: tuple[float, float]) -> tuple[float, float]:
        return pt[0] * scale + tx, pt[1] * scale + ty

    lines = [
        '<vector xmlns:android="http://schemas.android.com/apk/res/android"',
        '    android:width="108dp"',
        '    android:height="108dp"',
        '    android:viewportWidth="108"',
        '    android:viewportHeight="108">',
    ]
    for name, keys in _FACETS:
        coords = [tr(_V[k]) for k in keys]
        path_data = (
            f"M{coords[0][0]:.2f},{coords[0][1]:.2f} "
            + " ".join(f"L{x:.2f},{y:.2f}" for x, y in coords[1:])
            + " Z"
        )
        lines.append(
            f'    <path android:fillColor="{palette[name]}" '
            f'android:pathData="{path_data}" />'
        )
    lines.append("</vector>\n")
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text("\n".join(lines), encoding="utf-8")


def main() -> None:
    rsvg = _find_rsvg_convert()
    brand = ROOT / "assets/brand"
    brand.mkdir(parents=True, exist_ok=True)

    # 1. Launcher / Dock rounded tiles (pure white #FFFFFF light tile + deep midnight dark tile).
    light_tile_svg = _build_svg(
        LIGHT_PALETTE, margin_ratio=0.145, tile_fill="#FFFFFF", tile_radius=232.0
    )
    dark_tile_svg = _build_svg(
        DARK_PALETTE, margin_ratio=0.145, tile_fill="#111827", tile_radius=232.0
    )

    (brand / "app_icon.png").write_bytes(_render_svg_png(light_tile_svg, SIZE, rsvg))
    (brand / "app_icon_dark.png").write_bytes(
        _render_svg_png(dark_tile_svg, SIZE, rsvg)
    )

    # 2. Transparent UI logos used inside AppLogo rounded-square badges.
    logo_light_svg = _build_svg(LIGHT_PALETTE, margin_ratio=0.075)
    logo_dark_svg = _build_svg(DARK_PALETTE, margin_ratio=0.075)
    (brand / "app_logo.png").write_bytes(_render_svg_png(logo_light_svg, SIZE, rsvg))
    (brand / "app_logo_dark.png").write_bytes(
        _render_svg_png(logo_dark_svg, SIZE, rsvg)
    )

    # 3. macOS AppIcon catalog + dynamic Light/Dark Dock image sets + ICNS bundle icon.
    app_icon_set = ROOT / "macos/Runner/Assets.xcassets/AppIcon.appiconset"
    app_icon_set.mkdir(parents=True, exist_ok=True)
    for old in app_icon_set.glob("app_icon_*.png"):
        old.unlink()
    for size in (16, 32, 64, 128, 256, 512, 1024):
        (app_icon_set / f"app_icon_aqua_{size}.png").write_bytes(
            _render_svg_png(light_tile_svg, size, rsvg)
        )

    for name, tile_svg in (
        ("DclashDockIconLight.imageset", light_tile_svg),
        ("DclashDockIconDark.imageset", dark_tile_svg),
    ):
        image_set = ROOT / "macos/Runner/Assets.xcassets" / name
        image_set.mkdir(parents=True, exist_ok=True)
        for old in image_set.glob("icon_*.png"):
            old.unlink()
        (image_set / "icon_512.png").write_bytes(_render_svg_png(tile_svg, 512, rsvg))
        (image_set / "icon_1024.png").write_bytes(
            _render_svg_png(tile_svg, 1024, rsvg)
        )
        (image_set / "Contents.json").write_text(
            "{\n"
            '  "images" : [\n'
            '    { "filename" : "icon_512.png", "idiom" : "mac", "scale" : "1x" },\n'
            '    { "filename" : "icon_1024.png", "idiom" : "mac", "scale" : "2x" }\n'
            "  ],\n"
            '  "info" : { "author" : "xcode", "version" : 1 }\n'
            "}\n",
            encoding="utf-8",
        )

    # Bundle ICNS defaults to the crisp pure-white-background 2F crane tile.
    _write_icns(ROOT / "macos/Runner/Resources/Dclash.icns", light_tile_svg, rsvg)

    # 4. Windows executable icon (multi-size ICO).
    _write_ico(
        ROOT / "windows/runner/resources/app_icon.ico",
        [
            (s, _render_svg_png(light_tile_svg, s, rsvg))
            for s in (16, 24, 32, 48, 64, 128, 256)
        ],
    )

    # 5. Android mipmap PNGs + API 26+ adaptive icon vector drawables & pure white background.
    for density, size in {
        "mdpi": 48,
        "hdpi": 72,
        "xhdpi": 96,
        "xxhdpi": 144,
        "xxxhdpi": 192,
    }.items():
        directory = ROOT / f"android/app/src/main/res/mipmap-{density}"
        directory.mkdir(parents=True, exist_ok=True)
        for duplicate in directory.glob("ic_launcher*.webp"):
            duplicate.unlink()
        png = _render_svg_png(light_tile_svg, size, rsvg)
        (directory / "ic_launcher.png").write_bytes(png)
        (directory / "ic_launcher_round.png").write_bytes(png)

    _write_android_vector(
        ROOT / "android/app/src/main/res/drawable/ic_launcher_foreground.xml",
        LIGHT_PALETTE,
    )
    _write_android_vector(
        ROOT / "android/app/src/main/res/drawable/ic_launcher_foreground_tv.xml",
        LIGHT_PALETTE,
    )
    (
        ROOT / "android/app/src/main/res/values/ic_launcher_background.xml"
    ).write_text(
        '<?xml version="1.0" encoding="utf-8"?>\n'
        "<resources>\n"
        '    <color name="ic_launcher_background">#FFFFFF</color>\n'
        "</resources>\n",
        encoding="utf-8",
    )

    # 6. System tray icons:
    # - macOS menu bar template (1x=24x17, 2x=48x34, 3x=72x51): compact landscape canvas
    #   matching the origami crane's ~1.44:1 aspect ratio with refined hairline seams for
    #   bright, crisp 1:1 Retina rendering in the menu bar.
    tray_template_svg = _build_svg(
        TEMPLATE_PALETTE,
        margin_ratio=0.02,
        template_seam_width=28.0,
        canvas_w=1200,
        canvas_h=850,
    )
    for rel, w_px, h_px in (
        ("tray_template.png", 24, 17),
        ("2.0x/tray_template.png", 48, 34),
        ("3.0x/tray_template.png", 72, 51),
    ):
        target = brand / rel
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_bytes(_render_svg_png(tray_template_svg, w_px, rsvg, height=h_px))

    # - Linux & Windows full-color crisp origami crane tray icons (tight square crop, transparent bg).
    tray_color_svg = _build_svg(TRAY_COLOR_PALETTE, margin_ratio=0.015)
    for rel, px in (
        ("tray.png", 48),
        ("2.0x/tray.png", 96),
        ("3.0x/tray.png", 144),
    ):
        target = brand / rel
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_bytes(_render_svg_png(tray_color_svg, px, rsvg))

    _write_ico(
        brand / "tray.ico",
        [
            (s, _render_svg_png(tray_color_svg, s, rsvg))
            for s in (16, 24, 32, 48, 64)
        ],
    )


if __name__ == "__main__":
    main()
