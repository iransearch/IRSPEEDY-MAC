import Foundation
import Security
import SystemConfiguration
import Darwin

private let queue = DispatchQueue(label: "com.irspeedy.client.mac.tunnel.lifecycle")
// Accessed only from queue. One network owner, either a daemon child (tunnel)
// or the signed client's local listener (proxy), including during teardown.
private var owner: Tunnel?
private var proxyRecoveryPending = true

// A previous daemon may have exited after committing system settings. Never
// run recovery over a live lease or start another mode over a stale one.
private func recoverProxyIfNeeded() -> Bool {
    guard owner == nil else { return false }
    if proxyRecoveryPending { proxyRecoveryPending = IRSProxyRestore() != 1 }
    return !proxyRecoveryPending
}

private func recoverProxyAtLaunch(attempt: Int = 0) {
    guard owner == nil, !recoverProxyIfNeeded(), attempt < 2 else { return }
    queue.asyncAfter(deadline: .now() + .milliseconds(500)) {
        recoverProxyAtLaunch(attempt: attempt + 1)
    }
}

// Keep systemsetup outside the tunnel queue. While it waits for macOS the
// tunnel must still be able to stop, publish status or react to client exit.
private let clockQueue = DispatchQueue(label: "com.irspeedy.client.mac.clock")
private var clockOwner: Tunnel?

private func currentZone() -> String {
    NSTimeZone.resetSystemTimeZone()
    return NSTimeZone.system.identifier
}

private func validZone(_ id: String) -> Bool {
    id.utf8.count <= 80 &&
        id.range(of: "^[A-Za-z0-9_+-]+(/[A-Za-z0-9_+-]+)*$", options: .regularExpression) != nil &&
        (TimeZone.knownTimeZoneIdentifiers.contains(id) || ["GMT", "UTC", "Etc/UTC", "Etc/GMT"].contains(id))
}

private func sameZone(_ first: String, _ second: String) -> Bool {
    if first == second { return true }
    let universal: Set<String> = ["GMT", "UTC", "Etc/GMT", "Etc/UTC"]
    if universal.contains(first) && universal.contains(second) { return true }
    guard validZone(first), validZone(second) else { return false }
    let base = URL(fileURLWithPath: "/usr/share/zoneinfo", isDirectory: true)
    return base.appendingPathComponent(first).resolvingSymlinksInPath().path ==
        base.appendingPathComponent(second).resolvingSymlinksInPath().path
}

// Never run a shell, accept a path or compare regions by offset alone.
private func changeZone(_ id: String) -> Bool {
    guard validZone(id) else { return false }
    if sameZone(currentZone(), id) { return true }
    let task = Process()
    task.executableURL = URL(fileURLWithPath: "/usr/sbin/systemsetup")
    task.arguments = ["-settimezone", id]
    task.environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin"]
    task.standardInput = FileHandle.nullDevice
    task.standardError = FileHandle.nullDevice
    task.standardOutput = FileHandle.nullDevice
    do { try task.run() } catch { return false }
    DispatchQueue.global().asyncAfter(deadline: .now() + 6) {
        if task.isRunning { task.terminate() }
    }
    task.waitUntilExit()
    return sameZone(currentZone(), id)
}

// Retain a root-only record across restarts. Recover on the next daemon launch.
// Only a matching applied zone may be reverted. An intervening manual change
// always wins, even when it has the same UTC offset as the temporary zone.
private struct ZoneLease: Codable {
    let original: String
    let applied: String
    private static let path = "/private/var/db/com.irspeedy.client.mac.timezone"
    func save() -> Bool {
        guard let data = try? JSONEncoder().encode(self) else { return false }
        let fd = open(Self.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { return false }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        do {
            try file.write(contentsOf: data)
            try file.synchronize()
            return true
        } catch {
            unlink(Self.path)
            return false
        }
    }

    func restore() -> Bool {
        guard validZone(original), validZone(applied) else { return false }
        if sameZone(currentZone(), applied) && !changeZone(original) { return false }
        return unlink(Self.path) == 0 || errno == ENOENT
    }

    static func recover() -> Bool {
        let fd = open(path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { return errno == ENOENT }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        var meta = stat()
        guard fstat(fd, &meta) == 0, meta.st_uid == 0,
              (meta.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG),
              (meta.st_mode & 0o077) == 0, meta.st_size > 0, meta.st_size < 1024,
              let data = try? file.readToEnd(),
              let lease = try? JSONDecoder().decode(Self.self, from: data)
        else { return false }
        return lease.restore()
    }
}

// launchd can launch a BundleProgram with a relative argv[0]. Resolve the
// signed helper itself and require the complete installed layout. Never
// accept a core path from argv, the working directory or the XPC client.
private func bundledCore(for executable: URL) throws -> URL {
    guard executable.isFileURL, executable.baseURL == nil, executable.path.hasPrefix("/")
    else { throw TunnelStartFailure.coreLocation }
    let helper = executable.resolvingSymlinksInPath().standardizedFileURL
    let contents = helper.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    guard contents.lastPathComponent == "Contents",
          contents.deletingLastPathComponent().pathExtension == "app",
          helper.path == contents.appendingPathComponent("Library/LaunchServices/\(tunnelLabel)").path
    else { throw TunnelStartFailure.coreLocation }
    return contents.appendingPathComponent("Helpers/ThroneCore")
}

// Copy only data from a bounded regular file, using exclusive creation inside
// the private directory. Close the writer before checking both signed slices.
private func copyCore(from path: URL, to output: URL) throws {
    let fd = open(path.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
    guard fd >= 0 else {
        if errno == ENOENT { throw TunnelStartFailure.incomplete }
        throw TunnelStartFailure.coreAccess
    }
    let source = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    defer { try? source.close() }
    var meta = stat()
    let limit = 512 * 1024 * 1024
    guard fstat(fd, &meta) == 0, (meta.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG),
          meta.st_size > 0, meta.st_size <= off_t(limit)
    else { throw TunnelStartFailure.coreAccess }
    let writer = open(output.path, O_WRONLY | O_CLOEXEC | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
    guard writer >= 0 else { throw TunnelStartFailure.coreStaging }
    let dest = FileHandle(fileDescriptor: writer, closeOnDealloc: true)
    var copied = 0
    while true {
        let data: Data?
        do { data = try source.read(upToCount: 1024 * 1024) }
        catch { throw TunnelStartFailure.coreAccess }
        guard let chunk = data, !chunk.isEmpty else { break }
        copied += chunk.count
        guard off_t(copied) <= meta.st_size else { throw TunnelStartFailure.coreAccess }
        try dest.write(contentsOf: chunk)
    }
    guard off_t(copied) == meta.st_size else { throw TunnelStartFailure.coreAccess }
    guard fchmod(writer, 0o500) == 0 else { throw TunnelStartFailure.coreStaging }
    try dest.close()
}

// A verified private copy prevents a path swap between validation and exec.
// The privileged process never uses caller-controlled temporary directories.
private func privateCore() throws -> URL {
    guard let image = ownSigningInformation()?[kSecCodeInfoMainExecutable as String] as? URL
    else { throw TunnelStartFailure.coreLocation }
    let path = try bundledCore(for: image)
    let fs = FileManager.default
    let parent = geteuid() == 0 ? URL(fileURLWithPath: "/private/var/run", isDirectory: true)
                                : fs.temporaryDirectory
    let base = parent.appendingPathComponent("irspeedy-" + UUID().uuidString, isDirectory: true)
    guard mkdir(base.path, 0o700) == 0 else { throw TunnelStartFailure.coreStaging }
    let output = base.appendingPathComponent("ThroneCore")
    do {
        try copyCore(from: path, to: output)
        var code: SecStaticCode?
        var req: SecRequirement?
        guard let rule = peerRequirement("com.irspeedy.client.mac.core"),
              SecRequirementCreateWithString(rule as CFString, [], &req) == errSecSuccess, let requirement = req,
              SecStaticCodeCreateWithPath(output as CFURL, [], &code) == errSecSuccess, let binary = code,
              SecStaticCodeCheckValidity(binary, SecCSFlags(rawValue: kSecCSCheckAllArchitectures), requirement) == errSecSuccess
        else { throw TunnelStartFailure.coreSignature }
        return output
    } catch {
        try? fs.removeItem(at: base)
        throw (error as? TunnelStartFailure) ?? .coreStaging
    }
}

// Release-only entry point for an unprivileged user. No session data, TUN
// devices, system settings or registration are used by this loopback test.
private func verifyPrivateCore() throws {
    guard geteuid() != 0 else { throw TunnelStartFailure.coreAccess }
    let path = try privateCore()
    defer { try? FileManager.default.removeItem(at: path.deletingLastPathComponent()) }
    let task = Process()
    task.executableURL = path
    task.arguments = ["--self-test"]
    task.environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "HOME": "/var/empty"]
    task.standardInput = FileHandle.nullDevice
    task.standardError = FileHandle.nullDevice
    task.standardOutput = FileHandle.nullDevice
    try task.run()
    task.waitUntilExit()
    guard task.terminationReason == .exit, task.terminationStatus == 0
    else { throw TunnelStartFailure.coreLaunch }
}

private func consoleUser(_ uid: uid_t) -> Bool {
    var active: uid_t = 0
    return uid != 0 && SCDynamicStoreCopyConsoleUser(nil, &active, nil) != nil && uid == active
}

private final class Tunnel: NSObject, TunnelPeer {
    private let uid: uid_t
    private let clientPID: pid_t
    private var child: Process?
    private var coreDirectory: URL?
    private var input: Pipe?
    private var ready = false
    private var closed = false
    private var stopping = false
    private var pending: ((Bool) -> Void)?
    private var startFailure: TunnelStartFailure?
    private var stopReplies: [(Bool) -> Void] = []
    init(uid: uid_t, clientPID: pid_t) {
        self.uid = uid
        self.clientPID = clientPID
    }

    private var stats = "STATS 0 0 0 0"
    private var heartbeat = ProcessInfo.processInfo.systemUptime

    // Access only on clockQueue. A clock peer can outlive the tunnel and
    // must independently revoke its lease on logout or fast user switching.
    private var lease: ZoneLease?
    private var clockClosed = false
    private var pendingRestore = false
    private var clockRevision = 0

    private func restoreZone() -> Bool {
        guard clockOwner === self, let value = lease else {
            if pendingRestore && clockOwner == nil { pendingRestore = !ZoneLease.recover() }
            return !pendingRestore
        }
        pendingRestore = true
        guard value.restore() else { return false }
        pendingRestore = false
        lease = nil
        clockOwner = nil
        clockRevision += 1
        return true
    }

    private func monitorClock(_ revision: Int, attempts: Int = 0) {
        clockQueue.asyncAfter(deadline: .now() + 5) { [weak self] in
            guard let self, self.clockRevision == revision, clockOwner === self,
                  let active = self.lease else { return }
            if self.pendingRestore || self.clockClosed || !consoleUser(self.uid) ||
                !sameZone(currentZone(), active.applied) {
                if self.restoreZone() { return }
                if attempts >= 2 {
                    // Keep the journal. Recover on the next explicit request
                    // or daemon start instead of repeatedly invoking a failing tool.
                    self.lease = nil
                    clockOwner = nil
                    return
                }
                self.monitorClock(revision, attempts: attempts + 1)
            } else {
                self.monitorClock(revision)
            }
        }
    }

    func timeZone(_ zone: String, reply: @escaping (Bool) -> Void) {
        clockQueue.async {
            if zone.isEmpty { return reply(self.restoreZone()) }
            guard !self.clockClosed, clockOwner == nil, consoleUser(self.uid),
                  validZone(zone), ZoneLease.recover() else { return reply(false) }
            let original = currentZone()
            guard validZone(original), consoleUser(self.uid) else { return reply(false) }
            let value = ZoneLease(original: original, applied: zone)
            guard value.save() else { return reply(false) }
            self.pendingRestore = false
            self.lease = value
            clockOwner = self
            self.clockRevision += 1
            self.monitorClock(self.clockRevision)
            guard sameZone(currentZone(), original), changeZone(zone), consoleUser(self.uid)
            else {
                _ = self.restoreZone()
                return reply(false)
            }
            reply(true)
        }
    }

    // The client PID is from XPC, never from a command. The native transaction
    // validates the signed child and its listener before changing preferences.
    // A generation invalidates timers across stop/start on the same connection.
    private var proxyRevision = 0
    private var ownsProxy: Bool { owner === self && child == nil }
    private var proxyHealthy: Bool {
        !closed && consoleUser(uid) && ProcessInfo.processInfo.systemUptime - heartbeat <= 25 &&
            IRSProxyActive() == 1
    }

    private func proxyCommand(_ command: ProxyCommand, reply: @escaping (Bool) -> Void) {
        switch command {
        case .capability:
            // A read-only probe must not require taking the network lease.
            reply(!closed && consoleUser(uid))
        case let .start(port, pid):
            guard !closed, owner == nil, consoleUser(uid), clientPID > 1,
                  pid > 1, pid != clientPID, (1024...65535).contains(port),
                  recoverProxyIfNeeded(), consoleUser(uid) else { return reply(false) }
            owner = self
            startFailure = nil
            pending = reply
            proxyRevision += 1
            // Even a failed acquire may have committed before apply failed.
            guard IRSProxyAcquire(port, pid, clientPID, uid) == 1 else { return shutdown() }
            verifyProxy(proxyRevision, deadline: .now() + 4)
        case .status:
            guard ownsProxy, !stopping, pending == nil else { return reply(false) }
            guard proxyHealthy else {
                shutdown()
                return reply(false)
            }
            heartbeat = ProcessInfo.processInfo.systemUptime
            reply(true)
        }
    }

    private func verifyProxy(_ revision: Int, deadline: DispatchTime) {
        guard ownsProxy, proxyRevision == revision, !stopping, let reply = pending else { return }
        guard !closed, consoleUser(uid) else { return shutdown() }
        if IRSProxyActive() == 1 {
            pending = nil
            heartbeat = ProcessInfo.processInfo.systemUptime
            reply(true)
            monitorProxy(revision)
        } else if DispatchTime.now() >= deadline {
            shutdown()
        } else {
            queue.asyncAfter(deadline: .now() + .milliseconds(100)) { [weak self] in
                self?.verifyProxy(revision, deadline: deadline)
            }
        }
    }

    private func monitorProxy(_ revision: Int) {
        queue.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self, self.ownsProxy, self.proxyRevision == revision, !self.stopping else { return }
            guard self.proxyHealthy else { return self.shutdown() }
            self.monitorProxy(revision)
        }
    }

    private func restoreProxy(attempt: Int = 0) {
        let restored = IRSProxyRestore() == 1
        if !restored && attempt < 2 {
            // Keep exclusive ownership and all outstanding stop callbacks
            // until the final attempt. Other requests can still be answered.
            queue.asyncAfter(deadline: .now() + .milliseconds(500)) { [weak self] in
                self?.restoreProxy(attempt: attempt + 1)
            }
            return
        }
        proxyRecoveryPending = !restored
        owner = nil
        stopping = false
        pending?(false)
        pending = nil
        stopReplies.forEach { $0(restored) }
        stopReplies.removeAll()
    }

    private var updates = [String: String]()
    func command(_ request: String, reply: @escaping (Bool) -> Void) {
        queue.async {
            if let proxy = ProxyCommand.parse(request) {
                return self.proxyCommand(proxy, reply: reply)
            }
            guard self.ready, self.child?.isRunning == true, consoleUser(self.uid),
                  let data = SessionRequest.command(request), let pipe = self.input
            else { return reply(false) }
            do {
                try pipe.fileHandleForWriting.write(contentsOf: data)
                reply(true)
            } catch { reply(false) }
        }
    }

    func traffic(_ reply: @escaping (String) -> Void) {
        queue.async {
            guard consoleUser(self.uid) else {
                self.shutdown()
                return reply("")
            }
            if let issue = self.startFailure { return reply(issue.marker) }
            guard self.ready else { return reply("") }
            if ProcessInfo.processInfo.systemUptime - self.heartbeat > 25 { self.shutdown() }
            let snapshot = ([self.stats] + Array(self.updates.values)).joined(separator: "\n")
            self.updates.removeAll()
            reply(self.ready && self.child?.isRunning == true ? snapshot : "")
        }
    }

    func start(_ request: Data, reply: @escaping (Bool) -> Void) {
        queue.async {
            self.startFailure = nil
            guard !self.closed, owner == nil, consoleUser(self.uid),
                  var payload = SessionRequest.canonical(request), recoverProxyIfNeeded()
            else { return reply(false) }
            let path: URL
            do { path = try privateCore() }
            catch {
                self.startFailure = (error as? TunnelStartFailure) ?? .coreStaging
                return reply(false)
            }
            // The running core needs its executable path even after exec.
            // Before launch we own the directory, afterwards didExit owns it.
            let directory = path.deletingLastPathComponent()
            var launched = false
            defer {
                if !launched { try? FileManager.default.removeItem(at: directory) }
            }
            guard consoleUser(self.uid) else { return reply(false) }
            let proc = Process(), stdin = Pipe(), stdout = Pipe()
            proc.executableURL = path
            proc.environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "HOME": "/var/empty"]
            proc.arguments = ["--tun"]
            proc.standardInput = stdin
            proc.standardOutput = stdout
            proc.standardError = FileHandle.nullDevice
            proc.terminationHandler = { [weak self] task in
                queue.async { [weak self] in self?.didExit(task) }
            }
            do { try proc.run() } catch {
                self.startFailure = .coreLaunch
                return reply(false)
            }
            owner = self
            self.child = proc
            self.coreDirectory = directory
            launched = true
            self.input = stdin
            self.stats = "STATS 0 0 0 0"
            self.updates.removeAll()
            self.pending = reply
            payload.append(10)
            let data = payload
            DispatchQueue.global().async {
                do {
                    try stdin.fileHandleForWriting.write(contentsOf: data)
                    var buffer = Data()
                    let stream = stdout.fileHandleForReading
                    defer { try? stream.close() }
                    // A long-lived pipe must deliver short frames immediately.
                    // Foundation can wait for a full read or EOF on macOS.
                    var chunk = [UInt8](repeating: 0, count: 4096)
                    while true {
                        let count = chunk.withUnsafeMutableBytes { raw in
                            Darwin.read(stream.fileDescriptor, raw.baseAddress!, raw.count)
                        }
                        if count < 0 && errno == EINTR { continue }
                        guard count > 0 else { break }
                        buffer.append(contentsOf: chunk.prefix(count))
                        while let end = buffer.firstIndex(of: 10) {
                            let line = String(decoding: buffer[..<end], as: UTF8.self)
                            buffer.removeSubrange(...end)
                            queue.async {
                                guard self.child === proc, !self.stopping else { return }
                                if self.ready {
                                    if line.hasPrefix("STATS "), line.utf8.count <= 120 {
                                        self.stats = line
                                        self.heartbeat = ProcessInfo.processInfo.systemUptime
                                    } else if line.utf8.count <= 65536,
                                              let key = ["APPS", "CHECK", "LOCATION", "SHARE"].first(where: { line.hasPrefix($0 + " ") }) {
                                        self.updates[key] = line
                                    }
                                    return
                                }
                                guard line.hasPrefix("READY 0 "), proc.isRunning, consoleUser(self.uid)
                                else { return self.shutdown() }
                                self.heartbeat = ProcessInfo.processInfo.systemUptime
                                self.ready = true
                                self.pending?(true)
                                self.pending = nil
                                self.checkConsole(proc)
                            }
                        }
                        if buffer.count > 65536 { break }
                    }
                    queue.async { if self.child === proc { self.shutdown() } }
                } catch { queue.async { if self.child === proc { self.shutdown() } } }
            }
            queue.asyncAfter(deadline: .now() + 35) { [weak self, weak proc] in
                guard let self, let proc, self.child === proc else { return }
                if !self.ready { self.shutdown() }
            }
        }
    }

    // The app may be suspended during fast user switching. Never depend on its
    // status timer to relinquish a privileged session when the user changes.
    private func checkConsole(_ task: Process) {
        queue.asyncAfter(deadline: .now() + 5) { [weak self, weak task] in
            guard let self, let task, self.child === task, self.ready else { return }
            if consoleUser(self.uid) { self.checkConsole(task) } else { self.shutdown() }
        }
    }

    private func didExit(_ task: Process) {
        guard child === task else { return }
        if let directory = coreDirectory {
            try? FileManager.default.removeItem(at: directory)
            coreDirectory = nil
        }
        if pending != nil {
            startFailure = .exited(task.terminationStatus, normally: task.terminationReason == .exit)
        }
        pending?(false)
        pending = nil
        ready = false
        stopping = false
        try? input?.fileHandleForWriting.close()
        input = nil
        child = nil
        if owner === self { owner = nil }
        stopReplies.forEach { $0(true) }
        stopReplies.removeAll()
    }

    private func shutdown(_ completion: ((Bool) -> Void)? = nil) {
        if ownsProxy {
            if let completion { stopReplies.append(completion) }
            guard !stopping else { return }
            stopping = true
            return restoreProxy()
        }
        // A monitor may already have completed a failed restoration before
        // the client's stop arrives. Do not report a clean disconnect then.
        guard let task = child else { completion?(!proxyRecoveryPending); return }
        if let completion { stopReplies.append(completion) }
        guard !stopping else { return }
        stopping = true
        ready = false
        // EOF can arrive before the process termination callback. Retain the
        // one pending start reply until didExit has classified its exit code.
        // EOF asks the core to unwind routes. Keep serving XPC while it exits.
        try? input?.fileHandleForWriting.close()
        input = nil
        guard task.isRunning else { return didExit(task) }
        queue.asyncAfter(deadline: .now() + 7) { [weak self, weak task] in
            guard let self, let task, self.child === task else { return }
            if task.isRunning { task.terminate() } else { self.didExit(task) }
        }
        queue.asyncAfter(deadline: .now() + 10) { [weak self, weak task] in
            guard let self, let task, self.child === task else { return }
            guard task.isRunning else { return self.didExit(task) }
            // Report the timeout but keep ownership until the termination event.
            self.pending?(false)
            self.pending = nil
            self.stopReplies.forEach { $0(false) }
            self.stopReplies.removeAll()
        }
    }

    func stop(_ reply: @escaping (Bool) -> Void) {
        queue.async { self.shutdown(reply) }
    }
    func invalidate() {
        queue.async { self.closed = true; self.shutdown() }
        clockQueue.async { self.clockClosed = true; _ = self.restoreZone() }
    }
}

@main
private final class Daemon: NSObject, NSXPCListenerDelegate {
    // The nonprivileged release check exposes only these two probes, through
    // the same interface, code-signing requirements and console-user check.
    private final class ReadOnlyPeer: NSObject, TunnelPeer {
        let session: Tunnel
        init(_ session: Tunnel) { self.session = session }
        func start(_ request: Data, reply: @escaping (Bool) -> Void) { reply(false) }
        func stop(_ reply: @escaping (Bool) -> Void) { reply(false) }
        func timeZone(_ zone: String, reply: @escaping (Bool) -> Void) { reply(false) }
        func traffic(_ reply: @escaping (String) -> Void) { session.traffic(reply) }
        func command(_ value: String, reply: @escaping (Bool) -> Void) {
            guard value == ProxyCommand.capability.wire else { return reply(false) }
            session.command(value, reply: reply)
        }
    }

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        guard consoleUser(connection.effectiveUserIdentifier) else { return false }
        let session = Tunnel(uid: connection.effectiveUserIdentifier, clientPID: connection.processIdentifier)
        connection.exportedInterface = NSXPCInterface(with: TunnelPeer.self)
        if geteuid() == 0 { connection.exportedObject = session }
        else { connection.exportedObject = ReadOnlyPeer(session) }
        connection.invalidationHandler = { session.invalidate() }
        connection.interruptionHandler = { session.invalidate() }
        connection.resume()
        return true
    }

    static func main() {
        guard let rule = peerRequirement("com.irspeedy.client.mac") else { exit(EXIT_FAILURE) }
        signal(SIGPIPE, SIG_IGN)
        let privileged = geteuid() == 0
        if privileged {
            guard CommandLine.arguments.count == 1 else { exit(EXIT_FAILURE) }
            queue.async { recoverProxyAtLaunch() }
            clockQueue.async { _ = ZoneLease.recover() }
        } else {
            let arguments = Array(CommandLine.arguments.dropFirst())
            if arguments == ["--verify-core"] {
                do { try verifyPrivateCore() } catch { exit(EXIT_FAILURE) }
                exit(EXIT_SUCCESS)
            }
            guard arguments == ["--verify-service"] else { exit(EXIT_FAILURE) }
        }
        let daemon = Daemon()
        let listener = NSXPCListener(machServiceName: privileged ? tunnelLabel : signedCheckLabel)
        listener.setConnectionCodeSigningRequirement(rule)
        listener.delegate = daemon
        listener.resume()
        withExtendedLifetime((listener, daemon)) { dispatchMain() }
    }
}
