import Foundation
import UniformTypeIdentifiers

/// How the player shows a file once it is open (DEC-0036).
enum MediaViewer: Hashable, Sendable {
    /// AVPlayer: audio or video.
    case timeBased
    /// The bounded ImageIO view on iOS, Quick Look on the Mac.
    case image
    /// The sandboxed WebKit view for SVG (DEC-0028).
    case svg
    /// Quick Look: PDFs, 3D models and documents.
    case document
}

/// One way of handling a family of formats. Handlers are asked in registry
/// order; the first that recognises a file and succeeds wins (DEC-0036).
protocol MediaFormatHandler: Sendable {
    /// A short stable name, for diagnostics and tests.
    var id: String { get }
    /// Whether this handler may handle the file, from its type and extension
    /// alone. No file I/O.
    func recognizes(_ url: URL, type: UTType?) -> Bool
    /// The file's kind for listings before it is indexed, from type and
    /// extension alone. Nil when this handler has no opinion.
    func kind(of url: URL, type: UTType?) -> MediaPlaybackKind?
    /// Reads what Media indexes. Throws when this handler cannot use the file.
    func metadata(for url: URL) async throws -> ExtractedMediaMetadata
    /// How the player shows a file of `kind`. Nil when this handler has no opinion.
    func viewer(for url: URL, kind: MediaPlaybackKind) -> MediaViewer?
    /// Whether AVPlayer can open the file as it is. Only asked when more than one
    /// handler recognises a time-based file.
    func canPlayDirectly(_ url: URL) async -> Bool
    /// The file AVPlayer should open for a time-based file this handler
    /// recognises: the file itself, or a repackaged copy. `progress` runs 0…1.
    func playbackURL(for url: URL, progress: @escaping @Sendable (Double) -> Void) async throws -> URL
}

extension MediaFormatHandler {
    func kind(of url: URL, type: UTType?) -> MediaPlaybackKind? { nil }
    func viewer(for url: URL, kind: MediaPlaybackKind) -> MediaViewer? { nil }
    func canPlayDirectly(_ url: URL) async -> Bool { true }
    func playbackURL(for url: URL, progress: @escaping @Sendable (Double) -> Void) async throws -> URL { url }
}

enum MediaFormatError: LocalizedError, Equatable {
    case unsupported
    case unsupportedCodec
    case repackagingFailed
    case cancelled

    var errorDescription: String? {
        switch self {
        case .unsupported: "Mississipeer cannot open this kind of file yet."
        case .unsupportedCodec: "This file's video format can't be played on this device yet."
        case .repackagingFailed: "This file could not be prepared for playback. Check that there is free space and try again."
        case .cancelled: "Preparing the file was cancelled."
        }
    }
}

/// The one place that decides, for a file, whether Mississipeer recognises it,
/// what kind it is, how it is indexed, which viewer shows it and which URL the
/// player opens (DEC-0036). The indexer, player, image viewer and folder
/// browser ask here instead of deciding on their own.
struct MediaFormatRegistry: MediaMetadataExtracting {
    /// Most specific first; FFmpeg is the fallback for what Apple refuses.
    static let standard = MediaFormatRegistry(handlers: [
        SVGFormatHandler(),
        NativeMediaFormatHandler(),
        FFmpegRepackagingHandler()
    ])

    /// Media that no handler plays yet, so listings still show it as audio or
    /// video and opening it can explain why it does not play.
    static let knownUnplayableVideoExtensions: Set<String> = [
        "wmv", "asf", "rm", "rmvb", "divx", "vob", "ogv", "ogm"
    ]
    static let knownUnplayableAudioExtensions: Set<String> = ["ogg", "oga", "opus", "wma", "ape", "wv"]

    let handlers: [any MediaFormatHandler]

    static func type(of url: URL) -> UTType? {
        url.pathExtension.isEmpty ? nil : UTType(filenameExtension: url.pathExtension)
    }

    func handlers(recognizing url: URL, type: UTType?) -> [any MediaFormatHandler] {
        handlers.filter { $0.recognizes(url, type: type) }
    }

    // MARK: MediaMetadataExtracting

    func supports(URL: URL, typeIdentifier: String?) -> Bool {
        let type = typeIdentifier.flatMap(UTType.init) ?? Self.type(of: URL)
        return !handlers(recognizing: URL, type: type).isEmpty
    }

    func metadata(for URL: URL) async throws -> ExtractedMediaMetadata {
        let type = (try? URL.resourceValues(forKeys: [.contentTypeKey]).contentType) ?? Self.type(of: URL)
        var lastError: Error = MediaFormatError.unsupported
        for handler in handlers(recognizing: URL, type: type) {
            do {
                return try await handler.metadata(for: URL)
            } catch {
                lastError = error
            }
        }
        throw lastError
    }

    // MARK: Listings and viewers

    /// The file's kind from type and extension alone, for listings.
    func kind(of url: URL) -> MediaPlaybackKind? {
        let type = Self.type(of: url)
        for handler in handlers {
            if let kind = handler.kind(of: url, type: type) { return kind }
        }
        let pathExtension = url.pathExtension.lowercased()
        if Self.knownUnplayableVideoExtensions.contains(pathExtension) { return .video }
        if Self.knownUnplayableAudioExtensions.contains(pathExtension) { return .audio }
        return nil
    }

    func viewer(for url: URL, kind: MediaPlaybackKind) -> MediaViewer {
        let type = Self.type(of: url)
        for handler in handlers(recognizing: url, type: type) {
            if let viewer = handler.viewer(for: url, kind: kind) { return viewer }
        }
        switch kind {
        case .audio, .video: return .timeBased
        case .image: return .image
        case .pdf, .model, .document: return .document
        }
    }

    // MARK: Playback

    /// What AVPlayer opens for a local time-based file. When only one handler
    /// recognises the file it decides; when several do, the first that can play
    /// the file as it is wins, otherwise the last one (the fallback) prepares it.
    func playbackURL(for url: URL, progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> URL {
        let candidates = handlers(recognizing: url, type: Self.type(of: url))
        guard let fallback = candidates.last else { return url }
        if candidates.count > 1 {
            for handler in candidates.dropLast() where await handler.canPlayDirectly(url) {
                return try await handler.playbackURL(for: url, progress: progress)
            }
        }
        return try await fallback.playbackURL(for: url, progress: progress)
    }
}
