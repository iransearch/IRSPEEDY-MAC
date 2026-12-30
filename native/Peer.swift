import Foundation
import Security

let tunnelLabel = "com.irspeedy.client.mac.tunnel"

@objc(IRSPEEDYTunnel)
protocol TunnelPeer {
    func start(_ request: Data, reply: @escaping (Bool) -> Void)
    func stop(_ reply: @escaping (Bool) -> Void)
    func status(_ reply: @escaping (Bool) -> Void)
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
