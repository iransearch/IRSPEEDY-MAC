import Cocoa
import FlutterMacOS

private final class UsagePanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// A child panel follows its parent without resizing the connection window.
/// Keep the view when toggled, but release its engine on session termination.
private final class TrafficDrawer: NSObject {
    private weak var owner: NSWindow?
    private weak var bridge: FlutterMethodChannel?
    private let panel = UsagePanel(contentRect: NSRect(x: 0, y: 0, width: 440, height: 548),
                                   styleMask: [.borderless], backing: .buffered, defer: true)
    private let engine = FlutterEngine(name: "IRSPEEDYUsage", project: nil, allowHeadlessExecution: true)
    private var channel: FlutterMethodChannel?
    private var ready = false, open = false, stopped = false
    private var keys: Any?

    init?(_ window: NSWindow, bridge: FlutterMethodChannel) {
        owner = window
        self.bridge = bridge
        super.init()
        guard engine.run(withEntrypoint: "trafficMain") else { return nil }
        let pipe = FlutterMethodChannel(name: "com.irspeedy.client.mac/usage", binaryMessenger: engine.binaryMessenger)
        channel = pipe
        pipe.setMethodCallHandler { [weak self] call, result in
            guard let self, !self.stopped else { return result(nil) }
            switch call.method {
            case "ready":
                self.ready = true
                if self.open { self.show() }
            case "reset":
                guard self.open, let bridge = self.bridge else { return result(false) }
                bridge.invokeMethod("resetUsage", arguments: nil, result: result)
                return
            case "close": self.hide()
            case "hidden": if !self.open { self.detach() }
            default: return result(FlutterMethodNotImplemented)
            }
            result(nil)
        }
        let view = FlutterViewController(engine: engine, nibName: nil, bundle: nil)
        view.backgroundColor = .clear
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.isExcludedFromWindowsMenu = true
        panel.collectionBehavior = [.transient, .fullScreenAuxiliary]
        panel.isReleasedWhenClosed = false
        panel.contentViewController = view

        let center = NotificationCenter.default
        for name in [NSWindow.willMiniaturizeNotification, NSWindow.willCloseNotification] {
            center.addObserver(self, selector: #selector(ownerHidden), name: name, object: window)
        }
        center.addObserver(self, selector: #selector(ownerHidden), name: NSApplication.willHideNotification, object: nil)
        center.addObserver(self, selector: #selector(stop), name: NSApplication.willTerminateNotification, object: nil)
        for name in [NSWindow.didChangeScreenNotification, NSWindow.didResizeNotification] {
            center.addObserver(self, selector: #selector(reposition), name: name, object: window)
        }
        keys = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.open, event.keyCode == 53,
                  event.window === self.owner || event.window === self.panel else { return event }
            self.channel?.invokeMethod("escape", arguments: nil)
            return nil
        }
    }

    func toggle() {
        if open { hide(); return }
        open = true
        if ready { show() }
    }

    @objc private func reposition() {
        guard open, let owner, let work = owner.screen?.visibleFrame else { return }
        let rect = owner.frame
        let scale = min(1, max(0, work.width - rect.width) / 440)
        let width = floor(440 * scale)
        guard width >= 242 else { hide(immediately: true); return }
        let height = min(work.height, floor(max(280, rect.height - 152) * scale))
        if rect.minX - work.minX < width {
            owner.setFrameOrigin(NSPoint(x: work.minX + width, y: rect.minY))
        }
        let top = owner.frame.maxY - 56 - 12 * scale
        let y = max(work.minY, min(work.maxY - height, floor(top - height)))
        panel.setFrame(NSRect(x: owner.frame.minX - width, y: y, width: width, height: height), display: true)
    }

    private func show() {
        guard let owner, owner.isVisible, !owner.isMiniaturized else { open = false; return }
        reposition()
        guard open else { return }
        if panel.parent == nil { owner.addChildWindow(panel, ordered: .above) }
        panel.orderFront(nil)
        bridge?.invokeMethod("usageVisible", arguments: true)
        channel?.invokeMethod("show", arguments: nil)
    }

    func publish(_ snapshot: Any?) {
        guard open, ready else { return }
        channel?.invokeMethod("update", arguments: snapshot)
    }

    @objc func ownerHidden() { hide(immediately: true) }

    private func hide(immediately: Bool = false) {
        open = false
        bridge?.invokeMethod("usageVisible", arguments: false)
        if ready { channel?.invokeMethod("hide", arguments: immediately) }
        if immediately { detach() }
    }

    private func detach() {
        panel.parent?.removeChildWindow(panel)
        panel.orderOut(nil)
    }

    @objc func stop() {
        guard !stopped else { return }
        stopped = true
        NotificationCenter.default.removeObserver(self)
        if let keys { NSEvent.removeMonitor(keys); self.keys = nil }
        channel?.setMethodCallHandler(nil)
        detach()
        panel.contentViewController = nil
        engine.shutDownEngine()
        channel = nil
    }
}
