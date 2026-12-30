import Foundation
import Security
import Darwin

// This file is compiled into both the application and its unprivileged update
// agent. Neither uses a version, command, path or URL supplied by release notes.
struct MacVersion: Equatable {
    let name: String
    let build: Int

    static func components(_ name: String) -> [Int]? {
        let fields = name.split(separator: ".", omittingEmptySubsequences: false)
        guard fields.count == 3 else { return nil }
        var values = [Int]()
        for part in fields {
            guard let value = Int(part), value >= 0, String(value) == String(part) else { return nil }
            values.append(value)
        }
        return values
    }

    static func newer(_ candidate: String, than installed: String) -> Bool {
        guard let next = components(candidate), let current = components(installed) else { return false }
        return current.lexicographicallyPrecedes(next)
    }

    func upgrades(_ installed: MacVersion) -> Bool {
        build > installed.build && Self.newer(name, than: installed.name)
    }

    static func read(_ app: URL) -> MacVersion? {
        guard let data = try? Data(contentsOf: app.appendingPathComponent("Contents/Info.plist")),
              let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              info["CFBundleIdentifier"] as? String == MacUpdate.identifier,
              info["CFBundleExecutable"] as? String == "IRSPEEDY",
              let name = info["CFBundleShortVersionString"] as? String, components(name) != nil,
              let text = info["CFBundleVersion"] as? String,
              let build = Int(text), build > 0, String(build) == text else { return nil }
        return MacVersion(name: name, build: build)
    }
}

struct MacRelease: Equatable {
    let version: String
    let asset: Int
    let size: Int
    let digest: String

    private struct Release: Decodable {
        let draft, prerelease: Bool
        let tag_name: String
        let assets: [Asset]
        struct Asset: Decodable {
            let name, state: String
            let id, size: Int
            let digest: String?
        }
    }

    static func parse(_ data: Data) -> MacRelease? {
        guard data.count <= 1024 * 1024,
              let release = try? JSONDecoder().decode(Release.self, from: data),
              !release.draft, !release.prerelease, release.tag_name.hasPrefix("v") else { return nil }
        let name = String(release.tag_name.dropFirst())
        guard MacVersion.components(name) != nil else { return nil }
        let assets = release.assets.filter { $0.name == "IRSPEEDY-\(name)-universal.dmg" }
        guard assets.count == 1, let file = assets.first, file.id > 0,
              file.state == "uploaded", (1...MacUpdate.limit).contains(file.size),
              let hash = file.digest, hash.utf8.count == 71,
              hash.range(of: "^sha256:[0-9a-f]{64}$", options: .regularExpression) != nil
        else { return nil }
        return MacRelease(version: name, asset: file.id, size: file.size, digest: String(hash.dropFirst(7)))
    }
}

struct UpdateStage {
    let installed: URL
    let uuid: UUID
    var folder: URL {
        installed.deletingLastPathComponent().appendingPathComponent(".irspeedy-\(uuid.uuidString)", isDirectory: true)
    }
    var candidate: URL { folder.appendingPathComponent("IRSPEEDY.app", isDirectory: true) }
    var ready: URL { folder.appendingPathComponent("launched") }

    init?(_ installed: URL, uuid: UUID) {
        let valid = ["/Applications/IRSPEEDY.app", NSHomeDirectory() + "/Applications/IRSPEEDY.app"]
        guard geteuid() != 0, valid.contains(installed.path),
              installed.resolvingSymlinksInPath().path == installed.path else { return nil }
        self.installed = installed
        self.uuid = uuid
    }

    var privateFolder: Bool {
        var info = stat()
        return lstat(folder.path, &info) == 0 && info.st_uid == geteuid() &&
            (info.st_mode & mode_t(S_IFMT)) == mode_t(S_IFDIR) && (info.st_mode & 0o777) == 0o700
    }

    func clear() {
        guard privateFolder else { return }
        try? FileManager.default.removeItem(at: folder)
    }
}

// First launch from a disk image or Downloads. The caller cannot supply a
// path. Unlike an update, installation must never replace a destination.
enum MacInstallation {
    static let directory = URL(fileURLWithPath: "/Applications", isDirectory: true)
    static let target = directory.appendingPathComponent("IRSPEEDY.app", isDirectory: true)

    static func installed(_ app: URL) -> Bool {
        let bundle = app.standardizedFileURL.resolvingSymlinksInPath()
        guard bundle.pathExtension == "app" else { return false }
        let home = FileManager.default.homeDirectoryForCurrentUser.resolvingSymlinksInPath()
        return [directory, home.appendingPathComponent("Applications", isDirectory: true)].contains {
            bundle.path.hasPrefix($0.path + "/")
        }
    }

    static func publish(_ copy: URL, to destination: URL) -> Bool {
        renamex_np(copy.path, destination.path, UInt32(RENAME_EXCL)) == 0
    }

    // A previous download may be blocked even if the new disk image passed
    // verification. Only reuse an existing copy after a fresh Gatekeeper check.
    static func existingCopy(_ existing: MacVersion?, source: MacVersion) -> String? {
        guard let existing else { return "blockedCopy" }
        return existing == source || existing.upgrades(source) ? nil : "conflict"
    }

    // Validate the source, the private copy and the final launch target. Keep
    // quarantine and Gatekeeper in effect and leave any existing app intact.
    static func prepare() -> String? {
        let source = Bundle.main.bundleURL
        guard !installed(source), let version = MacUpdate.validApp(source) else { return "untrusted" }
        var metadata = stat()
        if lstat(target.path, &metadata) == 0 {
            guard (metadata.st_mode & mode_t(S_IFMT)) == mode_t(S_IFDIR) else { return "conflict" }
            return existingCopy(MacUpdate.validApp(target), source: version)
        }
        guard errno == ENOENT, let stage = UpdateStage(target, uuid: UUID()),
              mkdir(stage.folder.path, 0o700) == 0 else { return "manual" }
        defer { stage.clear() }
        guard stage.privateFolder,
              MacUpdate.invoke("/usr/bin/ditto", [source.path, stage.candidate.path]) != nil
        else { return "manual" }
        guard MacUpdate.validApp(stage.candidate) == version else { return "untrusted" }
        guard publish(stage.candidate, to: target) else { return errno == EEXIST ? "conflict" : "manual" }
        return MacUpdate.validApp(target) == version ? nil : "untrusted"
    }
}

enum MacUpdate {
    static let identifier = "com.irspeedy.client.mac"
    static let limit = 512 * 1024 * 1024

    static func trusted(_ path: URL, identifier: String) -> Bool {
        var code: SecStaticCode?
        var requirement: SecRequirement?
        guard let rule = peerRequirement(identifier),
              SecRequirementCreateWithString(rule as CFString, [], &requirement) == errSecSuccess,
              let expected = requirement,
              SecStaticCodeCreateWithPath(path as CFURL, [], &code) == errSecSuccess,
              let executable = code else { return false }
        let flags = SecCSFlags(rawValue: path.pathExtension == "dmg" ? 0 : kSecCSCheckAllArchitectures)
        return SecStaticCodeCheckValidity(executable, flags, expected) == errSecSuccess
    }

    // Drain on the worker thread, with a size ceiling even when GH or disk
    // utilities misbehave. No shell is involved. No authentication value is
    // read, exported, parsed or passed to the Flutter process.
    static func invoke(_ tool: String, _ arguments: [String], timeout: TimeInterval = 60,
                       captureErrors: Bool = false, bound: Int = 1024 * 1024,
                       saveTo file: FileHandle? = nil) -> Data? {
        let process = Process(), output = Pipe()
        process.executableURL = URL(fileURLWithPath: tool)
        process.currentDirectoryURL = URL(fileURLWithPath: "/", isDirectory: true)
        process.standardOutput = output
        process.standardInput = FileHandle.nullDevice
        if captureErrors { process.standardError = output } else { process.standardError = FileHandle.nullDevice }
        process.arguments = arguments
        process.environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "HOME": NSHomeDirectory(),
            "LANG": "C", "LC_ALL": "C", "GH_PROMPT_DISABLED": "1",
            "GH_NO_UPDATE_NOTIFIER": "1", "GH_NO_EXTENSION_UPDATE_NOTIFIER": "1",
            "GH_HOST": "github.com", "GH_PAGER": "cat", "NO_COLOR": "1"]
        do {
            try process.run()
            let watchdog = DispatchWorkItem {
                if process.isRunning { process.terminate() }
            }
            defer { watchdog.cancel() }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: watchdog)
            var data = Data(), size = 0
            let stream = output.fileHandleForReading
            while let chunk = try stream.read(upToCount: 65536), !chunk.isEmpty {
                size += chunk.count
                guard size <= bound else {
                    if process.isRunning { process.terminate() }
                    return nil
                }
                if let file { try file.write(contentsOf: chunk) } else { data.append(chunk) }
            }
            process.waitUntilExit()
            guard process.terminationReason == .exit, process.terminationStatus == 0,
                  file == nil || size == bound else { return nil }
            return data
        } catch {
            if process.isRunning { process.terminate() }
            return nil
        }
    }

    private static func gatekeeper(_ url: URL, image: Bool) -> Bool {
        var args = ["--assess", "--verbose=4", "--type", image ? "open" : "execute"]
        if image { args += ["--context", "context:primary-signature"] }
        guard let data = invoke("/usr/sbin/spctl", args + [url.path], captureErrors: true) else { return false }
        return String(decoding: data, as: UTF8.self).split(separator: "\n").contains("source=Notarized Developer ID")
    }

    static func validImage(_ url: URL) -> Bool {
        guard let meta = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
              meta.isRegularFile == true, meta.isSymbolicLink == false, let bytes = meta.fileSize,
              (1...limit).contains(bytes),
              trusted(url, identifier: identifier + ".dmg") else { return false }
        return gatekeeper(url, image: true)
    }

    // Read the fat Mach-O header directly. lipo on end user Macs may require
    // Command Line Tools. The signatures of all slices are checked separately.
    static func universal(_ header: Data) -> Bool {
        guard header.count >= 8 else { return false }
        func word(_ index: Int) -> UInt32 {
            header[index..<(index + 4)].reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        }
        let magic = word(0)
        guard magic == 0xcafebabe || magic == 0xcafebabf else { return false }
        let count = Int(word(4)), stride = magic == 0xcafebabe ? 20 : 32
        guard count >= 2, count <= 16, header.count >= 8 + count * stride else { return false }
        let architectures = Set((0..<count).map { word(8 + $0 * stride) })
        return architectures.contains(0x01000007) && architectures.contains(0x0100000c)
    }

    static func validApp(_ app: URL) -> MacVersion? {
        guard (try? app.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink == false,
              trusted(app, identifier: identifier),
              invoke("/usr/bin/codesign", ["--verify", "--deep", "--strict", "--all-architectures", app.path]) != nil,
              gatekeeper(app, image: false), let version = MacVersion.read(app) else { return nil }
        let root = app.resolvingSymlinksInPath()
        var programs = ["MacOS/IRSPEEDY", "Helpers/ThroneCore", "Helpers/ProxyLease", "Helpers/UpdateAgent",
                        "Library/LaunchServices/\(tunnelLabel)"]
        for framework in ["App", "FlutterMacOS"] {
            let prefix = "Frameworks/\(framework).framework/"
            let manifest = root.appendingPathComponent("Contents/" + prefix + "Resources/Info.plist")
                .resolvingSymlinksInPath()
            guard manifest.path.hasPrefix(root.path + "/"), let data = try? Data(contentsOf: manifest),
                  let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
                  let executable = info["CFBundleExecutable"] as? String,
                  !executable.isEmpty, !executable.contains("/") else { return nil }
            programs.append(prefix + executable)
        }
        for name in programs {
            let url = root.appendingPathComponent("Contents/" + name).resolvingSymlinksInPath()
            guard url.path.hasPrefix(root.path + "/"), let input = try? FileHandle(forReadingFrom: url) else { return nil }
            defer { try? input.close() }
            guard let header = try? input.read(upToCount: 520), universal(header) else { return nil }
        }
        return version
    }

    // Both directories must already exist on the same volume. The old app
    // remains intact at the candidate path until launch has been confirmed.
    static func swap(_ a: URL, _ b: URL) -> Bool {
        renamex_np(a.path, b.path, UInt32(RENAME_SWAP)) == 0
    }
}
