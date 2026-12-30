import Cocoa
import FlutterMacOS
import Security
import UniformTypeIdentifiers

// All account-independent settings are local to the signed application.
// Only the fixed, private repository is opened, using the user's own browser.
@MainActor
enum Maintenance {
    private static let consent = "com.irspeedy.client.mac.diagnosticsConsent"
    private static var verifying = false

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
        case "verifyUpdate":
            guard !verifying else { result("cancelled"); return true }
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
                    let outcome = MacUpdate.inspect(url)
                    DispatchQueue.main.async {
                        verifying = false
                        switch outcome {
                        case .rejected: result("rejected")
                        case .older: result("older")
                        case .ready(let mount):
                            if NSWorkspace.shared.open(mount) {
                                result("ready")
                            } else {
                                DispatchQueue.global().async { MacUpdate.detach(mount) }
                                result("rejected")
                            }
                        }
                    }
                }
            }
        default: return false
        }
        return true
    }
}

private enum MacUpdate {
    enum Outcome { case ready(URL), older, rejected }

    private static func trusted(_ path: URL, identifier: String) -> Bool {
        var code: SecStaticCode?
        var requirement: SecRequirement?
        guard let rule = peerRequirement(identifier),
              SecRequirementCreateWithString(rule as CFString, [], &requirement) == errSecSuccess,
              let expected = requirement,
              SecStaticCodeCreateWithPath(path as CFURL, [], &code) == errSecSuccess,
              let executable = code else { return false }
        let flags = SecCSFlags(rawValue: path.pathExtension == "app" ? kSecCSCheckAllArchitectures : 0)
        return SecStaticCodeCheckValidity(executable, flags, expected) == errSecSuccess
    }

    private static func invoke(_ tool: String, _ arguments: [String]) -> Data? {
        let process = Process(), output = Pipe()
        process.executableURL = URL(fileURLWithPath: tool)
        process.standardOutput = output
        process.standardInput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.arguments = arguments
        do {
            try process.run()
            let data = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return process.terminationStatus == 0 ? data : nil
        } catch { return nil }
    }

    static func detach(_ volume: URL) {
        _ = invoke("/usr/bin/hdiutil", ["detach", volume.path])
    }

    private static func mount(_ image: URL) -> URL? {
        guard let data = invoke("/usr/bin/hdiutil",
                                 ["attach", "-readonly", "-nobrowse", "-plist", image.path]),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil)
                as? [String: Any],
              let entities = plist["system-entities"] as? [[String: Any]],
              let path = entities.compactMap({ $0["mount-point"] as? String }).first,
              path.hasPrefix("/Volumes/") else { return nil }
        return URL(fileURLWithPath: path, isDirectory: true)
    }

    static func inspect(_ original: URL) -> Outcome {
        let fs = FileManager.default
        let limit = 512 * 1024 * 1024
        let work = fs.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let image = work.appendingPathComponent("IRSPEEDY.dmg")
        do {
            // Validate and mount the same private copy even if the original
            // download is replaced after the user selects it in Finder.
            guard original.isFileURL, original.pathExtension.lowercased() == "dmg",
                  let size = try original.resourceValues(forKeys: [.fileSizeKey]).fileSize,
                  (1...limit).contains(size),
                  try original.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true
            else { return .rejected }
            try fs.createDirectory(at: work, withIntermediateDirectories: false,
                                   attributes: [.posixPermissions: 0o700])
            defer { try? fs.removeItem(at: work) }
            try fs.copyItem(at: original, to: image)
            let meta = try image.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            guard meta.isRegularFile == true, meta.isSymbolicLink == false, meta.fileSize == size,
                  trusted(image, identifier: "com.irspeedy.client.mac.dmg"),
                  invoke("/usr/sbin/spctl", ["--assess", "--type", "open", "--context",
                                              "context:primary-signature", image.path]) != nil,
                  let volume = mount(image) else { return .rejected }
            var accepted = false
            defer { if !accepted { detach(volume) } }
            let app = volume.appendingPathComponent("IRSPEEDY.app", isDirectory: true)
            guard try app.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == false,
                  trusted(app, identifier: "com.irspeedy.client.mac"),
                  invoke("/usr/bin/codesign",
                         ["--verify", "--deep", "--strict", "--all-architectures", app.path]) != nil,
                  invoke("/usr/sbin/spctl", ["--assess", "--type", "execute", app.path]) != nil
            else { return .rejected }
            let info = try Data(contentsOf: app.appendingPathComponent("Contents/Info.plist"))
            guard let plist = try PropertyListSerialization.propertyList(from: info, format: nil)
                    as? [String: Any],
                  let next = plist["CFBundleVersion"] as? String,
                  let current = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String,
                  let build = Int(next), let installed = Int(current) else { return .rejected }
            guard build > installed else { return .older }
            // Finder lets the user quit and drag the verified release into
            // Applications. Never elevate or execute the downloaded binary.
            accepted = true
            return .ready(volume)
        } catch { return .rejected }
    }
}
