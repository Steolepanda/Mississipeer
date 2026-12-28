import Foundation
import PeerSyncKit

/// How long this Mac keeps files that another device replaced or deleted (DEC-0056).
enum OldVersionsSetting {
    static let defaultsKey = "keepOldVersionsDays"
    static let defaultDays = 30
    /// 0 keeps nothing.
    static let choices = [0, 7, 30, 90, 365]

    static func days(_ defaults: UserDefaults = .standard) -> Int {
        guard let days = defaults.object(forKey: defaultsKey) as? Int, choices.contains(days) else { return defaultDays }
        return days
    }

    static func label(_ days: Int) -> String {
        switch days {
        case 0: "Don't keep"
        case 365: "For 1 year"
        default: "For \(days) days"
        }
    }
}

/// Sets the engine's own "trash can" for folders. PeerSyncKit's folder record does
/// not carry this setting, so it is read and written here as plain JSON, and only
/// this one key is sent.
struct EngineOldVersions: Sendable {
    let session: URLSession
    let runtime: @Sendable () async throws -> SyncthingRuntimeInfo

    /// What to send to a folder that has `current` now, or nil when it is right.
    static func change(from current: [String: Any]?, days: Int) -> [String: Any]? {
        let type = current?["type"] as? String ?? ""
        let currentDays = (current?["params"] as? [String: Any])?["cleanoutDays"] as? String
        if days == 0 {
            return type == "trashcan" ? ["type": "", "params": [String: String]()] : nil
        }
        if type == "trashcan", currentDays == String(days) { return nil }
        return ["type": "trashcan", "params": ["cleanoutDays": String(days)]]
    }

    func apply(days: Int, to folderIDs: Set<String>) async throws {
        let base = "/rest/config/defaults/folder"
        if let defaults = try await send("GET", base) as? [String: Any],
           let change = Self.change(from: defaults["versioning"] as? [String: Any], days: days) {
            _ = try await send("PATCH", base, body: ["versioning": change])
        }
        for folder in try await send("GET", "/rest/config/folders") as? [[String: Any]] ?? [] {
            guard let id = folder["id"] as? String, folderIDs.contains(id),
                  let change = Self.change(from: folder["versioning"] as? [String: Any], days: days) else { continue }
            _ = try await send("PATCH", "/rest/config/folders/" + id, body: ["versioning": change])
        }
    }

    private func send(_ method: String, _ path: String, body: [String: Any]? = nil) async throws -> Any? {
        let runtime = try await runtime()
        guard var components = URLComponents(url: runtime.apiBaseURL, resolvingAgainstBaseURL: false) else {
            throw SyncthingAPIError.invalidRuntime
        }
        components.path = path
        guard let url = components.url else { throw SyncthingAPIError.invalidRuntime }
        var request = URLRequest(url: url, timeoutInterval: 30)
        request.httpMethod = method
        request.setValue(runtime.apiKey, forHTTPHeaderField: "X-API-Key")
        if let body {
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (data, response) = try await session.data(for: request)
        guard let status = (response as? HTTPURLResponse)?.statusCode else { throw SyncthingAPIError.invalidResponse }
        guard (200..<300).contains(status) else { throw SyncthingAPIError.http(status, nil) }
        return data.isEmpty ? nil : try? JSONSerialization.jsonObject(with: data)
    }
}
