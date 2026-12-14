import Foundation

enum PlaylistPlaybackDirection: Sendable, Equatable {
    case forward
    case backward
}

/// Ordered playlist navigation is keyed by PlaylistItem.id, not media UUID.
/// That distinction preserves intentional duplicate occurrences of a song or
/// image while a playlist is edited or played.
struct PlaylistPlaybackSequence: Sendable {
    let items: [PlaylistItem]

    init(items: [PlaylistItem]) {
        self.items = items.enumerated().sorted { lhs, rhs in
            if lhs.element.position != rhs.element.position {
                return lhs.element.position < rhs.element.position
            }
            return lhs.offset < rhs.offset
        }.map(\.element)
    }

    func firstAvailable(mediaIDs: Set<UUID>) -> PlaylistItem? {
        items.first { mediaIDs.contains($0.mediaItemID) }
    }

    func adjacent(
        to currentEntryID: UUID,
        direction: PlaylistPlaybackDirection,
        wrapping: Bool,
        availableMediaIDs: Set<UUID>
    ) -> PlaylistItem? {
        guard let currentIndex = items.firstIndex(where: { $0.id == currentEntryID }) else { return nil }
        let indexes: [Int]
        switch direction {
        case .forward:
            indexes = wrapping
                ? Array((currentIndex + 1)..<items.count) + Array(0..<currentIndex) + [currentIndex]
                : Array((currentIndex + 1)..<items.count)
        case .backward:
            indexes = wrapping
                ? Array((0..<currentIndex).reversed()) + Array((currentIndex..<items.count).reversed())
                : Array((0..<currentIndex).reversed())
        }
        return indexes.lazy.map { items[$0] }.first { availableMediaIDs.contains($0.mediaItemID) }
    }

    func imageEntries(availableItems: [UUID: MediaItem]) -> [PlaylistItem] {
        items.filter { availableItems[$0.mediaItemID]?.playbackKind == .image }
    }
}

/// Tracks a shuffled playlist by occurrence ID. Repeated media references are
/// distinct entries, and previous/next walks the same history rather than
/// generating a fresh random choice after each command.
struct PlaylistShuffleTraversal: Sendable, Equatable {
    private(set) var currentEntryID: UUID?
    private(set) var previousEntries: [UUID] = []
    private(set) var upcomingEntries: [UUID] = []

    init(currentEntryID: UUID?, availableEntryIDs: [UUID], shuffledEntryIDs: [UUID]) {
        let available = Self.unique(availableEntryIDs)
        let availableSet = Set(available)
        self.currentEntryID = currentEntryID.flatMap { availableSet.contains($0) ? $0 : nil }
        let current = self.currentEntryID
        let shuffled = Self.unique(shuffledEntryIDs).filter { availableSet.contains($0) && $0 != current }
        let shuffledSet = Set(shuffled)
        upcomingEntries = shuffled + available.filter { $0 != current && !shuffledSet.contains($0) }
    }

    mutating func advance(
        repeatMode: RepeatMode,
        availableEntryIDs: [UUID],
        nextCycleOrder: [UUID]
    ) -> UUID? {
        let available = Self.unique(availableEntryIDs)
        let availableSet = Set(available)
        previousEntries.removeAll { !availableSet.contains($0) }
        upcomingEntries.removeAll { !availableSet.contains($0) }
        if let currentEntryID, !availableSet.contains(currentEntryID) {
            self.currentEntryID = nil
        }

        let next: UUID
        if !upcomingEntries.isEmpty {
            next = upcomingEntries.removeFirst()
        } else if repeatMode == .all {
            var cycle = Self.unique(nextCycleOrder + available).filter { availableSet.contains($0) }
            if let currentEntryID, cycle.count > 1, cycle.first == currentEntryID {
                let first = cycle.removeFirst()
                cycle.append(first)
            }
            guard let first = cycle.first else { return nil }
            next = first
            upcomingEntries = Array(cycle.dropFirst())
        } else {
            return nil
        }

        if let currentEntryID {
            previousEntries.append(currentEntryID)
            // Keep enough history for one complete playlist traversal. Repeated
            // visits across repeat-all cycles do not grow memory indefinitely.
            if previousEntries.count > available.count {
                previousEntries.removeFirst(previousEntries.count - available.count)
            }
        }
        currentEntryID = next
        return next
    }

    mutating func previous(availableEntryIDs: [UUID]) -> UUID? {
        let available = Set(availableEntryIDs)
        while let previous = previousEntries.popLast() {
            guard available.contains(previous) else { continue }
            if let currentEntryID, available.contains(currentEntryID) {
                upcomingEntries.insert(currentEntryID, at: 0)
            }
            currentEntryID = previous
            return previous
        }
        return nil
    }

    /// Keeps the current history/order where possible, removes unavailable or
    /// deleted occurrences, and appends newly available entries in caller order.
    mutating func reconcile(availableEntryIDs: [UUID], appendedOrder: [UUID]) {
        let available = Self.unique(availableEntryIDs)
        let availableSet = Set(available)
        previousEntries.removeAll { !availableSet.contains($0) }
        upcomingEntries.removeAll { !availableSet.contains($0) }
        if let currentEntryID, !availableSet.contains(currentEntryID) {
            self.currentEntryID = nil
        }

        let known = Set(previousEntries + (currentEntryID.map { [$0] } ?? []) + upcomingEntries)
        let additions = Self.unique(appendedOrder).filter { availableSet.contains($0) && !known.contains($0) }
        let remaining = available.filter { !known.contains($0) && !additions.contains($0) }
        upcomingEntries.append(contentsOf: additions + remaining)
    }

    private static func unique(_ ids: [UUID]) -> [UUID] {
        var seen = Set<UUID>()
        return ids.filter { seen.insert($0).inserted }
    }
}
