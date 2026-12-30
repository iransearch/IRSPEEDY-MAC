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
    prefs.set(2, forKey: TunnelService.key)
    issue = await attempt { status = .enabled }
    precondition(issue == nil && removals == 1)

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
    precondition(issue == .service && probes == 4)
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
