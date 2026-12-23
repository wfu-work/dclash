import AppKit

final class TrayStatusItem {
    let statusItem: NSStatusItem

    private let contentView: TrayContentView

    init?(onMenuRequested: @escaping () -> Void) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        contentView = TrayContentView(onMenuRequested: onMenuRequested)

        guard let button = statusItem.button else {
            NSStatusBar.system.removeStatusItem(statusItem)
            return nil
        }
        button.addSubview(contentView)
        contentView.translatesAutoresizingMaskIntoConstraints = false
        let heightConstraint = contentView.heightAnchor.constraint(
            equalToConstant: NSStatusBar.system.thickness
        )
        heightConstraint.priority = .defaultHigh
        NSLayoutConstraint.activate([
            contentView.leadingAnchor.constraint(equalTo: button.leadingAnchor),
            contentView.trailingAnchor.constraint(equalTo: button.trailingAnchor),
            contentView.topAnchor.constraint(equalTo: button.topAnchor),
            contentView.bottomAnchor.constraint(equalTo: button.bottomAnchor),
            heightConstraint,
        ])
    }

    func setImage(_ image: NSImage, position: String) {
        if contentView.setImage(image, position: position) {
            statusItem.button?.sizeToFit()
        }
    }

    func setTitle(_ title: String) {
        if contentView.setTitle(title) {
            statusItem.button?.sizeToFit()
        }
    }

    func setToolTip(_ toolTip: String) {
        statusItem.button?.toolTip = toolTip
    }

    func openMenu(_ menu: NSMenu) {
        statusItem.menu = menu
        statusItem.button?.performClick(nil)
    }

    func closeMenu() {
        statusItem.menu = nil
    }

    func remove() {
        statusItem.menu = nil
        NSStatusBar.system.removeStatusItem(statusItem)
    }
}

private final class TrayContentView: NSView {
    private let onMenuRequested: () -> Void

    private let imageView: NSImageView = {
        let view = NSImageView()
        view.imageScaling = .scaleProportionallyDown
        view.isHidden = true
        view.setContentHuggingPriority(.required, for: .horizontal)
        view.setContentCompressionResistancePriority(.required, for: .horizontal)
        return view
    }()

    private let titleView = TrayTitleView()

    private let stackView: NSStackView = {
        let stack = NSStackView()
        stack.orientation = .horizontal
        stack.spacing = 6
        stack.distribution = .equalSpacing
        return stack
    }()

    init(onMenuRequested: @escaping () -> Void) {
        self.onMenuRequested = onMenuRequested
        super.init(frame: .zero)

        titleView.isHidden = true
        addSubview(stackView)
        stackView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            stackView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            stackView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            stackView.topAnchor.constraint(equalTo: topAnchor, constant: 1),
            stackView.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -1),
        ])

        applyPosition("leading")
        titleView.translatesAutoresizingMaskIntoConstraints = false
        titleView.setContentHuggingPriority(.required, for: .horizontal)
        titleView.setContentCompressionResistancePriority(.required, for: .horizontal)
        NSLayoutConstraint.activate([
            titleView.widthAnchor.constraint(
                greaterThanOrEqualToConstant: TrayTitleView.width
            ),
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func setImage(_ image: NSImage, position: String) -> Bool {
        let wasHidden = imageView.isHidden
        let previousSize = imageView.image?.size ?? .zero
        let sizeChanged = previousSize != image.size
        imageView.image = image
        imageView.isHidden = false
        updateImageTint()
        applyPosition(position)
        return wasHidden != imageView.isHidden || sizeChanged
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateImageTint()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateImageTint()
    }

    private func updateImageTint() {
        guard imageView.image?.isTemplate == true else {
            imageView.contentTintColor = nil
            return
        }
        let appearance = effectiveAppearance.bestMatch(from: [
            .darkAqua,
            .vibrantDark,
            .aqua,
            .vibrantLight,
        ])
        switch appearance {
        case .darkAqua, .vibrantDark:
            imageView.contentTintColor = .white
        default:
            imageView.contentTintColor = .black
        }
    }

    func setTitle(_ title: String) -> Bool {
        titleView.setTitle(title)
    }

    private func applyPosition(_ position: String) {
        let views: [NSView] = position == "trailing"
            ? [titleView, imageView]
            : [imageView, titleView]

        if stackView.arrangedSubviews == views {
            return
        }

        for view in stackView.arrangedSubviews {
            stackView.removeArrangedSubview(view)
        }
        for (index, view) in views.enumerated() {
            stackView.insertArrangedSubview(view, at: index)
        }
    }

    override func mouseDown(with event: NSEvent) {
        onMenuRequested()
    }

    override func rightMouseDown(with event: NSEvent) {
        onMenuRequested()
    }
}
