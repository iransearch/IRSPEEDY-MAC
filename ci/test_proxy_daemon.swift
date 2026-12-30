// Appended to Peer.swift and the daemon lifecycle, without its real console
// lookup or entry point. No Mach listener, child or network writes are used.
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
