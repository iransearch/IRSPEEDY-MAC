// Appended to Peer.swift and the daemon lifecycle, without its real console
// lookup, core lookup or entry point. Only a local pipe fixture is launched.
// No Mach listener, privileged operations or network writes are used.
private final class FakePreferences {
    var console = true
    var journal = true
    var acquireOK = true
    var active = true
    var lag = 0
    var restoreFailures = 0
    var acquisitions = 0
    var restores = 0
    var didRestore: DispatchSemaphore?
}
private let fake = FakePreferences()
private func consoleUser(_ uid: uid_t) -> Bool { fake.console && uid == 501 }

private func IRSProxyAcquire(_ port: Int32, _ pid: Int32, _ client: Int32, _ uid: UInt32) -> Int32 {
    dispatchPrecondition(condition: .onQueue(queue))
    precondition(!fake.journal && port == 8080 && pid == 91 && client == 78 && uid == 501)
    fake.acquisitions += 1
    fake.journal = true
    return fake.acquireOK ? 1 : 0
}

private func IRSProxyActive() -> Int32 {
    dispatchPrecondition(condition: .onQueue(queue))
    precondition(fake.journal)
    if fake.lag > 0 { fake.lag -= 1; return 0 }
    return fake.active ? 1 : 0
}

private func IRSProxyRestore() -> Int32 {
    dispatchPrecondition(condition: .onQueue(queue))
    fake.restores += 1
    if fake.restoreFailures > 0 { fake.restoreFailures -= 1; return 0 }
    fake.journal = false
    fake.didRestore?.signal()
    fake.didRestore = nil
    return 1
}

private final class Reply {
    private let received = DispatchSemaphore(value: 0)
    private var result: Bool?
    func finish(_ value: Bool) {
        precondition(result == nil)
        result = value
        received.signal()
    }
    func expect(_ expected: Bool) {
        precondition(received.wait(timeout: .now() + 8) == .success)
        precondition(result == expected)
    }
}

private func sendCommand(_ client: Tunnel, _ line: String) -> Reply {
    let reply = Reply()
    client.command(line, reply: reply.finish)
    return reply
}

private func disconnect(_ client: Tunnel) -> Reply {
    let reply = Reply()
    client.stop(reply.finish)
    return reply
}

private func testNetworkLease() {
    let first = Tunnel(uid: 501, clientPID: 78)
    let other = Tunnel(uid: 501, clientPID: 78)
    let start = "PROXY 8080 91"
    queue.sync { recoverProxyAtLaunch() }
    sendCommand(first, "PROXY?").expect(true)
    sendCommand(first, "PROXY 8080 78").expect(false)
    sendCommand(first, "PROXY 08080 91").expect(false)
    queue.sync {
        precondition(fake.restores == 1 && fake.acquisitions == 0 && !fake.journal)
        fake.lag = 1
    }

    // Two links from the same signed process never share ownership.
    let opening = sendCommand(first, start)
    sendCommand(other, "PROXY?").expect(true)
    sendCommand(other, start).expect(false)
    opening.expect(true)
    sendCommand(first, "ENV ON 1").expect(false) // proxy lease never owns a tunnel pipe
    sendCommand(other, "PROXY STATUS").expect(false)
    disconnect(other).expect(true)
    sendCommand(first, "PROXY STATUS").expect(true)
    queue.sync {
        precondition(fake.acquisitions == 1 && fake.restores == 1 && fake.lag == 0)
        fake.restoreFailures = 1
    }
    let firstStop = disconnect(first)
    let duplicate = disconnect(first)
    firstStop.expect(true)
    duplicate.expect(true)
    queue.sync { precondition(fake.restores == 3 && !fake.journal) }

    // Stop while activation is pending. A leftover timer must not take
    // ownership of the next generation or acknowledge the old request.
    queue.sync { fake.active = false }
    let interrupted = sendCommand(first, start)
    disconnect(first).expect(true)
    interrupted.expect(false)
    queue.sync { fake.active = true; fake.acquireOK = false }
    sendCommand(first, start).expect(false)
    queue.sync { precondition(!fake.journal); fake.acquireOK = true }
    sendCommand(first, start).expect(true)
    queue.sync { fake.restoreFailures = 4 }
    disconnect(first).expect(false)
    disconnect(first).expect(false)
    sendCommand(other, start).expect(false)
    queue.sync { precondition(fake.journal && fake.restoreFailures == 0) }
    sendCommand(other, start).expect(true)
    other.invalidate()
    queue.sync { precondition(!fake.journal && owner == nil) }
    sendCommand(other, start).expect(false)

    // Neither loss of the foreground user nor a changed route should need
    // another status call from the client to restore the prior preferences.
    for switchUser in [true, false] {
        sendCommand(first, start).expect(true)
        let restored = DispatchSemaphore(value: 0)
        queue.sync {
            fake.didRestore = restored
            if switchUser { fake.console = false } else { fake.active = false }
        }
        precondition(restored.wait(timeout: .now() + 5) == .success)
        queue.sync {
            precondition(!fake.journal && owner == nil)
            fake.console = true
            fake.active = true
        }
        sendCommand(first, "PROXY STATUS").expect(false)
    }
}

testNetworkLease()

private func expectCoreFailure(_ failure: TunnelStartFailure, _ work: () throws -> Void) {
    do {
        try work()
        preconditionFailure("unexpectedly accepted an invalid core")
    } catch { precondition((error as? TunnelStartFailure) == failure) }
}

private func testCoreFiles() throws {
    let fs = FileManager.default
    let base = fs.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try fs.createDirectory(at: base, withIntermediateDirectories: false)
    defer { try? fs.removeItem(at: base) }
    let contents = base.appendingPathComponent("Installed App.app/Contents")
    let helper = contents.appendingPathComponent("Library/LaunchServices/\(tunnelLabel)")
    let core = contents.appendingPathComponent("Helpers/ThroneCore")
    try fs.createDirectory(at: helper.deletingLastPathComponent(), withIntermediateDirectories: true)
    try fs.createDirectory(at: core.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data([1]).write(to: helper)
    let resolved = try bundledCore(for: helper)
    precondition(resolved.path == core.deletingLastPathComponent().resolvingSymlinksInPath().appendingPathComponent("ThroneCore").path)
    for wrong in [URL(fileURLWithPath: "/Contents/Library/LaunchServices/\(tunnelLabel)"),
                  helper.deletingLastPathComponent().appendingPathComponent("other"),
                  contents.appendingPathComponent("MacOS/\(tunnelLabel)")] {
        expectCoreFailure(.coreLocation) { _ = try bundledCore(for: wrong) }
    }

    let copy = base.appendingPathComponent("private-copy")
    expectCoreFailure(.incomplete) { try copyCore(from: resolved, to: copy) }
    try fs.createSymbolicLink(at: core, withDestinationURL: helper)
    expectCoreFailure(.coreAccess) { try copyCore(from: resolved, to: copy) }
    try fs.removeItem(at: core)
    let bytes = Data(repeating: 89, count: 1024 * 1024 + 19)
    try bytes.write(to: core)
    try copyCore(from: resolved, to: copy)
    let saved = try Data(contentsOf: copy)
    let permissions = try fs.attributesOfItem(atPath: copy.path)[.posixPermissions] as? NSNumber
    precondition(saved == bytes && permissions?.intValue == 0o500)
    expectCoreFailure(.coreStaging) { try copyCore(from: resolved, to: copy) }
    for failure in [TunnelStartFailure.coreLocation, .coreAccess, .coreStaging, .coreSignature, .coreLaunch] {
        precondition(TunnelStartFailure.reported(failure.marker) == failure)
        precondition(TunnelStartFailure.reported(failure.marker + " extra") == .engine)
    }
}
try testCoreFiles()

// Only the test translation unit substitutes the private copy. Exercise the
// actual start, stdout, exit and stop paths without a signed bundle or TUN.
private enum Fixture { case missing, earlyExit, running }
private var fixture = Fixture.missing
private var lastCopy: URL?

private func privateCore() throws -> URL {
    dispatchPrecondition(condition: .onQueue(queue))
    let fs = FileManager.default
    let base = fs.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try fs.createDirectory(at: base, withIntermediateDirectories: false)
    let path = base.appendingPathComponent("ThroneCore")
    lastCopy = path
    if fixture == .missing { return path }
    let script = """
    #!/bin/sh
    read -r request || exit 1
    \(fixture == .earlyExit ? "exit 21" : "")
    printf 'REA'
    /bin/sleep 0.1
    printf 'DY 0 42\\nSTATS 7 11 0 0\\nAPPS []\\n'
    while read -r command; do
        if [ "$command" = "ENV OFF 12" ]; then printf 'STATS 9 13 0 0\\n'; fi
    done
    """
    try Data(script.utf8).write(to: path)
    try fs.setAttributes([.posixPermissions: 0o700], ofItemAtPath: path.path)
    return path
}

private func testTunnelLifecycle() {
    signal(SIGPIPE, SIG_IGN)
    let client = Tunnel(uid: 501, clientPID: 78)
    let request = Data(#"{"links":["fixture"],"policy":{}}"#.utf8)
    let fs = FileManager.default
    func snapshot() -> String {
        let reply = Reply()
        var value = ""
        client.traffic { value = $0; reply.finish(true) }
        reply.expect(true)
        return value
    }
    for mode in [Fixture.missing, .earlyExit, .running, .running] {
        queue.sync { fixture = mode; lastCopy = nil }
        let started = Reply()
        client.start(request, reply: started.finish)
        started.expect(mode == .running)
        let path = queue.sync { lastCopy! }
        if mode == .running {
            precondition(fs.isExecutableFile(atPath: path.path))
            // Both frames must arrive before EOF, even with an open, idle pipe.
            let expected = "STATS 7 11 0 0\nAPPS []"
            var received = false
            for _ in 0..<100 {
                if snapshot() == expected { received = true; break }
                usleep(10000)
            }
            precondition(received)
            sendCommand(client, "ENV OFF 12\nUNSHARE").expect(false)
            sendCommand(client, "ENV OFF 12").expect(true)
            received = false
            for _ in 0..<100 {
                if snapshot() == "STATS 9 13 0 0" { received = true; break }
                usleep(10000)
            }
            precondition(received)
            disconnect(client).expect(true)
            sendCommand(client, "ENV ON 13").expect(false)
            precondition(snapshot().isEmpty)
        } else {
            let failure: TunnelStartFailure = mode == .missing ? .coreLaunch : .health
            precondition(snapshot() == failure.marker)
        }
        queue.sync { precondition(owner == nil) }
        precondition(!fs.fileExists(atPath: path.deletingLastPathComponent().path))
    }
}
testTunnelLifecycle()
