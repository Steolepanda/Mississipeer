import CryptoKit
import Foundation
import PeerSyncKit
import Security

struct InstallationIdentity: Codable, Hashable, Sendable {
    var id: UUID
    var privateKey: Data
}

actor DeviceIdentityStore {
    private let service: String
    private let account: String
    private let accessGroup: String?
    private let localTestIdentityFileURL: URL?
    private var cached: InstallationIdentity?

    init(
        service: String = PeerSyncNames.mississipeer.identityKeychainService,
        account: String = "installation",
        accessGroup: String? = DeviceIdentityStore.defaultAccessGroup(),
        localTestIdentityFileURL: URL? = nil
    ) {
        self.service = service
        self.account = account
        self.accessGroup = accessGroup
        if let localTestIdentityFileURL {
            self.localTestIdentityFileURL = localTestIdentityFileURL
        } else if Bundle.main.object(forInfoDictionaryKey: "MississipeerLocalTestBuild") as? Bool == true {
            self.localTestIdentityFileURL = SyncPaths.localTestIdentityFileURL()
        } else {
            self.localTestIdentityFileURL = nil
        }
    }

    func identity() throws -> InstallationIdentity {
        if let cached { return cached }
        if let existing = try read() {
            cached = existing
            return existing
        }
        let created = InstallationIdentity(
            id: UUID(),
            privateKey: Curve25519.Signing.PrivateKey().rawRepresentation
        )
        do {
            try write(created)
        } catch {
            // The app and the sync helper can create the identity concurrently on
            // first launch. The loser of that race must adopt the winner's
            // identity rather than surface an error, which would fail pairing in
            // the app and skip a manifest publish in the helper.
            if let winner = try? read() {
                cached = winner
                return winner
            }
            throw error
        }
        cached = created
        return created
    }

    func publicKey() throws -> Data {
        try Curve25519.Signing.PrivateKey(rawRepresentation: identity().privateKey)
            .publicKey.rawRepresentation
    }

    func sign(_ data: Data) throws -> Data {
        try Curve25519.Signing.PrivateKey(rawRepresentation: identity().privateKey)
            .signature(for: data)
    }

    func makeEnvelope(
        displayName: String,
        platform: DevicePlatform,
        role: DeviceRole,
        syncthingDeviceID: String?,
        controlFolderID: String?
    ) throws -> PairingEnvelope {
        let identity = try identity()
        var capabilities: Set<DeviceCapability> = []
        if syncthingDeviceID != nil { capabilities.insert(.syncthing) }
        if role == .homeHub { capabilities.insert(.homeHub) }
        return PairingEnvelope(
            version: PairingEnvelope.currentVersion,
            installationID: identity.id,
            displayName: displayName,
            platform: platform,
            role: role,
            publicKey: try publicKey(),
            capabilities: capabilities,
            syncthingDeviceID: syncthingDeviceID,
            controlFolderID: controlFolderID
        )
    }

    func signManifest(_ manifest: DeviceManifest) throws -> SignedDeviceManifest {
        SignedDeviceManifest(manifest: manifest, signature: try sign(manifest.canonicalData()))
    }

    static func verify(_ signed: SignedDeviceManifest, expectedPublicKey: Data? = nil) throws {
        if let expectedPublicKey, expectedPublicKey != signed.manifest.publicKey {
            throw PairingError.identityChanged
        }
        let publicKey = try Curve25519.Signing.PublicKey(rawRepresentation: signed.manifest.publicKey)
        guard publicKey.isValidSignature(signed.signature, for: try signed.manifest.canonicalData()) else {
            throw PairingError.signatureInvalid
        }
    }

    static func fingerprint(for publicKey: Data) -> String {
        let digest = SHA256.hash(data: publicKey)
        return digest.prefix(10).map { String(format: "%02X", $0) }.joined(separator: ":")
    }

    private static func defaultAccessGroup() -> String? {
        if let configured = KeychainAccessGroup.configured() {
            return configured
        }
        #if os(macOS)
        guard let task = SecTaskCreateFromSelf(nil),
              let groups = SecTaskCopyValueForEntitlement(
                task,
                "keychain-access-groups" as CFString,
                nil
              ) as? [String] else {
            return nil
        }
        return groups.first { $0.hasSuffix(PeerSyncNames.mississipeer.keychainGroupSuffix) }
        #else
        return nil
        #endif
    }

    private func query() -> [CFString: Any] {
        var query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account,
            kSecUseDataProtectionKeychain: true
        ]
        if let accessGroup, !accessGroup.isEmpty { query[kSecAttrAccessGroup] = accessGroup }
        return query
    }

    private func read() throws -> InstallationIdentity? {
        if let localTestIdentityFileURL {
            guard FileManager.default.fileExists(atPath: localTestIdentityFileURL.path) else { return nil }
            return try JSONDecoder().decode(
                InstallationIdentity.self,
                from: Data(contentsOf: localTestIdentityFileURL)
            )
        }
        var query = query()
        query[kSecReturnData] = true
        query[kSecMatchLimit] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else {
            throw IdentityStoreError.keychain(status)
        }
        return try JSONDecoder().decode(InstallationIdentity.self, from: data)
    }

    private func write(_ identity: InstallationIdentity) throws {
        if let localTestIdentityFileURL {
            try FileManager.default.createDirectory(
                at: localTestIdentityFileURL.deletingLastPathComponent(),
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            try JSONEncoder().encode(identity).write(to: localTestIdentityFileURL, options: [.atomic])
            try FileManager.default.setAttributes(
                [.posixPermissions: 0o600],
                ofItemAtPath: localTestIdentityFileURL.path
            )
            return
        }
        var attributes = query()
        attributes[kSecValueData] = try JSONEncoder().encode(identity)
        attributes[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(attributes as CFDictionary, nil)
        guard status == errSecSuccess else { throw IdentityStoreError.keychain(status) }
    }
}

enum IdentityStoreError: LocalizedError {
    case keychain(OSStatus)

    var errorDescription: String? {
        switch self {
        // errSecMissingEntitlement: an unsigned or ad-hoc-signed copy (for
        // example one built with CODE_SIGNING_ALLOWED=NO) may not use the
        // shared Keychain group that holds the identity (DEC-0005).
        case .keychain(errSecMissingEntitlement):
            "This copy of Mississipeer is not signed with your Apple developer team, so it cannot open the device identity in the Keychain. Run a signed build from Xcode."
        case let .keychain(status): "The device identity could not be accessed (Keychain error \(status))."
        }
    }
}
