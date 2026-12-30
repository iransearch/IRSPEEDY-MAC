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
}

await testRegistration()
