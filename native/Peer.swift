import Foundation
import Security

let tunnelLabel = "com.irspeedy.client.mac.tunnel"
// A disposable user-domain endpoint for a read-only check after signing.
// Never used to start a session, register a daemon or change network settings.
let signedCheckLabel = "com.irspeedy.client.mac.verify-service"

@objc(IRSPEEDYTunnel)
protocol TunnelPeer {
    func start(_ request: Data, reply: @escaping (Bool) -> Void)
    func stop(_ reply: @escaping (Bool) -> Void)
    func timeZone(_ zone: String, reply: @escaping (Bool) -> Void)
    func command(_ request: String, reply: @escaping (Bool) -> Void)
    func traffic(_ reply: @escaping (String) -> Void)
}

// Keep the v3 selectors and reply types. Only a client that received false
// from start reads a failure marker with traffic(). Older helpers return "".
// Never relay arbitrary core output, OS errors or service replies to Flutter.
enum TunnelStartFailure: String, Error, Sendable {
    case engine, network, health, incomplete, service
    case coreLocation, coreAccess, coreStaging, coreSignature, coreLaunch

    static func exited(_ status: Int32, normally: Bool) -> Self {
        guard normally else { return .engine }
        switch status {
        case 20: return .network
        case 21: return .health
        default: return .engine
        }
    }

    var marker: String { "START " + rawValue }

    static func reported(_ marker: String) -> Self {
        switch marker {
        case Self.network.marker: return .network
        case Self.health.marker: return .health
        case Self.incomplete.marker: return .incomplete
        case Self.coreLocation.marker: return .coreLocation
        case Self.coreAccess.marker: return .coreAccess
        case Self.coreStaging.marker: return .coreStaging
        case Self.coreSignature.marker: return .coreSignature
        case Self.coreLaunch.marker: return .coreLaunch
        default: return .engine
        }
    }
}

// Read the identity and executable of the running image, independent of argv.
func ownSigningInformation() -> [String: Any]? {
    var code: SecCode?
    var info: CFDictionary?
    var snapshot: SecStaticCode?
    guard SecCodeCopySelf([], &code) == errSecSuccess, let own = code,
          SecCodeCopyStaticCode(own, [], &snapshot) == errSecSuccess, let binary = snapshot,
          SecCodeCopySigningInformation(binary, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess
    else { return nil }
    return info as? [String: Any]
}

// Bind every endpoint to a Developer ID binary issued to the current signer.
func peerRequirement(_ identifier: String) -> String? {
    guard let team = ownSigningInformation()?[kSecCodeInfoTeamIdentifier as String] as? String,
          team.range(of: "^[A-Z0-9]{10}$", options: .regularExpression) != nil else { return nil }
    return "anchor apple generic and identifier \"\(identifier)\" and certificate leaf[subject.OU] = \"\(team)\" and certificate leaf[field.1.2.840.113635.100.6.1.13] exists"
}


// Send only power state and an opaque path generation, never SSIDs, addresses
// or interface names. A sleeping Mac may still receive path/display events.
struct PoolEnvironment {
    private var generation: UInt32 = 0
    private var online = true
    private var sleeping = false
    var screenOff = false

    mutating func pathChanged(online: Bool? = nil) {
        if let online { self.online = online }
        generation &+= 1
    }

    mutating func setSleeping(_ value: Bool) {
        sleeping = value
        if !value { generation &+= 1 }
    }

    var command: String {
        let mode = sleeping ? "SLEEP" : !online ? "OFFLINE" : screenOff ? "OFF" : "ON"
        return "ENV \(mode) \(generation)"
    }
}

// Decode, limit and re-encode at both sides of XPC. No file paths are executed,
// no caller-supplied core configuration or command-line options are accepted.
struct SessionRequest: Codable {
    struct Share: Codable {
        let address: String
        let port: Int
        let user, password: String
    }
    struct Policy: Codable {
        let apps, direct, vpn, shield, ai: [String]?
        let smart, gaming, perApp: Bool?
        let share: Share?
        let hotspot: String?
    }
    let links: [String]
    let policy: Policy

    static func command(_ value: String) -> Data? {
        if ["CHECK", "LOCATION", "UNSHARE"].contains(value) { return Data((value + "\n").utf8) }
        if value.hasPrefix("ENV ") {
            guard value.utf8.count <= 22 else { return nil }
            let parts = value.split(separator: " ", omittingEmptySubsequences: false)
            guard parts.count == 3, ["ON", "OFF", "SLEEP", "OFFLINE"].contains(String(parts[1])),
                  let generation = UInt32(parts[2]), String(generation) == parts[2] else { return nil }
            return Data((value + "\n").utf8)
        }
        guard value.utf8.count <= 512, value.hasPrefix("SHARE "),
              let share = try? JSONDecoder().decode(Share.self, from: Data(value.dropFirst(6).utf8)),
              share.user == "irspeedy", (1024...65535).contains(share.port),
              share.password.range(of: "^[A-Za-z0-9_-]{16,96}$", options: .regularExpression) != nil,
              share.address.range(of: "^[0-9.]{7,15}$", options: .regularExpression) != nil,
              let data = try? JSONEncoder().encode(share) else { return nil }
        return Data("SHARE ".utf8) + data + Data([10])
    }

    static func canonical(_ data: Data) -> Data? {
        let limit = 8 * 1024 * 1024
        guard data.count < limit, let req = try? JSONDecoder().decode(Self.self, from: data),
              (1...512).contains(req.links.count) else { return nil }
        let rules = req.policy
        let apps = rules.apps ?? [], ai = rules.ai ?? []
        let direct = rules.direct ?? [], vpn = rules.vpn ?? []
        guard apps.count <= 128, ai.count <= 256, direct.count <= 256, vpn.count <= 256,
              (rules.shield ?? []).count <= 8,
              apps.isEmpty || rules.gaming != true,
              rules.share == nil || rules.hotspot == nil,
              rules.perApp != true || !apps.isEmpty,
              apps.allSatisfy({ path in
                  path.hasPrefix("/") && path.utf8.count <= 1024 &&
                  path.rangeOfCharacter(from: .controlCharacters) == nil &&
                  path.dropFirst().split(separator: "/", omittingEmptySubsequences: false)
                    .allSatisfy { !$0.isEmpty && $0 != ".." && $0 != "." }
              }),
              (direct + vpn).allSatisfy({ !$0.isEmpty && $0.utf8.count <= 253 }),
              (req.links + ai).allSatisfy({ !$0.isEmpty && $0.utf8.count <= 262144 && !$0.contains("\n") })
        else { return nil }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        guard let payload = try? encoder.encode(req), payload.count + 1 < limit else { return nil }
        return payload
    }
}

// A signed app may request only a lease for its own signed child's listener.
// Do not pass strings from this protocol to the core or to a shell. The
// read-only query is understood as an unsupported command by v3 helpers.
enum ProxyCommand: Equatable {
    case capability, start(port: Int32, pid: Int32), status

    var wire: String {
        switch self {
        case .capability: return "PROXY?"
        case .status: return "PROXY STATUS"
        case .start(let port, let pid): return "PROXY \(port) \(pid)"
        }
    }

    static func parse(_ line: String) -> Self? {
        guard line.utf8.count <= 24 else { return nil }
        if line == Self.capability.wire { return .capability }
        if line == Self.status.wire { return .status }
        let parts = line.split(separator: " ", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0] == "PROXY",
              let port = Int32(parts[1]), (1024...65535).contains(port),
              let pid = Int32(parts[2]), pid > 1 else { return nil }
        let result = Self.start(port: port, pid: pid)
        return line == result.wire ? result : nil
    }
}
