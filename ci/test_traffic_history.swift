// Run only with an isolated defaults suite and scratch directory.
private func checkTrafficHistory() throws {
    let name = "com.irspeedy.test." + UUID().uuidString
    let prefs = UserDefaults(suiteName: name)!
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(name)
    defer {
        prefs.removePersistentDomain(forName: name)
        try? FileManager.default.removeItem(at: dir)
    }
    let history = TrafficHistory(directory: dir, defaults: prefs)
    let primary = dir.appendingPathComponent("usage-v1.json")
    let backup = dir.appendingPathComponent("usage-v1.backup")
    let first = #"{"Mail":[9223372036850,1000]}"#
    let second = #"{"Mail":[9223372036851,1001]}"#
    prefs.set(first, forKey: "localUsage.v1")
    let migrated = try history.load()
    precondition(migrated == first && history.since == nil)
    try history.write(first, reset: false)
    precondition(prefs.object(forKey: "localUsage.v1") == nil)
    try history.write(second, reset: false)
    let current = try history.load()
    precondition(current == second)
    try Data("broken".utf8).write(to: primary)
    let recovered = try history.load()
    precondition(recovered == first)
    try history.write("{}", reset: true)
    let zero = try history.load()
    precondition(zero == "{}" && !FileManager.default.fileExists(atPath: backup.path))
    let afterReset = TrafficHistory(directory: dir, defaults: prefs)
    precondition(afterReset.since != nil && afterReset.since == history.since)
    for value in [#"{"a/b":[1,2]}"#, #"{"a.b":[1,-2]}"#, #"{"a":[1]}"#, #"{"a\u202eb":[1,2]}"#] {
        do { try history.write(value, reset: false); fatalError("invalid row saved") } catch {}
    }
    try Data("broken".utf8).write(to: primary)
    do { _ = try history.load(); fatalError("corruption ignored") } catch {}
    do { try history.write("{}", reset: true); fatalError("corrupt history overwritten") } catch {}
    let unchanged = try Data(contentsOf: primary)
    precondition(unchanged == Data("broken".utf8))
}
try checkTrafficHistory()
print("Usage migration, backup, reset, invalid rows and recovery checks passed")
