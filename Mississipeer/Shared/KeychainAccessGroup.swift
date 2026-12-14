import Foundation
import PeerSyncKit

/// Mississipeer's shared Keychain group. The value in Info.plist is
/// `$(AppIdentifierPrefix)com.steolepanda.mississipeer.shared` in signed builds and empty in
/// the unsigned Local Test build. PeerSyncKit's `KeychainAccessGroup` does the checking.
extension KeychainAccessGroup {
    static let suffix = PeerSyncNames.mississipeer.keychainGroupSuffix
    static let infoKey = "MississipeerKeychainGroup"

    static func configured(in bundle: Bundle = .main) -> String? {
        configured(in: bundle, infoKey: infoKey, suffix: suffix)
    }

    static func normalized(_ value: String?) -> String? {
        normalized(value, suffix: suffix)
    }
}
