import Foundation

/// Where this copy of the Mac app gets its updates (DEC-0050).
///
/// Only a packaged beta carries a feed and a key. Every other build has neither, so it can never
/// replace itself with a copy from another channel: the beta keeps its device key in a file and a
/// signed build keeps it in the Keychain, and swapping one for the other would make this Mac a
/// new device to everyone it syncs with.
struct UpdateFeedConfiguration: Equatable {
    static let feedKey = "SUFeedURL"
    static let publicKeyKey = "SUPublicEDKey"

    var feedURL: URL
    var publicKey: String

    init?(info: [String: Any]) {
        guard let feed = info[Self.feedKey] as? String,
              let feedURL = URL(string: feed),
              Self.isAllowed(feedURL),
              let publicKey = info[Self.publicKeyKey] as? String,
              Data(base64Encoded: publicKey)?.count == 32 else { return nil }
        self.feedURL = feedURL
        self.publicKey = publicKey
    }

    /// HTTPS, or this Mac itself, which Scripts/test-app-update.sh serves its test feed from.
    private static func isAllowed(_ url: URL) -> Bool {
        guard let host = url.host, !host.isEmpty else { return false }
        return url.scheme == "https" || (url.scheme == "http" && host == "127.0.0.1")
    }
}

/// Remembers which build ran last, so the sync helper can be restarted once after an update.
struct AppBuildRecord {
    static let defaultsKey = "lastLaunchedAppBuild"

    var defaults: UserDefaults = .standard
    var currentBuild: String? = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String

    /// False on the first launch that keeps a record: there is no older build to compare with.
    var buildChanged: Bool {
        guard let currentBuild, let last = defaults.string(forKey: Self.defaultsKey) else { return false }
        return last != currentBuild
    }

    func save() {
        if let currentBuild { defaults.set(currentBuild, forKey: Self.defaultsKey) }
    }
}
