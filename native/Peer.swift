import Foundation
import Security

let tunnelLabel = "com.irspeedy.client.mac.tunnel"

@objc(IRSPEEDYTunnel)
protocol TunnelPeer {
    func start(_ request: Data, reply: @escaping (Bool) -> Void)
    func stop(_ reply: @escaping (Bool) -> Void)
    func traffic(_ reply: @escaping (String) -> Void)
}

// Bind every endpoint to a Developer ID binary issued to the current signer.
func peerRequirement(_ identifier: String) -> String? {
    var code: SecCode?
    var info: CFDictionary?
    var snapshot: SecStaticCode?
    guard SecCodeCopySelf([], &code) == errSecSuccess, let own = code,
          SecCodeCopyStaticCode(own, [], &snapshot) == errSecSuccess, let binary = snapshot,
          SecCodeCopySigningInformation(binary, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
          let team = (info as? [String: Any])?[kSecCodeInfoTeamIdentifier as String] as? String,
          team.range(of: "^[A-Z0-9]{10}$", options: .regularExpression) != nil else { return nil }
    return "anchor apple generic and identifier \"\(identifier)\" and certificate leaf[subject.OU] = \"\(team)\" and certificate leaf[field.1.2.840.113635.100.6.1.13] exists"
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
        let smart, gaming: Bool?
        let share: Share?
        let hotspot: String?
    }
    let links: [String]
    let policy: Policy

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
              apps.allSatisfy({ $0.hasPrefix("/") && $0.hasSuffix(".app") && $0.utf8.count <= 1024 }),
              (direct + vpn).allSatisfy({ !$0.isEmpty && $0.utf8.count <= 253 }),
              (req.links + ai).allSatisfy({ !$0.isEmpty && $0.utf8.count <= 262144 && !$0.contains("\n") })
        else { return nil }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        guard let payload = try? encoder.encode(req), payload.count + 1 < limit else { return nil }
        return payload
    }
}
