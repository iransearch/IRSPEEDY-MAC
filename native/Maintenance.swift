import Cocoa
import CryptoKit
import FlutterMacOS
import Security
import UniformTypeIdentifiers

@MainActor
enum Maintenance {
    private static let consent = "com.irspeedy.client.mac.diagnosticsConsent"
    private static let automatic = "com.irspeedy.client.mac.automaticUpdates"
    private static var verifying = false
    private static var release: MacRelease?
    private static var staged: (UpdateStage, MacVersion)?

    static func handle(_ call: FlutterMethodCall, _ result: @escaping FlutterResult) -> Bool {
        switch call.method {
        case "diagnosticsConsent":
            if let value = call.arguments as? Bool {
                UserDefaults.standard.set(value, forKey: consent)
            }
            result(UserDefaults.standard.bool(forKey: consent))
        case "openReleases":
            let address = "https://github.com/iransearch/IRSPEEDY-MAC/releases/latest"
            result(URL(string: address).map { NSWorkspace.shared.open($0) } ?? false)
        case "updateStarted":
            let args = CommandLine.arguments
            if let index = args.firstIndex(of: "--irspeedy-update"), index + 1 < args.count {
                if args[index + 1] == "failed" { result("rollback"); return true }
                if let id = UUID(uuidString: args[index + 1]),
                   let stage = UpdateStage(Bundle.main.bundleURL, uuid: id), stage.privateFolder {
                    try? Data().write(to: stage.ready, options: .withoutOverwriting)
                }
            }
            result("ok")
        case "automaticUpdates":
            let prefs = UserDefaults.standard
            if let value = call.arguments as? Bool { prefs.set(value, forKey: automatic) }
            result(prefs.object(forKey: automatic) as? Bool ?? true)
        case "checkUpdate":
            guard !verifying, staged == nil else { result("busy"); return true }
            verifying = true
            release = nil
            DispatchQueue.global(qos: .utility).async {
                let (message, latest) = ReleaseDownload.check()
                DispatchQueue.main.async {
                    release = latest
                    verifying = false
                    result(message)
                }
            }
        case "prepareUpdate":
            guard !verifying, staged == nil, let latest = release,
                  call.arguments as? String == latest.version else { result("rejected"); return true }
            verifying = true
            DispatchQueue.global(qos: .userInitiated).async {
                let outcome = ReleaseDownload.prepare(latest)
                DispatchQueue.main.async { finish(outcome, result) }
            }
        case "discardUpdate":
            if let (stage, _) = staged {
                staged = nil
                DispatchQueue.global(qos: .utility).async { stage.clear() }
            }
            result(true)
        case "installUpdate":
            guard !verifying, let (stage, version) = staged,
                  call.arguments as? String == version.name else { result(false); return true }
            staged = nil
            verifying = true
            DispatchQueue.global(qos: .userInitiated).async {
                let started = ReleaseDownload.startAgent(stage, version)
                if !started { stage.clear() }
                DispatchQueue.main.async {
                    verifying = started
                    result(started)
                    // Flutter's AppLifecycleListener owns connection and
                    // account cleanup. Never use exit() in the GUI process.
                    if started { NSApp.terminate(nil) }
                }
            }
        case "verifyUpdate":
            guard !verifying, staged == nil else { result("cancelled"); return true }
            verifying = true
            let picker = NSOpenPanel()
            picker.canChooseDirectories = false
            picker.allowsMultipleSelection = false
            picker.resolvesAliases = false
            picker.allowedContentTypes = [UTType(filenameExtension: "dmg") ?? .data]
            picker.prompt = "بررسی نسخه"
            picker.begin { response in
                guard response == .OK, let url = picker.url else {
                    verifying = false
                    return result("cancelled")
                }
                DispatchQueue.global(qos: .userInitiated).async {
                    let outcome = ReleaseDownload.inspect(url)
                    DispatchQueue.main.async { finish(outcome, result) }
                }
            }
        default: return false
        }
        return true
    }

    private static func finish(_ outcome: ReleaseDownload.Outcome, _ result: @escaping FlutterResult) {
        verifying = false
        switch outcome {
        case .rejected: result("rejected")
        case .older: result("older")
        case .failed: result("failed")
        case .staged(let stage, let version):
            staged = (stage, version)
            result("staged:" + version.name)
        case .ready(let mount):
            if NSWorkspace.shared.open(mount) {
                result("ready")
            } else {
                DispatchQueue.global().async { ReleaseDownload.detach(mount) }
                result("rejected")
            }
        }
    }
}

private enum ReleaseDownload {
    enum Outcome { case ready(URL), staged(UpdateStage, MacVersion), older, rejected, failed }

    // Only the user's pre-existing GitHub CLI session is used. No calls to
    // "gh auth token", login flows, ambient GH_TOKEN or private-repo PATs.
    private static let api = "repos/iransearch/IRSPEEDY-MAC/releases"
    private static let request = ["api", "--hostname", "github.com", "--method", "GET"]

    private static func cli() -> String? {
        for prefix in ["/opt/homebrew", "/usr/local"] {
            let path = prefix + "/bin/gh"
            let resolved = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
            var info = stat()
            guard (resolved == path || (resolved.hasPrefix(prefix + "/Cellar/gh/") && resolved.hasSuffix("/bin/gh"))),
                  lstat(resolved, &info) == 0, (info.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG),
                  info.st_uid == geteuid() || info.st_uid == 0, (info.st_mode & 0o022) == 0,
                  FileManager.default.isExecutableFile(atPath: resolved) else { continue }
            return resolved
        }
        return nil
    }

    static func check() -> (String, MacRelease?) {
        guard let tool = cli() else { return ("manual", nil) }
        guard let data = MacUpdate.invoke(tool, request + [api + "/latest"], timeout: 20),
              let latest = MacRelease.parse(data),
              let current = MacVersion.read(Bundle.main.bundleURL) else { return ("unavailable", nil) }
        guard MacVersion.newer(latest.version, than: current.name) else { return ("current", nil) }
        return ("available:" + latest.version, latest)
    }

    static func prepare(_ release: MacRelease) -> Outcome {
        guard let tool = cli() else { return .failed }
        return withImage { image in
            guard FileManager.default.createFile(atPath: image.path, contents: nil,
                                                 attributes: [.posixPermissions: 0o600]) else { return .failed }
            let handle = try FileHandle(forWritingTo: image)
            defer { try? handle.close() }
            let args = request + ["--header", "Accept: application/octet-stream", api + "/assets/\(release.asset)"]
            guard MacUpdate.invoke(tool, args, timeout: 180, bound: release.size, saveTo: handle) != nil
            else { return .failed }
            try handle.synchronize()
            try handle.close()
            let data = try Data(contentsOf: image, options: .mappedIfSafe)
            let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            guard data.count == release.size, hash == release.digest else { return .rejected }
            return verify(image, expected: release.version)
        }
    }

    private static func withImage(_ action: (URL) throws -> Outcome) -> Outcome {
        let fs = FileManager.default
        let work = fs.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        do {
            try fs.createDirectory(at: work, withIntermediateDirectories: false,
                                   attributes: [.posixPermissions: 0o700])
            defer { try? fs.removeItem(at: work) }
            return try action(work.appendingPathComponent("IRSPEEDY.dmg"))
        } catch { return .failed }
    }

    static func inspect(_ original: URL) -> Outcome {
        withImage { image in
            guard original.isFileURL, original.pathExtension.lowercased() == "dmg",
                  let size = try original.resourceValues(forKeys: [.fileSizeKey]).fileSize,
                  (1...MacUpdate.limit).contains(size),
                  try original.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true
            else { return .rejected }
            try FileManager.default.copyItem(at: original, to: image)
            return verify(image, expected: nil)
        }
    }

    static func detach(_ volume: URL) {
        _ = MacUpdate.invoke("/usr/bin/hdiutil", ["detach", volume.path])
    }

    private static func mount(_ image: URL) -> URL? {
        guard let data = MacUpdate.invoke("/usr/bin/hdiutil",
                                 ["attach", "-readonly", "-nobrowse", "-noautoopen", "-plist", image.path]),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil)
                as? [String: Any],
              let entities = plist["system-entities"] as? [[String: Any]],
              let path = entities.compactMap({ $0["mount-point"] as? String }).first,
              path.hasPrefix("/Volumes/") else { return nil }
        return URL(fileURLWithPath: path, isDirectory: true)
    }

    private static func verify(_ image: URL, expected: String?) -> Outcome {
        guard MacUpdate.validImage(image), let volume = mount(image) else { return .rejected }
        var keepMounted = false
        defer { if !keepMounted { detach(volume) } }
        let app = volume.appendingPathComponent("IRSPEEDY.app", isDirectory: true)
        let installed = Bundle.main.bundleURL
        guard let next = MacUpdate.validApp(app), let current = MacVersion.read(installed),
              expected == nil || expected == next.name else { return .rejected }
        guard next.upgrades(current) else { return .older }
        guard expected != nil, let stage = UpdateStage(installed, uuid: UUID()),
              mkdir(stage.folder.path, 0o700) == 0 else {
            // Preserve a manual Finder path for an existing browser download,
            // a read-only installation or a non-standard bundle location.
            keepMounted = true
            return .ready(volume)
        }
        guard stage.privateFolder,
              MacUpdate.invoke("/usr/bin/ditto", [app.path, stage.candidate.path]) != nil,
              MacUpdate.validApp(stage.candidate) == next else {
            stage.clear()
            return .rejected
        }
        return .staged(stage, next)
    }

    static func startAgent(_ stage: UpdateStage, _ version: MacVersion) -> Bool {
        let agent = stage.installed.appendingPathComponent("Contents/Helpers/UpdateAgent")
        guard stage.privateFolder,
              MacUpdate.trusted(agent, identifier: MacUpdate.identifier + ".update") else { return false }
        let process = Process(), ready = Pipe(), permission = Pipe()
        process.executableURL = agent
        process.arguments = ["--install", stage.uuid.uuidString, version.name, String(version.build)]
        process.standardOutput = ready
        process.standardError = FileHandle.nullDevice
        process.standardInput = permission
        process.currentDirectoryURL = URL(fileURLWithPath: "/", isDirectory: true)
        process.environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "HOME": NSHomeDirectory()]
        do {
            try process.run()
            let timeout = DispatchWorkItem { if process.isRunning { process.terminate() } }
            DispatchQueue.global().asyncAfter(deadline: .now() + 15, execute: timeout)
            defer { timeout.cancel() }
            let answer = try ready.fileHandleForReading.read(upToCount: 1)
            guard answer == Data([1]) else { return false }
            try permission.fileHandleForWriting.write(contentsOf: Data([1]))
            try? permission.fileHandleForWriting.close()
            return true
        } catch { return false }
    }
}
