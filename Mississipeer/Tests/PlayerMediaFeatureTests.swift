import Foundation
import MediaPlayer
import XCTest
@testable import Mississipeer

final class PlayerMediaFeatureTests: XCTestCase {
    @MainActor
    func testPlaybackHoldsAndReleasesSelectiveFileUseLease() async throws {
        let root = TestScratch.makeDirectory()
        let library = makeLibrary(root: root)
        let file = root.appendingPathComponent("leased.m4a")
        try Data("audio fixture".utf8).write(to: file)
        let item = makeItem(library: library, kind: .audio, name: file.lastPathComponent, url: file)
        let leases = SelectiveFileUseLeaseRegistry()
        let service = MediaPlayerService(fileUseLeases: leases)

        await service.load(item)
        let playingLeaseCount = await leases.activeUseCount(libraryID: library.id, relativePath: item.relativePath)
        XCTAssertEqual(playingLeaseCount, 1)
        await service.stop()
        for _ in 0..<100 {
            let count = await leases.activeUseCount(libraryID: library.id, relativePath: item.relativePath)
            if count == 0 { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        let stoppedLeaseCount = await leases.activeUseCount(libraryID: library.id, relativePath: item.relativePath)
        XCTAssertEqual(stoppedLeaseCount, 0)
    }

    @MainActor
    func testRestoredCheckpointCannotOverwriteLaterSeekWhenStoreWriteFinishesLate() async throws {
        let store = DelayedPlaybackStateStore()
        let root = TestScratch.makeDirectory()
        let library = makeLibrary(root: root)
        let file = root.appendingPathComponent("delayed-checkpoint.m4a")
        try Data("placeholder".utf8).write(to: file)
        let item = makeItem(library: library, kind: .audio, name: file.lastPathComponent, url: file)
        var restored = PlaybackState.empty
        restored.position = 42
        restored.duration = item.duration
        await store.seed(restored, for: item.id)

        let service = MediaPlayerService(stateStore: store)
        await service.load(item)
        await store.waitForDelayedWriteToStart()

        // `load` schedules a write of the restored position. Hold that first
        // write while a newer seek/checkpoint is queued, then let the old write
        // finish late. The final persisted state must still be the later seek.
        service.seek(to: 12)
        let finalCheckpoint = Task { @MainActor in await service.checkpoint() }
        await Task.yield()
        let startedPositions = await store.startedWritePositions()
        XCTAssertEqual(startedPositions, [42])
        await store.releaseDelayedWrite()
        await finalCheckpoint.value

        let finalState = try await store.state(for: item.id)
        XCTAssertEqual(finalState?.position, 12)
    }

    func testPersistentPlaylistsArePerDatabaseAndEditingKeepsMediaHistoryAndEntryIDs() async throws {
        let root = TestScratch.makeDirectory()
        let library = makeLibrary(root: root)
        let first = makeItem(library: library, kind: .audio, name: "Track.m4a")
        let second = makeItem(library: library, kind: .image, name: "Cover.png")
        var snapshot = AppSnapshot.empty
        snapshot.libraries = [library]
        snapshot.mediaItems = [first, second]
        let database = SQLiteAppDatabase(fileURL: root.appendingPathComponent("device-one.sqlite"))
        try await database.saveSnapshot(snapshot)
        var checkpoint = PlaybackState.empty
        checkpoint.position = 64
        try await database.savePlaybackState(checkpoint, for: first.id)

        let firstEntry = PlaylistItem(id: UUID(), mediaItemID: first.id, position: 0, addedAt: Date(timeIntervalSince1970: 10))
        let missingEntry = PlaylistItem(id: UUID(), mediaItemID: UUID(), position: 1, addedAt: Date(timeIntervalSince1970: 11))
        let repeatedEntry = PlaylistItem(id: UUID(), mediaItemID: first.id, position: 2, addedAt: Date(timeIntervalSince1970: 12))
        let imageEntry = PlaylistItem(id: UUID(), mediaItemID: second.id, position: 3, addedAt: Date(timeIntervalSince1970: 13))
        let playlist = Playlist(id: UUID(), name: "  Long walk  ",
                                items: [firstEntry, missingEntry, repeatedEntry, imageEntry],
                                createdAt: Date(timeIntervalSince1970: 1), updatedAt: Date(timeIntervalSince1970: 2))
        let manager = DatabasePlaylistManager(database: database, now: { Date(timeIntervalSince1970: 100) })
        try await manager.save(playlist)

        let savedPlaylists = try await manager.playlists()
        let saved = try XCTUnwrap(savedPlaylists.first)
        XCTAssertEqual(saved.name, "Long walk")
        XCTAssertEqual(saved.items.map(\.id), [firstEntry.id, missingEntry.id, repeatedEntry.id, imageEntry.id])
        XCTAssertEqual(saved.items.map(\.position), [0, 1, 2, 3])
        XCTAssertEqual(saved.items[1].mediaItemID, missingEntry.mediaItemID)

        // A second device database has independent local playlist state.
        let otherManager = DatabasePlaylistManager(database: SQLiteAppDatabase(fileURL: root.appendingPathComponent("device-two.sqlite")))
        let otherDevicePlaylists = try await otherManager.playlists()
        XCTAssertTrue(otherDevicePlaylists.isEmpty)

        // Reorder and remove only playlist entries. Stable item IDs, duplicate
        // occurrences, checkpoint position, and last-played time remain intact.
        var edited = saved
        edited.name = "Evening walk"
        edited.items = [imageEntry, repeatedEntry, firstEntry]
        try await manager.save(edited)
        let reopened = SQLiteAppDatabase(fileURL: root.appendingPathComponent("device-one.sqlite"))
        let restoredPlaylists = try await reopened.loadPlaylists()
        let restored = try XCTUnwrap(restoredPlaylists.first)
        XCTAssertEqual(restored.items.map(\.id), [imageEntry.id, repeatedEntry.id, firstEntry.id])
        XCTAssertEqual(restored.items.map(\.mediaItemID), [second.id, first.id, first.id])
        let restoredPlayback = try await reopened.playbackState(for: first.id)
        let reopenedSnapshot = try await reopened.loadSnapshot()
        XCTAssertEqual(restoredPlayback?.position, 64)
        XCTAssertNotNil(reopenedSnapshot.mediaItems.first(where: { $0.id == first.id })?.lastPlayedAt)
    }

    func testMixedPlaylistNavigationKeepsOccurrencesSkipsMissingRootsAndWrapsRepeatAll() {
        let songID = UUID()
        let imageID = UUID()
        let documentID = UUID()
        let missingID = UUID()
        let firstSong = playlistEntry(songID, position: 0)
        let image = playlistEntry(imageID, position: 1)
        let missing = playlistEntry(missingID, position: 2)
        let secondSong = playlistEntry(songID, position: 3)
        let document = playlistEntry(documentID, position: 4)
        let sequence = PlaylistPlaybackSequence(items: [document, missing, secondSong, image, firstSong])
        let available: Set<UUID> = [songID, imageID, documentID]

        XCTAssertEqual(sequence.firstAvailable(mediaIDs: available)?.id, firstSong.id)
        XCTAssertEqual(sequence.adjacent(to: firstSong.id, direction: .forward, wrapping: false,
                                         availableMediaIDs: available)?.id, image.id)
        XCTAssertEqual(sequence.adjacent(to: image.id, direction: .forward, wrapping: false,
                                         availableMediaIDs: available)?.id, secondSong.id)
        XCTAssertEqual(sequence.adjacent(to: secondSong.id, direction: .forward, wrapping: false,
                                         availableMediaIDs: available)?.id, document.id)
        XCTAssertEqual(sequence.adjacent(to: document.id, direction: .forward, wrapping: true,
                                         availableMediaIDs: available)?.id, firstSong.id)
        XCTAssertEqual(sequence.adjacent(to: secondSong.id, direction: .backward, wrapping: false,
                                         availableMediaIDs: available)?.id, image.id)
        XCTAssertEqual(sequence.items.map(\.id), [firstSong.id, image.id, missing.id, secondSong.id, document.id],
                       "An unavailable or disconnected root remains a playlist entry.")

        let singleton = PlaylistPlaybackSequence(items: [firstSong])
        XCTAssertEqual(singleton.adjacent(to: firstSong.id, direction: .forward, wrapping: true,
                                          availableMediaIDs: [songID])?.id, firstSong.id)
    }

    func testPlaylistShuffleTraversalKeepsOccurrenceHistoryAndReconcilesEditsAndAvailability() {
        // `first` and `repeatOccurrence` represent separate entries for the
        // same media UUID; the traversal itself must only identify occurrences.
        let first = UUID()
        let other = UUID()
        let repeatOccurrence = UUID()
        let removed = UUID()
        let added = UUID()
        var traversal = PlaylistShuffleTraversal(
            currentEntryID: first,
            availableEntryIDs: [first, other, repeatOccurrence, removed],
            shuffledEntryIDs: [removed, repeatOccurrence, other, first]
        )

        XCTAssertEqual(traversal.advance(repeatMode: .off,
                                         availableEntryIDs: [first, other, repeatOccurrence, removed],
                                         nextCycleOrder: []), removed)
        XCTAssertEqual(traversal.advance(repeatMode: .off,
                                         availableEntryIDs: [first, other, repeatOccurrence, removed],
                                         nextCycleOrder: []), repeatOccurrence)
        XCTAssertEqual(traversal.previous(availableEntryIDs: [first, other, repeatOccurrence, removed]), removed)
        XCTAssertEqual(traversal.advance(repeatMode: .off,
                                         availableEntryIDs: [first, other, repeatOccurrence, removed],
                                         nextCycleOrder: []), repeatOccurrence,
                       "Next after Previous follows the same shuffled future.")
        XCTAssertEqual(traversal.advance(repeatMode: .off,
                                         availableEntryIDs: [first, other, repeatOccurrence, removed],
                                         nextCycleOrder: []), other)
        XCTAssertNil(traversal.advance(repeatMode: .off,
                                       availableEntryIDs: [first, other, repeatOccurrence, removed],
                                       nextCycleOrder: []))
        XCTAssertNil(traversal.advance(repeatMode: .one,
                                       availableEntryIDs: [first, other, repeatOccurrence, removed],
                                       nextCycleOrder: []),
                     "Repeat One affects natural completion; explicit Next still stops at the end.")

        XCTAssertEqual(traversal.advance(repeatMode: .all,
                                         availableEntryIDs: [first, other, repeatOccurrence, removed],
                                         nextCycleOrder: [other, first, removed, repeatOccurrence]), first,
                       "Repeat All starts a new shuffled cycle and avoids repeating the same occurrence at the boundary.")
        XCTAssertEqual(traversal.previous(availableEntryIDs: [first, other, repeatOccurrence, removed]), other)
        XCTAssertEqual(traversal.advance(repeatMode: .off,
                                         availableEntryIDs: [first, other, repeatOccurrence, removed],
                                         nextCycleOrder: []), first,
                       "After Previous, Next reuses the same cycle order.")

        traversal.reconcile(availableEntryIDs: [first, other, repeatOccurrence, added],
                            appendedOrder: [added, other, repeatOccurrence, first])
        XCTAssertEqual(traversal.advance(repeatMode: .off,
                                         availableEntryIDs: [first, other, repeatOccurrence, added],
                                         nextCycleOrder: []), repeatOccurrence,
                       "Removed/disconnected future entries are skipped and newly available entries join after the retained order.")
        traversal.reconcile(availableEntryIDs: [first, other, added], appendedOrder: [added])
        XCTAssertNil(traversal.currentEntryID, "A disconnected current occurrence is no longer a traversal cursor.")
        XCTAssertEqual(traversal.advance(repeatMode: .off,
                                         availableEntryIDs: [first, other, added],
                                         nextCycleOrder: []), other)
    }

    @MainActor
    func testActivePersistentPlaylistUsesDeterministicOccurrenceShuffleAndRepeatModes() async throws {
        let root = TestScratch.makeDirectory()
        let library = makeLibrary(root: root)
        let firstURL = root.appendingPathComponent("First.png")
        let secondURL = root.appendingPathComponent("Second.png")
        let thirdURL = root.appendingPathComponent("Third.png")
        for url in [firstURL, secondURL, thirdURL] { try Data("image fixture".utf8).write(to: url) }
        let first = makeItem(library: library, kind: .image, name: firstURL.lastPathComponent, url: firstURL)
        let second = makeItem(library: library, kind: .image, name: secondURL.lastPathComponent, url: secondURL)
        let third = makeItem(library: library, kind: .image, name: thirdURL.lastPathComponent, url: thirdURL)
        let database = InMemoryAppDatabase(snapshot: AppSnapshot(
            libraries: [library], mediaItems: [first, second, third], playbackStates: [:],
            playlists: [], devices: [], downloads: []))
        let manager = DatabasePlaylistManager(database: database)
        let service = MediaPlayerService(stateStore: DatabasePlaybackStateStore(database: database))
        let indexer = PlayerMediaIndexer(state: MediaLibraryState(
            libraries: [library], mediaItems: [first, second, third], statusByLibraryID: [:], databaseError: nil))
        let model = PlayerViewModel(service: service, indexer: indexer, playlistManager: manager,
                                    shuffleOrder: { Array($0.reversed()) })
        await model.prepare()

        let firstOccurrence = playlistEntry(first.id, position: 0)
        let repeatedOccurrence = playlistEntry(first.id, position: 1)
        let secondOccurrence = playlistEntry(second.id, position: 2)
        let thirdOccurrence = playlistEntry(third.id, position: 3)
        let created = await model.savePlaylist(named: "Shuffled pages",
                                               items: [firstOccurrence, repeatedOccurrence,
                                                       secondOccurrence, thirdOccurrence])
        XCTAssertTrue(created)
        let playlist = try XCTUnwrap(model.playlists.first)
        model.toggleShuffle()
        await model.selectPlaylistEntry(playlistID: playlist.id, entryID: firstOccurrence.id, autoplay: false)

        var visited = [firstOccurrence.id]
        for expected in [thirdOccurrence.id, secondOccurrence.id, repeatedOccurrence.id] {
            let advanced = await model.next()
            XCTAssertTrue(advanced)
            XCTAssertEqual(model.activePlaylistItemID, expected)
            visited.append(expected)
        }
        XCTAssertEqual(Set(visited), Set(playlist.items.map(\.id)))
        XCTAssertEqual(visited.count, Set(visited).count,
                       "Shuffle visits each occurrence once, including two entries for the same media UUID.")
        let stoppedAtEnd = await model.next()
        XCTAssertFalse(stoppedAtEnd)

        let previous = await model.previous()
        XCTAssertTrue(previous)
        XCTAssertEqual(model.activePlaylistItemID, secondOccurrence.id)
        let nextAgain = await model.next()
        XCTAssertTrue(nextAgain)
        XCTAssertEqual(model.activePlaylistItemID, repeatedOccurrence.id,
                       "Next after Previous reuses the current shuffled future.")

        service.cycleRepeatMode()
        let repeatAllAdvance = await model.next()
        XCTAssertTrue(repeatAllAdvance)
        XCTAssertEqual(model.activePlaylistItemID, thirdOccurrence.id,
                       "Repeat All starts the next deterministic shuffled cycle.")
        service.cycleRepeatMode()
        let repeatOneExplicitAdvance = await model.next()
        XCTAssertTrue(repeatOneExplicitAdvance)
        XCTAssertEqual(model.activePlaylistItemID, secondOccurrence.id,
                       "Explicit Next advances in Repeat One rather than replaying the current occurrence.")
        await service.stop()
    }

    @MainActor
    func testPlayerPlaylistRoutesMixedItemsToImageAndDocumentViewersAndRetainsActiveEntryIdentity() async throws {
        let root = TestScratch.makeDirectory()
        let library = makeLibrary(root: root)
        let audioURL = root.appendingPathComponent("Narration.m4a")
        let imageURL = root.appendingPathComponent("Page.png")
        let documentURL = root.appendingPathComponent("Notes.pdf")
        for url in [audioURL, imageURL, documentURL] { try Data("local media fixture".utf8).write(to: url) }
        let audio = makeItem(library: library, kind: .audio, name: audioURL.lastPathComponent, url: audioURL)
        let image = makeItem(library: library, kind: .image, name: imageURL.lastPathComponent, url: imageURL)
        let document = makeItem(library: library, kind: .pdf, name: documentURL.lastPathComponent, url: documentURL)
        let database = InMemoryAppDatabase(snapshot: AppSnapshot(
            libraries: [library], mediaItems: [audio, image, document], playbackStates: [:], playlists: [], devices: [], downloads: []))
        let manager = DatabasePlaylistManager(database: database)
        let service = MediaPlayerService(stateStore: DatabasePlaybackStateStore(database: database))
        let indexer = PlayerMediaIndexer(state: MediaLibraryState(
            libraries: [library], mediaItems: [audio, image, document], statusByLibraryID: [:], databaseError: nil))
        let model = PlayerViewModel(service: service, indexer: indexer, playlistManager: manager)
        await model.prepare()
        let audioFirst = playlistEntry(audio.id, position: 0)
        let audioRepeat = playlistEntry(audio.id, position: 1)
        let imageEntry = playlistEntry(image.id, position: 2)
        let documentEntry = playlistEntry(document.id, position: 3)
        let created = await model.savePlaylist(named: "Mixed", items: [audioFirst, audioRepeat, imageEntry, documentEntry])
        XCTAssertTrue(created)
        let playlist = try XCTUnwrap(model.playlists.first)

        await model.selectPlaylistEntry(playlistID: playlist.id, entryID: audioFirst.id, autoplay: false)
        XCTAssertEqual(model.activePlaylistItemID, audioFirst.id)
        XCTAssertEqual(model.selectedItem?.id, audio.id)
        service.seek(to: 48)
        await service.checkpoint()
        let firstNext = await model.next()
        XCTAssertTrue(firstNext)
        XCTAssertEqual(model.selectedItem?.id, audio.id)
        XCTAssertEqual(model.activePlaylistItemID, audioRepeat.id,
                       "Repeated media has distinct queue occurrence identity.")
        service.seek(to: 48)
        await service.checkpoint()
        let secondNext = await model.next()
        XCTAssertTrue(secondNext)
        XCTAssertEqual(model.selectedItem?.playbackKind, .image)
        XCTAssertEqual(service.documentURL, imageURL)
        let thirdNext = await model.next()
        XCTAssertTrue(thirdNext)
        XCTAssertEqual(model.selectedItem?.playbackKind, .pdf)
        XCTAssertEqual(service.documentURL, documentURL)
        let previous = await model.previous()
        XCTAssertTrue(previous)
        XCTAssertEqual(model.selectedItem?.id, image.id)
        XCTAssertEqual(model.activePlaylistItemID, imageEntry.id)

        let audioHistoryBeforeEdit = try await database.playbackState(for: audio.id)
        let audioSnapshotBeforeEdit = try await database.loadSnapshot()
        let editedItems = [audioFirst, documentEntry]
        let edited = await model.savePlaylist(named: "Mixed renamed", items: editedItems, replacing: playlist)
        XCTAssertTrue(edited)
        XCTAssertEqual(model.activePlaylistID, playlist.id)
        XCTAssertNil(model.activePlaylistItemID,
                     "Removing the playing occurrence leaves playback intact and schedules a valid next entry.")
        let audioHistory = try await database.playbackState(for: audio.id)
        let audioSnapshot = try await database.loadSnapshot()
        XCTAssertEqual(audioHistory?.position, audioHistoryBeforeEdit?.position)
        XCTAssertEqual(audioHistory?.rate, audioHistoryBeforeEdit?.rate)
        let lastPlayedBeforeEdit = audioSnapshotBeforeEdit.mediaItems.first(where: { $0.id == audio.id })?.lastPlayedAt
        let lastPlayedAfterEdit = audioSnapshot.mediaItems.first(where: { $0.id == audio.id })?.lastPlayedAt
        XCTAssertNotNil(lastPlayedBeforeEdit)
        XCTAssertEqual(lastPlayedAfterEdit, lastPlayedBeforeEdit,
                       "Editing away another occurrence does not rewrite this media's last-played history.")

        // A later edit can remove the pending fallback before Next is pressed.
        // The cursor must then move to the remaining selectable occurrence.
        let editedAgain = await model.savePlaylist(named: "Mixed renamed", items: [documentEntry], replacing: playlist)
        XCTAssertTrue(editedAgain)
        let afterRemovalNext = await model.next()
        XCTAssertTrue(afterRemovalNext)
        XCTAssertEqual(model.activePlaylistItemID, documentEntry.id,
                       "Next re-enters the edited playlist at a current available occurrence.")
        XCTAssertEqual(model.selectedItem?.id, document.id)
        await service.stop()
    }

    @MainActor
    func testPlayerSkipsUnavailablePlaylistRootsWithoutDeletingTheirSavedEntries() async throws {
        let root = TestScratch.makeDirectory()
        let library = makeLibrary(root: root)
        let presentURL = root.appendingPathComponent("Present.png")
        try Data("present".utf8).write(to: presentURL)
        let present = makeItem(library: library, kind: .image, name: presentURL.lastPathComponent, url: presentURL)
        let missingItemID = UUID()
        let unavailable = playlistEntry(missingItemID, position: 0)
        let available = playlistEntry(present.id, position: 1)
        let database = InMemoryAppDatabase(snapshot: AppSnapshot(
            libraries: [library], mediaItems: [present], playbackStates: [:], playlists: [], devices: [], downloads: []))
        let manager = DatabasePlaylistManager(database: database)
        try await manager.save(Playlist(id: UUID(), name: "Reconnected", items: [unavailable, available],
                                        createdAt: Date(), updatedAt: Date()))
        let service = MediaPlayerService(stateStore: DatabasePlaybackStateStore(database: database))
        let indexer = PlayerMediaIndexer(state: MediaLibraryState(
            libraries: [library], mediaItems: [present], statusByLibraryID: [:], databaseError: nil))
        let model = PlayerViewModel(service: service, indexer: indexer, playlistManager: manager)
        await model.prepare()
        let playlist = try XCTUnwrap(model.playlists.first)
        await model.playPlaylist(playlist.id)
        XCTAssertEqual(model.selectedItem?.id, present.id)
        XCTAssertEqual(model.activePlaylistItemID, available.id)
        let retainedPlaylists = try await manager.playlists()
        let retained = try XCTUnwrap(retainedPlaylists.first)
        XCTAssertEqual(retained.items.map(\.id), [unavailable.id, available.id])
        await service.stop()
    }

    func testAudiobookChapterNavigationSleepTimerAndSlideshowPolicies() {
        XCTAssertEqual(PlaybackChapterNavigation.previousIndex(currentIndex: 0, position: 4, chapterStart: 0), 0)
        XCTAssertNil(PlaybackChapterNavigation.previousIndex(currentIndex: 0, position: 3, chapterStart: 0))
        XCTAssertEqual(PlaybackChapterNavigation.previousIndex(currentIndex: 2, position: 61, chapterStart: 60), 1)
        XCTAssertEqual(PlaybackChapterNavigation.previousIndex(currentIndex: 2, position: 64, chapterStart: 60), 2)
        XCTAssertEqual(PlaybackChapterNavigation.nextIndex(currentIndex: 0, chapterCount: 2), 1)
        XCTAssertNil(PlaybackChapterNavigation.nextIndex(currentIndex: 1, chapterCount: 2))

        XCTAssertEqual(SleepTimerDuration.minutes15.seconds, 900)
        XCTAssertEqual(SleepTimerDuration.minutes60.label, "60 minutes")
        XCTAssertEqual(ImageSlideshowPolicy.advanceIntervalNanoseconds, 5_000_000_000)
        XCTAssertTrue(ImageSlideshowPolicy.shouldRun(sceneIsActive: true))
        XCTAssertFalse(ImageSlideshowPolicy.shouldRun(sceneIsActive: false),
                       "A scene interruption stops the show instead of advancing while hidden or resuming unexpectedly.")
        XCTAssertEqual(ImageSlideshowPolicy.adjacentIndex(currentIndex: 0, direction: .backward, count: 3), 2)
        XCTAssertEqual(ImageSlideshowPolicy.adjacentIndex(currentIndex: 2, direction: .forward, count: 3), 0)
        XCTAssertNil(ImageSlideshowPolicy.adjacentIndex(currentIndex: 0, direction: .forward, count: 1))
    }

    func testInterruptionResumeEligibilityIsBoundToLoadAndInvalidatedByExplicitStateChanges() {
        let itemID = UUID()
        let generation = UUID()
        var policy = PlaybackInterruptionResumePolicy()
        policy.interruptionBegan(wasPlaying: true, mediaItemID: itemID, loadGeneration: generation)
        XCTAssertEqual(policy.interruptionEnded(mediaItemID: UUID(), loadGeneration: generation,
                                                 systemAllowsResume: true), .ignoreStaleInterruption,
                       "A different selected item cannot inherit the prior item's resume permission.")

        policy.interruptionBegan(wasPlaying: true, mediaItemID: itemID, loadGeneration: generation)
        XCTAssertEqual(policy.interruptionEnded(mediaItemID: itemID, loadGeneration: UUID(),
                                                 systemAllowsResume: true), .ignoreStaleInterruption,
                       "A different load generation cannot inherit the prior item's resume permission.")

        let invalidations: [PlaybackResumeInvalidation] = [
            .explicitPause, .itemLoad, .stop, .sleepTimerExpired, .outputRouteLost
        ]
        for invalidation in invalidations {
            policy.interruptionBegan(wasPlaying: true, mediaItemID: itemID, loadGeneration: generation)
            policy.invalidate(invalidation)
            XCTAssertEqual(policy.interruptionEnded(mediaItemID: itemID, loadGeneration: generation,
                                                     systemAllowsResume: true), .ignoreStaleInterruption,
                           "\(invalidation) must cancel stale interruption actions.")
        }

        policy.interruptionBegan(wasPlaying: false, mediaItemID: itemID, loadGeneration: generation)
        XCTAssertEqual(policy.interruptionEnded(mediaItemID: itemID, loadGeneration: generation,
                                                 systemAllowsResume: true), .ignoreStaleInterruption)
        policy.interruptionBegan(wasPlaying: true, mediaItemID: itemID, loadGeneration: generation)
        XCTAssertEqual(policy.interruptionEnded(mediaItemID: itemID, loadGeneration: generation,
                                                 systemAllowsResume: false), .remainPaused)
        policy.interruptionBegan(wasPlaying: true, mediaItemID: itemID, loadGeneration: generation)
        XCTAssertEqual(policy.interruptionEnded(mediaItemID: itemID, loadGeneration: generation,
                                                 systemAllowsResume: true), .resume)
        XCTAssertEqual(policy.interruptionEnded(mediaItemID: itemID, loadGeneration: generation,
                                                 systemAllowsResume: true), .ignoreStaleInterruption,
                       "The permission is consumed by one interruption end event.")

        XCTAssertTrue(PlaybackAudioPolicy.shouldPauseForRouteChange(oldOutputUnavailable: true, wasPlaying: true))
        XCTAssertFalse(PlaybackAudioPolicy.shouldPauseForRouteChange(oldOutputUnavailable: true, wasPlaying: false))
        XCTAssertFalse(PlaybackAudioPolicy.shouldPauseForRouteChange(oldOutputUnavailable: false, wasPlaying: true))
    }

    @MainActor
    func testPlaylistSaveDoesNotReportSuccessWhenRefreshFails() async throws {
        let root = TestScratch.makeDirectory()
        let library = makeLibrary(root: root)
        let manager = RetryablePlaylistManager()
        let service = MediaPlayerService()
        let indexer = PlayerMediaIndexer(state: MediaLibraryState(
            libraries: [library], mediaItems: [], statusByLibraryID: [:], databaseError: nil))
        let model = PlayerViewModel(service: service, indexer: indexer, playlistManager: manager)
        await model.prepare()

        let draftID = UUID()
        let createdAt = Date(timeIntervalSince1970: 42)
        let mediaID = UUID()
        let entries = [playlistEntry(mediaID, position: 0), playlistEntry(mediaID, position: 1)]
        let firstSave = await model.savePlaylist(named: "Saved but not reloadable", items: entries,
                                                 draftID: draftID, draftCreatedAt: createdAt)
        XCTAssertFalse(firstSave, "The editor must remain open when the post-save refresh fails.")
        XCTAssertEqual(model.playlistError, "Playlists could not be loaded from this device.")

        let retry = await model.savePlaylist(named: "Saved but not reloadable", items: entries,
                                             draftID: draftID, draftCreatedAt: createdAt)
        XCTAssertTrue(retry)
        let persisted = try await manager.playlists()
        let saved = try XCTUnwrap(persisted.first)
        XCTAssertEqual(persisted.count, 1, "Retrying the same draft upserts instead of creating a duplicate playlist.")
        XCTAssertEqual(saved.id, draftID)
        XCTAssertEqual(saved.createdAt, createdAt)
        XCTAssertEqual(saved.items.map(\.id), entries.map(\.id))
        XCTAssertNil(model.playlistError)
        await service.stop()
    }

    @MainActor
    func testSleepTimerCancellationAndExpiryPauseAndCheckpointPlayback() async throws {
        let root = TestScratch.makeDirectory()
        let url = root.appendingPathComponent("Timer.m4a")
        try Data("audio fixture".utf8).write(to: url)
        let library = makeLibrary(root: root)
        let item = makeItem(library: library, kind: .audio, name: url.lastPathComponent, url: url)
        let store = MockPlaybackStateStore()
        let scheduler = ManualSleepTimerScheduler()
        let service = MediaPlayerService(stateStore: store, sleepTimerScheduler: scheduler)
        await service.load(item)
        service.togglePlayback()
        XCTAssertTrue(service.playbackState.isPlaying)
        service.startSleepTimer(.minutes15)
        XCTAssertEqual(scheduler.scheduledSeconds, 900)
        service.startSleepTimer(.minutes30)
        XCTAssertEqual(scheduler.cancelCount, 1)
        XCTAssertEqual(service.sleepTimerDuration, .minutes30)
        service.cancelSleepTimer()
        XCTAssertNil(service.sleepTimerDuration)
        XCTAssertNil(scheduler.action)

        service.startSleepTimer(.minutes15)
        scheduler.fire()
        XCTAssertFalse(service.playbackState.isPlaying)
        XCTAssertNil(service.sleepTimerDuration)
        await service.checkpoint()
        let savedState = try await store.state(for: item.id)
        XCTAssertNotNil(savedState)
        await service.stop()
    }

    @MainActor
    func testRemoteNowPlayingCommandsUpdatePositionRateAndMetadata() async throws {
        let root = TestScratch.makeDirectory()
        let url = root.appendingPathComponent("Remote.m4a")
        try Data("audio fixture".utf8).write(to: url)
        let library = makeLibrary(root: root)
        var item = makeItem(library: library, kind: .audio, name: "Remote", url: url)
        item.artist = "Reader"
        item.albumTitle = "Book"
        let service = MediaPlayerService()
        await service.load(item)
        let info = try XCTUnwrap(MPNowPlayingInfoCenter.default().nowPlayingInfo)
        XCTAssertEqual(info[MPMediaItemPropertyTitle] as? String, "Remote")
        XCTAssertEqual(info[MPMediaItemPropertyArtist] as? String, "Reader")
        XCTAssertEqual(info[MPMediaItemPropertyAlbumTitle] as? String, "Book")
        let seekAccepted = await service.handleRemoteAction(.seek(21))
        XCTAssertTrue(seekAccepted)
        XCTAssertEqual(service.playbackState.position, 21)
        let skipAccepted = await service.handleRemoteAction(.skip(15))
        XCTAssertTrue(skipAccepted)
        XCTAssertEqual(service.playbackState.position, 36)
        let rateAccepted = await service.handleRemoteAction(.setRate(1.5))
        XCTAssertTrue(rateAccepted)
        XCTAssertEqual(service.playbackState.rate, 1.5)
        let unsupportedRateAccepted = await service.handleRemoteAction(.setRate(1.1))
        XCTAssertFalse(unsupportedRateAccepted)
        let reportedRate = MPNowPlayingInfoCenter.default().nowPlayingInfo?[MPNowPlayingInfoPropertyPlaybackRate] as? NSNumber
        XCTAssertEqual(reportedRate?.floatValue, 0)

        var unavailable = makeItem(library: library, kind: .audio, name: "missing.m4a",
                                   url: root.appendingPathComponent("missing.m4a"))
        unavailable.title = "Unavailable"
        unavailable.localURL = root.appendingPathComponent("missing.m4a")
        unavailable.remoteURL = nil
        unavailable.isAvailableLocally = false
        await service.load(unavailable)
        XCTAssertFalse(service.hasPlayableItem)
        XCTAssertNil(MPNowPlayingInfoCenter.default().nowPlayingInfo,
                     "A failed new load clears the previous track's Now Playing metadata immediately.")
        XCTAssertFalse(MPRemoteCommandCenter.shared().playCommand.isEnabled)
        XCTAssertFalse(MPRemoteCommandCenter.shared().skipForwardCommand.isEnabled)
        await service.stop()
        XCTAssertNil(MPNowPlayingInfoCenter.default().nowPlayingInfo)
    }

    private func makeLibrary(root: URL) -> Library {
        Library(id: UUID(), name: "Books", source: .localFolder, rootURL: root,
                securityScopedBookmark: nil, mediaItemIDs: [], hostedByDeviceIDs: [], lastIndexedAt: nil)
    }

    private func makeItem(library: Library, kind: MediaPlaybackKind, name: String, url: URL? = nil) -> MediaItem {
        let mediaURL = url ?? library.rootURL!.appendingPathComponent(name)
        return MediaItem(id: UUID(), libraryID: library.id, source: .downloaded,
                         title: (name as NSString).deletingPathExtension, fileName: name, relativePath: name,
                         mediaKind: kind.mediaKind, playbackKind: kind,
                         duration: kind.isTimeBased ? 120 : 0, fileSize: 12,
                         localURL: mediaURL, isAvailableLocally: true, hostedByDeviceIDs: [], playbackPosition: 0)
    }

    private func playlistEntry(_ mediaItemID: UUID, position: Int) -> PlaylistItem {
        PlaylistItem(id: UUID(), mediaItemID: mediaItemID, position: position,
                     addedAt: Date(timeIntervalSince1970: TimeInterval(position + 1)))
    }
}

private actor PlayerMediaIndexer: MediaLibraryIndexing {
    private let state: MediaLibraryState
    init(state: MediaLibraryState) { self.state = state }
    func currentState() async -> MediaLibraryState { state }
    func updates() async -> AsyncStream<MediaLibraryState> { AsyncStream { $0.yield(state); $0.finish() } }
    func start() async {}
    func addFolders(at URLs: [URL]) async {}
    func rescan(libraryID: UUID) async {}
    func rescanAll() async {}
    func removeLibrary(id: UUID) async {}
}

private actor DelayedPlaybackStateStore: PlaybackStateStoring {
    private var states: [UUID: PlaybackState] = [:]
    private var writes: [TimeInterval] = []
    private var delayedWriteStarted = false
    private var delayNextRestoredWrite = true
    private var startWaiter: CheckedContinuation<Void, Never>?
    private var releaseWaiter: CheckedContinuation<Void, Never>?

    func seed(_ state: PlaybackState, for mediaItemID: UUID) {
        states[mediaItemID] = state
    }

    func state(for mediaItemID: UUID) async throws -> PlaybackState? { states[mediaItemID] }

    func save(_ state: PlaybackState, for mediaItemID: UUID) async throws {
        writes.append(state.position)
        if delayNextRestoredWrite, state.position == 42 {
            delayNextRestoredWrite = false
            delayedWriteStarted = true
            startWaiter?.resume()
            startWaiter = nil
            await withCheckedContinuation { continuation in
                releaseWaiter = continuation
            }
        }
        states[mediaItemID] = state
    }

    func waitForDelayedWriteToStart() async {
        guard !delayedWriteStarted else { return }
        await withCheckedContinuation { continuation in startWaiter = continuation }
    }

    func releaseDelayedWrite() {
        releaseWaiter?.resume()
        releaseWaiter = nil
    }

    func startedWritePositions() -> [TimeInterval] { writes }
}

private actor RetryablePlaylistManager: PlaylistManaging {
    private var values: [UUID: Playlist] = [:]
    private var failNextReload = false
    private var shouldFailAfterSave = true

    func playlists() async throws -> [Playlist] {
        if failNextReload {
            failNextReload = false
            throw PlaylistRefreshTestError.unavailable
        }
        return Array(values.values)
    }

    func save(_ playlist: Playlist) async throws {
        values[playlist.id] = playlist
        if shouldFailAfterSave {
            failNextReload = true
            shouldFailAfterSave = false
        }
    }

    func delete(id: UUID) async throws { values.removeValue(forKey: id) }
}

private enum PlaylistRefreshTestError: Error {
    case unavailable
}

@MainActor
private final class ManualSleepTimerScheduler: PlaybackSleepTimerScheduling {
    private(set) var scheduledSeconds: TimeInterval?
    private(set) var cancelCount = 0
    var action: (@MainActor () -> Void)?

    func schedule(after seconds: TimeInterval, action: @escaping @MainActor () -> Void) {
        cancel()
        scheduledSeconds = seconds
        self.action = action
    }

    func cancel() {
        if action != nil { cancelCount += 1 }
        action = nil
    }

    func fire() {
        let pending = action
        action = nil
        pending?()
    }
}
