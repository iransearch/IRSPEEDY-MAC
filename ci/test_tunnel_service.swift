// Appended to the production registration logic by bootstrap.sh. No launch
// daemon is registered or removed, and no user preferences are shared.
@MainActor
func testRegistration() async {
    let suite = "com.irspeedy.test." + UUID().uuidString
    let prefs = UserDefaults(suiteName: suite)!
    defer { prefs.removePersistentDomain(forName: suite) }
    var status = SMAppService.Status.notRegistered
    var registrations = 0, removals = 0
    let denied = NSError(domain: "SMAppServiceErrorDomain", code: Int(EPERM))

    @MainActor
    func attempt(_ action: () throws -> Void) async -> TunnelService.Issue? {
        await TunnelService.prepare(defaults: prefs, status: { status }, register: {
            registrations += 1
            try action()
        }, unregister: {
            removals += 1
            status = .notRegistered
        })
    }

    var issue = await attempt { status = .requiresApproval; throw denied }
    precondition(issue == .approval && registrations == 1)
    issue = await attempt { fatalError("must respect pending approval") }
    precondition(issue == .approval && registrations == 1)
    status = .enabled
    issue = await attempt { fatalError("must reuse the approved service") }
    precondition(issue == nil && removals == 0)

    status = .notRegistered
    issue = await attempt { throw denied }
    precondition(issue == .approval)
    status = .enabled
    issue = await attempt { fatalError("a delayed approval must not cause another registration") }
    precondition(issue == nil && removals == 0)
    prefs.set(3, forKey: TunnelService.key)
    issue = await attempt { status = .enabled }
    precondition(issue == nil && removals == 1)
    for _ in 0..<3 {
        issue = await attempt { fatalError("must reuse the upgraded service") }
        precondition(issue == nil && removals == 1 && prefs.integer(forKey: TunnelService.key) == 4)
    }

    status = .notFound
    issue = await attempt { throw NSError(domain: "other", code: Int(EPERM)) }
    precondition(issue == .registration)
    issue = await attempt { status = .enabled }
    precondition(issue == nil && registrations == 5)

    // The first status read after a successful registration can be stale.
    // A second register() or an unregister() would invalidate fresh approval.
    status = .notRegistered
    var pending = false
    issue = await TunnelService.prepare(defaults: prefs, status: {
        defer { if pending { status = .enabled } }
        return status
    }, register: {
        pending = true
        registrations += 1
    }, unregister: { fatalError("must preserve registration") })
    precondition(issue == nil && registrations == 6 && removals == 1)

    let revision = Data([91])
    precondition(!TunnelService.claimRepair(defaults: prefs, revision: revision, status: .requiresApproval, idle: true))
    precondition(!TunnelService.claimRepair(defaults: prefs, revision: revision, status: .enabled, idle: false))
    precondition(TunnelService.claimRepair(defaults: prefs, revision: revision, status: .enabled, idle: true))
    precondition(!TunnelService.claimRepair(defaults: prefs, revision: revision, status: .enabled, idle: true))
    for index in 0..<3 {
        issue = await TunnelService.prepare(defaults: prefs, revision: index == 2 ? Data([99]) : revision,
            repair: index == 0, status: { status }, register: { registrations += 1; status = .enabled },
            unregister: { removals += 1; status = .notRegistered })
        precondition(issue == nil && removals == (index == 2 ? 3 : 2))
    }

    var probes = 0
    issue = await TunnelService.handshake(status: { .enabled }) {
        probes += 1
        return probes == 2
    }
    precondition(issue == nil && probes == 2)
    issue = await TunnelService.handshake(status: { .enabled }) {
        probes += 1
        return false
    }
    precondition(issue == .service && probes == 6)
    issue = await TunnelService.handshake(status: { .requiresApproval }) {
        fatalError("never contact an unapproved service")
    }
    precondition(issue == .approval)
    issue = await TunnelService.handshake(status: { .notRegistered }) {
        fatalError("never contact an unregistered service")
    }
    precondition(issue == .registration)
    issue = await TunnelService.handshake(status: { status }) {
        status = .requiresApproval
        return true
    }
    precondition(issue == .approval)

    // A signal number is not a startup exit code. Unknown markers (including
    // an empty reply from a v3 daemon) must not be surfaced verbatim.
    let codes: [(Int32, TunnelStartFailure)] = [(20, .network), (21, .health), (1, .engine)]
    for (status, failure) in codes {
        precondition(TunnelStartFailure.exited(status, normally: true) == failure)
        precondition(TunnelStartFailure.exited(status, normally: false) == .engine)
        precondition(TunnelStartFailure.reported(failure.marker) == failure)
    }
    precondition(TunnelStartFailure.reported("START incomplete") == .incomplete)
    for value in ["", "START service", "START health\n", "START network extra", "STATS 1 2 3 4"] {
        precondition(TunnelStartFailure.reported(value) == .engine)
    }
}

await testRegistration()

for operation in [ProxyCommand.capability, .status, .start(port: 1024, pid: 2), .start(port: 65535, pid: Int32.max)] {
    precondition(ProxyCommand.parse(operation.wire) == operation)
    precondition(SessionRequest.command(operation.wire) == nil)
}
for text in ["PROXY 1023 12", "PROXY 65536 12", "PROXY 8000 1", "PROXY 8000 -3",
             "PROXY 8000 2147483648", "PROXY 8000 03", "PROXY 08000 12", "PROXY +8000 12",
             "PROXY 8000 12\n", "PROXY 8000 12 0", "PROXY  host 1", "PROXY STATUS ", "PROXY?\0"] {
    precondition(ProxyCommand.parse(text) == nil)
}
