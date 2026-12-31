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
    func attempt(_ action: () throws -> Void) async -> TunnelService.Preparation {
        await TunnelService.prepare(defaults: prefs, status: { status }, register: {
            registrations += 1
            try action()
        }, unregister: {
            removals += 1
            status = .notRegistered
        })
    }

    var preparation = await attempt { status = .requiresApproval; throw denied }
    precondition(preparation == .failed(.approval) && registrations == 1)
    preparation = await attempt { fatalError("must respect pending approval") }
    precondition(preparation == .failed(.approval) && registrations == 1)
    status = .enabled
    preparation = await attempt { fatalError("must reuse the approved service") }
    precondition(preparation == .reused && removals == 0)

    status = .notRegistered
    preparation = await attempt { throw denied }
    precondition(preparation == .failed(.approval))
    status = .enabled
    preparation = await attempt { fatalError("a delayed approval must not cause another registration") }
    precondition(preparation == .reused && removals == 0)
    prefs.set(3, forKey: TunnelService.key)
    preparation = await attempt { status = .enabled }
    precondition(preparation == .registered && removals == 1)
    for _ in 0..<3 {
        preparation = await attempt { fatalError("must reuse the upgraded service") }
        precondition(preparation == .reused && removals == 1 && prefs.integer(forKey: TunnelService.key) == 4)
    }

    status = .notFound
    preparation = await attempt { throw NSError(domain: "other", code: Int(EPERM)) }
    precondition(preparation == .failed(.registration))
    preparation = await attempt { status = .enabled }
    precondition(preparation == .registered && registrations == 5)

    // The first status read after a successful registration can be stale.
    // A second register() or an unregister() would invalidate fresh approval.
    status = .notRegistered
    var pending = false
    preparation = await TunnelService.prepare(defaults: prefs, status: {
        defer { if pending { status = .enabled } }
        return status
    }, register: {
        pending = true
        registrations += 1
    }, unregister: { fatalError("must preserve registration") })
    precondition(preparation == .registered && registrations == 6 && removals == 1)

    let revision = Data([91])
    @MainActor
    func claim(_ state: TunnelService.Preparation, _ id: Data, idle: Bool = true) -> Bool {
        TunnelService.claimRepair(defaults: prefs, revision: id, preparation: state, status: status, idle: idle)
    }

    // Neither a fresh registration nor an upgrade may be undone on first contact.
    precondition(!claim(preparation, revision))
    status = .requiresApproval
    precondition(!claim(.reused, revision))
    status = .enabled
    precondition(!claim(.reused, revision, idle: false))
    precondition(claim(.reused, revision))
    precondition(!claim(.reused, revision))
    for index in 0..<3 {
        let current = index == 2 ? Data([99]) : revision
        preparation = await TunnelService.prepare(defaults: prefs, revision: current,
            repair: index == 0, status: { status }, register: { registrations += 1; status = .enabled },
            unregister: { removals += 1; status = .notRegistered })
        precondition(preparation == (index == 1 ? .reused : .registered) && removals == (index == 2 ? 3 : 2))
        precondition(!claim(preparation, current))
    }

    var probes = 0
    var issue = await TunnelService.handshake(defaults: prefs, revision: Data([99]), status: { .enabled }) {
        probes += 1
        return probes == 2
    }
    precondition(issue == nil && probes == 2)
    precondition(!claim(.reused, revision)) // Another revision's reply cannot reset a guard.
    issue = await TunnelService.handshake(defaults: prefs, revision: revision, status: { .enabled }) {
        probes += 1
        return false
    }
    precondition(issue == .handshake && probes == 6 && !claim(.reused, revision))
    issue = await TunnelService.handshake(defaults: prefs, revision: revision, status: { .requiresApproval }) {
        fatalError("never contact an unapproved service")
    }
    precondition(issue == .approval)
    issue = await TunnelService.handshake(defaults: prefs, revision: revision, status: { .notRegistered }) {
        fatalError("never contact an unregistered service")
    }
    precondition(issue == .registration)
    issue = await TunnelService.handshake(defaults: prefs, revision: revision, status: { status }) {
        status = .requiresApproval
        return true
    }
    precondition(issue == .approval)
    status = .enabled
    precondition(!claim(.reused, revision))
    issue = await TunnelService.handshake(defaults: prefs, revision: revision, status: { status }) {
        status = .notFound
        return true
    }
    precondition(issue == .registration)
    status = .enabled
    precondition(!claim(.reused, revision))
    issue = await TunnelService.handshake(defaults: prefs, revision: revision, status: { status }) { true }
    precondition(issue == nil && claim(.reused, revision) && !claim(.reused, revision))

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

var environment = PoolEnvironment()
precondition(environment.command == "ENV ON 0")
environment.pathChanged(online: true)
environment.pathChanged() // physical path changed, utun remained online
precondition(environment.command == "ENV ON 2")
environment.screenOff = true
precondition(environment.command == "ENV OFF 2")
environment.setSleeping(true)
environment.pathChanged(online: false)
precondition(environment.command == "ENV SLEEP 3")
environment.setSleeping(false)
precondition(environment.command == "ENV OFFLINE 4")
environment.pathChanged(online: true)
precondition(environment.command == "ENV OFF 5")
environment.screenOff = false
precondition(environment.command == "ENV ON 5")
for line in ["ENV ON 0", "ENV OFF 1", "ENV OFFLINE 4294967295", "ENV SLEEP 234"] {
    precondition(SessionRequest.command(line) == Data((line + "\n").utf8))
    precondition(ProxyCommand.parse(line) == nil)
}
for line in ["ENV ON 0\nCHECK", "ENV ON 0\r", "ENV ON +1", "ENV ON 01", "ENV ON -1",
             "ENV OFF 4294967296", "ENV OFF  1", "ENV offline 1", "ENV SLEEP", "ENV ON 1 "] {
    precondition(SessionRequest.command(line) == nil)
}

for operation in [ProxyCommand.capability, .status, .start(port: 1024, pid: 2), .start(port: 65535, pid: Int32.max)] {
    precondition(ProxyCommand.parse(operation.wire) == operation)
    precondition(SessionRequest.command(operation.wire) == nil)
}
for text in ["PROXY 1023 12", "PROXY 65536 12", "PROXY 8000 1", "PROXY 8000 -3",
             "PROXY 8000 2147483648", "PROXY 8000 03", "PROXY 08000 12", "PROXY +8000 12",
             "PROXY 8000 12\n", "PROXY 8000 12 0", "PROXY  host 1", "PROXY STATUS ", "PROXY?\0"] {
    precondition(ProxyCommand.parse(text) == nil)
}
