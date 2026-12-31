import Foundation

// All I/O runs on one queue. Retain the v1 payload for migration, never
// store credentials, connection details, process paths or destinations.
private final class TrafficHistory {
    private let queue = DispatchQueue(label: "com.irspeedy.client.mac.usage", qos: .utility)
    private let directory: URL
    private let defaults: UserDefaults
    private var primary: URL { directory.appendingPathComponent("usage-v1.json") }
    private var backup: URL { directory.appendingPathComponent("usage-v1.backup") }
    private var blocked = false
    private let legacy = "localUsage.v1"
    private let periodKey = "usage.v1.started"
    // This is display metadata only. An imported nonempty history has
    // no known start date, so don't invent one before its first reset.
    var since: Int64? {
        guard let date = defaults.object(forKey: periodKey) as? Date else { return nil }
        return Int64(date.timeIntervalSince1970 * 1000)
    }

    init(directory: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
         .appendingPathComponent("com.irspeedy.client.mac"), defaults: UserDefaults = .standard) {
        self.directory = directory
        self.defaults = defaults
    }

    private func valid(_ data: Data) -> Bool {
        guard data.count <= 256 * 1024,
              let rows = try? JSONDecoder().decode([String:[Int64]].self, from: data),
              rows.count <= 512 else { return false }
        let invalid = CharacterSet.controlCharacters.union(CharacterSet(charactersIn: "/\\"))
            .union(CharacterSet(charactersIn: "\u{202a}"..."\u{202e}"))
            .union(CharacterSet(charactersIn: "\u{2066}"..."\u{2069}"))
        return rows.allSatisfy {
            !$0.key.isEmpty && $0.key.utf8.count <= 256 && $0.key.rangeOfCharacter(from: invalid) == nil &&
            $0.value.count == 2 && $0.value.allSatisfy { $0 >= 0 }
        }
    }

    private func read(_ url: URL) -> Data? {
        guard let meta = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey]),
              meta.isRegularFile == true, meta.isSymbolicLink != true, (meta.fileSize ?? Int.max) <= 256 * 1024,
              let data = try? Data(contentsOf: url), valid(data) else { return nil }
        return data
    }

    func load() throws -> String? {
        if let data = read(primary) ?? read(backup) {
            return String(decoding: data, as: UTF8.self)
        }
        let old = defaults.string(forKey: legacy)
        if FileManager.default.fileExists(atPath: primary.path) ||
           FileManager.default.fileExists(atPath: backup.path) ||
           (old != nil && !valid(Data((old ?? "").utf8))) {
            blocked = true
            throw CocoaError(.fileReadCorruptFile)
        }
        if old == nil || old == "{}" { defaults.set(Date(), forKey: periodKey) }
        return old
    }

    func write(_ value: String, reset: Bool) throws {
        let data = Data(value.utf8)
        guard !blocked, valid(data), !reset || value == "{}" else { throw CocoaError(.fileWriteUnknown) }
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true,
                               attributes: [.posixPermissions: 0o700])
        if reset {
            // Do not resurrect pre-reset data on a later recovery. If only
            // the backup survived, repair the primary before retiring it.
            if read(primary) == nil, let recovered = read(backup) {
                try recovered.write(to: primary, options: .atomic)
            }
            if fm.fileExists(atPath: backup.path) { try fm.removeItem(at: backup) }
        } else if let last = read(primary) {
            try last.write(to: backup, options: .atomic)
        }
        try data.write(to: primary, options: .atomic)
        if reset { defaults.set(Date(), forKey: periodKey) }
        defaults.removeObject(forKey: legacy)
    }

    func handle(_ action: String, value: String?, completion: @escaping (Any?) -> Void) {
        queue.async { [self] in
            do {
                if action == "appCounters" {
                    let result = try load()
                    DispatchQueue.main.async { completion(result) }
                } else {
                    try write(value ?? "", reset: action == "resetCounters")
                    DispatchQueue.main.async { completion(true) }
                }
            } catch {
                DispatchQueue.main.async { completion(action == "appCounters" ? "" as Any : false as Any) }
            }
        }
    }
}
