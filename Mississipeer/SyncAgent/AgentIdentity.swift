import CryptoKit
import Foundation
import PeerSyncKit
import Security

enum IdentityAccess {
    struct Identity { var id: UUID; var privateKey: Curve25519.Signing.PrivateKey }
    private struct StoredIdentity: Codable { var id: UUID; var privateKey: Data }

    static func identity() throws -> Identity? {
        if Bundle.main.object(forInfoDictionaryKey: "MississipeerLocalTestBuild") as? Bool == true {
            guard FileManager.default.fileExists(atPath: AgentPaths.localTestIdentityFile.path) else { return nil }
            let stored = try JSONDecoder().decode(
                StoredIdentity.self,
                from: Data(contentsOf: AgentPaths.localTestIdentityFile)
            )
            return Identity(
                id: stored.id,
                privateKey: try Curve25519.Signing.PrivateKey(rawRepresentation: stored.privateKey)
            )
        }
        var query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: PeerSyncNames.mississipeer.identityKeychainService,
            kSecAttrAccount: "installation",
            kSecReturnData: true,
            kSecMatchLimit: kSecMatchLimitOne,
            kSecUseDataProtectionKeychain: true
        ]
        if let accessGroup = accessGroup() { query[kSecAttrAccessGroup] = accessGroup }
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else { throw AgentError.keychain(status) }
        let stored = try JSONDecoder().decode(StoredIdentity.self, from: data)
        return Identity(id: stored.id, privateKey: try Curve25519.Signing.PrivateKey(rawRepresentation: stored.privateKey))
    }

    private static func accessGroup() -> String? {
        if let configured = KeychainAccessGroup.configured() {
            return configured
        }
        guard let task = SecTaskCreateFromSelf(nil),
              let groups = SecTaskCopyValueForEntitlement(
                task,
                "keychain-access-groups" as CFString,
                nil
              ) as? [String] else {
            return nil
        }
        return groups.first { $0.hasSuffix(PeerSyncNames.mississipeer.keychainGroupSuffix) }
    }
}

enum AgentError: LocalizedError {
    case requestFailed
    case keychain(OSStatus)

    var errorDescription: String? {
        switch self {
        case .requestFailed: "A managed Syncthing request failed."
        case let .keychain(status): "The shared identity could not be read (Keychain error \(status))."
        }
    }
}
