import Foundation

enum MediaGatewayError: LocalizedError {
    case unavailable

    var errorDescription: String? { "The Home Hub media gateway is unavailable." }
}

actor MockMediaGateway: MediaGatewayProtocol {
    func fetchCatalogue() async throws -> [MediaItem] { [] }

    func remoteURL(for mediaItem: MediaItem) async throws -> URL {
        guard let url = mediaItem.remoteURL else { throw MediaGatewayError.unavailable }
        return url
    }

    func uploadToInbox(fileURL: URL) async throws {
        _ = fileURL
    }

    // TODO: Replace with authenticated local HTTPS catalogue, range requests, and uploads.
}
