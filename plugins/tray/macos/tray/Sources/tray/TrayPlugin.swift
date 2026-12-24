import Cocoa
import FlutterMacOS

public class TrayPlugin: NSObject, FlutterPlugin {
    private var channel: FlutterMethodChannel!
    private var statusItem: TrayStatusItem?
    private var menu: TrayMenu?

    public static func register(with registrar: FlutterPluginRegistrar) {
        let channel = FlutterMethodChannel(name: "tray", binaryMessenger: registrar.messenger)
        let instance = TrayPlugin()
        instance.channel = channel
        registrar.addMethodCallDelegate(instance, channel: channel)
    }

    public func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
        switch call.method {
        case "show":
            result(show(call.arguments as? [String: Any]))
        case "setTitle":
            result(setTitle(call.arguments as? [String: Any]))
        case "hide":
            hide()
            result(true)
        case "openMenu":
            result(openMenu())
        default:
            result(FlutterMethodNotImplemented)
        }
    }

    private func show(_ arguments: [String: Any]?) -> Bool {
        guard let arguments = arguments else {
            return false
        }

        guard let item = statusItem ?? makeStatusItem() else {
            return false
        }

        if let icon = arguments["icon"] as? [String: Any] {
            guard let image = makeImage(icon) else {
                return false
            }
            item.setImage(image, position: icon["position"] as? String ?? "leading")
        }

        item.setToolTip(arguments["toolTip"] as? String ?? "")
        item.setTitle(arguments["title"] as? String ?? "")

        if let items = arguments["menu"] as? [[String: Any]] {
            let masks = arguments["menuIcons"] as? [String: FlutterStandardTypedData] ?? [:]
            let style = TrayMenuStyle(
                theme: arguments["menuTheme"] as? String,
                accent: arguments["menuAccent"] as? Int,
                masks: masks.mapValues { $0.data }
            )
            menu = TrayMenu(
                items: items,
                style: style,
                onSelect: { [weak self] id in
                    self?.channel.invokeMethod("onMenuItemSelected", arguments: ["id": id])
                },
                onClose: { [weak self] in
                    self?.statusItem?.closeMenu()
                }
            )
        }

        return true
    }

    private func setTitle(_ arguments: [String: Any]?) -> Bool {
        guard let statusItem = statusItem else {
            return false
        }
        statusItem.setTitle(arguments?["title"] as? String ?? "")
        return true
    }

    private func hide() {
        statusItem?.remove()
        statusItem = nil
        menu = nil
    }

    private func openMenu() -> Bool {
        guard let statusItem = statusItem, let menu = menu else {
            return false
        }
        statusItem.openMenu(menu)
        return true
    }

    private func makeStatusItem() -> TrayStatusItem? {
        guard let item = TrayStatusItem(onMenuRequested: { [weak self] in
            self?.channel.invokeMethod("onMenuRequested", arguments: nil)
        }) else {
            return nil
        }
        statusItem = item
        return item
    }

    private func makeImage(_ icon: [String: Any]) -> NSImage? {
        let targetHeight = CGFloat(icon["size"] as? Int ?? 18)
        guard targetHeight > 0 else {
            return nil
        }

        var bitmaps: [NSBitmapImageRep] = []
        for rep in icon["reps"] as? [[String: Any]] ?? [] {
            guard let encoded = rep["bytes"] as? String,
                  let data = Data(base64Encoded: encoded, options: .ignoreUnknownCharacters),
                  let bitmap = NSBitmapImageRep(data: data),
                  bitmap.pixelsWide > 0,
                  bitmap.pixelsHigh > 0 else {
                continue
            }
            bitmaps.append(bitmap)
        }
        guard let reference = bitmaps.max(by: { $0.pixelsHigh < $1.pixelsHigh }) else {
            return nil
        }

        let aspectRatio = CGFloat(reference.pixelsWide) / CGFloat(reference.pixelsHigh)
        let pointSize = NSSize(
            width: max(1, (targetHeight * aspectRatio).rounded()),
            height: targetHeight
        )
        let image = NSImage(size: pointSize)
        for bitmap in bitmaps {
            bitmap.size = pointSize
            image.addRepresentation(bitmap)
        }
        image.isTemplate = icon["isTemplate"] as? Bool ?? false
        return image
    }
}
