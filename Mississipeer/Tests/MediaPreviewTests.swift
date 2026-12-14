import AVFoundation
import CoreVideo
import Foundation
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import Mississipeer

final class MediaPreviewTests: XCTestCase {
    func testSamplesAvoidEndpointsAndRejectUnknownDuration() {
        XCTAssertEqual(VideoPreviewPolicy.sampleTimes(duration: 100), [10, 20, 30, 40, 50, 60, 70, 80, 90])
        XCTAssertTrue(VideoPreviewPolicy.sampleTimes(duration: 0).isEmpty)
        XCTAssertTrue(VideoPreviewPolicy.sampleTimes(duration: .infinity).isEmpty)
        XCTAssertTrue(VideoPreviewPolicy.sampleTimes(duration: .nan).isEmpty)
    }

    @MainActor
    func testDownloadedOnlyCombinesWithKindAndSearch() async {
        let library = library(root: TestScratch.makeDirectory())
        let local = media(library: library, name: "Movie 1.mp4")
        var remote = media(library: library, name: "Movie 2.mp4")
        remote.source = .remote
        remote.isAvailableLocally = false
        remote.localURL = nil
        remote.hostedByDeviceIDs = [UUID()]
        var audio = media(library: library, name: "Song.mp3")
        audio.playbackKind = .audio
        audio.mediaKind = .music
        var demo = media(library: library, name: "Demo.mp4")
        demo.source = .demo
        let indexer = PreviewTestIndexer(state: MediaLibraryState(
            libraries: [library], mediaItems: [local, remote, audio, demo], statusByLibraryID: [:], databaseError: nil
        ))
        let viewModel = LibraryViewModel(indexer: indexer)
        await viewModel.load()
        viewModel.onlyShowDownloadedMedia = true
        viewModel.filter = .movies
        XCTAssertEqual(viewModel.folderGroups.flatMap(\.items).map(\.id), [local.id])
        viewModel.searchText = "Movie 2"
        XCTAssertTrue(viewModel.folderGroups.isEmpty)
        viewModel.onlyShowDownloadedMedia = false
        XCTAssertEqual(viewModel.folderGroups.flatMap(\.items).map(\.id), [remote.id])
        viewModel.onlyShowDownloadedMedia = true
        viewModel.searchText = ""
        viewModel.filter = .music
        XCTAssertEqual(viewModel.folderGroups.flatMap(\.items).map(\.id), [audio.id])
    }

    func testOffByDefaultAndEnablingGeneratesWholeFolderWithoutRemoteOrDemoReads() async throws {
        let fixture = try await fixture()
        let generator = RecordingPreviewGenerator(frames: try smallFrames())
        let cache = cache(fixture, generator: generator)
        let second = media(library: fixture.library, name: "Movie 2.mp4")
        try Data("film".utf8).write(to: XCTUnwrap(second.localURL))
        var remote = media(library: fixture.library, name: "Online.mp4")
        remote.isAvailableLocally = false
        remote.source = .remote
        var demo = media(library: fixture.library, name: "Demo.mp4")
        demo.source = .demo
        await cache.updateCatalogue(libraries: [fixture.library], items: [fixture.item, second, remote, demo])
        let initially = await cache.currentState()
        XCTAssertTrue(initially.enabledLibraryIDs.isEmpty)
        let initialCalls = await generator.count()
        XCTAssertEqual(initialCalls, 0)
        await cache.setEnabled(true, libraryID: fixture.library.id)
        await settle(cache)
        let ready = await cache.currentState()
        XCTAssertEqual(Set(ready.readyKeys.keys), [fixture.item.id, second.id])
        let calls = await generator.count()
        XCTAssertEqual(calls, 2)
        let cachedFrames = await cache.cachedFrames(for: fixture.item)
        XCTAssertEqual(cachedFrames.map(\.percent), VideoPreviewPolicy.percentages)
    }

    func testReopenReusesCacheAndChangedVideoInvalidatesIt() async throws {
        let fixture = try await fixture()
        let generator = RecordingPreviewGenerator(frames: try smallFrames())
        let first = cache(fixture, generator: generator)
        await first.updateCatalogue(libraries: [fixture.library], items: [fixture.item])
        await first.setEnabled(true, libraryID: fixture.library.id)
        await settle(first)
        let reopened = cache(fixture, generator: generator)
        await reopened.updateCatalogue(libraries: [fixture.library], items: [fixture.item])
        await reopened.setEnabled(true, libraryID: fixture.library.id)
        await settle(reopened)
        let reusedCalls = await generator.count()
        XCTAssertEqual(reusedCalls, 1)
        var changed = fixture.item
        try Data("changed movie".utf8).write(to: XCTUnwrap(changed.localURL))
        changed.fileSize = 13
        await reopened.updateCatalogue(libraries: [fixture.library], items: [changed])
        await settle(reopened)
        let regeneratedCalls = await generator.count()
        XCTAssertEqual(regeneratedCalls, 2)
    }

    func testFolderOptInPersistsAcrossCacheInstances() async throws {
        let fixture = try await fixture()
        let suite = "com.steolepanda.mississipeer.preview-tests.\(UUID().uuidString)"
        let preferences = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { preferences.removePersistentDomain(forName: suite) }
        let generator = RecordingPreviewGenerator(frames: try smallFrames())
        let first = MediaPreviewCache(directory: fixture.cacheDirectory, access: fixture.access,
                                     generator: generator, preferences: preferences)
        await first.updateCatalogue(libraries: [fixture.library], items: [fixture.item])
        await first.setEnabled(true, libraryID: fixture.library.id)
        await settle(first)
        let reopened = MediaPreviewCache(directory: fixture.cacheDirectory, access: fixture.access,
                                        generator: generator, preferences: preferences)
        await reopened.updateCatalogue(libraries: [fixture.library], items: [fixture.item])
        let restored = await reopened.currentState()
        XCTAssertEqual(restored.enabledLibraryIDs, [fixture.library.id])
        XCTAssertNotNil(restored.readyKeys[fixture.item.id])
        let calls = await generator.count()
        XCTAssertEqual(calls, 1)
        await reopened.setEnabled(false, libraryID: fixture.library.id)
        let disabled = MediaPreviewCache(directory: fixture.cacheDirectory, access: fixture.access,
                                        generator: generator, preferences: preferences)
        let disabledState = await disabled.currentState()
        XCTAssertTrue(disabledState.enabledLibraryIDs.isEmpty)
    }

    func testClearKeepsOptInAndSourceAndWaitsForExplicitRequestToRegenerate() async throws {
        let fixture = try await fixture()
        let generator = RecordingPreviewGenerator(frames: try smallFrames())
        let cache = cache(fixture, generator: generator)
        await cache.updateCatalogue(libraries: [fixture.library], items: [fixture.item])
        await cache.setEnabled(true, libraryID: fixture.library.id)
        await settle(cache)
        await cache.clearCache()
        await cache.updateCatalogue(libraries: [fixture.library], items: [fixture.item])
        let cleared = await cache.currentState()
        XCTAssertEqual(cleared.enabledLibraryIDs, [fixture.library.id])
        XCTAssertTrue(cleared.readyKeys.isEmpty)
        XCTAssertFalse(cleared.isGenerating)
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(fixture.item.localURL)), Data("film".utf8))
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.cacheDirectory.path))
        let callsAfterClear = await generator.count()
        XCTAssertEqual(callsAfterClear, 1)
        await cache.requestPreview(for: fixture.item.id)
        await settle(cache)
        let requested = await cache.currentState()
        XCTAssertNotNil(requested.readyKeys[fixture.item.id])
    }

    func testClearingRejectsLateGenerationResult() async throws {
        try await assertLateResultDiscarded(clear: true)
    }

    func testPreviewGenerationHoldsSelectiveFileUseLeaseUntilReadFinishes() async throws {
        let fixture = try await fixture()
        let generator = GatedPreviewGenerator(frames: try smallFrames())
        let leases = SelectiveFileUseLeaseRegistry()
        let cache = MediaPreviewCache(directory: fixture.cacheDirectory, access: fixture.access,
                                      generator: generator, preferences: nil, fileUseLeases: leases)
        await cache.updateCatalogue(libraries: [fixture.library], items: [fixture.item])
        await cache.setEnabled(true, libraryID: fixture.library.id)
        let started = expectation(description: "Preview read starts")
        Task { await generator.waitForStart(); started.fulfill() }
        await fulfillment(of: [started], timeout: 10)
        let inUseDuringPreview = await leases.isInUse(libraryID: fixture.library.id, relativePath: fixture.item.relativePath)
        XCTAssertTrue(inUseDuringPreview)

        await generator.finish()
        await settle(cache)
        for _ in 0..<100 {
            let inUse = await leases.isInUse(libraryID: fixture.library.id, relativePath: fixture.item.relativePath)
            if !inUse { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        let inUseAfterPreview = await leases.isInUse(libraryID: fixture.library.id, relativePath: fixture.item.relativePath)
        XCTAssertFalse(inUseAfterPreview)
    }

    func testDisablingRejectsLateGenerationResult() async throws {
        try await assertLateResultDiscarded(clear: false)
    }

    func testCacheBudgetEvictsWithoutRepeatedGenerationAndCorruptionCanBeRetried() async throws {
        let fixture = try await fixture()
        let frames = try smallFrames()
        let generator = RecordingPreviewGenerator(frames: frames)
        let budget = try JSONEncoder().encode(frames).count + 1024
        let cache = MediaPreviewCache(directory: fixture.cacheDirectory, access: fixture.access,
                                      generator: generator, preferences: nil, maximumCacheBytes: budget)
        let second = media(library: fixture.library, name: "Movie 2.mp4")
        try Data("film".utf8).write(to: XCTUnwrap(second.localURL))
        await cache.updateCatalogue(libraries: [fixture.library], items: [fixture.item, second])
        await cache.setEnabled(true, libraryID: fixture.library.id)
        await settle(cache)
        let ready = await cache.currentState()
        XCTAssertEqual(ready.readyKeys.count, 1)
        let files = try FileManager.default.contentsOfDirectory(at: fixture.cacheDirectory, includingPropertiesForKeys: [.fileSizeKey])
        XCTAssertEqual(files.count, 1)
        let bytes = try files.reduce(0) { try $0 + ($1.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) }
        XCTAssertLessThanOrEqual(bytes, budget)
        await cache.updateCatalogue(libraries: [fixture.library], items: [fixture.item, second])
        await settle(cache)
        let calls = await generator.count()
        XCTAssertEqual(calls, 2)
        let cachedItem = [fixture.item, second].first { ready.readyKeys[$0.id] != nil }!
        try Data("corrupt".utf8).write(to: XCTUnwrap(files.first))
        let corrupted = await cache.cachedFrames(for: cachedItem)
        XCTAssertTrue(corrupted.isEmpty)
        await cache.requestPreview(for: cachedItem.id)
        await settle(cache)
        let retried = await cache.cachedFrames(for: cachedItem)
        XCTAssertEqual(retried.count, 9)
    }

    func testIndexerAndCachePreservePlaybackPositionAndLastPlayedTime() async throws {
        let fixture = try await fixture()
        var snapshot = AppSnapshot.empty
        snapshot.libraries = [fixture.library]
        snapshot.mediaItems = [fixture.item]
        let database = InMemoryAppDatabase(snapshot: snapshot)
        var playback = PlaybackState.empty
        playback.position = 42
        try await database.savePlaybackState(playback, for: fixture.item.id)
        let before = try await database.loadSnapshot()
        let cache = cache(fixture, generator: RecordingPreviewGenerator(frames: try smallFrames()))
        let indexer = LocalMediaLibraryIndexer(database: database,
            scanner: AVFoundationMediaScanner(extractor: PreviewMetadataExtractor()), access: fixture.access, previews: cache)
        await indexer.start()
        await cache.setEnabled(true, libraryID: fixture.library.id)
        await settle(cache)
        await cache.clearCache()
        await indexer.rescanAll()
        let after = try await database.loadSnapshot()
        XCTAssertEqual(after.mediaItems.first?.id, before.mediaItems.first?.id)
        XCTAssertEqual(after.mediaItems.first?.playbackPosition, 42)
        XCTAssertEqual(after.mediaItems.first?.lastPlayedAt, before.mediaItems.first?.lastPlayedAt)
        XCTAssertEqual(after.playbackStates[fixture.item.id]?.position, 42)
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(fixture.item.localURL)), Data("film".utf8))
    }

    func testRealAVFoundationGenerationProducesNineSmallJPEGs() async throws {
        let URL = TestScratch.makeDirectory().appendingPathComponent("generated.mov")
        try await writeTestVideo(to: URL)
        let frames = try await AVFoundationVideoPreviewGenerator().frames(for: URL)
        XCTAssertEqual(frames.map(\.percent), VideoPreviewPolicy.percentages)
        XCTAssertEqual(frames.map(\.seconds), [1, 2, 3, 4, 5, 6, 7, 8, 9])
        for frame in frames {
            XCTAssertLessThanOrEqual(frame.jpeg.count, VideoPreviewPolicy.maximumFrameBytes)
            let source = try XCTUnwrap(CGImageSourceCreateWithData(frame.jpeg as CFData, nil))
            XCTAssertEqual(CGImageSourceGetType(source) as String?, UTType.jpeg.identifier)
            let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
            XCTAssertLessThanOrEqual(max(image.width, image.height), 160)
        }
    }

    private struct Fixture {
        var library: Library
        var item: MediaItem
        var access: SecurityScopedLibraryAccess
        var cacheDirectory: URL
    }

    private func fixture() async throws -> Fixture {
        let root = TestScratch.makeDirectory()
        let library = library(root: root)
        let item = media(library: library, name: "Movie 1.mp4")
        try Data("film".utf8).write(to: XCTUnwrap(item.localURL))
        let access = SecurityScopedLibraryAccess(coder: PreviewBookmarkCoder())
        _ = try await access.register(library)
        return Fixture(library: library, item: item, access: access,
                       cacheDirectory: TestScratch.makeDirectory().appendingPathComponent("previews"))
    }

    private func cache(_ fixture: Fixture, generator: any VideoPreviewGenerating) -> MediaPreviewCache {
        MediaPreviewCache(directory: fixture.cacheDirectory, access: fixture.access, generator: generator, preferences: nil)
    }

    private func library(root: URL) -> Library {
        Library(id: UUID(), name: "Movies", source: .localFolder, rootURL: root,
                securityScopedBookmark: Data(), mediaItemIDs: [], hostedByDeviceIDs: [], lastIndexedAt: nil)
    }

    private func media(library: Library, name: String) -> MediaItem {
        MediaItem(id: UUID(), libraryID: library.id, source: .localFolder, title: name,
                  artist: nil, albumTitle: nil, fileName: name, relativePath: name,
                  mediaKind: .movie, playbackKind: .video, duration: 10, fileSize: 4,
                  fileModificationDate: nil, contentHash: nil, localURL: library.rootURL?.appendingPathComponent(name),
                  remoteURL: nil, artworkURL: nil, isAvailableLocally: true, hostedByDeviceIDs: [],
                  lastPlayedAt: nil, playbackPosition: 0)
    }

    private func settle(_ cache: MediaPreviewCache) async {
        let done = expectation(description: "Preview generation finishes")
        let task = Task {
            for await state in await cache.updates() {
                if !state.isGenerating { done.fulfill(); break }
            }
        }
        await fulfillment(of: [done], timeout: 10)
        task.cancel()
    }

    private func assertLateResultDiscarded(clear: Bool) async throws {
        let fixture = try await fixture()
        let generator = GatedPreviewGenerator(frames: try smallFrames())
        let cache = cache(fixture, generator: generator)
        await cache.updateCatalogue(libraries: [fixture.library], items: [fixture.item])
        await cache.setEnabled(true, libraryID: fixture.library.id)
        let started = expectation(description: "Generator starts")
        Task { await generator.waitForStart(); started.fulfill() }
        await fulfillment(of: [started], timeout: 10)
        if clear { await cache.clearCache() }
        else { await cache.setEnabled(false, libraryID: fixture.library.id) }
        let stream = await cache.updates()
        var iterator = stream.makeAsyncIterator()
        _ = await iterator.next()
        let finished = expectation(description: "Late result discarded")
        let task = Task { _ = await iterator.next(); finished.fulfill() }
        await generator.finish()
        await fulfillment(of: [finished], timeout: 10)
        task.cancel()
        let state = await cache.currentState()
        XCTAssertTrue(state.readyKeys.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.cacheDirectory.path))
    }

    private func smallFrames() throws -> [VideoPreviewFrame] {
        let context = try XCTUnwrap(CGContext(data: nil, width: 16, height: 9, bitsPerComponent: 8, bytesPerRow: 64,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(gray: 0.4, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 16, height: 9))
        let image = try XCTUnwrap(context.makeImage())
        let data = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.25] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return VideoPreviewPolicy.percentages.map { VideoPreviewFrame(percent: $0, seconds: Double($0) / 10, jpeg: data as Data) }
    }

    private func writeTestVideo(to URL: URL) async throws {
        let writer = try AVAssetWriter(outputURL: URL, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 320, AVVideoHeightKey: 180
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: 320, kCVPixelBufferHeightKey as String: 180
        ])
        writer.add(input)
        XCTAssertTrue(writer.startWriting())
        writer.startSession(atSourceTime: .zero)
        for index in 0..<10 {
            while !input.isReadyForMoreMediaData { try Task.checkCancellation(); await Task.yield() }
            var buffer: CVPixelBuffer?
            XCTAssertEqual(CVPixelBufferCreate(kCFAllocatorDefault, 320, 180, kCVPixelFormatType_32BGRA, nil, &buffer), kCVReturnSuccess)
            let pixel = try XCTUnwrap(buffer)
            CVPixelBufferLockBaseAddress(pixel, [])
            let context = try XCTUnwrap(CGContext(data: CVPixelBufferGetBaseAddress(pixel), width: 320, height: 180,
                bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(pixel), space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue))
            context.setFillColor(CGColor(red: CGFloat(index) / 10, green: 0.5, blue: 0.8, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: 320, height: 180))
            CVPixelBufferUnlockBaseAddress(pixel, [])
            XCTAssertTrue(adaptor.append(pixel, withPresentationTime: CMTime(seconds: Double(index), preferredTimescale: 600)))
        }
        writer.endSession(atSourceTime: CMTime(seconds: 10, preferredTimescale: 600))
        input.markAsFinished()
        await writer.finishWriting()
        XCTAssertEqual(writer.status, .completed)
    }
}

private actor RecordingPreviewGenerator: VideoPreviewGenerating {
    let result: [VideoPreviewFrame]
    var calls = 0
    init(frames: [VideoPreviewFrame]) { result = frames }
    func frames(for URL: URL) async throws -> [VideoPreviewFrame] { calls += 1; return result }
    func count() -> Int { calls }
}

private actor GatedPreviewGenerator: VideoPreviewGenerating {
    let result: [VideoPreviewFrame]
    var gate: CheckedContinuation<Void, Never>?
    var startWaiters: [CheckedContinuation<Void, Never>] = []
    init(frames: [VideoPreviewFrame]) { result = frames }
    func frames(for URL: URL) async throws -> [VideoPreviewFrame] {
        await withCheckedContinuation { continuation in
            gate = continuation
            for waiter in startWaiters { waiter.resume() }
            startWaiters.removeAll()
        }
        return result
    }
    func waitForStart() async {
        if gate != nil { return }
        await withCheckedContinuation { startWaiters.append($0) }
    }
    func finish() { gate?.resume(); gate = nil }
}

private struct PreviewBookmarkCoder: SecurityScopedBookmarkCoding {
    func makeBookmark(for URL: URL) throws -> Data { Data() }
    func resolve(_ bookmark: Data, fallbackURL: URL?) throws -> BookmarkResolution {
        BookmarkResolution(URL: try XCTUnwrap(fallbackURL), isStale: false)
    }
    func startAccessing(_ URL: URL) -> Bool { true }
    func stopAccessing(_ URL: URL) {}
}

private struct PreviewMetadataExtractor: MediaMetadataExtracting {
    func supports(URL: URL, typeIdentifier: String?) -> Bool { URL.pathExtension == "mp4" }
    func metadata(for URL: URL) async throws -> ExtractedMediaMetadata {
        ExtractedMediaMetadata(title: nil, artist: nil, albumTitle: nil, duration: 10, playbackKind: .video)
    }
}

private actor PreviewTestIndexer: MediaLibraryIndexing {
    let state: MediaLibraryState
    init(state: MediaLibraryState) { self.state = state }
    func currentState() async -> MediaLibraryState { state }
    func updates() async -> AsyncStream<MediaLibraryState> {
        AsyncStream { $0.yield(state); $0.finish() }
    }
    func start() async {}
    func addFolders(at URLs: [URL]) async {}
    func rescan(libraryID: UUID) async {}
    func rescanAll() async {}
    func removeLibrary(id: UUID) async {}
}
