import Network
import CoreImage

private func selectedPath(_ url: URL) -> String? {
    let path = url.resolvingSymlinksInPath().standardizedFileURL
    if path.pathExtension == "app" { return applicationPath(path) }
    guard path.path.utf8.count <= 1024, FileManager.default.isExecutableFile(atPath: path.path),
          (try? path.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
    else { return nil }
    return path.path
}

private func selectedFolder(_ root: URL) -> [String]? {
    let keys: [URLResourceKey] = [.isSymbolicLinkKey, .isDirectoryKey]
    guard let items = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys,
        options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return nil }
    var paths = Set<String>(), seen = 0
    while let file = items.nextObject() as? URL {
        seen += 1
        if seen > 25000 { return nil }
        guard let values = try? file.resourceValues(forKeys: Set(keys)), values.isSymbolicLink == false,
              values.isDirectory == false || file.pathExtension == "app" else { continue }
        if let match = selectedPath(file) { paths.insert(match) }
        if paths.count > 128 { return nil }
    }
    return paths.sorted()
}

// The picker requests only rows that Flutter is displaying or about to display.
// Render into a private bitmap on a serial queue, never into the window context.
private enum ApplicationIcon {
    static let queue = DispatchQueue(label: "com.irspeedy.client.mac.icons", qos: .userInitiated)

    static func png(path: String, pixels: Int) -> Data? {
        guard (36...144).contains(pixels), path.hasPrefix("/"), path.utf8.count <= 1024,
              !path.utf8.contains(0), selectedPath(URL(fileURLWithPath: path)) == path,
              let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
                  bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                  colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        else { return nil }

        // Set the point size before creating the context so AppKit selects the
        // appropriate icon representation for this display's backing scale.
        bitmap.size = NSSize(width: 36, height: 36)
        guard let context = NSGraphicsContext(bitmapImageRep: bitmap) else { return nil }
        let bounds = NSRect(origin: .zero, size: bitmap.size)
        let image = NSWorkspace.shared.icon(forFile: path)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        context.imageInterpolation = .high
        image.draw(in: bounds, from: .zero, operation: .copy, fraction: 1)
        NSGraphicsContext.restoreGraphicsState()
        return bitmap.representation(using: .png, properties: [:])
    }
}

@MainActor
private func qrImage(_ value: String) -> Data? {
    guard value.hasPrefix("socks5://"), value.utf8.count < 256,
          let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
    filter.setValue(Data(value.utf8), forKey: "inputMessage")
    filter.setValue("M", forKey: "inputCorrectionLevel")
    guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 8, y: 8)),
          let image = CIContext().createCGImage(output, from: output.extent) else { return nil }
    return NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
}

@MainActor
private final class Desktop: NSObject {
    private weak var window: NSWindow?
    private var bridge: FlutterMethodChannel?
    // The default path can stay on utun across a Wi-Fi/Ethernet handover.
    // Physical monitors invalidate measurements but never decide reachability.
    private let network = [NWPathMonitor(), NWPathMonitor(requiredInterfaceType: .wifi),
                           NWPathMonitor(requiredInterfaceType: .wiredEthernet)]
    private var environment = PoolEnvironment()
    private var started = false
    private var drawer: TrafficDrawer?
    private let history = TrafficHistory()
    private lazy var status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let state = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private let disconnect = NSMenuItem(title: "قطع اتصال", action: #selector(Desktop.stopLink), keyEquivalent: "")
    init(_ window: NSWindow) { self.window = window; super.init() }
    deinit { for monitor in network { monitor.cancel() } }

    func hideUsage() { drawer?.ownerHidden() }

    private func publishEnvironment() {
        bridge?.invokeMethod("environment", arguments: environment.command)
    }

    @objc private func powerChanged(_ notification: Notification) {
        switch notification.name {
        case NSWorkspace.willSleepNotification: environment.setSleeping(true)
        case NSWorkspace.didWakeNotification: environment.setSleeping(false)
        case NSWorkspace.screensDidSleepNotification: environment.screenOff = true
        case NSWorkspace.screensDidWakeNotification: environment.screenOff = false
        default: return
        }
        publishEnvironment()
    }

    @objc private func reveal() {
        NSApp.activate(ignoringOtherApps: true)
        if window?.isMiniaturized == true { window?.deminiaturize(nil) }
        window?.makeKeyAndOrderFront(nil)
    }
    @objc private func stopLink() { bridge?.invokeMethod("disconnect", arguments: nil) }
    @objc private func quit() { NSApp.terminate(self) }

    private func start() {
        if started { return }
        started = true
        let menu = NSMenu()
        menu.autoenablesItems = false
        state.isEnabled = false
        menu.addItem(state)
        menu.addItem(.separator())
        menu.addItem(withTitle: "نمایش IRSPEEDY", action: #selector(reveal), keyEquivalent: "").target = self
        disconnect.target = self
        menu.addItem(disconnect)
        menu.addItem(.separator())
        menu.addItem(withTitle: "خروج از برنامه", action: #selector(quit), keyEquivalent: "q").target = self
        status.menu = menu
        update("idle")
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.didWakeNotification,
                     NSWorkspace.screensDidSleepNotification, NSWorkspace.screensDidWakeNotification] {
            center.addObserver(self, selector: #selector(powerChanged(_:)), name: name, object: nil)
        }
        let queue = DispatchQueue(label: "com.irspeedy.client.mac.network")
        for (index, monitor) in network.enumerated() {
            monitor.pathUpdateHandler = { [weak self] path in
                let online: Bool? = index == 0 ? path.status != .unsatisfied : nil
                DispatchQueue.main.async { [weak self] in
                    self?.environment.pathChanged(online: online)
                    self?.publishEnvironment()
                }
            }
            monitor.start(queue: queue)
        }
    }

    private func update(_ phase: String) {
        let labels = ["connected": "متصل", "starting": "در حال اتصال", "stopping": "در حال قطع",
                      "idle": "قطع"]
        let label = "IRSPEEDY  ·  " + (labels[phase] ?? "قطع")
        state.title = label
        disconnect.isEnabled = ["connected", "starting"].contains(phase)
        if phase != "connected" { drawer?.stop(); drawer = nil }
        let symbol = phase == "connected" ? "checkmark.shield.fill" : "shield"
        status.button?.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
        status.button?.toolTip = label
    }

    private func appearance(_ value: String) {
        NSApp.appearance = value == "dark" ? NSAppearance(named: .darkAqua)
            : value == "light" ? NSAppearance(named: .aqua) : nil
    }

    func handle(_ call: FlutterMethodCall, _ result: @escaping FlutterResult, _ channel: FlutterMethodChannel) -> Bool {
        let defaults = UserDefaults.standard
        switch call.method {
        case "desktopReady":
            bridge = channel
            start()
            publishEnvironment()
            let mode = defaults.string(forKey: "appearance") ?? "system"
            appearance(mode)
            result(mode)
        case "appearance":
            guard let mode = call.arguments as? String, ["system","light","dark"].contains(mode)
            else { result(false); return true }
            defaults.set(mode, forKey: "appearance")
            appearance(mode)
            result(true)
        case "status":
            update(call.arguments as? String ?? "idle")
            result(nil)
        case "toggleUsage":
            guard let window else { result(nil); return true }
            if drawer == nil { drawer = TrafficDrawer(window, bridge: channel) }
            guard let drawer else {
                result(FlutterError(code: "drawer", message: nil, details: nil))
                return true
            }
            drawer.toggle()
            result(nil)
        case "usageSnapshot":
            if var payload = call.arguments as? [String: Any] {
                payload["since"] = history.since
                drawer?.publish(payload)
            }
            result(nil)
        case "appCounters", "saveCounters", "resetCounters":
            history.handle(call.method, value: call.arguments as? String, completion: result)
        case "applicationIcon":
            guard let args = call.arguments as? [String: Any],
                  let path = args["path"] as? String, let pixels = args["pixels"] as? Int
            else { result(nil); return true }
            ApplicationIcon.queue.async {
                let data = autoreleasepool { ApplicationIcon.png(path: path, pixels: pixels) }
                DispatchQueue.main.async {
                    result(data.map { FlutterStandardTypedData(bytes: $0) })
                }
            }
        case "qr":
            if let value = call.arguments as? String, let data = qrImage(value) {
                result(FlutterStandardTypedData(bytes: data))
            } else { result(nil) }
        case "renew":
            guard let text = call.arguments as? String, text.utf8.count <= 2048,
                  let url = URL(string: text), url.scheme?.lowercased() == "https",
                  let host = url.host?.lowercased(), url.user == nil, url.password == nil,
                  url.fragment == nil, (url.port ?? 443) == 443,
                  ["ir-speedy.online", "irspeedy.us", "irspeedy.com", "irspeedy.ir"].contains(where: {
                      host == $0 || host.hasSuffix("." + $0)
                  }) || (host == "t.me" && url.path.lowercased().range(
                      of: "^/(digi|ir)speedy(_?bot)?(/|$)", options: .regularExpression) != nil)
            else { result(false); return true }
            result(NSWorkspace.shared.open(url))
        case "pickFolder", "pickFiles":
            guard let window else { result(nil); return true }
            let folder = call.method == "pickFolder"
            let panel = NSOpenPanel()
            panel.canChooseDirectories = folder
            panel.canChooseFiles = !folder
            panel.allowsMultipleSelection = !folder
            panel.treatsFilePackagesAsDirectories = !folder
            panel.beginSheetModal(for: window) { answer in
                guard answer == .OK, let first = panel.urls.first else { result([String]()); return }
                let urls = panel.urls
                DispatchQueue.global(qos: .userInitiated).async {
                    let paths: [String]? = folder ? selectedFolder(first) : urls.compactMap(selectedPath)
                    DispatchQueue.main.async {
                        guard let paths, !paths.isEmpty, paths.count <= 128,
                              folder || paths.count == urls.count else {
                            result(FlutterError(code: "selection", message: nil, details: nil))
                            return
                        }
                        result(paths)
                    }
                }
            }
        default: return false
        }
        return true
    }
}
