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
    private var proxyLease = false
    private var proxyInterrupted = false
    private var clock: NSXPCConnection?
    private var clockInterrupted = false
    private lazy var desktop = Desktop(self)
    private var floatingHost: FloatingHost?
    private var stopping = false
    private let keychainQueue = DispatchQueue(label: "com.irspeedy.client.mac.keychain", qos: .userInitiated)
    private var preparing: Task<Void, Never>?
    private var installing = false
    private var dragOrigin: NSEvent?
    private var originalWindowSize: (height: CGFloat, minimum: NSSize)?
    private lazy var service = SMAppService.daemon(plistName: tunnelLabel + ".plist")
    private lazy var serviceRevision = TunnelService.revision(Bundle.main.bundleURL.appendingPathComponent("Contents/Library"))

    override func awakeFromNib() {
        if Array(CommandLine.arguments.dropFirst()) == ["--verify-service"] && geteuid() != 0 {
            verifySignedService()
        }
        let controller = FlutterViewController()
        contentViewController = controller
        RegisterGeneratedPlugins(registry: controller)
        floatingHost = FloatingHost(controller.engine.binaryMessenger, owner: self)
        let channel = FlutterMethodChannel(name: "com.irspeedy.client.mac/control",
                                          binaryMessenger: controller.engine.binaryMessenger)
        bridge = channel
        channel.setMethodCallHandler { [weak self] call, result in
            guard let self else { return result(FlutterMethodNotImplemented) }
            self.handle(call, result)
        }
        super.awakeFromNib()
        delegate = self
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        titlebarSeparatorStyle = .none
        styleMask.insert(.fullSizeContentView)
        styleMask.remove(.resizable)
        for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            standardWindowButton(button)?.isHidden = true
        }
        contentMinSize = NSSize(width: 420, height: 610)
        setContentSize(NSSize(width: 420, height: 700))
        if let screen {
            var bounds = constrainFrameRect(frame, to: screen)
            bounds.size.height = min(bounds.height, screen.visibleFrame.height)
            setFrame(bounds, display: true)
        }
        center()
    }

    // Exercise both halves of the installed, signed XPC pair. No Flutter
    // startup, credentials, actual system service or proxy settings involved.
    private func verifySignedService() -> Never {
        guard let requirement = peerRequirement(tunnelLabel) else { exit(EXIT_FAILURE) }
        let link = NSXPCConnection(machServiceName: signedCheckLabel, options: [])
        link.remoteObjectInterface = NSXPCInterface(with: TunnelPeer.self)
        link.setCodeSigningRequirement(requirement)
        link.resume()
        let complete = DispatchSemaphore(value: 0)
        guard let remote = link.remoteObjectProxyWithErrorHandler({ _ in exit(EXIT_FAILURE) }) as? TunnelPeer
        else { exit(EXIT_FAILURE) }
        remote.traffic { status in
            guard status.isEmpty else { exit(EXIT_FAILURE) }
            remote.command(ProxyCommand.capability.wire) { supported in
                guard supported else { exit(EXIT_FAILURE) }
                complete.signal()
            }
        }
        guard complete.wait(timeout: .now() + 15) == .success else { exit(EXIT_FAILURE) }
        link.invalidate()
        exit(EXIT_SUCCESS)
    }

    // AppKit needs the original press when Flutter recognizes a header drag.
    override func sendEvent(_ event: NSEvent) {
        if event.type == .leftMouseDown { dragOrigin = event }
        if event.type == .leftMouseUp { dragOrigin = nil }
        super.sendEvent(event)
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        desktop.hideUsage()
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

    private func installApplication(_ result: @escaping FlutterResult) {
        guard !installing, preparing == nil, client == nil, clock == nil,
              !MacInstallation.installed(Bundle.main.bundleURL) else { return result("manual") }
        installing = true
        DispatchQueue.global(qos: .userInitiated).async {
            let failure = MacInstallation.prepare()
            DispatchQueue.main.async {
                if let failure {
                    self.installing = false
                    return result(failure)
                }
                self.openInstalledApplication(result)
            }
        }
    }

    private func openInstalledApplication(_ result: @escaping FlutterResult) {
        let target = MacInstallation.target
        let options = NSWorkspace.OpenConfiguration()
        // Reopen a hidden installed window if one exists. Otherwise request
        // a separate process so the DMG copy cannot be reactivated instead.
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: MacUpdate.identifier)
        options.createsNewApplicationInstance = !running.contains {
            !$0.isTerminated && $0.processIdentifier != getpid() && $0.bundleURL?.path == target.path
        }
        options.activates = true
        NSWorkspace.shared.openApplication(at: target, configuration: options) { app, _ in
            DispatchQueue.main.async {
                guard let app, !app.isTerminated, app.processIdentifier != getpid(),
                      app.bundleURL?.path == target.path else {
                    self.installing = false
                    return result("launchFailed")
                }
                result("opened")
                NSApp.terminate(nil)
            }
        }
    }

    // With fullSizeContentView the Flutter viewport fills the entire frame.
    // Keep the title bar in place, including after a drag onto another screen.
    private func fitSettings(_ points: Int) {
        let height: CGFloat
        let minimum: NSSize
        if points == 0 {
            guard let saved = originalWindowSize else { return }
            originalWindowSize = nil
            height = saved.height
            minimum = saved.minimum
        } else {
            if originalWindowSize == nil {
                originalWindowSize = (frame.height, contentMinSize)
            }
            height = min(700, max(180, CGFloat(points)))
            minimum = NSSize(width: contentMinSize.width, height: 180)
        }
        let visible = screen?.visibleFrame
        var next = frame
        next.size.height = min(height, visible?.height ?? height)
        next.origin.y = frame.maxY - next.height
        if let visible {
            next.origin.y = max(visible.minY, min(next.origin.y, visible.maxY - next.height))
        }
        if points != 0 { contentMinSize = minimum }
        if frame != next { setFrame(next, display: true, animate: false) }
        if points == 0 { contentMinSize = minimum }
    }

    private func handle(_ call: FlutterMethodCall, _ result: @escaping FlutterResult) {
        if let bridge, desktop.handle(call, result, bridge) { return }
        if Maintenance.handle(call, result) { return }
        switch call.method {
        case "settingsHeight":
            guard let points = call.arguments as? Int, points >= 0 else {
                return result(FlutterMethodNotImplemented)
            }
            fitSettings(points)
            result(nil)
        case "dragWindow":
            if let press = dragOrigin, NSEvent.pressedMouseButtons & 1 != 0 {
                dragOrigin = nil
                performDrag(with: press)
            }
            result(nil)
        case "minimizeWindow":
            miniaturize(nil)
            result(nil)
        case "closeWindow":
            performClose(nil)
            result(nil)
        case "needsInstallation":
            result(!MacInstallation.installed(Bundle.main.bundleURL))
        case "installApplication":
            installApplication(result)
        case "openApplications":
            result(NSWorkspace.shared.open(MacInstallation.directory))
        case "preferences":
            result(UserDefaults.standard.string(forKey: "routePreferences.v1"))
        case "savePreferences":
            guard let text = call.arguments as? String, text.utf8.count < 512 * 1024,
                  let object = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
                  Set(object.keys).isSubset(of: ["apps", "split", "direct", "vpn", "shield", "smart", "gaming"])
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
        case "startProxy":
            guard client == nil, !stopping,
                  let args = call.arguments as? [String: Any], args.count == 2,
                  let port = args["port"] as? Int32, let pid = args["pid"] as? Int32,
                  (1024...65535).contains(port), pid > 1, pid != getpid() else { return result(false) }
            guard let rule = peerRequirement(tunnelLabel)
            else { return result(FlutterError(code: "coreSignature", message: nil, details: nil)) }
            withService(result) { [self] revision, preparation in
                await startNetwork(.proxy(port, pid), rule, result, revision: revision, preparation: preparation)
            }
        case "proxyActive":
            guard let link = client, proxyLease, !stopping else { return result(false) }
            sendProxy(.status, link, result)
        case "start":
            guard client == nil else { return result(false) }
            guard let json = call.arguments as? String, let data = SessionRequest.canonical(Data(json.utf8))
            else { return result(FlutterError(code: "engine", message: nil, details: nil)) }
            guard let requirement = peerRequirement(tunnelLabel)
            else { return result(FlutterError(code: "coreSignature", message: nil, details: nil)) }
            guard let request = try? JSONDecoder().decode(SessionRequest.self, from: data),
                  (request.policy.apps ?? []).allSatisfy({ selectedPath(URL(fileURLWithPath: $0)) == $0 })
            else { return result(FlutterError(code: "apps", message: nil, details: nil)) }
            withService(result) { [self] revision, preparation in
                await startNetwork(.tunnel(data), requirement, result, revision: revision, preparation: preparation)
            }
        case "stop":
            preparing?.cancel()
            guard let link = client else {
                let restored = !proxyInterrupted
                proxyInterrupted = false
                return result(restored)
            }
            stopping = true
            stopTunnel(link, result)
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
            if clock != nil { return sendZone(zone, result) }
            if zone.isEmpty {
                preparing?.cancel()
                let clean = !clockInterrupted
                clockInterrupted = false
                return result(clean)
            }
            guard let rule = peerRequirement(tunnelLabel) else { return result(false) }
            withService(result) { [self] _, _ in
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
                sendZone(zone, result)
            }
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

    private func sendZone(_ zone: String, _ result: @escaping FlutterResult) {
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
    }

    private func withService(_ result: @escaping FlutterResult,
                             run: @escaping @MainActor (Data, TunnelService.Preparation) async -> Void) {
        guard !installing, preparing == nil else { return result(false) }
        let bundle = Bundle.main.bundleURL
        guard MacInstallation.installed(bundle) else {
            return result(FlutterError(code: "installation", message: nil, details: nil))
        }
        let library = bundle.appendingPathComponent("Contents/Library")
        let fs = FileManager.default
        guard fs.isReadableFile(atPath: library.appendingPathComponent("LaunchDaemons/\(tunnelLabel).plist").path),
              fs.isExecutableFile(atPath: library.appendingPathComponent("LaunchServices/\(tunnelLabel)").path)
        else { return result(FlutterError(code: "incomplete", message: nil, details: nil)) }

        preparing = Task { @MainActor [self] in
            defer { preparing = nil }
            guard !Task.isCancelled else { return result(false) }
            guard let revision = serviceRevision else {
                return result(FlutterError(code: "incomplete", message: nil, details: nil))
            }
            let preparation = await TunnelService.prepare(revision: revision, status: { self.service.status },
                register: { try self.service.register() },
                unregister: { try await self.service.unregister() })
            guard !Task.isCancelled else { return result(false) }
            if case let .failed(issue) = preparation {
                if issue == .approval { SMAppService.openSystemSettingsLoginItems() }
                return result(FlutterError(code: issue.rawValue, message: nil, details: nil))
            }
            await run(revision, preparation)
        }
    }

    // Validate the signed service before transmitting any session data. A
    // failed preflight has not started a child and is safe to retry.
    private func probeTunnel(_ requirement: String) async -> NSXPCConnection? {
        let link = NSXPCConnection(machServiceName: tunnelLabel, options: .privileged)
        link.remoteObjectInterface = NSXPCInterface(with: TunnelPeer.self)
        link.setCodeSigningRequirement(requirement)
        link.invalidationHandler = { [weak self, weak link] in
            DispatchQueue.main.async {
                guard let self, let link, self.client === link else { return }
                self.client = nil
                self.stopping = false
                if self.proxyLease {
                    self.proxyLease = false
                    self.proxyInterrupted = true
                    // A clean stop clears client first. If the daemon crashed,
                    // wake the approved service to recover its own journal.
                    Task { @MainActor [weak self] in
                        guard let self, self.service.status == .enabled else { return }
                        let recovery = await self.probeTunnel(requirement)
                        recovery?.invalidate()
                    }
                }
            }
        }
        link.interruptionHandler = { [weak link] in link?.invalidate() }
        link.resume()
        let reached: Bool = await withCheckedContinuation { continuation in
            let reply = TunnelResponse<Bool> { continuation.resume(returning: $0) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { reply.receive(false) }
            guard let peer = link.remoteObjectProxyWithErrorHandler({ _ in reply.receive(false) }) as? TunnelPeer
            else { return reply.receive(false) }
            peer.traffic { reply.receive($0.isEmpty) }
        }
        guard reached, !Task.isCancelled else {
            link.invalidate()
            return nil
        }
        return link
    }

    private enum NetworkRequest {
        case tunnel(Data)
        case proxy(Int32, Int32)
    }

    private func sendProxy(_ command: ProxyCommand, _ link: NSXPCConnection,
                           _ result: @escaping FlutterResult) {
        let reply = TunnelResponse<Bool> { [weak self] value in
            result(self?.client === link && self?.stopping == false && value)
        }
        let limit: Double = command == .status ? 5 : 15
        DispatchQueue.main.asyncAfter(deadline: .now() + limit) { reply.receive(false) }
        guard let peer = link.remoteObjectProxyWithErrorHandler({ _ in reply.receive(false) }) as? TunnelPeer
        else { return reply.receive(false) }
        peer.command(command.wire, reply: reply.receive)
    }

    private func supportsProxy(_ link: NSXPCConnection) async -> Bool? {
        await withCheckedContinuation { continuation in
            let reply = TunnelResponse<Bool?> { continuation.resume(returning: $0) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) { reply.receive(nil) }
            guard let peer = link.remoteObjectProxyWithErrorHandler({ _ in reply.receive(nil) }) as? TunnelPeer
            else { return reply.receive(nil) }
            peer.command(ProxyCommand.capability.wire) { reply.receive($0) }
        }
    }

    private func startNetwork(_ request: NetworkRequest, _ requirement: String, _ result: @escaping FlutterResult,
                              revision: Data, preparation: TunnelService.Preparation) async {
        var candidate: NSXPCConnection?
        var issue = await TunnelService.handshake(revision: revision, status: { self.service.status }) {
            candidate = await self.probeTunnel(requirement)
            return candidate != nil
        }
        // Ventura can retain an enabled registration even when the job is
        // missing from launchd. Re-register only before a session is claimed.
        if issue == .handshake, candidate == nil,
           TunnelService.claimRepair(revision: revision, preparation: preparation, status: service.status,
                                     idle: client == nil && clock == nil && !proxyInterrupted) {
            let repair = await TunnelService.prepare(revision: revision, repair: true,
                status: { self.service.status }, register: { try self.service.register() },
                unregister: { try await self.service.unregister() })
            if case let .failed(failure) = repair {
                issue = failure
            } else if !Task.isCancelled {
                issue = await TunnelService.handshake(revision: revision, status: { self.service.status }) {
                    candidate = await self.probeTunnel(requirement)
                    return candidate != nil
                }
            }
        }
        guard !Task.isCancelled else {
            candidate?.invalidate()
            return result(false)
        }
        guard issue == nil, let link = candidate else {
            candidate?.invalidate()
            if issue == .approval { SMAppService.openSystemSettingsLoginItems() }
            let code = (issue ?? .handshake).rawValue
            return result(FlutterError(code: code, message: nil, details: nil))
        }
        let data: Data
        switch request {
        case .proxy(let port, let pid):
            let supported = await supportsProxy(link)
            let permission = TunnelService.permissionIssue(service.status)
            guard !Task.isCancelled, supported == true, permission == nil else {
                link.invalidate()
                if Task.isCancelled { return result(false) }
                if permission == .approval { SMAppService.openSystemSettingsLoginItems() }
                let code = permission?.rawValue ?? (supported == false ? "oldService" : "handshake")
                return result(FlutterError(code: code, message: nil, details: nil))
            }
            client = link
            proxyInterrupted = false
            proxyLease = true
            return sendProxy(.start(port: port, pid: pid), link, result)
        case .tunnel(let payload):
            data = payload
        }
        client = link
        let response = TunnelResponse<TunnelStartFailure?> { [weak self] failure in
            guard let self, self.client === link else {
                return result(FlutterError(code: "service", message: nil, details: nil))
            }
            guard !self.stopping else { return result(false) }
            if let failure {
                // Dart releases the session with stop(), including after a
                // timeout. Preserve the link until the helper confirms exit.
                return result(FlutterError(code: failure.rawValue, message: nil, details: nil))
            }
            result(true)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 48) { response.receive(.service) }
        guard let peer = link.remoteObjectProxyWithErrorHandler({ _ in response.receive(.service) }) as? TunnelPeer
        else { return response.receive(.service) }
        peer.start(data) { started in
            if started { return response.receive(nil) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { response.receive(.engine) }
            peer.traffic { marker in response.receive(TunnelStartFailure.reported(marker)) }
        }
    }

    private func stopTunnel(_ link: NSXPCConnection, _ result: @escaping FlutterResult) {
        let response = TunnelResponse<Bool> { [weak self] value in
            guard let self, self.client === link else { return result(false) }
            self.client = nil
            self.proxyLease = false
            self.stopping = false
            link.invalidate()
            result(value)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 12) { response.receive(false) }
        guard let proxy = link.remoteObjectProxyWithErrorHandler({ _ in response.receive(false) }) as? TunnelPeer
        else { return response.receive(false) }
        proxy.stop(response.receive)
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
