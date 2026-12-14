import Foundation

protocol LibraryFileMonitoring: AnyObject, Sendable {
    func setChangeHandler(_ handler: @escaping @Sendable (Set<UUID>) -> Void)
    func update(roots: [UUID: URL])
    func stop()
}

#if os(macOS)
import CoreServices

final class FSEventsLibraryFileMonitor: LibraryFileMonitoring, @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.steolepanda.mississipeer.library-monitor")
    private var stream: FSEventStreamRef?
    private var roots: [UUID: URL] = [:]
    private var handler: (@Sendable (Set<UUID>) -> Void)?
    private var pendingLibraryIDs: Set<UUID> = []
    private var debounceWorkItem: DispatchWorkItem?

    func setChangeHandler(_ handler: @escaping @Sendable (Set<UUID>) -> Void) {
        queue.async { self.handler = handler }
    }

    func update(roots: [UUID: URL]) {
        queue.async {
            self.roots = roots
            self.restartStream()
        }
    }

    func stop() {
        queue.sync {
            stopStream()
            debounceWorkItem?.cancel()
            debounceWorkItem = nil
            pendingLibraryIDs.removeAll()
        }
    }

    deinit {
        stopStream()
    }

    private func restartStream() {
        stopStream()
        guard !roots.isEmpty else { return }

        var context = FSEventStreamContext(
            version: 0,
            info: Unmanaged.passUnretained(self).toOpaque(),
            retain: nil,
            release: nil,
            copyDescription: nil
        )
        let paths = roots.values.map(\.path) as CFArray
        let flags = FSEventStreamCreateFlags(
            kFSEventStreamCreateFlagUseCFTypes |
            kFSEventStreamCreateFlagFileEvents |
            kFSEventStreamCreateFlagWatchRoot |
            kFSEventStreamCreateFlagIgnoreSelf
        )
        stream = FSEventStreamCreate(
            nil,
            { _, info, count, eventPaths, _, _ in
                guard let info else { return }
                let monitor = Unmanaged<FSEventsLibraryFileMonitor>.fromOpaque(info).takeUnretainedValue()
                let array = unsafeBitCast(eventPaths, to: NSArray.self) as? [String] ?? []
                monitor.receive(paths: Array(array.prefix(count)))
            },
            &context,
            paths,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            1.0,
            flags
        )
        if let stream {
            FSEventStreamSetDispatchQueue(stream, queue)
            FSEventStreamStart(stream)
        }
    }

    private func receive(paths: [String]) {
        pendingLibraryIDs.formUnion(Self.libraryIDs(for: paths, roots: roots))
        guard !pendingLibraryIDs.isEmpty else { return }
        debounceWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            let changed = pendingLibraryIDs
            pendingLibraryIDs.removeAll()
            handler?(changed)
        }
        debounceWorkItem = work
        queue.asyncAfter(deadline: .now() + 1, execute: work)
    }

    static func libraryIDs(for paths: [String], roots: [UUID: URL]) -> Set<UUID> {
        var result: Set<UUID> = []
        for path in paths {
            for (id, root) in roots where path == root.path || path.hasPrefix(root.path + "/") {
                result.insert(id)
            }
        }
        return result
    }

    private func stopStream() {
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        self.stream = nil
    }
}

typealias PlatformLibraryFileMonitor = FSEventsLibraryFileMonitor
#else
/// iOS has no FSEvents. Managed folders change only through the embedded
/// engine, so `SyncthingCoordinator` rescans a library when its folder finishes
/// pulling (`SyncthingLibraryRescanTrigger`) instead of watching the files.
final class NoopLibraryFileMonitor: LibraryFileMonitoring, @unchecked Sendable {
    func setChangeHandler(_ handler: @escaping @Sendable (Set<UUID>) -> Void) { _ = handler }
    func update(roots: [UUID: URL]) { _ = roots }
    func stop() {}
}

typealias PlatformLibraryFileMonitor = NoopLibraryFileMonitor
#endif
