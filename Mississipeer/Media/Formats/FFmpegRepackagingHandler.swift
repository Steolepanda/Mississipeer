import Foundation
import UniformTypeIdentifiers
#if canImport(MississipeerFFmpeg)
internal import MississipeerFFmpeg
#endif

/// Audio and video in containers Apple's player refuses. Compatible streams are
/// copied, without re-encoding, into an MP4 that AVPlayer plays, so picture in
/// picture, AirPlay, Now Playing, tracks and resume keep working (DEC-0036).
struct FFmpegRepackagingHandler: MediaFormatHandler {
    let id = "ffmpeg-repackage"

    static let videoContainerExtensions: Set<String> = ["mkv", "webm", "avi", "ts", "m2ts", "mts", "flv"]
    static let audioContainerExtensions: Set<String> = ["mka"]

    /// False when the app was built without the FFmpeg framework.
    static var isAvailable: Bool {
        #if canImport(MississipeerFFmpeg)
        true
        #else
        false
        #endif
    }

    private let cache: RepackagedMediaCache

    init(cache: RepackagedMediaCache = .shared) {
        self.cache = cache
    }

    func recognizes(_ url: URL, type: UTType?) -> Bool {
        guard Self.isAvailable else { return false }
        let pathExtension = url.pathExtension.lowercased()
        return Self.videoContainerExtensions.contains(pathExtension) || Self.audioContainerExtensions.contains(pathExtension)
    }

    func kind(of url: URL, type: UTType?) -> MediaPlaybackKind? {
        let pathExtension = url.pathExtension.lowercased()
        if Self.videoContainerExtensions.contains(pathExtension) { return .video }
        if Self.audioContainerExtensions.contains(pathExtension) { return .audio }
        return nil
    }

    func metadata(for url: URL) async throws -> ExtractedMediaMetadata {
        let probe = try await Task.detached(priority: .utility) { try Self.probe(url) }.value
        return try Self.metadata(from: probe)
    }

    func viewer(for url: URL, kind: MediaPlaybackKind) -> MediaViewer? {
        kind.isTimeBased ? .timeBased : nil
    }

    func playbackURL(for url: URL, progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        try await cache.repackaged(url, progress: progress)
    }

    /// What a probe found, independent of the C layer so it can be tested.
    struct Probe: Equatable, Sendable {
        var duration: TimeInterval
        var hasVideo: Bool
        var hasAudio: Bool
        var videoCopyable: Bool
        var copyableAudioCount: Int
        var title: String?
        var artist: String?
        var album: String?
    }

    /// A file with video plays only if that video can be copied; an audio-only
    /// file needs at least one audio stream that can.
    static func metadata(from probe: Probe) throws -> ExtractedMediaMetadata {
        if probe.hasVideo {
            guard probe.videoCopyable else { throw MediaFormatError.unsupportedCodec }
        } else {
            guard probe.copyableAudioCount > 0 else {
                throw probe.hasAudio ? MediaFormatError.unsupportedCodec : MediaFormatError.unsupported
            }
        }
        return ExtractedMediaMetadata(
            title: probe.title,
            artist: probe.artist,
            albumTitle: probe.album,
            duration: max(0, probe.duration),
            playbackKind: probe.hasVideo ? .video : .audio
        )
    }

    static func probe(_ url: URL) throws -> Probe {
        #if canImport(MississipeerFFmpeg)
        var result = MPFProbe()
        let status = url.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { return Int32(MPF_ERROR_OPEN) }
            return mpf_probe(path, &result)
        }
        guard status == Int32(MPF_OK) else { throw MediaFormatError.unsupported }
        func text<T>(_ tuple: T) -> String? {
            let value = withUnsafeBytes(of: tuple) { raw in
                String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
            }.trimmingCharacters(in: .whitespacesAndNewlines)
            return value.isEmpty ? nil : value
        }
        return Probe(
            duration: result.duration.isFinite ? result.duration : 0,
            hasVideo: result.has_video != 0,
            hasAudio: result.has_audio != 0,
            videoCopyable: result.video_copyable != 0,
            copyableAudioCount: Int(result.copyable_audio_count),
            title: text(result.title),
            artist: text(result.artist),
            album: text(result.album)
        )
        #else
        throw MediaFormatError.unsupported
        #endif
    }

    /// Copies `input` into an MP4 at `output`. Blocking; call off the main actor.
    static func repackage(_ input: URL, to output: URL, progress: @escaping @Sendable (Double) -> Void, isCancelled: @escaping @Sendable () -> Bool) throws {
        #if canImport(MississipeerFFmpeg)
        final class Context {
            let progress: @Sendable (Double) -> Void
            let isCancelled: @Sendable () -> Bool
            init(progress: @escaping @Sendable (Double) -> Void, isCancelled: @escaping @Sendable () -> Bool) {
                self.progress = progress
                self.isCancelled = isCancelled
            }
        }
        let context = Context(progress: progress, isCancelled: isCancelled)
        let pointer = Unmanaged.passRetained(context).toOpaque()
        defer { Unmanaged<Context>.fromOpaque(pointer).release() }
        let callback: MPFProgress = { raw, fraction in
            guard let raw else { return 0 }
            let context = Unmanaged<Context>.fromOpaque(raw).takeUnretainedValue()
            context.progress(fraction)
            return context.isCancelled() ? 1 : 0
        }
        let status = input.withUnsafeFileSystemRepresentation { inputPath -> Int32 in
            output.withUnsafeFileSystemRepresentation { outputPath -> Int32 in
                guard let inputPath, let outputPath else { return Int32(MPF_ERROR_OPEN) }
                return mpf_repackage_mp4(inputPath, outputPath, callback, pointer)
            }
        }
        switch status {
        case Int32(MPF_OK): return
        case Int32(MPF_ERROR_CANCELLED): throw MediaFormatError.cancelled
        case Int32(MPF_ERROR_NO_STREAMS): throw MediaFormatError.unsupportedCodec
        case Int32(MPF_ERROR_OPEN): throw MediaFormatError.unsupported
        default: throw MediaFormatError.repackagingFailed
        }
        #else
        throw MediaFormatError.unsupported
        #endif
    }

    static var ffmpegVersion: String? {
        #if canImport(MississipeerFFmpeg)
        String(cString: mpf_ffmpeg_version())
        #else
        nil
        #endif
    }
}
