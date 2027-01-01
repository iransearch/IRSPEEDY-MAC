import Cocoa
import FlutterMacOS

// A standalone panel stays available when the dashboard is miniaturized.
// Keep only geometry and display choices on disk, never a connection snapshot.
private final class FloatingHost {
    private let host: FlutterMethodChannel
    private weak var owner: NSWindow?
    private var widget: FloatingPanel?

    init(_ messenger: FlutterBinaryMessenger, owner: NSWindow) {
        self.owner = owner
        host = FlutterMethodChannel(name: "com.irspeedy.client.mac/widgetHost", binaryMessenger: messenger)
        host.setMethodCallHandler { [weak self] call, result in
            guard let self else { return result(false) }
            switch call.method {
            case "open":
                guard let owner = self.owner, let payload = call.arguments as? [String: Any]
                else { return result(false) }
                if self.widget == nil { self.widget = FloatingPanel(owner, self.host, payload) }
                result(self.widget != nil)
            case "update":
                if let payload = call.arguments as? [String: Any] { self.widget?.publish(payload) }
                result(nil)
            case "close":
                self.widget?.stop()
                self.widget = nil
                result(nil)
            case "reveal":
                NSApp.activate(ignoringOtherApps: true)
                self.owner?.deminiaturize(nil)
                self.owner?.makeKeyAndOrderFront(nil)
                result(nil)
            default: result(FlutterMethodNotImplemented)
            }
        }
    }
}

private final class FloatingWindowPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    private var press: NSEvent?
    override func sendEvent(_ event: NSEvent) {
        if event.type == .leftMouseDown { press = event }
        if event.type == .leftMouseUp { press = nil }
        super.sendEvent(event)
    }
    func beginDrag() {
        guard let event = press, NSEvent.pressedMouseButtons & 1 != 0 else { return }
        press = nil
        performDrag(with: event)
    }
}

private final class FloatingPanel: NSObject {
    private let engine = FlutterEngine(name: "IRSPEEDYFloating", project: nil, allowHeadlessExecution: true)
    private let window = FloatingWindowPanel(contentRect: NSRect(x: 0, y: 0, width: 280, height: 148),
                                            styleMask: [.borderless], backing: .buffered, defer: true)
    private let defaults = UserDefaults.standard
    private let key = "floatingPanelV1"
    private var pipe: FlutterMethodChannel?
    private var latest: [String: Any]
    private var ready = false, stopped = false
    private var anchor: NSPoint
    private var preferences: [String: Any]

    init?(_ owner: NSWindow, _ dashboard: FlutterMethodChannel, _ data: [String: Any]) {
        latest = data
        preferences = defaults.dictionary(forKey: key) ?? [:]
        let frame = owner.frame
        let space = owner.screen?.visibleFrame ?? frame
        let x = frame.minX - space.minX >= 300 ? frame.minX - 158 : frame.maxX + 158
        anchor = NSPoint(x: x, y: frame.maxY - 40)
        if let position = defaults.string(forKey: key + ".anchor") {
            anchor = NSPointFromString(position)
        }
        super.init()
        guard engine.run(withEntrypoint: "floatingMain") else { return nil }
        let channel = FlutterMethodChannel(name: "com.irspeedy.client.mac/floating", binaryMessenger: engine.binaryMessenger)
        pipe = channel
        channel.setMethodCallHandler { [weak self, weak dashboard] call, result in
            guard let self, !self.stopped else { return result(nil) }
            switch call.method {
            case "ready":
                self.ready = true
                result(["data": self.latest, "options": self.preferences] as [String: Any])
            case "layout":
                if let config = call.arguments as? [String: Any] { self.layout(config) }
                result(nil)
            case "drag":
                result(nil)
                self.window.beginDrag()
                if self.window.isVisible {
                    self.anchor = NSPoint(x: self.window.frame.midX, y: self.window.frame.maxY)
                    self.fit(self.window.frame.size)
                    self.defaults.set(NSStringFromPoint(self.anchor), forKey: self.key + ".anchor")
                }
            case "power", "mode", "picker", "select":
                guard let dashboard, self.ready else { return result(false) }
                dashboard.invokeMethod(call.method, arguments: call.arguments, result: result)
            case "dismiss":
                result(nil)
                dashboard?.invokeMethod("dismiss", arguments: nil)
            default: result(FlutterMethodNotImplemented)
            }
        }

        window.isReleasedWhenClosed = false
        window.hidesOnDeactivate = false
        window.isExcludedFromWindowsMenu = true
        window.isOpaque = false
        window.hasShadow = true
        window.backgroundColor = .clear
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.title = "ویجت IRSPEEDY"

        let container = NSViewController()
        let glass = NSVisualEffectView(frame: NSRect(origin: .zero, size: window.frame.size))
        glass.blendingMode = .behindWindow
        glass.state = .active
        glass.material = .hudWindow
        glass.wantsLayer = true
        glass.layer?.masksToBounds = true
        container.view = glass
        let flutter = FlutterViewController(engine: engine, nibName: nil, bundle: nil)
        flutter.backgroundColor = .clear
        container.addChild(flutter)
        flutter.view.frame = glass.bounds
        flutter.view.autoresizingMask = [.width, .height]
        glass.addSubview(flutter.view)
        window.contentViewController = container
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(stop), name: NSApplication.willTerminateNotification, object: nil)
        center.addObserver(self, selector: #selector(screenChanged),
                           name: NSApplication.didChangeScreenParametersNotification, object: nil)
    }

    private func layout(_ config: [String: Any]) {
        guard let page = config["page"] as? String, let percent = config["size"] as? Int,
              let alpha = config["opacity"] as? Int, let pin = config["pin"] as? Bool,
              let dark = config["dark"] as? Bool, (85...120).contains(percent), (40...100).contains(alpha),
              ["compact", "bubble", "servers", "options"].contains(page) else { return }
        let options: [String: Any] = ["size": percent, "opacity": alpha, "pin": pin, "dark": dark]
        if !NSDictionary(dictionary: preferences).isEqual(to: options) {
            preferences = options
            defaults.set(options, forKey: key)
        }
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.level = pin ? .floating : .normal
        let scale = CGFloat(percent) / 100
        let bubble = page == "bubble"
        let width: CGFloat = bubble ? 76 : 280
        let height: CGFloat = bubble ? 76 : page == "compact" ? 148 : 346
        fit(NSSize(width: round(width * scale), height: round(height * scale)))
        window.contentView?.layer?.cornerRadius = bubble ? window.frame.width / 2 : 24 * scale
        window.invalidateShadow()
        if !window.isVisible { window.orderFront(nil) }
    }

    private func fit(_ size: NSSize) {
        let target = NSScreen.screens.first { $0.frame.contains(anchor) } ?? window.screen ?? NSScreen.main
        guard let visible = target?.visibleFrame else { return }
        let x = max(visible.minX, min(visible.maxX - size.width, anchor.x - size.width / 2))
        let y = max(visible.minY, min(visible.maxY - size.height, anchor.y - size.height))
        window.setFrame(NSRect(x: round(x), y: round(y), width: size.width, height: size.height), display: true)
    }

    @objc private func screenChanged() { fit(window.frame.size) }

    func publish(_ snapshot: [String: Any]) {
        guard !stopped else { return }
        latest = snapshot
        if ready { pipe?.invokeMethod("update", arguments: snapshot) }
    }

    @objc func stop() {
        guard !stopped else { return }
        stopped = true
        NotificationCenter.default.removeObserver(self)
        latest.removeAll()
        pipe?.setMethodCallHandler(nil)
        window.orderOut(nil)
        window.contentViewController = nil
        pipe = nil
        engine.shutDownEngine()
    }
}
