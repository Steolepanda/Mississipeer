import CoreGraphics
import Foundation
import QuickLookThumbnailing

/// Artwork for the Media grid and Cover Flow (DEC-0035). QuickLook draws a
/// thumbnail for every kind Media lists: a photo, a video frame, a PDF page,
/// album art embedded in audio, a document's first page. Only files on this
/// device are read, under the library's access and a file-use lease so a
/// download being removed is never held open; thumbnails stay in memory and
/// nothing is written to disk. Opt-in video previews (DEC-0016) are unchanged.
actor MediaThumbnailLoader {
    /// Enough for a few screens of tiles; the oldest are dropped first.
    static let memoryLimit = 300

    private let access: SecurityScopedLibraryAccess
    private var cache: [String: CGImage] = [:]
    private var order: [String] = []
    private var inFlight: [String: Task<CGImage?, Never>] = [:]

    init(access: SecurityScopedLibraryAccess) {
        self.access = access
    }

    static func key(for item: MediaItem, pixelSize: Int) -> String {
        let modified = item.fileModificationDate?.timeIntervalSince1970 ?? 0
        return "\(item.id.uuidString)-\(item.fileSize)-\(modified)-\(pixelSize)"
    }

    func thumbnail(for item: MediaItem, pixelSize: Int) async -> CGImage? {
        guard item.source != .demo, item.isAvailableLocally, let url = item.localURL,
              let libraryID = item.libraryID else { return nil }
        let key = Self.key(for: item, pixelSize: pixelSize)
        if let cached = cache[key] { return cached }
        if let running = inFlight[key] { return await running.value }
        let access = self.access
        let relativePath = item.relativePath
        let task = Task<CGImage?, Never> {
            guard (try? await access.acquire(libraryID: libraryID)) != nil else { return nil }
            let lease = await SelectiveFileUseLeaseRegistry.shared.acquire(
                libraryID: libraryID, relativePath: relativePath, kind: .documentPreview
            )
            defer { lease.release() }
            let image = await Self.generate(url: url, pixelSize: pixelSize)
            await access.release(libraryID: libraryID)
            return image
        }
        inFlight[key] = task
        let image = await task.value
        inFlight[key] = nil
        if let image { store(image, for: key) }
        return image
    }

    func clear() {
        cache = [:]
        order = []
    }

    private func store(_ image: CGImage, for key: String) {
        cache[key] = image
        order.append(key)
        while order.count > Self.memoryLimit {
            cache.removeValue(forKey: order.removeFirst())
        }
    }

    private static func generate(url: URL, pixelSize: Int) async -> CGImage? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let request = QLThumbnailGenerator.Request(
            fileAt: url,
            size: CGSize(width: pixelSize, height: pixelSize),
            scale: 1,
            representationTypes: .thumbnail
        )
        return await withCheckedContinuation { continuation in
            QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { representation, _ in
                continuation.resume(returning: representation?.cgImage)
            }
        }
    }
}
