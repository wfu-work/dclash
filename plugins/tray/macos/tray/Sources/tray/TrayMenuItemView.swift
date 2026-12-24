import AppKit

/// The same native appearance and tint are shared by every submenu. A nil
/// appearance lets AppKit keep tracking the system without changing NSApp.
struct TrayMenuStyle {
    let appearance: NSAppearance?
    let accent: NSColor
    let icons: [String: NSImage]

    init(theme: String?, accent: Int?, masks: [String: Data]) {
        switch theme {
        case "dark": appearance = NSAppearance(named: .darkAqua)
        case "light": appearance = NSAppearance(named: .aqua)
        default: appearance = nil
        }
        if let rgb = accent {
            let base = NSColor(srgbRed: CGFloat((rgb >> 16) & 255) / 255,
                               green: CGFloat((rgb >> 8) & 255) / 255,
                               blue: CGFloat(rgb & 255) / 255, alpha: 1)
            self.accent = NSColor(name: nil) { appearance in
                appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
                    ? base.blended(withFraction: 0.32, of: .white) ?? base : base
            }
        } else {
            self.accent = .controlAccentColor
        }
        icons = masks.compactMapValues(Self.template)
    }

    private static func template(_ alpha: Data) -> NSImage? {
        let side = 48
        guard alpha.count == side * side,
              let bitmap = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side,
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 4 * side, bitsPerPixel: 32
              ), let pixels = bitmap.bitmapData else { return nil }
        for (index, value) in alpha.enumerated() {
            pixels[index * 4 + 3] = value
        }
        let image = NSImage(size: NSSize(width: 16, height: 16))
        image.addRepresentation(bitmap)
        return image
    }
}

final class TrayMenuItemView: NSView {
    struct Content {
        let label: String
        let detail: String?
        let icon: NSImage?
        let statusTone: String?
        let isSwitch: Bool
        let checked: Bool
        let enabled: Bool
        let hasSubmenu: Bool
    }

    private static let titleFont = NSFont.menuFont(ofSize: 13)
    private static let headerFont = NSFont.systemFont(ofSize: 13, weight: .semibold)
    private static let detailFont = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)
    private static let checkmark = symbol("checkmark", size: 12)
    private static let arrow = symbol("chevron.right", size: 10)
    private let content: Content
    private let accent: NSColor
    private let titleX: CGFloat
    private let detailWidth: CGFloat
    private let titleFont: NSFont

    init(content: Content, style: TrayMenuStyle, isRoot: Bool) {
        self.content = content
        accent = style.accent
        let header = content.statusTone != nil
        titleFont = header ? Self.headerFont : Self.titleFont
        titleX = isRoot ? 42 : 34
        detailWidth = min(158, Self.width(content.detail ?? "", font: Self.detailFont))
        let titleWidth = Self.width(content.label, font: titleFont)
        var width = titleX + titleWidth + 18
        if content.isSwitch { width += 42 }
        if content.hasSubmenu { width += 16 }
        if content.detail != nil { width += detailWidth + (header ? 36 : 20) }
        let height: CGFloat = header ? 38 : (isRoot ? 30 : 27)
        let size = NSSize(width: min(356, max(isRoot ? 272 : 160, width)), height: height)
        super.init(frame: NSRect(origin: .zero, size: size))
        autoresizingMask = [.width]
        appearance = style.appearance
        setAccessibilityElement(true)
        setAccessibilityRole(.menuItem)
        setAccessibilityLabel([content.label, content.detail].compactMap { $0 }.joined(separator: ", "))
        setAccessibilityEnabled(content.enabled)
        if content.isSwitch || content.checked {
            setAccessibilityValue(content.checked)
        }
        if width > size.width || detailWidth == 158 {
            toolTip = [content.label, content.detail].compactMap { $0 }.joined(separator: " · ")
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isFlipped: Bool { true }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let highlighted = content.enabled && enclosingMenuItem?.isHighlighted == true
        let header = content.statusTone != nil
        let enabled = content.enabled || header
        let highContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        if highlighted {
            let highlight = highContrast ? NSColor.selectedContentBackgroundColor : accent.withAlphaComponent(0.16)
            highlight.setFill()
            NSBezierPath(roundedRect: bounds.insetBy(dx: 6, dy: 1), xRadius: 6, yRadius: 6).fill()
        }

        let inverted = highlighted && highContrast
        let primary: NSColor = inverted ? .alternateSelectedControlTextColor : enabled ? .labelColor : .disabledControlTextColor
        let secondary = enabled && !highlighted && !highContrast ? primary.withAlphaComponent(0.68) : primary
        let tint = inverted || !enabled ? primary : accent
        if let icon = content.icon {
            drawSymbol(icon, centerX: titleX - 18, color: header || highlighted ? tint : secondary)
        } else if content.checked && !content.isSwitch {
            drawSymbol(Self.checkmark, centerX: 18, color: tint)
        }

        var trailing = bounds.maxX - 18
        if content.isSwitch {
            drawSwitch(endX: trailing)
            trailing -= 40
        } else if content.hasSubmenu {
            drawSymbol(Self.arrow, centerX: trailing - 4, color: secondary)
            trailing -= 17
        }
        if let detail = content.detail {
            // Keep both columns readable even with long Unicode node names.
            let width = min(detailWidth, (trailing - titleX - 16) * 0.55)
            drawText(detail, x: trailing - width, width: width, color: secondary, font: Self.detailFont)
            trailing -= width
            if let tone = content.statusTone {
                let color: NSColor
                switch tone {
                case "success": color = .systemGreen
                case "busy": color = .systemOrange
                case "error": color = .systemRed
                default: color = .secondaryLabelColor
                }
                color.setFill()
                NSBezierPath(ovalIn: NSRect(x: trailing - 13, y: bounds.midY - 3.5, width: 7, height: 7)).fill()
                trailing -= 13
            }
            trailing -= 14
        }
        drawText(content.label, x: titleX, width: trailing - titleX, color: primary, font: titleFont)
    }

    private func drawSwitch(endX: CGFloat) {
        let track = NSRect(x: endX - 26, y: bounds.midY - 7.5, width: 26, height: 15)
        let color = content.checked ? accent : NSColor.labelColor.withAlphaComponent(0.32)
        color.withAlphaComponent(color.alphaComponent * (content.enabled ? 1 : 0.45)).setFill()
        NSBezierPath(roundedRect: track, xRadius: 7.5, yRadius: 7.5).fill()
        NSColor.white.withAlphaComponent(content.enabled ? 1 : 0.75).setFill()
        let x = content.checked ? track.maxX - 13 : track.minX + 2
        NSBezierPath(ovalIn: NSRect(x: x, y: track.minY + 2, width: 11, height: 11)).fill()
    }

    override func mouseUp(with event: NSEvent) {
        guard content.enabled, !content.hasSubmenu, let item = enclosingMenuItem,
              let action = item.action else { return }
        var root = item.menu
        while let parent = root?.supermenu { root = parent }
        root?.cancelTracking()
        NSApp.sendAction(action, to: item.target, from: item)
    }

    private func drawText(_ text: String, x: CGFloat, width: CGFloat, color: NSColor, font: NSFont) {
        guard width > 0 else { return }
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        let height = ceil(font.ascender - font.descender + font.leading)
        let rect = NSRect(x: x, y: (bounds.height - height) / 2, width: width, height: height)
        (text as NSString).draw(
            with: rect,
            options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
            attributes: [.font: font, .foregroundColor: color, .paragraphStyle: style]
        )
    }

    private func drawSymbol(_ image: NSImage, centerX: CGFloat, color: NSColor) {
        let size = image.size
        let rect = NSRect(
            x: centerX - size.width / 2, y: (bounds.height - size.height) / 2,
            width: size.width, height: size.height
        )
        let tinted = NSImage(size: size, flipped: false) { bounds in
            image.draw(in: bounds)
            color.setFill()
            bounds.fill(using: .sourceIn)
            return true
        }
        tinted.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }

    private static func width(_ text: String, font: NSFont) -> CGFloat {
        ceil((text as NSString).size(withAttributes: [.font: font]).width)
    }

    private static func symbol(_ name: String, size: CGFloat) -> NSImage {
        let configuration = NSImage.SymbolConfiguration(pointSize: size, weight: .semibold)
        return NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(configuration) ?? NSImage()
    }
}
