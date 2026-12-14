import Darwin
import Foundation
import PeerSyncKit

/// Copies a Mac's Finder tags onto this device's copy of a file (DEC-0045).
///
/// Used on iPhone and iPad, where the engine scans no extended attributes. When
/// the engine finishes writing an item, the tag list is read from its record of
/// the newest version — the attributes the announcing Mac recorded — and set on
/// the local copy, or removed when that Mac recorded none. A record from a device
/// that does not scan attributes (another iPhone, or a Mac on an older version)
/// says nothing about tags, so the local copy is left as it is.
///
/// Only the tag attribute is ever written, only after it parses as a list of
/// tag strings, never through a symbolic link, and never outside the folder.
/// Writing an attribute changes neither the content nor the modification time,
/// and the engine there compares neither, so nothing is announced to peers.
enum FinderTagMirror {
    struct Item: Hashable, Sendable {
        var folderID: String
        var path: String
        var root: URL
    }

    enum Change: Equatable {
        case set(Data)
        case remove
    }

    /// Items the engine finished writing without an error, by engine folder ID
    /// and folder-relative path.
    static func finishedItems(in events: [SyncthingEventDTO]) -> [(folderID: String, path: String)] {
        events.compactMap { event in
            guard event.type == "ItemFinished",
                  case let .object(data)? = event.data,
                  case let .string(folder)? = data["folder"],
                  case let .string(item)? = data["item"],
                  case let .string(type)? = data["type"], type == "file" || type == "dir",
                  case let .string(action)? = data["action"], action == "update" || action == "metadata"
            else { return nil }
            if let error = data["error"], case .string = error { return nil }
            return (folder, item)
        }
    }

    /// What the local copy should carry, or nil to leave it alone.
    static func change(for record: SyncthingFileRecordDTO?) -> Change? {
        guard let record, record.deleted != true, record.ignored != true, record.invalid != true,
              let darwin = record.platform?.darwin else { return nil }
        guard let attribute = darwin.xattrs.first(where: { $0.name == FinderTagSync.attributeName }) else {
            return .remove
        }
        return isTagList(attribute.value) ? .set(attribute.value) : nil
    }

    /// The engine sends whatever value a peer announced; only a small property
    /// list of strings is accepted.
    static func isTagList(_ value: Data) -> Bool {
        guard !value.isEmpty, value.count + FinderTagSync.attributeName.utf8.count <= FinderTagSync.maximumEntrySize else {
            return false
        }
        return (try? PropertyListSerialization.propertyList(from: value, format: nil)) is [String]
    }

    static func mirror(_ item: Item, client: SyncthingRESTClient) async {
        guard let file = try? await client.fileInfo(folderID: item.folderID, relativePath: item.path),
              let change = change(for: file.global),
              let url = existingItemURL(item.path, under: item.root) else { return }
        try? apply(change, to: url)
    }

    static func apply(_ change: Change, to url: URL) throws {
        let name = FinderTagSync.attributeName
        let current = currentValue(at: url)
        switch change {
        case let .set(value):
            guard current != value else { return }
            let result = value.withUnsafeBytes { buffer in
                setxattr(url.path, name, buffer.baseAddress, buffer.count, 0, XATTR_NOFOLLOW)
            }
            if result != 0 { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        case .remove:
            guard current != nil else { return }
            if removexattr(url.path, name, XATTR_NOFOLLOW) != 0, errno != ENOATTR {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
        }
    }

    static func currentValue(at url: URL) -> Data? {
        let name = FinderTagSync.attributeName
        let size = getxattr(url.path, name, nil, 0, 0, XATTR_NOFOLLOW)
        guard size > 0 else { return nil }
        var data = Data(count: size)
        let read = data.withUnsafeMutableBytes { getxattr(url.path, name, $0.baseAddress, size, 0, XATTR_NOFOLLOW) }
        return read == size ? data : nil
    }

    /// An existing file or directory under the root, with no symbolic link in
    /// the root or in any component.
    static func existingItemURL(_ relativePath: String, under root: URL) -> URL? {
        guard SyncthingRelativePathSafety.isValid(relativePath), root.isFileURL else { return nil }
        let rootURL = root.standardizedFileURL
        guard fileType(rootURL.path) == S_IFDIR else { return nil }
        let canonicalRoot = rootURL.resolvingSymlinksInPath().path
        let rootPrefix = canonicalRoot.hasSuffix("/") ? canonicalRoot : canonicalRoot + "/"
        var candidate = rootURL
        let components = relativePath.split(separator: "/", omittingEmptySubsequences: false)
        for (index, component) in components.enumerated() {
            candidate.appendPathComponent(String(component))
            guard let type = fileType(candidate.path), type != S_IFLNK else { return nil }
            let isFinal = index == components.count - 1
            guard isFinal ? (type == S_IFREG || type == S_IFDIR) : type == S_IFDIR else { return nil }
            guard candidate.resolvingSymlinksInPath().path.hasPrefix(rootPrefix) else { return nil }
        }
        return candidate.standardizedFileURL
    }

    private static func fileType(_ path: String) -> mode_t? {
        var attributes = stat()
        guard lstat(path, &attributes) == 0 else { return nil }
        return attributes.st_mode & mode_t(S_IFMT)
    }
}

/// Reads the engine's `ItemFinished` events on a subscription of its own and
/// mirrors those items one at a time, off the coordinator, so a large download
/// never waits on one REST lookup per file. The coordinator's own subscription
/// leaves these events out on purpose: one per file would refresh everything
/// once per file (DEC-0044).
actor FinderTagMirrorQueue {
    static let eventTypes = ["ItemFinished"]

    private let client: SyncthingRESTClient
    private var cursor = 0
    private var lastMainEventID = 0
    private var pending: [FinderTagMirror.Item] = []
    private var queued = Set<FinderTagMirror.Item>()
    private var worker: Task<Void, Never>?

    init(client: SyncthingRESTClient) {
        self.client = client
    }

    /// Called whenever the coordinator's own subscription delivers events;
    /// reads this subscription without waiting. The engine keeps a subscription
    /// from its first request, so the first call starts it. A restarted engine
    /// numbers events from 1 again: when the coordinator's events go backwards,
    /// this cursor starts over too.
    func finishedItems(afterMainEvents mainEventIDs: [Int]) async -> [(folderID: String, path: String)] {
        if let first = mainEventIDs.min(), first < lastMainEventID { cursor = 0 }
        lastMainEventID = max(lastMainEventID, mainEventIDs.max() ?? 0)
        let since = cursor
        guard let events = try? await client.events(since: since, timeout: 0, types: Self.eventTypes) else { return [] }
        let fresh = events.filter { $0.id > since }
        cursor = max(cursor, fresh.map(\.id).max() ?? since)
        return FinderTagMirror.finishedItems(in: fresh)
    }

    func enqueue(_ items: [FinderTagMirror.Item]) {
        for item in items where queued.insert(item).inserted { pending.append(item) }
        guard worker == nil, !pending.isEmpty else { return }
        worker = Task { await self.drain() }
    }

    func waitUntilIdle() async {
        await worker?.value
    }

    private func drain() async {
        while !pending.isEmpty {
            let item = pending.removeFirst()
            queued.remove(item)
            await FinderTagMirror.mirror(item, client: client)
        }
        worker = nil
    }
}

extension SyncthingCoordinator {
    /// iPhone and iPad only: a Mac announces tags, this device copies them.
    /// The configuration is read only when something finished.
    func mirrorFinderTags(after events: [SyncthingEventDTO]) async {
        let finished = await finderTagMirror.finishedItems(afterMainEvents: events.map(\.id))
        guard !finished.isEmpty, let configuration = try? await configurationStore.load() else { return }
        var roots: [String: URL] = [:]
        for folder in configuration.folders where !folder.isControlFolder {
            if let url = folder.localURL { roots[folder.syncthingFolderID] = url }
        }
        let items = finished.compactMap { entry in
            roots[entry.folderID].map { FinderTagMirror.Item(folderID: entry.folderID, path: entry.path, root: $0) }
        }
        await finderTagMirror.enqueue(items)
    }
}
