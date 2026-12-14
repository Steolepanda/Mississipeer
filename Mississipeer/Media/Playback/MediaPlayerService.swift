import AVFoundation
import Combine
import Foundation
import MediaPlayer
#if os(iOS)
import UIKit
#else
import AppKit
#endif

enum PlaybackRemoteAction: Equatable {
    case play
    case pause
    case toggle
    case next
    case previous
    case seek(TimeInterval)
    case skip(TimeInterval)
    case setRate(Float)
}

@MainActor
final class MediaPlayerService: ObservableObject, MediaPlaybackManaging {
    let player = AVPlayer()

    @Published private(set) var playbackState: PlaybackState = .empty
    @Published private(set) var hasPlayableItem = false
    @Published private(set) var playbackError: String?
    @Published private(set) var documentURL: URL?
    @Published private(set) var subtitleOptions: [MediaTrackOption] = []
    @Published private(set) var audioOptions: [MediaTrackOption] = []
    @Published private(set) var chapters: [PlaybackChapter] = []
    @Published private(set) var sleepTimerDuration: SleepTimerDuration?
    @Published private(set) var sleepTimerDeadline: Date?
    @Published private(set) var artwork: CGImage?
    /// While a file in a container Apple's player refuses is being repackaged
    /// for it (DEC-0036): 0…1. Nil otherwise.
    @Published private(set) var preparationProgress: Double?
    var onPlaybackEnded: ((UUID) async -> Void)?
    var onRemoteNext: (() async -> Bool)?
    var onRemotePrevious: (() async -> Bool)?
    private var subtitleGroup: AVMediaSelectionGroup?
    private var audioGroup: AVMediaSelectionGroup?
    private var loadGeneration = UUID()
    private var nowPlayingArtwork: MPMediaItemArtwork?
    /// An explicit seek owns the position until AVPlayer reports it complete;
    /// a periodic tick from before the seek must not overwrite it.
    private var requestedSeekGeneration: UInt64 = 0
    private var completedSeekGeneration: UInt64 = 0

    private let stateStore: any PlaybackStateStoring
    private let libraryAccess: SecurityScopedLibraryAccess
    private let fileUseLeases: SelectiveFileUseLeaseRegistry
    private let formats: MediaFormatRegistry
    private var preparationTask: Task<URL, Error>?
    private var activeFileUseLease: SelectiveFileUseLease?
    private var selectedItem: MediaItem?
    private var accessedLibraryID: UUID?
    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?
    private var failedObserver: NSObjectProtocol?
    private var timeControlObservation: NSKeyValueObservation?
    #if os(iOS)
    private var interruptionObserver: NSObjectProtocol?
    private var routeChangeObserver: NSObjectProtocol?
    private var interruptionResumePolicy = PlaybackInterruptionResumePolicy()
    #endif
    private let sleepTimerScheduler: any PlaybackSleepTimerScheduling
    private var remoteCommandTokens: [(MPRemoteCommand, Any)] = []
    private var lastCheckpointPosition: TimeInterval = 0
    private var checkpointInFlight = false
    private var checkpointTail: Task<Void, Never>?

    init(
        stateStore: any PlaybackStateStoring = MockPlaybackStateStore(),
        libraryAccess: SecurityScopedLibraryAccess = SecurityScopedLibraryAccess(),
        sleepTimerScheduler: (any PlaybackSleepTimerScheduling)? = nil,
        fileUseLeases: SelectiveFileUseLeaseRegistry = .shared,
        formats: MediaFormatRegistry = .standard
    ) {
        self.formats = formats
        self.stateStore = stateStore
        self.libraryAccess = libraryAccess
        self.fileUseLeases = fileUseLeases
        self.sleepTimerScheduler = sleepTimerScheduler ?? TaskPlaybackSleepTimerScheduler()
        player.allowsExternalPlayback = true
        #if os(iOS)
        interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification, object: nil, queue: .main
        ) { [weak self] notification in
            Task { @MainActor in
                guard let self else { return }
                await self.handleInterruption(notification)
            }
        }
        routeChangeObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main
        ) { [weak self] notification in
            Task { @MainActor in
                guard let self else { return }
                await self.handleRouteChange(notification)
            }
        }
        #endif
        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.5, preferredTimescale: 600),
            queue: .main
        ) { [weak self] time in
            Task { @MainActor in
                guard let self else { return }
                if self.completedSeekGeneration == self.requestedSeekGeneration {
                    self.playbackState.position = max(0, time.seconds.isFinite ? time.seconds : 0)
                }
                if let duration = self.player.currentItem?.duration.seconds, duration.isFinite {
                    let resolvedDuration = max(0, duration)
                    if resolvedDuration != self.playbackState.duration {
                        self.playbackState.duration = resolvedDuration
                        self.updateNowPlayingInfo()
                    }
                }
                if self.playbackState.position - self.lastCheckpointPosition >= 5, !self.checkpointInFlight {
                    self.checkpointInFlight = true
                    await self.checkpoint()
                    self.checkpointInFlight = false
                }
            }
        }
        endObserver = NotificationCenter.default.addObserver(
            forName: AVPlayerItem.didPlayToEndTimeNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            Task { @MainActor in
                guard let self, notification.object as AnyObject? === self.player.currentItem else { return }
                await self.handlePlaybackEnded()
            }
        }
        failedObserver = NotificationCenter.default.addObserver(
            forName: AVPlayerItem.failedToPlayToEndTimeNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            Task { @MainActor in
                guard let self, notification.object as AnyObject? === self.player.currentItem else { return }
                self.playbackState.isPlaying = false
                self.playbackError = "Playback stopped because the media could not be read."
                await self.checkpoint()
            }
        }
        timeControlObservation = player.observe(\.timeControlStatus, options: [.new]) { [weak self] player, _ in
            Task { @MainActor in
                guard let self else { return }
                let wasPlaying = self.playbackState.isPlaying
                self.playbackState.isPlaying = player.timeControlStatus != .paused
                self.updateNowPlayingInfo()
                if wasPlaying && !self.playbackState.isPlaying { await self.checkpoint() }
            }
        }
        installRemoteCommands()
    }

    func load(_ mediaItem: MediaItem) async {
        let generation = UUID()
        loadGeneration = generation
        cancelPreparation()
        #if os(iOS)
        interruptionResumePolicy.invalidate(.itemLoad)
        #endif
        hasPlayableItem = false
        player.pause()
        playbackState.isPlaying = false
        updateNowPlayingInfo()
        await checkpoint()
        guard loadGeneration == generation else { return }
        player.replaceCurrentItem(with: nil)
        completedSeekGeneration = requestedSeekGeneration
        await releaseCurrentAccess()
        guard loadGeneration == generation else { return }
        player.pause()
        selectedItem = mediaItem
        playbackError = nil
        hasPlayableItem = false
        documentURL = nil
        chapters = []
        subtitleGroup = nil
        audioGroup = nil
        subtitleOptions = []
        audioOptions = []
        setArtwork(nil)

        let storedState: PlaybackState?
        do {
            storedState = try await stateStore.state(for: mediaItem.id)
        } catch {
            storedState = nil
            playbackError = "The saved playback position could not be read."
        }
        guard loadGeneration == generation else { return }
        let initialDuration = max(mediaItem.duration, 0)
        let requestedPosition = storedState?.position ?? mediaItem.playbackPosition
        let initialPosition = PlaybackResumePolicy.clampedPosition(requestedPosition, duration: initialDuration)
        playbackState = PlaybackState(
            mediaItemID: mediaItem.id,
            isPlaying: false,
            position: initialPosition,
            duration: initialDuration,
            rate: storedState?.rate ?? 1,
            isShuffleEnabled: playbackState.isShuffleEnabled,
            repeatMode: playbackState.repeatMode
        )
        lastCheckpointPosition = initialPosition

        if mediaItem.source == .demo {
            playbackError = "Demo media is an unavailable example. Add a local folder to play real files."
            return
        }

        if mediaItem.source == .localFolder, let libraryID = mediaItem.libraryID {
            do {
                _ = try await libraryAccess.acquire(libraryID: libraryID)
                guard loadGeneration == generation else {
                    await libraryAccess.release(libraryID: libraryID)
                    return
                }
                accessedLibraryID = libraryID
                if mediaItem.localURL?.isFileURL == true {
                    await acquireFileUseLease(for: mediaItem)
                    guard loadGeneration == generation else {
                        await releaseCurrentAccess()
                        return
                    }
                }
            } catch {
                guard loadGeneration == generation else { return }
                playbackError = "This library folder is unavailable. Reconnect the drive or check folder access."
                return
            }
        } else if mediaItem.localURL?.isFileURL == true {
            // Synced/downloaded copies need no library scope, but selective
            // sync must still see the file as in use while it is open.
            await acquireFileUseLease(for: mediaItem)
            guard loadGeneration == generation else {
                await releaseCurrentAccess()
                return
            }
        }

        let resolvedURL = await playableURL(for: mediaItem)
        guard loadGeneration == generation else { return }
        guard let URL = resolvedURL else {
            playbackError = "The media file is not currently available."
            await releaseCurrentAccess()
            return
        }

        if !URL.isFileURL || URL.standardizedFileURL != mediaItem.localURL?.standardizedFileURL {
            await releaseFileUseLease()
        }

        if !mediaItem.playbackKind.isTimeBased {
            guard URL.isFileURL else {
                playbackError = "Download this file before opening it."
                return
            }
            documentURL = URL
            updateNowPlayingInfo()
            return
        }
        #if os(iOS)
        // Selecting the category does not interrupt other apps' audio; the
        // session is activated only when playback starts (DEC-0021). The
        // category is needed before AVKit offers Picture in Picture.
        do {
            try AVAudioSession.sharedInstance().setCategory(.playback, mode: .default)
        } catch {
            playbackError = "Audio output could not be activated. Try playing again."
            await releaseCurrentAccess()
            return
        }
        #endif
        // The format registry says what AVPlayer opens: the file itself, or a
        // repackaged copy of a container Apple's player refuses (DEC-0036). The
        // file-use lease stays on the original while the copy plays.
        let playURL: URL
        if URL.isFileURL {
            let formats = self.formats
            let task = Task.detached(priority: .userInitiated) { [weak self] () throws -> URL in
                try await formats.playbackURL(for: URL) { fraction in
                    Task { @MainActor [weak self] in
                        guard let self, self.loadGeneration == generation, self.preparationTask != nil else { return }
                        self.preparationProgress = fraction
                    }
                }
            }
            preparationTask = task
            do {
                let prepared = try await task.value
                guard loadGeneration == generation else { return }
                preparationTask = nil
                preparationProgress = nil
                playURL = prepared
            } catch {
                guard loadGeneration == generation else { return }
                preparationTask = nil
                preparationProgress = nil
                playbackError = (error as? LocalizedError)?.errorDescription ?? "This file could not be prepared for playback."
                await releaseCurrentAccess()
                return
            }
        } else {
            playURL = URL
        }
        let playerItem = AVPlayerItem(url: playURL)
        player.replaceCurrentItem(with: playerItem)
        completedSeekGeneration = requestedSeekGeneration
        hasPlayableItem = true
        if let loadedDuration = try? await playerItem.asset.load(.duration).seconds,
           loadedDuration.isFinite, loadedDuration > 0 {
            guard loadGeneration == generation, playerItem === player.currentItem else { return }
            playbackState.duration = loadedDuration
        }
        guard loadGeneration == generation, playerItem === player.currentItem else { return }
        seek(to: PlaybackResumePolicy.clampedPosition(requestedPosition, duration: playbackState.duration))
        lastCheckpointPosition = playbackState.position
        updateNowPlayingInfo()
        await refreshTrackOptions()
        if mediaItem.playbackKind == .audio {
            await refreshChapters(for: playerItem)
            await refreshArtwork(for: playerItem)
        }
    }

    func togglePlayback() {
#if os(iOS)
        interruptionResumePolicy.invalidate(.explicitPause)
#endif
        guard hasPlayableItem else { return }
        if player.timeControlStatus != .paused {
            player.pause()
            playbackState.isPlaying = false
            updateNowPlayingInfo()
            scheduleCheckpoint()
        } else {
            guard activateAudioSessionForPlayback() else { return }
            player.playImmediately(atRate: playbackState.rate)
            playbackState.isPlaying = true
            updateNowPlayingInfo()
        }
    }

    /// Activates the shared audio session immediately before playback starts.
    /// Activation interrupts other apps' audio, so it never happens on load.
    private func activateAudioSessionForPlayback() -> Bool {
        #if os(iOS)
        do {
            try AVAudioSession.sharedInstance().setCategory(.playback, mode: .default)
            try AVAudioSession.sharedInstance().setActive(true)
        } catch {
            playbackError = "Audio output could not be activated. Try playing again."
            return false
        }
        #endif
        return true
    }

    /// Releases the audio session so other apps may resume their audio.
    private func deactivateAudioSession() {
        #if os(iOS)
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        #endif
    }

    func pausePlayback() {
#if os(iOS)
        interruptionResumePolicy.invalidate(.explicitPause)
#endif
        guard hasPlayableItem else { return }
        player.pause()
        playbackState.isPlaying = false
        updateNowPlayingInfo()
        scheduleCheckpoint()
    }

    func seek(to position: TimeInterval) {
        let clamped = PlaybackResumePolicy.clampedPosition(position, duration: playbackState.duration)
        playbackState.position = clamped
        updateNowPlayingInfo()
        guard hasPlayableItem else { return }
        requestedSeekGeneration &+= 1
        let seekGeneration = requestedSeekGeneration
        // AVPlayer calls the handler when the seek finishes or is superseded.
        player.seek(to: CMTime(seconds: clamped, preferredTimescale: 600)) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, seekGeneration > self.completedSeekGeneration else { return }
                self.completedSeekGeneration = min(seekGeneration, self.requestedSeekGeneration)
            }
        }
        scheduleCheckpoint()
    }

    func skip(by interval: TimeInterval) {
        seek(to: playbackState.position + interval)
    }

    func setRate(_ rate: Float) {
        let supportedRates: [Float] = [0.75, 1, 1.25, 1.5, 2]
        guard supportedRates.contains(rate) else { return }
        playbackState.rate = rate
        if playbackState.isPlaying, hasPlayableItem { player.rate = rate }
        updateNowPlayingInfo()
    }

    func setShuffle(_ enabled: Bool) {
        playbackState.isShuffleEnabled = enabled
    }

    func cycleRepeatMode() {
        switch playbackState.repeatMode {
        case .off: playbackState.repeatMode = .all
        case .all: playbackState.repeatMode = .one
        case .one: playbackState.repeatMode = .off
        }
    }

    var currentChapterIndex: Int? {
        guard !chapters.isEmpty else { return nil }
        return chapters.lastIndex(where: { $0.start <= playbackState.position }) ?? 0
    }

    func seekToChapter(_ index: Int) {
        guard chapters.indices.contains(index) else { return }
        seek(to: chapters[index].start)
    }

    func nextChapter() -> Bool {
        guard let index = currentChapterIndex,
              let next = PlaybackChapterNavigation.nextIndex(currentIndex: index, chapterCount: chapters.count) else { return false }
        seekToChapter(next)
        return true
    }

    func previousChapter() -> Bool {
        guard let index = currentChapterIndex,
              let previous = PlaybackChapterNavigation.previousIndex(
                currentIndex: index,
                position: playbackState.position,
                chapterStart: chapters[index].start
              ) else { return false }
        seekToChapter(previous)
        return true
    }

    func startSleepTimer(_ duration: SleepTimerDuration) {
        sleepTimerScheduler.schedule(after: duration.seconds) { [weak self] in
            guard let self else { return }
#if os(iOS)
            self.interruptionResumePolicy.invalidate(.sleepTimerExpired)
#endif
            self.sleepTimerDuration = nil
            self.sleepTimerDeadline = nil
            self.player.pause()
            self.playbackState.isPlaying = false
            self.updateNowPlayingInfo()
            self.scheduleCheckpoint()
        }
        sleepTimerDuration = duration
        sleepTimerDeadline = Date().addingTimeInterval(duration.seconds)
    }

    func cancelSleepTimer() {
        sleepTimerScheduler.cancel()
        sleepTimerDuration = nil
        sleepTimerDeadline = nil
    }

    @discardableResult
    func handleRemoteAction(_ action: PlaybackRemoteAction) async -> Bool {
        switch action {
        case .play:
            guard hasPlayableItem else { return false }
            if !playbackState.isPlaying { togglePlayback() }
        case .pause:
            guard hasPlayableItem else { return false }
            pausePlayback()
        case .toggle:
            guard hasPlayableItem else { return false }
            togglePlayback()
        case .next:
            return await onRemoteNext?() ?? false
        case .previous:
            return await onRemotePrevious?() ?? false
        case .seek(let position):
            guard hasPlayableItem else { return false }
            seek(to: position)
        case .skip(let interval):
            guard hasPlayableItem else { return false }
            skip(by: interval)
        case .setRate(let rate):
            guard hasPlayableItem, [0.75, 1, 1.25, 1.5, 2].contains(rate) else { return false }
            setRate(rate)
        }
        return true
    }

    func checkpoint() async {
        guard let selectedItem, playbackState.mediaItemID == selectedItem.id else { return }
        let task = enqueueCheckpoint(playbackState, for: selectedItem.id, generation: loadGeneration)
        await task.value
    }

    private func scheduleCheckpoint() {
        guard let selectedItem, playbackState.mediaItemID == selectedItem.id else { return }
        _ = enqueueCheckpoint(playbackState, for: selectedItem.id, generation: loadGeneration)
    }

    private func enqueueCheckpoint(
        _ savedState: PlaybackState,
        for mediaItemID: UUID,
        generation: UUID
    ) -> Task<Void, Never> {
        let previousCheckpoint = checkpointTail
        let task = Task { @MainActor [weak self] in
            await previousCheckpoint?.value
            guard let self, generation == self.loadGeneration else { return }
            do {
                try await self.stateStore.save(savedState, for: mediaItemID)
                guard generation == self.loadGeneration else { return }
                self.lastCheckpointPosition = savedState.position
            } catch {
                guard generation == self.loadGeneration else { return }
                self.playbackError = "The playback position could not be saved."
            }
        }
        checkpointTail = task
        return task
    }

    func stop() async {
        let generation = UUID()
        loadGeneration = generation
        cancelPreparation()
#if os(iOS)
        interruptionResumePolicy.invalidate(.stop)
#endif
        hasPlayableItem = false
        player.pause()
        playbackState.isPlaying = false
        updateNowPlayingInfo()
        await checkpoint()
        guard loadGeneration == generation else { return }
        player.pause()
        player.replaceCurrentItem(with: nil)
        completedSeekGeneration = requestedSeekGeneration
        await releaseCurrentAccess()
        guard loadGeneration == generation else { return }
        playbackState = .empty
        hasPlayableItem = false
        selectedItem = nil
        documentURL = nil
        chapters = []
        subtitleOptions = []
        audioOptions = []
        cancelSleepTimer()
        setArtwork(nil)
        updateNowPlayingInfo()
        deactivateAudioSession()
    }

    private func cancelPreparation() {
        preparationTask?.cancel()
        preparationTask = nil
        preparationProgress = nil
    }

    private func playableURL(for item: MediaItem) async -> URL? {
        if let localURL = item.localURL,
           await Task.detached(priority: .userInitiated, operation: {
               FileManager.default.fileExists(atPath: localURL.path)
           }).value {
            return localURL
        }
        if let remoteURL = item.remoteURL,
           ["http", "https"].contains(remoteURL.scheme?.lowercased() ?? ""),
           remoteURL.host?.hasSuffix(".invalid") == false {
            return remoteURL
        }
        return nil
    }

    private func releaseCurrentAccess() async {
        await releaseFileUseLease()
        if let accessedLibraryID {
            self.accessedLibraryID = nil
            await libraryAccess.release(libraryID: accessedLibraryID)
        }
    }

    private func acquireFileUseLease(for item: MediaItem) async {
        guard activeFileUseLease == nil, item.localURL?.isFileURL == true, let libraryID = item.libraryID else { return }
        activeFileUseLease = await fileUseLeases.acquire(
            libraryID: libraryID,
            relativePath: item.relativePath,
            kind: item.playbackKind.isTimeBased ? .playback : .documentPreview
        )
    }

    private func releaseFileUseLease() async {
        guard let lease = activeFileUseLease else { return }
        activeFileUseLease = nil
        await lease.releaseAndWait()
    }

    func handlePlaybackEnded() async {
        guard let id = selectedItem?.id else { return }
        let generation = loadGeneration
        playbackState.position = 0
        playbackState.isPlaying = false
        await player.seek(to: .zero)
        guard generation == loadGeneration else { return }
        await checkpoint()
        guard generation == loadGeneration else { return }
        await onPlaybackEnded?(id)
        // Nothing continued playing: the queue ended or advanced to a
        // non-time-based item. Let other apps resume their audio.
        if player.timeControlStatus == .paused, !playbackState.isPlaying {
            deactivateAudioSession()
        }
    }

    private func refreshArtwork(for playerItem: AVPlayerItem) async {
        guard let metadata = try? await playerItem.asset.load(.commonMetadata),
              playerItem === player.currentItem,
              let artworkItem = metadata.first(where: { $0.commonKey == .commonKeyArtwork }),
              let data = try? await artworkItem.load(.dataValue),
              playerItem === player.currentItem else { return }
        let image = await Task.detached(priority: .utility) { PlaybackArtwork.decode(data) }.value
        guard playerItem === player.currentItem, let image else { return }
        setArtwork(image)
        updateNowPlayingInfo()
    }

    private func setArtwork(_ image: CGImage?) {
        artwork = image
        guard let image else {
            nowPlayingArtwork = nil
            return
        }
        #if os(iOS)
        let platformImage = UIImage(cgImage: image)
        #else
        let platformImage = NSImage(cgImage: image, size: CGSize(width: image.width, height: image.height))
        #endif
        nowPlayingArtwork = MPMediaItemArtwork(boundsSize: platformImage.size) { _ in platformImage }
    }

    func refreshTrackOptions() async {
        guard let item = player.currentItem else { return }
        let subtitles = try? await item.asset.loadMediaSelectionGroup(for: .legible)
        let audio = try? await item.asset.loadMediaSelectionGroup(for: .audible)
        guard item === player.currentItem else { return }
        subtitleGroup = subtitles
        audioGroup = audio
        updateTrackLabels()
    }

    private func refreshChapters(for playerItem: AVPlayerItem) async {
        do {
            let groups = try await playerItem.asset.loadChapterMetadataGroups(
                withTitleLocale: Locale.current,
                containingItemsWithCommonKeys: []
            )
            guard playerItem === player.currentItem else { return }
            var ordered: [(title: String, start: TimeInterval, duration: TimeInterval)] = []
            for group in groups {
                let start = group.timeRange.start.seconds
                let duration = group.timeRange.duration.seconds
                guard start.isFinite, duration.isFinite, start >= 0 else { continue }
                let titleItem = group.items.first(where: { $0.commonKey == .commonKeyTitle })
                let loadedTitle: String? = if let titleItem {
                    try? await titleItem.load(.stringValue)
                } else {
                    nil
                }
                let trimmedTitle = loadedTitle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let title = trimmedTitle.isEmpty ? "Chapter" : trimmedTitle
                ordered.append((title, start, max(duration, 0)))
            }
            guard playerItem === player.currentItem else { return }
            ordered.sort { $0.start < $1.start }
            chapters = ordered.enumerated().map { index, chapter in
                PlaybackChapter(index: index, title: chapter.title == "Chapter" ? "Chapter \(index + 1)" : chapter.title,
                                start: chapter.start, duration: chapter.duration)
            }
        } catch {
            guard playerItem === player.currentItem else { return }
            chapters = []
        }
    }

    #if os(iOS)
    private func handleInterruption(_ notification: Notification) async {
        guard let userInfo = notification.userInfo,
              let rawType = userInfo[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: rawType) else { return }
        switch type {
        case .began:
            interruptionResumePolicy.interruptionBegan(
                wasPlaying: playbackState.isPlaying || player.timeControlStatus != .paused,
                mediaItemID: selectedItem?.id,
                loadGeneration: loadGeneration
            )
            player.pause()
            playbackState.isPlaying = false
            updateNowPlayingInfo()
            await checkpoint()
        case .ended:
            let optionsValue = userInfo[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            let options = AVAudioSession.InterruptionOptions(rawValue: optionsValue)
            let decision = interruptionResumePolicy.interruptionEnded(
                mediaItemID: selectedItem?.id,
                loadGeneration: loadGeneration,
                systemAllowsResume: options.contains(.shouldResume)
            )
            switch decision {
            case .ignoreStaleInterruption:
                return
            case .remainPaused:
                player.pause()
                playbackState.isPlaying = false
                updateNowPlayingInfo()
                return
            case .resume:
                guard hasPlayableItem else {
                    playbackState.isPlaying = false
                    updateNowPlayingInfo()
                    return
                }
            }
            do {
                try AVAudioSession.sharedInstance().setActive(true)
                player.playImmediately(atRate: playbackState.rate)
                playbackState.isPlaying = true
                updateNowPlayingInfo()
            } catch {
                playbackError = "Audio output could not resume. Press Play to try again."
            }
        @unknown default:
            interruptionResumePolicy.invalidate(.explicitPause)
        }
    }

    private func handleRouteChange(_ notification: Notification) async {
        guard let rawReason = notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
              let reason = AVAudioSession.RouteChangeReason(rawValue: rawReason) else { return }
        let shouldPause = PlaybackAudioPolicy.shouldPauseForRouteChange(
            oldOutputUnavailable: reason == .oldDeviceUnavailable,
            wasPlaying: playbackState.isPlaying || player.timeControlStatus != .paused
        )
        guard reason == .oldDeviceUnavailable else { return }
        interruptionResumePolicy.invalidate(.outputRouteLost)
        guard shouldPause else { return }
        player.pause()
        playbackState.isPlaying = false
        updateNowPlayingInfo()
        await checkpoint()
    }
    #endif

    private func installRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()
        remoteCommandTokens.append((center.playCommand, center.playCommand.addTarget { [weak self] _ in
            Task { @MainActor in _ = await self?.handleRemoteAction(.play) }
            return .success
        }))
        remoteCommandTokens.append((center.pauseCommand, center.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in _ = await self?.handleRemoteAction(.pause) }
            return .success
        }))
        remoteCommandTokens.append((center.togglePlayPauseCommand, center.togglePlayPauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in _ = await self?.handleRemoteAction(.toggle) }
            return .success
        }))
        remoteCommandTokens.append((center.nextTrackCommand, center.nextTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in _ = await self?.handleRemoteAction(.next) }
            return .success
        }))
        remoteCommandTokens.append((center.previousTrackCommand, center.previousTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in _ = await self?.handleRemoteAction(.previous) }
            return .success
        }))
        remoteCommandTokens.append((center.changePlaybackPositionCommand, center.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            Task { @MainActor in _ = await self?.handleRemoteAction(.seek(event.positionTime)) }
            return .success
        }))
        center.changePlaybackRateCommand.supportedPlaybackRates = [0.75, 1, 1.25, 1.5, 2]
        remoteCommandTokens.append((center.changePlaybackRateCommand, center.changePlaybackRateCommand.addTarget { [weak self] event in
            guard let event = event as? MPChangePlaybackRateCommandEvent else { return .commandFailed }
            Task { @MainActor in _ = await self?.handleRemoteAction(.setRate(event.playbackRate)) }
            return .success
        }))
        center.skipBackwardCommand.preferredIntervals = [15]
        remoteCommandTokens.append((center.skipBackwardCommand, center.skipBackwardCommand.addTarget { [weak self] event in
            let interval = (event as? MPSkipIntervalCommandEvent)?.interval ?? 15
            Task { @MainActor in _ = await self?.handleRemoteAction(.skip(-interval)) }
            return .success
        }))
        center.skipForwardCommand.preferredIntervals = [30]
        remoteCommandTokens.append((center.skipForwardCommand, center.skipForwardCommand.addTarget { [weak self] event in
            let interval = (event as? MPSkipIntervalCommandEvent)?.interval ?? 30
            Task { @MainActor in _ = await self?.handleRemoteAction(.skip(interval)) }
            return .success
        }))
        updateRemoteCommands()
    }

    private func updateRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()
        let canControl = hasPlayableItem
        center.playCommand.isEnabled = canControl
        center.pauseCommand.isEnabled = canControl
        center.togglePlayPauseCommand.isEnabled = canControl
        center.nextTrackCommand.isEnabled = canControl && onRemoteNext != nil
        center.previousTrackCommand.isEnabled = canControl && onRemotePrevious != nil
        center.changePlaybackPositionCommand.isEnabled = canControl
        center.changePlaybackRateCommand.isEnabled = canControl
        center.skipBackwardCommand.isEnabled = canControl
        center.skipForwardCommand.isEnabled = canControl
    }

    private func updateNowPlayingInfo() {
        updateRemoteCommands()
        guard let selectedItem, hasPlayableItem else {
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            return
        }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: selectedItem.title,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: playbackState.position,
            MPNowPlayingInfoPropertyPlaybackRate: playbackState.isPlaying ? playbackState.rate : 0,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: playbackState.rate,
            MPNowPlayingInfoPropertyMediaType: NSNumber(value: selectedItem.playbackKind == .video
                ? MPNowPlayingInfoMediaType.video.rawValue
                : MPNowPlayingInfoMediaType.audio.rawValue)
        ]
        if let artist = selectedItem.artist { info[MPMediaItemPropertyArtist] = artist }
        if let album = selectedItem.albumTitle { info[MPMediaItemPropertyAlbumTitle] = album }
        if playbackState.duration > 0 { info[MPMediaItemPropertyPlaybackDuration] = playbackState.duration }
        if let nowPlayingArtwork { info[MPMediaItemPropertyArtwork] = nowPlayingArtwork }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    func selectSubtitle(_ index: Int?) {
        guard let item = player.currentItem, let group = subtitleGroup else { return }
        if let index, group.options.indices.contains(index) { item.select(group.options[index], in: group) }
        else if index == nil && group.allowsEmptySelection { item.select(nil, in: group) }
        updateTrackLabels()
    }
    func selectAudio(_ index: Int) {
        guard let item = player.currentItem, let group = audioGroup, group.options.indices.contains(index) else { return }
        item.select(group.options[index], in: group)
        updateTrackLabels()
    }
    var canDisableSubtitles: Bool { subtitleGroup?.allowsEmptySelection == true }
    var subtitlesDisabled: Bool {
        guard let item = player.currentItem, let group = subtitleGroup else { return true }
        return item.currentMediaSelection.selectedMediaOption(in: group) == nil
    }
    private func updateTrackLabels() {
        guard let item = player.currentItem else { return }
        func options(_ group: AVMediaSelectionGroup?) -> [MediaTrackOption] {
            guard let group else { return [] }
            let selected = item.currentMediaSelection.selectedMediaOption(in: group)
            return group.options.enumerated().map { MediaTrackOption(id: $0.offset, title: $0.element.displayName, isSelected: $0.element == selected) }
        }
        subtitleOptions = options(subtitleGroup)
        audioOptions = options(audioGroup)
    }

    deinit {
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        if let failedObserver { NotificationCenter.default.removeObserver(failedObserver) }
        timeControlObservation?.invalidate()
        #if os(iOS)
        if let interruptionObserver { NotificationCenter.default.removeObserver(interruptionObserver) }
        if let routeChangeObserver { NotificationCenter.default.removeObserver(routeChangeObserver) }
        #endif
        for (command, token) in remoteCommandTokens { command.removeTarget(token) }
    }
}

struct MediaTrackOption: Identifiable {
    let id: Int
    let title: String
    let isSelected: Bool
}
