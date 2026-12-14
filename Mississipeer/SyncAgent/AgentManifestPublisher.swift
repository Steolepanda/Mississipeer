import Foundation
import PeerSyncHelper
import PeerSyncKit

/// Watches one engine's events and publishes this Mac's signed manifest. A new one is made for
/// each engine start, because event IDs begin again.
actor AgentManifestPublisher {
    private let engine: EngineConnection
    private let session: URLSession
    private var lastManifest = Date.distantPast
    private var lastEventID = 0
    private var sawRelevantEvent = false
    /// Conflict counts, recounted in the background so a slow folder never
    /// holds up supervision or its heartbeat (DEC-0044).
    private var conflictCounts = SyncFolderConflictCounts()

    init(engine: EngineConnection, session: URLSession) {
        self.engine = engine
        self.session = session
    }

    /// Returns the names that newly connected devices announced.
    func readEvents() async -> [String: String] {
        let result = try? await relevantEvents(since: lastEventID)
        if let result { lastEventID = result.lastID }
        sawRelevantEvent = result?.hasRelevantEvent == true
        return result?.announcedNames ?? [:]
    }

    /// Publishes after a relevant event, and at least every 60 s.
    func publishIfDue() async {
        guard sawRelevantEvent || Date().timeIntervalSince(lastManifest) >= 60 else { return }
        try? await publish()
        lastManifest = Date()
    }

    private func publish() async throws {
        guard let configuration = AgentConfigurationFile.load(), let identity = try IdentityAccess.identity() else { return }

        let system = try await getJSON(engine.baseURL.appendingPathComponent("rest/system/status"))
        let connectionResponse = (try? await getJSON(engine.baseURL.appendingPathComponent("rest/system/connections"))) ?? [:]
        let connections = connectionResponse["connections"] as? [String: [String: Any]] ?? [:]
        guard let syncthingID = system["myID"] as? String else { return }
        var manifestFolders: [AgentManifestFolder] = []
        for folder in configuration.folders where !folder.isControlFolder {
            // Build the query with URLComponents. `.urlQueryAllowed` does not
            // escape `&`, `=`, `+`, or `?`, so a folder identifier accepted from
            // a peer would otherwise corrupt the query and silently report zero
            // progress for that folder.
            var components = URLComponents(
                url: engine.baseURL.appendingPathComponent("rest/db/status"),
                resolvingAgainstBaseURL: false
            )
            components?.queryItems = [URLQueryItem(name: "folder", value: folder.syncthingFolderID)]
            guard let statusURL = components?.url else { continue }
            let status = (try? await getJSON(statusURL)) ?? [:]
            let totalBytes = Self.int64(status["globalBytes"])
            let inSyncBytes = Self.int64(status["inSyncBytes"])
            let totalItems = Self.int(status["globalFiles"]) + Self.int(status["globalDirectories"])
            let progress = totalBytes > 0 ? min(1, Double(inSyncBytes) / Double(totalBytes)) : 1
            manifestFolders.append(AgentManifestFolder(
                id: folder.id,
                syncthingFolderID: folder.syncthingFolderID,
                name: folder.name,
                mode: folder.mode,
                memberSyncthingDeviceIDs: folder.sharedWithSyncthingDeviceIDs,
                totalBytes: totalBytes,
                totalItems: totalItems,
                progress: progress,
                health: progress < 0.999 ? .syncing : .healthy,
                conflictCount: cachedConflictCount(folderID: folder.id, at: folder.localURL)
            ))
        }
        let sequence = try nextManifestSequence()
        let manifestDevices = configuration.pairedDevices.map { device in
            let connection = device.syncthingDeviceID.flatMap { connections[$0] }
            let state: AgentConnectionState
            if connection?["paused"] as? Bool == true { state = .paused }
            else if connection?["connected"] as? Bool == true { state = .online }
            else { state = .offline }
            return AgentManifestDevice(
                id: device.id,
                name: device.name,
                role: device.role,
                platform: device.platform,
                syncthingDeviceID: device.syncthingDeviceID,
                connectionState: state
            )
        }
        let manifest = AgentDeviceManifest(
            version: 1,
            sequence: sequence,
            emittedAt: Date(),
            installationID: identity.id,
            displayName: Host.current().localizedName ?? "Mac",
            syncthingDeviceID: syncthingID,
            publicKey: identity.privateKey.publicKey.rawRepresentation,
            devices: manifestDevices,
            folders: manifestFolders
        )
        let signature = try identity.privateKey.signature(for: manifest.canonicalData())
        let signed = AgentSignedManifest(manifest: manifest, signature: signature)
        try FileManager.default.createDirectory(at: AgentPaths.manifestDirectory, withIntermediateDirectories: true)
        let destination = AgentPaths.manifestDirectory.appendingPathComponent("\(identity.id.uuidString.lowercased()).json")
        try JSONEncoder.agent.encode(signed).write(to: destination, options: [.atomic])
    }

    private func getJSON(_ URL: URL) async throws -> [String: Any] {
        var request = URLRequest(url: URL)
        request.setValue(engine.apiKey, forHTTPHeaderField: "X-API-Key")
        let (data, response) = try await session.data(for: request)
        guard (200..<300).contains((response as? HTTPURLResponse)?.statusCode ?? 0) else {
            throw AgentError.requestFailed
        }
        return try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
    }

    private func relevantEvents(since: Int) async throws -> (lastID: Int, hasRelevantEvent: Bool, announcedNames: [String: String]) {
        guard var components = URLComponents(url: engine.baseURL.appendingPathComponent("rest/events"), resolvingAgainstBaseURL: false) else {
            throw AgentError.requestFailed
        }
        components.queryItems = [
            URLQueryItem(name: "since", value: String(since)),
            URLQueryItem(name: "timeout", value: "0"),
            URLQueryItem(name: "limit", value: "100"),
            URLQueryItem(name: "events", value: "ConfigSaved,DeviceConnected,DeviceDisconnected,FolderCompletion,FolderErrors,StateChanged")
        ]
        guard let URL = components.url else { throw AgentError.requestFailed }
        var request = URLRequest(url: URL)
        request.setValue(engine.apiKey, forHTTPHeaderField: "X-API-Key")
        let (data, response) = try await session.data(for: request)
        guard (200..<300).contains((response as? HTTPURLResponse)?.statusCode ?? 0),
              let events = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            throw AgentError.requestFailed
        }
        let configuration = AgentConfigurationFile.load()
        let controlFolderID = configuration?.controlFolderID
        var relevant = false
        var lastID = since
        var announcedNames: [String: String] = [:]
        for event in events {
            lastID = max(lastID, (event["id"] as? NSNumber)?.intValue ?? since)
            let type = event["type"] as? String
            let eventData = event["data"] as? [String: Any]
            let folderID = eventData?["folder"] as? String ?? eventData?["folderID"] as? String
            if type == "ConfigSaved" || type == "DeviceConnected" || type == "DeviceDisconnected" || folderID != controlFolderID {
                relevant = true
            }
            if type == "DeviceConnected", let id = eventData?["id"] as? String, let name = eventData?["deviceName"] as? String {
                announcedNames[id] = name
            }
        }
        return (lastID, relevant, announcedNames)
    }

    private func nextManifestSequence() throws -> UInt64 {
        let previous = (try? String(contentsOf: AgentPaths.sequenceFile, encoding: .utf8)).flatMap(UInt64.init) ?? 0
        let next = previous + 1
        try Data(String(next).utf8).write(to: AgentPaths.sequenceFile, options: [.atomic])
        return next
    }

    private static func int64(_ value: Any?) -> Int64 {
        (value as? NSNumber)?.int64Value ?? 0
    }
    private static func int(_ value: Any?) -> Int {
        (value as? NSNumber)?.intValue ?? 0
    }
    private func cachedConflictCount(folderID: UUID, at url: URL?) -> Int {
        if let url, conflictCounts.beginIfDue(folderID) {
            Task.detached(priority: .utility) { [weak self] in
                let count = SyncFolderConflictCounts.count(at: url)
                await self?.finishConflictCount(folderID: folderID, count: count)
            }
        }
        return conflictCounts.count(for: folderID)
    }

    private func finishConflictCount(folderID: UUID, count: Int) {
        // The next manifest carries it; no extra publish for a count.
        _ = conflictCounts.finish(folderID, count: count)
    }
}

enum AgentFolderHealth: Codable { case healthy, syncing, paused, waitingForDevice(String), unavailable(String), remoteOnly, needsAttention(String) }

struct AgentManifestDevice: Codable {
    var id: UUID
    var name: String
    var role: AgentDeviceRole
    var platform: AgentDevicePlatform
    var syncthingDeviceID: String?
    var connectionState: AgentConnectionState
}
struct AgentManifestFolder: Codable {
    var id: UUID
    var syncthingFolderID: String
    var name: String
    var mode: AgentFolderMode
    var memberSyncthingDeviceIDs: [String]
    var totalBytes: Int64
    var totalItems: Int
    var progress: Double
    var health: AgentFolderHealth
    var conflictCount: Int
}
struct AgentDeviceManifest: Codable {
    var version: Int
    var sequence: UInt64
    var emittedAt: Date
    var installationID: UUID
    var displayName: String
    var syncthingDeviceID: String
    var publicKey: Data
    var devices: [AgentManifestDevice]
    var folders: [AgentManifestFolder]

    func canonicalData() throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(self)
    }
}
struct AgentSignedManifest: Codable { var manifest: AgentDeviceManifest; var signature: Data }
