import Cocoa
import Darwin
import Security

// Signed and included in the running installation. No privileged operations,
// downloaded scripts, arbitrary source folders or arbitrary destination paths.
@main
enum UpdateAgent {
    static func main() {
        let args = Array(CommandLine.arguments.dropFirst())
        let exe = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL
        if args == ["--self-test"] {
            guard selfTest() else { exit(EXIT_FAILURE) }
            print("Updater policy and reversible bundle swap passed")
            return
        }
        if args.count == 5, args[0] == "--verify-release" {
            let image = URL(fileURLWithPath: args[1])
            let app = URL(fileURLWithPath: args[2], isDirectory: true)
            guard MacUpdate.validImage(image) else {
                print("Update image rejected")
                exit(EXIT_FAILURE)
            }
            guard let actual = MacUpdate.validApp(app), actual.name == args[3],
                  actual.build == Int(args[4]) else {
                print("Update app rejected")
                exit(EXIT_FAILURE)
            }
            print("Update agent verified signed universal release")
            return
        }
        guard args.count == 4, args[0] == "--install", let id = UUID(uuidString: args[1]),
              let build = Int(args[3]),
              let stage = UpdateStage(exe.deletingLastPathComponent().deletingLastPathComponent()
                                            .deletingLastPathComponent(), uuid: id),
              stage.privateFolder, exe.path == stage.installed.appendingPathComponent("Contents/Helpers/UpdateAgent").path,
              trustedParent() else { exit(EXIT_FAILURE) }
        let parent = getppid()
        let expected = MacVersion(name: args[2], build: build)
        guard parent > 1, let old = MacVersion.read(stage.installed), expected.upgrades(old),
              MacVersion.read(stage.candidate) == expected else { exit(EXIT_FAILURE) }
        // The app sends its approval only after the user has confirmed and
        // the agent is listening. Closing the dialog mid-transfer is a cancel.
        FileHandle.standardOutput.write(Data([1]))
        guard FileHandle.standardInput.readData(ofLength: 1) == Data([1]) else { exit(EXIT_FAILURE) }
        for _ in 0..<900 {
            if kill(parent, 0) != 0 && errno == ESRCH { break }
            Thread.sleep(forTimeInterval: 0.1)
        }
        guard kill(parent, 0) != 0 && errno == ESRCH, !isRunning(stage) else {
            stage.clear()
            return
        }
        install(stage, from: old, to: expected)
    }

    private static func trustedParent() -> Bool {
        let attributes = [kSecGuestAttributePid as String: NSNumber(value: getppid())]
        var code: SecCode?
        var req: SecRequirement?
        guard let rule = peerRequirement(MacUpdate.identifier),
              SecRequirementCreateWithString(rule as CFString, [], &req) == errSecSuccess, let required = req,
              SecCodeCopyGuestWithAttributes(nil, attributes as CFDictionary, [], &code) == errSecSuccess,
              let parent = code else { return false }
        return SecCodeCheckValidity(parent, [], required) == errSecSuccess
    }

    private static func isRunning(_ stage: UpdateStage) -> Bool {
        NSRunningApplication.runningApplications(withBundleIdentifier: MacUpdate.identifier)
            .contains { !$0.isTerminated && $0.bundleURL?.path == stage.installed.path }
    }

    private static func launch(_ app: URL, marker: String) -> Bool {
        MacUpdate.invoke("/usr/bin/open", ["-n", app.path, "--args", "--irspeedy-update", marker]) != nil
    }

    private static func install(_ stage: UpdateStage, from old: MacVersion, to next: MacVersion) {
        let target = stage.installed, source = stage.candidate
        guard stage.privateFolder, MacUpdate.validApp(target) == old else { return }
        guard MacUpdate.validApp(source) == next, !isRunning(stage),
              MacUpdate.swap(target, source) else {
            stage.clear()
            if !isRunning(stage) { _ = launch(target, marker: "failed") }
            return
        }
        // Confirm both the installed path and the first Flutter frame. Retain
        // the previous app if the new process is alive but unresponsive.
        if MacUpdate.validApp(target) == next && launch(target, marker: stage.uuid.uuidString) {
            for _ in 0..<300 {
                RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.1))
                if FileManager.default.fileExists(atPath: stage.ready.path) && isRunning(stage) {
                    stage.clear()
                    return
                }
            }
        }
        guard !isRunning(stage), stage.privateFolder, MacUpdate.validApp(source) == old,
              MacUpdate.swap(target, source), MacUpdate.validApp(target) == old else { return }
        stage.clear()
        _ = launch(target, marker: "failed")
    }

    private static func selfTest() -> Bool {
        for path in ["/Volumes/IRSPEEDY/IRSPEEDY.app", NSHomeDirectory() + "/Downloads/IRSPEEDY.app",
                     "/Applications-old/IRSPEEDY.app", "/private/tmp/AppTranslocation/X/d/IRSPEEDY.app"] {
            if MacInstallation.installed(URL(fileURLWithPath: path)) { return false }
        }
        guard MacInstallation.installed(MacInstallation.target),
              MacInstallation.installed(URL(fileURLWithPath: NSHomeDirectory() + "/Applications/IRSPEEDY.app"))
        else { return false }
        let old = MacVersion(name: "1.2.9", build: 42)
        let fresh = MacVersion(name: "1.2.10", build: 43)
        guard MacInstallation.existingCopy(nil, source: fresh) == "blockedCopy",
              MacInstallation.existingCopy(old, source: fresh) == "conflict",
              MacInstallation.existingCopy(fresh, source: fresh) == nil,
              MacInstallation.existingCopy(fresh, source: old) == nil,
              fresh.upgrades(old),
              !MacVersion(name: "1.2.10", build: 42).upgrades(old),
              !MacVersion(name: "1.2.8", build: 44).upgrades(old),
              !MacVersion.newer("1.2.09", than: old.name),
              !MacVersion.newer("1.3.0-beta", than: old.name),
              !MacUpdate.universal(Data([0xca, 0xfe, 0xba, 0xbe])) else { return false }
        let digest = String(repeating: "a", count: 64)
        let fixture = """
        {"draft":false,"prerelease":false,"tag_name":"v1.2.10","assets":[
          {"id":25,"name":"IRSPEEDY-1.2.10-universal.dmg","size":500,"state":"uploaded","digest":"sha256:\(digest)"}
        ]}
        """
        guard MacRelease.parse(Data(fixture.utf8))?.asset == 25 else { return false }
        for (key, replacement) in [("false", "true"), ("uploaded", "pending"), ("universal", "arm64"),
                                   ("v1.2.10", "v1.2.11"), ("sha256:", "sha256:x")] {
            let invalid = fixture.replacingOccurrences(of: key, with: replacement)
            if MacRelease.parse(Data(invalid.utf8)) != nil { return false }
        }
        let fs = FileManager.default
        let folder = fs.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let a = folder.appendingPathComponent("previous"), b = folder.appendingPathComponent("new")
        let name = "fixture"
        do {
            try fs.createDirectory(at: folder, withIntermediateDirectories: false)
            defer { try? fs.removeItem(at: folder) }
            try fs.createDirectory(at: a, withIntermediateDirectories: false)
            try fs.createDirectory(at: b, withIntermediateDirectories: false)
            try Data([1]).write(to: a.appendingPathComponent(name))
            let installed = folder.appendingPathComponent("installed")
            guard !MacInstallation.publish(a, to: b), fs.fileExists(atPath: a.appendingPathComponent(name).path),
                  MacInstallation.publish(b, to: installed),
                  !MacInstallation.publish(a, to: installed),
                  MacInstallation.publish(installed, to: b) else { return false }
            return MacUpdate.swap(a, b) && fs.fileExists(atPath: b.appendingPathComponent(name).path) &&
                MacUpdate.swap(a, b) && fs.fileExists(atPath: a.appendingPathComponent(name).path)
        } catch { return false }
    }
}
