import AVFoundation
import Foundation
import UniformTypeIdentifiers

/// Apple's own frameworks: AVFoundation audio and video, and images, PDFs, 3D
/// models and documents shown through ImageIO and Quick Look (DEC-0017).
struct NativeMediaFormatHandler: MediaFormatHandler {
    let id = "native"
    private let extractor = AVFoundationMetadataExtractor()
    private static let audiovisualTypes: [UTType] = AVURLAsset.audiovisualTypes().compactMap { UTType($0.rawValue) }

    func recognizes(_ url: URL, type: UTType?) -> Bool {
        extractor.supports(URL: url, typeIdentifier: type?.identifier)
    }

    func kind(of url: URL, type: UTType?) -> MediaPlaybackKind? {
        guard let type else { return nil }
        if let kind = AVFoundationMetadataExtractor.documentKind(for: type) { return kind }
        if type.conforms(to: .audio) { return .audio }
        if type.conforms(to: .movie) || type.conforms(to: .video) { return .video }
        return nil
    }

    func metadata(for url: URL) async throws -> ExtractedMediaMetadata {
        try await extractor.metadata(for: url)
    }

    func viewer(for url: URL, kind: MediaPlaybackKind) -> MediaViewer? {
        switch kind {
        case .audio, .video: .timeBased
        case .image: .image
        case .pdf, .model, .document: .document
        }
    }

    func canPlayDirectly(_ url: URL) async -> Bool {
        (try? await AVURLAsset(url: url).load(.isPlayable)) ?? false
    }
}

/// SVG keeps its sandboxed WebKit viewer (DEC-0028).
struct SVGFormatHandler: MediaFormatHandler {
    let id = "svg"

    func recognizes(_ url: URL, type: UTType?) -> Bool {
        if let type, type.conforms(to: .svg) { return true }
        return SVGPreview.isSVG(url)
    }

    func kind(of url: URL, type: UTType?) -> MediaPlaybackKind? {
        recognizes(url, type: type) ? .image : nil
    }

    func metadata(for url: URL) async throws -> ExtractedMediaMetadata {
        ExtractedMediaMetadata(duration: 0, playbackKind: .image)
    }

    func viewer(for url: URL, kind: MediaPlaybackKind) -> MediaViewer? {
        kind == .image ? .svg : nil
    }
}
