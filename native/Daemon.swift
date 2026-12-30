import Foundation
import Security
import SystemConfiguration
import Darwin

private let queue = DispatchQueue(label: "com.irspeedy.client.mac.tunnel.lifecycle")
// Accessed only from queue. Retain a disconnecting session until exit is confirmed.
private var owner: Tunnel?

// Only accept one tunnel, owned by a live, signed, foreground client.
// Run a verified private copy so a path change between validation and exec
// cannot substitute an untrusted program in the root process.
private func privateCore() throws -> URL {
    let fs = FileManager.default
    let base = URL(fileURLWithPath: "/private/var/run", isDirectory: true)
        .appendingPathComponent("irspeedy-" + UUID().uuidString, isDirectory: true)
    try fs.createDirectory(at: base, withIntermediateDirectories: false,
                           attributes: [.posixPermissions: 0o700])
    let output = base.appendingPathComponent("ThroneCore")
    do {
        let binaryPath = CommandLine.arguments.first.map { URL(fileURLWithPath: $0) }
        guard let this = [binaryPath, Bundle.main.executableURL]
            .compactMap({ $0?.resolvingSymlinksInPath() })
            .first(where: { $0.path.hasSuffix("/Contents/Library/LaunchServices/\(tunnelLabel)") })
        else { throw CocoaError(.fileReadNoSuchFile) }
        let path = this.deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Helpers/ThroneCore")
        let fd = open(path.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { throw CocoaError(.fileReadNoPermission) }
        let source = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? source.close() }
        var meta = stat()
        let limit = 512 * 1024 * 1024
        guard fstat(fd, &meta) == 0, (meta.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG),
              meta.st_size > 0, meta.st_size <= off_t(limit),
              fs.createFile(atPath: output.path, contents: nil, attributes: [.posixPermissions: 0o700])
        else { throw CocoaError(.fileReadCorruptFile) }
        let dest = try FileHandle(forWritingTo: output)
        var copied = 0
        while let chunk = try source.read(upToCount: 1024 * 1024), !chunk.isEmpty {
            copied += chunk.count
            guard copied <= limit else { throw CocoaError(.fileReadTooLarge) }
            try dest.write(contentsOf: chunk)
        }
        try dest.close()
        guard off_t(copied) == meta.st_size else { throw CocoaError(.fileReadCorruptFile) }
        var code: SecStaticCode?
        var req: SecRequirement?
        guard let rule = peerRequirement("com.irspeedy.client.mac.core"),
              SecRequirementCreateWithString(rule as CFString, [], &req) == errSecSuccess, let requirement = req,
              SecStaticCodeCreateWithPath(output as CFURL, [], &code) == errSecSuccess, let binary = code,
              SecStaticCodeCheckValidity(binary, SecCSFlags(rawValue: kSecCSCheckAllArchitectures), requirement) == errSecSuccess
        else { throw CocoaError(.fileReadNoPermission) }
        return output
    } catch {
        try? fs.removeItem(at: base)
        throw error
    }
}

private func consoleUser(_ uid: uid_t) -> Bool {
    var active: uid_t = 0
    return uid != 0 && SCDynamicStoreCopyConsoleUser(nil, &active, nil) != nil && uid == active
}

private final class Tunnel: NSObject, TunnelPeer {
    private let uid: uid_t
    private var child: Process?
    private var input: Pipe?
    private var ready = false
    private var closed = false
    private var stopping = false
    private var pending: ((Bool) -> Void)?
    private var stopReplies: [(Bool) -> Void] = []
    init(uid: uid_t) { self.uid = uid }

    private var stats = "STATS 0 0 0 0"
    private var heartbeat = ProcessInfo.processInfo.systemUptime

    func traffic(_ reply: @escaping (String) -> Void) {
        queue.async {
            if !consoleUser(self.uid) || ProcessInfo.processInfo.systemUptime - self.heartbeat > 25 { self.shutdown() }
            reply(self.ready && self.child?.isRunning == true ? self.stats : "")
        }
    }

    func start(_ request: Data, reply: @escaping (Bool) -> Void) {
        queue.async {
            guard !self.closed, owner == nil, consoleUser(self.uid),
                  var payload = SessionRequest.canonical(request), let path = try? privateCore()
            else { return reply(false) }
            defer { try? FileManager.default.removeItem(at: path.deletingLastPathComponent()) }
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
            do { try proc.run() } catch { return reply(false) }
            owner = self
            self.child = proc
            self.input = stdin
            self.pending = reply
            payload.append(10)
            let data = payload
            DispatchQueue.global().async {
                do {
                    try stdin.fileHandleForWriting.write(contentsOf: data)
                    var buffer = Data()
                    let stream = stdout.fileHandleForReading
                    while let chunk = try stream.read(upToCount: 4096), !chunk.isEmpty {
                        buffer.append(chunk)
                        while let end = buffer.firstIndex(of: 10) {
                            let line = String(decoding: buffer[..<end], as: UTF8.self)
                            buffer.removeSubrange(...end)
                            queue.async {
                                guard self.child === proc, !self.stopping else { return }
                                if self.ready {
                                    if line.hasPrefix("STATS "), line.utf8.count <= 120 {
                                        self.stats = line
                                        self.heartbeat = ProcessInfo.processInfo.systemUptime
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
                        if buffer.count > 120 { break }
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
        guard let task = child else { completion?(true); return }
        if let completion { stopReplies.append(completion) }
        guard !stopping else { return }
        stopping = true
        ready = false
        pending?(false)
        pending = nil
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
            self.stopReplies.forEach { $0(false) }
            self.stopReplies.removeAll()
        }
    }

    func stop(_ reply: @escaping (Bool) -> Void) {
        queue.async { self.shutdown(reply) }
    }
    func invalidate() {
        queue.async { self.closed = true; self.shutdown() }
    }
}

@main
private final class Daemon: NSObject, NSXPCListenerDelegate {
    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        guard consoleUser(connection.effectiveUserIdentifier) else { return false }
        let session = Tunnel(uid: connection.effectiveUserIdentifier)
        connection.exportedInterface = NSXPCInterface(with: TunnelPeer.self)
        connection.exportedObject = session
        connection.invalidationHandler = { session.invalidate() }
        connection.interruptionHandler = { session.invalidate() }
        connection.resume()
        return true
    }

    static func main() {
        guard let rule = peerRequirement("com.irspeedy.client.mac") else { exit(EXIT_FAILURE) }
        signal(SIGPIPE, SIG_IGN)
        let daemon = Daemon()
        let listener = NSXPCListener(machServiceName: tunnelLabel)
        listener.setConnectionCodeSigningRequirement(rule)
        listener.delegate = daemon
        listener.resume()
        withExtendedLifetime((listener, daemon)) { dispatchMain() }
    }
}
