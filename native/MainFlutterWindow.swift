import Cocoa
import FlutterMacOS
import ServiceManagement
import Security

// XPC responses and errors arrive on arbitrary queues and can race the timeout.
// Consume the Flutter callback only once, always on the platform thread.
@MainActor
private final class TunnelResponse {
    private var completion: ((Bool) -> Void)?

    init(_ completion: @escaping (Bool) -> Void) { self.completion = completion }

    nonisolated func receive(_ value: Bool) {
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
        setContentSize(NSSize(width: 500, height: 740))
        if let screen {
            var bounds = constrainFrameRect(frame, to: screen)
            bounds.size.height = min(bounds.height, screen.visibleFrame.height)
            setFrame(bounds, display: true)
        }
        center()
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        NSApp.terminate(self)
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
        switch call.method {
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
            let encoder = JSONEncoder()
            encoder.outputFormatting = .withoutEscapingSlashes
            guard let links = call.arguments as? [String], (1...512).contains(links.count),
                  let data = try? encoder.encode(links), data.count + 1 < 8 * 1024 * 1024, client == nil,
                  let requirement = peerRequirement(tunnelLabel) else { return result(false) }
            do {
                if service.status == .notRegistered { try service.register() }
                guard service.status == .enabled else {
                    guard service.status == .requiresApproval else {
                        return result(FlutterError(code: "installation", message: nil, details: nil))
                    }
                    SMAppService.openSystemSettingsLoginItems()
                    return result(FlutterError(code: "approval", message: nil, details: nil))
                }
            } catch {
                return result(FlutterError(code: "installation", message: nil, details: nil))
            }
            let link = NSXPCConnection(machServiceName: tunnelLabel, options: .privileged)
            link.remoteObjectInterface = NSXPCInterface(with: TunnelPeer.self)
            link.setCodeSigningRequirement(requirement)
            client = link
            link.resume()
            invoke(link, result, close: false, start: true) { peer, callback in
                peer.start(data, reply: callback)
            }
        case "stop":
            guard let link = client else { return result(true) }
            stopping = true
            invoke(link, result, close: true) { peer, callback in peer.stop(callback) }
        case "status":
            guard let link = client else { return result(false) }
            invoke(link, result, close: false) { peer, callback in peer.status(callback) }
        default: result(FlutterMethodNotImplemented)
        }
    }

    private func invoke(_ link: NSXPCConnection, _ result: @escaping FlutterResult,
                        close: Bool, start: Bool = false,
                        _ send: (TunnelPeer, @escaping (Bool) -> Void) -> Void) {
        let response = TunnelResponse { [weak self] value in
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
