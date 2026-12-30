import Cocoa
import FlutterMacOS
import ServiceManagement
import Security
import UniformTypeIdentifiers

// XPC responses and errors arrive on arbitrary queues and can race the timeout.
// Consume the Flutter callback only once, always on the platform thread.
@MainActor
private final class TunnelResponse<Value: Sendable> {
    private var completion: ((Value) -> Void)?

    init(_ completion: @escaping (Value) -> Void) { self.completion = completion }

    nonisolated func receive(_ value: Value) {
        DispatchQueue.main.async {
            guard let callback = self.completion else { return }
            self.completion = nil
            callback(value)
        }
    }
}

class MainFlutterWindow: NSWindow, NSWindowDelegate {
    private var bridge: FlutterMethodChannel?
    private var client: NSXPCConnection?
    private var clock: NSXPCConnection?
    private var clockInterrupted = false
    private lazy var desktop = Desktop(self)
    private var stopping = false
    private let keychainQueue = DispatchQueue(label: "com.irspeedy.client.mac.keychain", qos: .userInitiated)
    private let service = SMAppService.daemon(plistName: tunnelLabel + ".plist")

    override func awakeFromNib() {
        let controller = FlutterViewController()
        contentViewController = controller
        RegisterGeneratedPlugins(registry: controller)
        let channel = FlutterMethodChannel(name: "com.irspeedy.client.mac/control",
                                          binaryMessenger: controller.engine.binaryMessenger)
        bridge = channel
        channel.setMethodCallHandler { [weak self] call, result in
            guard let self else { return result(FlutterMethodNotImplemented) }
            self.handle(call, result)
        }
        super.awakeFromNib()
        delegate = self
        contentMinSize = NSSize(width: 420, height: 610)
        setContentSize(NSSize(width: 968, height: 716))
        if let screen {
            var bounds = constrainFrameRect(frame, to: screen)
            bounds.size.height = min(bounds.height, screen.visibleFrame.height)
            setFrame(bounds, display: true)
        }
        center()
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        sender.orderOut(nil)
        return false
    }

    private func keychain(_ action: String, _ value: String?, _ result: @escaping FlutterResult) {
        // A delayed save must never run after a subsequent logout deletion.
        keychainQueue.async {
            let item: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: "com.irspeedy.client.mac.account",
                kSecAttrAccount as String: "login"
            ]
            var status: OSStatus = errSecParam
            var answer: String?
            switch action {
            case "read":
                var query = item
                query[kSecReturnData as String] = true
                var data: CFTypeRef?
                status = SecItemCopyMatching(query as CFDictionary, &data)
                if let payload = data as? Data { answer = String(data: payload, encoding: .utf8) }
            case "save":
                guard let text = value else { break }
                let changes: [String: Any] = [kSecValueData as String: Data(text.utf8)]
                status = SecItemUpdate(item as CFDictionary, changes as CFDictionary)
                if status == errSecItemNotFound {
                    status = SecItemAdd(item.merging(changes) { _, rhs in rhs } as CFDictionary, nil)
                }
            default:
                status = SecItemDelete(item as CFDictionary)
            }
            let ok = status == errSecSuccess || (action != "save" && status == errSecItemNotFound)
            let stored = answer
            DispatchQueue.main.async {
                if ok { result(stored) }
                else { result(FlutterError(code: "keychain", message: nil, details: nil)) }
            }
        }
    }

    private func handle(_ call: FlutterMethodCall, _ result: @escaping FlutterResult) {
        if let bridge, desktop.handle(call, result, bridge) { return }
        if Maintenance.handle(call, result) { return }
        switch call.method {
        case "preferences":
            result(UserDefaults.standard.string(forKey: "routePreferences.v1"))
        case "savePreferences":
            guard let text = call.arguments as? String, text.utf8.count < 512 * 1024,
                  let object = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
                  Set(object.keys).isSubset(of: ["apps", "split", "direct", "vpn", "shield", "smart", "gaming", "reconnect"])
            else { return result(false) }
            UserDefaults.standard.set(text, forKey: "routePreferences.v1")
            result(true)
        case "applications":
            DispatchQueue.global(qos: .userInitiated).async {
                let paths = applicationPaths()
                DispatchQueue.main.async { result(paths) }
            }
        case "pickApps":
            let picker = NSOpenPanel()
            picker.canChooseFiles = true
            picker.canChooseDirectories = false
            picker.allowsMultipleSelection = true
            picker.allowedContentTypes = [.applicationBundle]
            picker.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
            picker.beginSheetModal(for: self) { response in
                result(response == .OK ? picker.urls.compactMap(applicationPath) : [String]())
            }
        case "sharingSettings":
            if let url = URL(string: "x-apple.systempreferences:com.apple.Sharing-Settings.extension") {
                result(NSWorkspace.shared.open(url))
            } else { result(false) }

        case "read", "save", "forget":
            keychain(call.method, call.arguments as? String, result)
        case "installID":
            let defaults = UserDefaults.standard
            if let id = defaults.string(forKey: "installation"),
               id.range(of: "^[0-9A-Fa-f]{32}$", options: .regularExpression) != nil {
                return result(id)
            }
            let id = UUID().uuidString.replacingOccurrences(of: "-", with: "")
            defaults.set(id, forKey: "installation")
            result(id)
        case "start":
            guard let json = call.arguments as? String, let data = SessionRequest.canonical(Data(json.utf8)),
                  client == nil,
                  let requirement = peerRequirement(tunnelLabel) else { return result(false) }
            guard let request = try? JSONDecoder().decode(SessionRequest.self, from: data),
                  (request.policy.apps ?? []).allSatisfy({ selectedPath(URL(fileURLWithPath: $0)) == $0 })
            else { return result(FlutterError(code: "apps", message: nil, details: nil)) }
            guard ensureService() else {
                return result(FlutterError(code: service.status == .requiresApproval ? "approval" : "installation",
                                           message: nil, details: nil))
            }
            let link = NSXPCConnection(machServiceName: tunnelLabel, options: .privileged)
            link.remoteObjectInterface = NSXPCInterface(with: TunnelPeer.self)
            link.setCodeSigningRequirement(requirement)
            link.invalidationHandler = { [weak self, weak link] in
                DispatchQueue.main.async {
                    guard let self, let link, self.client === link else { return }
                    self.client = nil
                    self.stopping = false
                }
            }
            client = link
            link.resume()
            invoke(link, result, close: false, start: true) { peer, callback in
                peer.start(data, reply: callback)
            }
        case "stop":
            guard let link = client else { return result(true) }
            stopping = true
            invoke(link, result, close: true) { peer, callback in peer.stop(callback) }
        case "command":
            guard let link = client, !stopping, let line = call.arguments as? String,
                  SessionRequest.command(line) != nil else { return result(false) }
            let reply = TunnelResponse<Bool> { [weak self] value in result(self?.client === link && value) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 6) { reply.receive(false) }
            guard let peer = link.remoteObjectProxyWithErrorHandler({ _ in reply.receive(false) }) as? TunnelPeer
            else { return reply.receive(false) }
            peer.command(line, reply: reply.receive)
        case "timeZone":
            guard let zone = call.arguments as? String else { return result(false) }
            if zone.isEmpty && clock == nil {
                let clean = !clockInterrupted
                clockInterrupted = false
                return result(clean)
            }
            if clock == nil {
                guard let rule = peerRequirement(tunnelLabel), ensureService() else { return result(false) }
                let link = NSXPCConnection(machServiceName: tunnelLabel, options: .privileged)
                link.remoteObjectInterface = NSXPCInterface(with: TunnelPeer.self)
                link.setCodeSigningRequirement(rule)
                let interrupted: @Sendable () -> Void = { [weak self, weak link] in
                    DispatchQueue.main.async { [weak self, weak link] in
                        guard let self, let link, self.clock === link else { return }
                        self.clockInterrupted = true
                        self.clock = nil
                        link.invalidate()
                    }
                }
                link.invalidationHandler = interrupted
                link.interruptionHandler = interrupted
                clockInterrupted = false
                clock = link
                link.resume()
            }
            guard let link = clock else { return result(false) }
            let reply = TunnelResponse<Bool> { [weak self] value in
                guard let self, self.clock === link else { return result(false) }
                if zone.isEmpty || !value {
                    self.clock = nil
                    link.invalidate()
                }
                result(value)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 12) { reply.receive(false) }
            guard let peer = link.remoteObjectProxyWithErrorHandler({ _ in reply.receive(false) }) as? TunnelPeer
            else { return reply.receive(false) }
            peer.timeZone(zone, reply: reply.receive)
        case "traffic":
            guard let link = client else { return result("") }
            let response = TunnelResponse<String> { [weak self] value in
                result(self?.client === link ? value : "")
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 8) { response.receive("") }
            guard let proxy = link.remoteObjectProxyWithErrorHandler({ _ in response.receive("") }) as? TunnelPeer
            else { return response.receive("") }
            proxy.traffic(response.receive)
        default: result(FlutterMethodNotImplemented)
        }
    }

    private func ensureService() -> Bool {
            do {
                // Reload an earlier daemon once when its XPC contract changes.
                // Upgrade on the first explicit tunnel start, respecting denial.
                let defaults = UserDefaults.standard
                let serviceVersion = "irspeedyServiceProtocol"
                if service.status == .enabled && defaults.integer(forKey: serviceVersion) < 3 {
                    try service.unregister()
                }
                if service.status == .notRegistered { try service.register() }
                defaults.set(3, forKey: serviceVersion)
                guard service.status == .enabled else {
                    guard service.status == .requiresApproval else {
                        return false
                    }
                    SMAppService.openSystemSettingsLoginItems()
                    return false
                }
            } catch {
                if service.status == .requiresApproval {
                    SMAppService.openSystemSettingsLoginItems()
                    return false
                }
                return false
            }
        return true
    }

    private func invoke(_ link: NSXPCConnection, _ result: @escaping FlutterResult,
                        close: Bool, start: Bool = false,
                        _ send: (TunnelPeer, @escaping (Bool) -> Void) -> Void) {
        let response = TunnelResponse<Bool> { [weak self] value in
            guard let self, self.client === link else { return result(false) }
            // A status response may arrive while the stop request is in flight.
            if close || (!value && !self.stopping) {
                self.client = nil
                self.stopping = false
                link.invalidate()
            }
            result(value)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + (start ? 48 : 12)) { response.receive(false) }
        guard let proxy = link.remoteObjectProxyWithErrorHandler({ _ in response.receive(false) }) as? TunnelPeer
        else { return response.receive(false) }
        send(proxy, response.receive)
    }
}

private func applicationPath(_ url: URL) -> String? {
    let path = url.resolvingSymlinksInPath().standardizedFileURL
    guard path.pathExtension == "app", path.path.utf8.count <= 1024,
          let info = Bundle(url: path), info.bundleIdentifier != nil,
          info.executableURL != nil else { return nil }
    return path.path
}

private func applicationPaths() -> [String] {
    let fs = FileManager.default
    let roots = [URL(fileURLWithPath: "/Applications"), URL(fileURLWithPath: "/System/Applications"),
                 fs.homeDirectoryForCurrentUser.appendingPathComponent("Applications")]
    var paths = Set<String>()
    for root in roots {
        guard let dirs = fs.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey],
                                       options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { continue }
        while let url = dirs.nextObject() as? URL {
            if dirs.level >= 3 { dirs.skipDescendants() }
            if url.pathExtension == "app", let path = applicationPath(url) { paths.insert(path) }
        }
    }
    return paths.sorted()
}
