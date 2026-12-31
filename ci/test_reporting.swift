// Use a disposable suite, never the running user's preferences.
private func testReportingPreference() {
    let suite = "com.irspeedy.test." + UUID().uuidString
    let key = "com.irspeedy.client.mac.diagnosticsConsent"
    let prefs = UserDefaults(suiteName: suite)!
    defer { prefs.removePersistentDomain(forName: suite) }

    // Fresh install and an upgrade without an explicit choice.
    precondition(ReportingPreference.enabled(in: prefs))
    precondition(prefs.object(forKey: key) == nil)
    prefs.set(false, forKey: "com.irspeedy.client.mac.automaticUpdates")
    precondition(ReportingPreference.enabled(in: prefs))
    precondition(prefs.object(forKey: key) == nil)

    for choice in [false, true] {
        prefs.set(choice, forKey: key)
        precondition(ReportingPreference.enabled(in: prefs) == choice)
        precondition(ReportingPreference.enabled(!choice, in: prefs) == !choice)
        let reopened = UserDefaults(suiteName: suite)!
        precondition(ReportingPreference.enabled(in: reopened) == !choice)
    }
    prefs.set("invalid", forKey: key)
    precondition(!ReportingPreference.enabled(in: prefs))
    prefs.removeObject(forKey: key)
    precondition(ReportingPreference.enabled(in: prefs))
}

testReportingPreference()
print("CrashRelay defaults, upgrades and explicit choices passed")
