import Foundation

extension SyncthingCoordinator {
    /// How much of a selective folder is on this device. The engine's in-sync
    /// size cannot say: it also counts files that are online only. The shared
    /// package does not model `localBytes`, so it is read here.
    func localBytes(of folderID: String) async -> Int64? {
        struct Status: Decodable { var localBytes: Int64? }
        let manager = serviceManager
        let rest = URLSessionShareEnrollmentREST(session: enrollmentSession) {
            let runtime = try await manager.runtime()
            return (runtime.apiBaseURL, runtime.apiKey)
        }
        guard let data = try? await rest.get("rest/db/status", query: [URLQueryItem(name: "folder", value: folderID)]) else { return nil }
        return (try? JSONDecoder().decode(Status.self, from: data))?.localBytes
    }
}
