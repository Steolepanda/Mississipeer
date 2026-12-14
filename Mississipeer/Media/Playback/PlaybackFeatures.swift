import Foundation
import ImageIO

struct PlaybackChapter: Identifiable, Hashable, Sendable {
    let index: Int
    let title: String
    let start: TimeInterval
    let duration: TimeInterval

    var id: Int { index }
}

enum PlaybackChapterNavigation {
    /// Previous begins the current chapter again after the same three-second
    /// restart threshold used by the transport's Previous action.
    static func previousIndex(currentIndex: Int, position: TimeInterval, chapterStart: TimeInterval) -> Int? {
        if position - chapterStart > 3 { return currentIndex }
        guard currentIndex > 0 else { return nil }
        return currentIndex - 1
    }

    static func nextIndex(currentIndex: Int, chapterCount: Int) -> Int? {
        let next = currentIndex + 1
        return next < chapterCount ? next : nil
    }
}

enum ImageSlideshowPolicy {
    /// Automatic slides advance every five seconds. This is a single sleep per
    /// slide, not a polling loop, and can be cancelled when the viewer closes.
    static let advanceIntervalNanoseconds: UInt64 = 5_000_000_000

    static func shouldRun(sceneIsActive: Bool) -> Bool { sceneIsActive }

    static func adjacentIndex(currentIndex: Int, direction: PlaylistPlaybackDirection, count: Int) -> Int? {
        guard count > 1, (0..<count).contains(currentIndex) else { return nil }
        let offset = direction == .forward ? 1 : -1
        return (currentIndex + offset + count) % count
    }
}

enum PlaybackAudioPolicy {
    static func shouldPauseForRouteChange(oldOutputUnavailable: Bool, wasPlaying: Bool) -> Bool {
        oldOutputUnavailable && wasPlaying
    }
}

/// Resume positions are clamped only to a known duration. An unknown (zero)
/// duration keeps the saved position, and the player clamps again once the
/// asset reports its real length, so a stale index never discards progress.
enum PlaybackResumePolicy {
    static func clampedPosition(_ position: TimeInterval, duration: TimeInterval) -> TimeInterval {
        let lowerBounded = max(position.isFinite ? position : 0, 0)
        guard duration.isFinite, duration > 0 else { return lowerBounded }
        return min(lowerBounded, duration)
    }
}

/// Embedded cover art is decoded once per loaded item, off the main actor,
/// into a bounded thumbnail for the player view and Now Playing.
enum PlaybackArtwork {
    static let maximumPixelSize = 600

    static func decode(_ data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maximumPixelSize
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}

enum PlaybackResumeInvalidation: Sendable {
    case explicitPause
    case itemLoad
    case stop
    case sleepTimerExpired
    case outputRouteLost
}

/// A resume permission belongs to the exact item load that was interrupted.
/// Explicit user/service state changes invalidate it before `.ended` arrives.
struct PlaybackInterruptionResumePolicy: Sendable, Equatable {
    private struct Candidate: Sendable, Equatable {
        let mediaItemID: UUID
        let loadGeneration: UUID
    }

    private var candidate: Candidate?

    enum EndDecision: Sendable, Equatable {
        case ignoreStaleInterruption
        case remainPaused
        case resume
    }

    mutating func interruptionBegan(wasPlaying: Bool, mediaItemID: UUID?, loadGeneration: UUID) {
        guard wasPlaying, let mediaItemID else {
            candidate = nil
            return
        }
        candidate = Candidate(mediaItemID: mediaItemID, loadGeneration: loadGeneration)
    }

    mutating func invalidate(_ reason: PlaybackResumeInvalidation) {
        _ = reason
        candidate = nil
    }

    mutating func interruptionEnded(
        mediaItemID: UUID?,
        loadGeneration: UUID,
        systemAllowsResume: Bool
    ) -> EndDecision {
        defer { candidate = nil }
        guard let candidate,
              candidate.mediaItemID == mediaItemID,
              candidate.loadGeneration == loadGeneration else { return .ignoreStaleInterruption }
        return systemAllowsResume ? .resume : .remainPaused
    }
}

enum SleepTimerDuration: Int, CaseIterable, Identifiable, Sendable {
    case minutes15 = 15
    case minutes30 = 30
    case minutes45 = 45
    case minutes60 = 60

    var id: Int { rawValue }
    var seconds: TimeInterval { TimeInterval(rawValue * 60) }
    var label: String { "\(rawValue) minutes" }
}

@MainActor
protocol PlaybackSleepTimerScheduling: AnyObject {
    func schedule(after seconds: TimeInterval, action: @escaping @MainActor () -> Void)
    func cancel()
}

@MainActor
final class TaskPlaybackSleepTimerScheduler: PlaybackSleepTimerScheduling {
    private var task: Task<Void, Never>?

    func schedule(after seconds: TimeInterval, action: @escaping @MainActor () -> Void) {
        cancel()
        let nanoseconds = UInt64(max(0, seconds) * 1_000_000_000)
        task = Task { [weak self] in
            do {
                try await Task.sleep(nanoseconds: nanoseconds)
            } catch {
                return
            }
            guard let self, !Task.isCancelled else { return }
            self.task = nil
            action()
        }
    }

    func cancel() {
        task?.cancel()
        task = nil
    }
}
