import Foundation

/// Session queue. Shuffle visits each item once before a repeat-all cycle;
/// repeat-one applies to natural completion, not the explicit Next action.
struct PlaybackQueue {
    private(set) var catalogue: [UUID] = []
    private(set) var order: [UUID] = []
    private(set) var currentID: UUID?
    private(set) var isShuffled = false

    mutating func update(_ ids: [UUID]) {
        var seen = Set<UUID>()
        catalogue = ids.filter { seen.insert($0).inserted }
        if isShuffled {
            order = order.filter { catalogue.contains($0) }
            order += catalogue.filter { !order.contains($0) }.shuffled()
        } else { order = catalogue }
        if let currentID, !catalogue.contains(currentID) { self.currentID = nil }
    }
    mutating func select(_ id: UUID) {
        guard catalogue.contains(id) else { return }
        currentID = id
    }
    mutating func setShuffle(_ enabled: Bool) {
        isShuffled = enabled
        order = enabled ? catalogue.filter { $0 != currentID }.shuffled() : catalogue
        if enabled, let currentID { order.insert(currentID, at: 0) }
    }
    mutating func next(repeatMode: RepeatMode, atEnd: Bool) -> UUID? {
        guard !order.isEmpty else { return nil }
        if atEnd && repeatMode == .one { return currentID }
        guard let currentID, let index = order.firstIndex(of: currentID) else { return order.first }
        if index + 1 < order.count { return order[index + 1] }
        guard repeatMode == .all else { return nil }
        if isShuffled && order.count > 1 {
            order = catalogue.filter { $0 != currentID }.shuffled() + [currentID]
        }
        return order.first
    }
    func previous() -> UUID? {
        guard let currentID, let index = order.firstIndex(of: currentID), index > 0 else { return nil }
        return order[index - 1]
    }
}
