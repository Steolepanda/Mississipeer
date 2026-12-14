import AVFoundation
import CryptoKit
import Foundation
import XCTest
@testable import Mississipeer

/// DEC-0036: one registry decides how each format is recognised, indexed,
/// shown and played; FFmpeg repackages what Apple's player refuses.
final class MediaFormatRegistryTests: XCTestCase {
    private static let fixtures = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .appendingPathComponent("Fixtures/Media", isDirectory: true)

    private var scratch: URL!

    override func setUpWithError() throws {
        scratch = TestScratch.makeDirectory()
    }

    private func fixture(_ name: String) -> URL { Self.fixtures.appendingPathComponent(name) }

    private func registry(cacheDirectory: URL) -> MediaFormatRegistry {
        MediaFormatRegistry(handlers: [
            SVGFormatHandler(),
            NativeMediaFormatHandler(),
            FFmpegRepackagingHandler(cache: RepackagedMediaCache(directory: cacheDirectory))
        ])
    }

    private func sha256(_ url: URL) throws -> String {
        SHA256.hash(data: try Data(contentsOf: url)).map { String(format: "%02x", $0) }.joined()
    }

    // MARK: Registry decisions

    func testStandardRegistryOrderAndKinds() {
        let registry = MediaFormatRegistry.standard
        XCTAssertEqual(registry.handlers.map(\.id), ["svg", "native", "ffmpeg-repackage"])
        let file = { (name: String) in URL(fileURLWithPath: "/library/\(name)") }
        XCTAssertEqual(registry.kind(of: file("movie.mov")), .video)
        XCTAssertEqual(registry.kind(of: file("song.m4a")), .audio)
        XCTAssertEqual(registry.kind(of: file("photo.png")), .image)
        XCTAssertEqual(registry.kind(of: file("star.svg")), .image)
        XCTAssertEqual(registry.kind(of: file("paper.pdf")), .pdf)
        XCTAssertEqual(registry.kind(of: file("film.MKV")), .video)
        XCTAssertEqual(registry.kind(of: file("old.avi")), .video)
        XCTAssertEqual(registry.kind(of: file("score.mka")), .audio)
        XCTAssertEqual(registry.kind(of: file("clip.wmv")), .video, "listed as video though nothing plays it yet")
        XCTAssertEqual(registry.kind(of: file("voice.opus")), .audio)
        XCTAssertNil(registry.kind(of: file("archive.zip")))
    }

    func testViewersComeFromTheRegistry() {
        let registry = MediaFormatRegistry.standard
        XCTAssertEqual(registry.viewer(for: URL(fileURLWithPath: "/a/star.svg"), kind: .image), .svg)
        XCTAssertEqual(registry.viewer(for: URL(fileURLWithPath: "/a/photo.jpg"), kind: .image), .image)
        XCTAssertEqual(registry.viewer(for: URL(fileURLWithPath: "/a/film.mkv"), kind: .video), .timeBased)
        XCTAssertEqual(registry.viewer(for: URL(fileURLWithPath: "/a/paper.pdf"), kind: .pdf), .document)
    }

    func testRegistrySupportsFFmpegContainersOnlyWhenTheFrameworkIsLinked() {
        let registry = MediaFormatRegistry.standard
        XCTAssertTrue(FFmpegRepackagingHandler.isAvailable, "this build links MississipeerFFmpeg")
        XCTAssertTrue(registry.supports(URL: URL(fileURLWithPath: "/a/film.mkv"), typeIdentifier: nil))
        XCTAssertFalse(registry.supports(URL: URL(fileURLWithPath: "/a/clip.wmv"), typeIdentifier: nil))
        XCTAssertNotNil(FFmpegRepackagingHandler.ffmpegVersion)
    }

    func testNativeFilesPlayAsTheyAreWithoutTouchingTheCache() async throws {
        let cache = scratch.appendingPathComponent("cache", isDirectory: true)
        let movie = URL(fileURLWithPath: "/library/movie.mov")
        let url = try await registry(cacheDirectory: cache).playbackURL(for: movie)
        XCTAssertEqual(url, movie)
        XCTAssertFalse(FileManager.default.fileExists(atPath: cache.path))
    }

    // MARK: Probe rules

    func testProbeRules() throws {
        var probe = FFmpegRepackagingHandler.Probe(
            duration: 5, hasVideo: true, hasAudio: true, videoCopyable: true,
            copyableAudioCount: 1, title: "T", artist: nil, album: nil
        )
        XCTAssertEqual(try FFmpegRepackagingHandler.metadata(from: probe).playbackKind, .video)
        probe.videoCopyable = false
        XCTAssertThrowsError(try FFmpegRepackagingHandler.metadata(from: probe)) {
            XCTAssertEqual($0 as? MediaFormatError, .unsupportedCodec, "video that cannot be copied is never dropped to audio only")
        }
        probe.hasVideo = false
        XCTAssertEqual(try FFmpegRepackagingHandler.metadata(from: probe).playbackKind, .audio)
        probe.copyableAudioCount = 0
        XCTAssertThrowsError(try FFmpegRepackagingHandler.metadata(from: probe))
    }

    func testProbesRealContainers() async throws {
        let handler = FFmpegRepackagingHandler(cache: RepackagedMediaCache(directory: scratch))
        let movie = try await handler.metadata(for: fixture("h264-aac.mkv"))
        XCTAssertEqual(movie.playbackKind, .video)
        XCTAssertEqual(movie.title, "Fixture Movie")
        XCTAssertEqual(movie.duration, 2, accuracy: 0.2)

        let hevc = try await handler.metadata(for: fixture("hevc-ac3.mkv"))
        XCTAssertEqual(hevc.playbackKind, .video)

        let tone = try await handler.metadata(for: fixture("flac-audio.mka"))
        XCTAssertEqual(tone.playbackKind, .audio)
        XCTAssertEqual(tone.title, "Fixture Tone")
        XCTAssertEqual(tone.artist, "Fixture Artist")

        do {
            _ = try await handler.metadata(for: fixture("vp9-opus.webm"))
            XCTFail("VP9 cannot be copied into a file AVPlayer plays")
        } catch {
            XCTAssertEqual(error as? MediaFormatError, .unsupportedCodec)
        }
    }

    // MARK: Repackaging

    func testRepackagedMatroskaPlaysInAVFoundationAndLeavesTheOriginalAlone() async throws {
        for (name, expectsVideo) in [("h264-aac.mkv", true), ("hevc-ac3.mkv", true), ("flac-audio.mka", false)] {
            let source = scratch.appendingPathComponent(name)
            try FileManager.default.copyItem(at: fixture(name), to: source)
            let before = try sha256(source)
            let cache = scratch.appendingPathComponent("cache-\(name)", isDirectory: true)
            let url = try await registry(cacheDirectory: cache).playbackURL(for: source)
            XCTAssertNotEqual(url, source)
            XCTAssertEqual(url.deletingLastPathComponent().standardizedFileURL, cache.standardizedFileURL)
            XCTAssertEqual(try sha256(source), before, "\(name) was modified")

            let asset = AVURLAsset(url: url)
            let playable = try await asset.load(.isPlayable)
            XCTAssertTrue(playable, "\(name) repackaged is not playable")
            let video = try await asset.loadTracks(withMediaType: .video)
            let audio = try await asset.loadTracks(withMediaType: .audio)
            XCTAssertEqual(!video.isEmpty, expectsVideo, name)
            XCTAssertFalse(audio.isEmpty, name)
            if expectsVideo {
                let generator = AVAssetImageGenerator(asset: asset)
                let frame = try await generator.image(at: CMTime(seconds: 1, preferredTimescale: 600)).image
                XCTAssertEqual(frame.width, 160, "\(name) did not decode a frame")
            }
            let duration = try await asset.load(.duration).seconds
            XCTAssertEqual(duration, 2, accuracy: 0.25, name)
            let leftovers = try FileManager.default.contentsOfDirectory(atPath: cache.path).filter { $0.contains(".partial") }
            XCTAssertEqual(leftovers, [])
        }
    }

    func testUnsupportedVideoIsRefusedWithoutACopy() async throws {
        let cache = scratch.appendingPathComponent("cache", isDirectory: true)
        do {
            _ = try await registry(cacheDirectory: cache).playbackURL(for: fixture("vp9-opus.webm"))
            XCTFail("expected a refusal")
        } catch {
            XCTAssertEqual(error as? MediaFormatError, .unsupportedCodec)
        }
        let contents = (try? FileManager.default.contentsOfDirectory(atPath: cache.path)) ?? []
        XCTAssertEqual(contents, [])
    }

    func testIndexerAddsRepackagableFilesAndSkipsUnsupportedOnes() async throws {
        let root = scratch.appendingPathComponent("library", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        for name in ["h264-aac.mkv", "vp9-opus.webm", "flac-audio.mka"] {
            try FileManager.default.copyItem(at: fixture(name), to: root.appendingPathComponent(name))
        }
        let library = Library(id: UUID(), name: "Library", source: .localFolder, rootURL: root,
                              securityScopedBookmark: nil, mediaItemIDs: [], hostedByDeviceIDs: [], lastIndexedAt: nil)
        let result = try await AVFoundationMediaScanner().scan(library: library, rootURL: root, existing: [])
        let byName = Dictionary(uniqueKeysWithValues: result.mediaItems.map { ($0.fileName, $0) })
        XCTAssertEqual(byName["h264-aac.mkv"]?.playbackKind, .video)
        XCTAssertEqual(byName["h264-aac.mkv"]?.title, "Fixture Movie")
        XCTAssertEqual(byName["flac-audio.mka"]?.playbackKind, .audio)
        XCTAssertNil(byName["vp9-opus.webm"])
        XCTAssertEqual(result.skippedFileCount, 1)
    }

    // MARK: Cache

    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0
        func increment() { lock.lock(); value += 1; lock.unlock() }
        var count: Int { lock.lock(); defer { lock.unlock() }; return value }
    }

    func testCacheReusesACopyUntilTheSourceChangesAndKeepsOnlyRecentCopies() async throws {
        let calls = Counter()
        let cache = RepackagedMediaCache(directory: scratch.appendingPathComponent("cache"), keepCount: 2) { _, output, _, _ in
            calls.increment()
            try Data("mp4".utf8).write(to: output)
        }
        var sources: [URL] = []
        for index in 0..<3 {
            let source = scratch.appendingPathComponent("film\(index).mkv")
            try Data("source \(index)".utf8).write(to: source)
            sources.append(source)
        }
        let first = try await cache.repackaged(sources[0])
        let again = try await cache.repackaged(sources[0])
        XCTAssertEqual(first, again)
        XCTAssertEqual(calls.count, 1)

        try Data("edited".utf8).write(to: sources[0])
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(60)], ofItemAtPath: sources[0].path)
        let edited = try await cache.repackaged(sources[0])
        XCTAssertNotEqual(edited, first)
        XCTAssertEqual(calls.count, 2)

        _ = try await cache.repackaged(sources[1])
        let latest = try await cache.repackaged(sources[2])
        let remaining = try FileManager.default.contentsOfDirectory(at: scratch.appendingPathComponent("cache"), includingPropertiesForKeys: nil)
        XCTAssertEqual(remaining.count, 2)
        XCTAssertTrue(remaining.map(\.standardizedFileURL).contains(latest.standardizedFileURL))
        for source in sources { XCTAssertTrue(FileManager.default.fileExists(atPath: source.path)) }
    }

    func testCancellingLeavesNoPartialCopy() async throws {
        let directory = scratch.appendingPathComponent("cache")
        let cache = RepackagedMediaCache(directory: directory) { _, output, _, isCancelled in
            try Data("partial".utf8).write(to: output)
            while !isCancelled() { Thread.sleep(forTimeInterval: 0.01) }
            throw MediaFormatError.cancelled
        }
        let source = scratch.appendingPathComponent("film.mkv")
        try Data("source".utf8).write(to: source)
        let task = Task { try await cache.repackaged(source) }
        try await Task.sleep(nanoseconds: 100_000_000)
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("expected cancellation")
        } catch {
            XCTAssertEqual(error as? MediaFormatError, .cancelled)
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), [])
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.path))
    }
}
