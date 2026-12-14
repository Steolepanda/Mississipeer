import Foundation
import UniformTypeIdentifiers

/// Where an item's contents are (DEC-0015 asks for a clear state on every item).
enum FolderItemAvailability: Hashable, Sendable {
    /// On this device.
    case local
    /// Bytes are arriving now.
    case downloading
    /// Chosen, or in a folder that downloads everything, and waiting its turn.
    case queued
    /// Chosen, but no connected device has it.
    case waitingForDevice
    /// Only on other devices; nothing downloads until it is chosen.
    case onlineOnly

    /// Wanted on this device and not here yet.
    var isPending: Bool { self == .downloading || self == .queued || self == .waitingForDevice }

    /// Sort order for a status column: here, arriving, queued, waiting, online only.
    var rank: Int {
        switch self {
        case .local: 0
        case .downloading: 1
        case .queued: 2
        case .waitingForDevice: 3
        case .onlineOnly: 4
        }
    }
}

struct FolderBrowserEntry: Identifiable, Hashable, Sendable {
    var url: URL
    var name: String
    var isDirectory: Bool
    var byteCount: Int64
    var modifiedAt: Date?
    var availability: FolderItemAvailability = .local
    /// When the file was created on this device; nil for items not here yet,
    /// which sort by their modification date instead.
    var createdAt: Date?
    /// Finder color tags on this device's copy, in Finder's order (DEC-0044).
    var tagColors: [FinderTagColor] = []

    var id: URL { url }
    var isLocal: Bool { availability == .local }
}

enum FolderBrowserListingError: LocalizedError, Equatable {
    case outsideFolder

    var errorDescription: String? { "This location is outside the shared folder." }
}

/// Reads one level of a synced folder for display. It only ever reads. Hidden
/// items are left out, which covers Syncthing's own `.stfolder`, `.stignore`,
/// `.stversions` and in-progress `.syncthing.*.tmp` files. Symbolic links are left
/// out too: a peer can sync one, and following it could open files outside the
/// folder.
enum FolderBrowserListing {
    /// How long a browser waits for a syncing folder to settle before listing
    /// it again. The same 1 s as the library file monitor's debounce (DEC-0038).
    static let refreshCoalescing: Duration = .seconds(1)

    static func entries(in directory: URL, root: URL) throws -> [FolderBrowserEntry] {
        let rootPath = comparablePath(root)
        let directoryPath = comparablePath(directory)
        guard directoryPath == rootPath || directoryPath.hasPrefix(rootPath + "/") else {
            throw FolderBrowserListingError.outsideFolder
        }
        let keys: Set<URLResourceKey> = [
            .isDirectoryKey, .isPackageKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey, .creationDateKey
        ]
        let contents = try FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: Array(keys),
            options: [.skipsHiddenFiles]
        )
        return contents.compactMap { url -> FolderBrowserEntry? in
            guard let values = try? url.resourceValues(forKeys: keys), values.isSymbolicLink != true else { return nil }
            // A package (an .rtfd, .pages or .app bundle) is one document to the
            // user, so it is listed and opened as a file with its total size.
            let isPackage = values.isDirectory == true && Self.isPackage(url, flag: values.isPackage)
            return FolderBrowserEntry(
                url: url,
                name: url.lastPathComponent,
                isDirectory: values.isDirectory == true && !isPackage,
                byteCount: isPackage ? summary(of: url, packagesAsFiles: false).byteCount : Int64(values.fileSize ?? 0),
                modifiedAt: values.contentModificationDate,
                createdAt: values.creationDate,
                tagColors: FinderTags.colors(of: url)
            )
        }
        .sorted { lhs, rhs in
            if lhs.isDirectory != rhs.isDirectory { return lhs.isDirectory }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }
}

/// Totals for a subfolder, shown under its name in the browser.
struct FolderBrowserSummary: Hashable, Sendable {
    var byteCount: Int64 = 0
    var fileCount = 0
}

enum FolderBrowserSort: String, CaseIterable, Identifiable, Sendable {
    case name, modified, created, size

    var id: Self { self }

    var label: String {
        switch self {
        case .name: "Name"
        case .modified: "Date Modified"
        case .created: "Date Created"
        case .size: "Size"
        }
    }
}

/// Which entries the browser shows. Media filters keep subfolders visible so you
/// can still open them.
enum FolderBrowserFilter: String, CaseIterable, Identifiable, Sendable {
    case all, folders, audio, video, images, documents

    var id: Self { self }

    var label: String {
        switch self {
        case .all: "All Items"
        case .folders: "Folders Only"
        case .audio: "Audio"
        case .video: "Video"
        case .images: "Images"
        case .documents: "Documents"
        }
    }

    var symbolName: String {
        switch self {
        case .all: "square.grid.2x2"
        case .folders: "folder"
        case .audio: "music.note"
        case .video: "film"
        case .images: "photo"
        case .documents: "doc"
        }
    }
}

enum FolderBrowserFileKind: Sendable {
    case audio, video, image, pdf, document

    /// The format registry decides first (DEC-0036), so containers only FFmpeg
    /// opens, and media no handler plays yet, still list as audio or video.
    init(url: URL) {
        switch MediaFormatRegistry.standard.kind(of: url) {
        case .audio: self = .audio; return
        case .video: self = .video; return
        case .image: self = .image; return
        case .pdf: self = .pdf; return
        case .model, .document: self = .document; return
        case nil: break
        }
        guard let type = UTType(filenameExtension: url.pathExtension) else { self = .document; return }
        if type.conforms(to: .audio) { self = .audio }
        else if type.conforms(to: .movie) || type.conforms(to: .video) { self = .video }
        else if type.conforms(to: .image) { self = .image }
        else if type.conforms(to: .pdf) { self = .pdf }
        else { self = .document }
    }
}

extension FolderBrowserListing {
    /// The indexed Media item for a file in a browsed folder, so the browser can
    /// open it in the player (with its resume position and picture in picture)
    /// rather than Quick Look. Paths are compared after resolving symbolic links,
    /// because the app container's path can be reached through `/private`.
    static func mediaItem(at url: URL, in items: [MediaItem]) -> MediaItem? {
        let path = comparablePath(url)
        return items.first { item in
            guard let localURL = item.localURL, localURL.isFileURL else { return false }
            return comparablePath(localURL) == path
        }
    }

    /// The folder-relative path of `url` ("" for the root), as Syncthing names it.
    /// "" also for a location outside the root, which callers treat as the root
    /// or reject; it never names another folder's file.
    static func relativePath(of url: URL, root: URL) -> String {
        let rootPath = comparablePath(root)
        let path = comparablePath(url)
        guard path == rootPath || path.hasPrefix(rootPath == "/" ? "/" : rootPath + "/") else { return "" }
        return path.dropFirst(rootPath.count).split(separator: "/").joined(separator: "/")
    }

    /// A path for comparing two locations. Foundation drops a leading `/private`
    /// only from paths that exist, and on iPhone and iPad the app container is
    /// `/private/var/…`, reached as `/var/…`. A subfolder that is still only on
    /// other devices does not exist here yet, so without this its path kept
    /// `/private` while the root's lost it: the subfolder then read as the root
    /// and its files had no valid path to download.
    static func comparablePath(_ url: URL) -> String {
        let path = url.standardizedFileURL.resolvingSymlinksInPath().path
        for prefix in ["/private/var/", "/private/tmp/"] where path.hasPrefix(prefix) {
            return String(path.dropFirst("/private".count))
        }
        return path
    }

    /// Adds the items other devices have that are not on this device: online
    /// only, or downloading, queued or waiting for a device when they are wanted.
    /// Local entries win on a name clash. With no remote listing (sync off, or
    /// the folder not readable) only local items show.
    static func merged(
        local: [FolderBrowserEntry],
        remote: [RemoteFolderEntry]?,
        directory: URL,
        isSelective: Bool,
        selectedPaths: [String],
        onlineOnlyPaths: [String] = []
    ) -> [FolderBrowserEntry] {
        guard let remote else { return local }
        let localNames = Set(local.map(\.name))
        let missing = remote.filter { !localNames.contains($0.name) && !$0.name.hasPrefix(".") }.map { item in
            let wanted = !isSelective
                || SelectiveIgnorePatterns.isSelected(item.relativePath, selected: selectedPaths, onlineOnly: onlineOnlyPaths)
                || (item.isDirectory && selectedPaths.contains { $0.hasPrefix(item.relativePath + "/") })
            let availability: FolderItemAvailability = switch (wanted, item.transfer) {
            case (false, _): .onlineOnly
            case (true, .downloading): .downloading
            case (true, .waitingForDevice): .waitingForDevice
            case (true, .queued), (true, nil): .queued
            }
            return FolderBrowserEntry(
                url: directory.appendingPathComponent(item.name, isDirectory: item.isDirectory),
                name: item.name,
                isDirectory: item.isDirectory,
                byteCount: item.byteCount,
                modifiedAt: item.modifiedAt,
                availability: availability
            )
        }
        return local + missing
    }

    /// Whether a selective folder still has something to choose at `relativePath`:
    /// true unless it, or a directory above it, is already chosen with nothing
    /// inside made online only.
    static func canChoose(
        _ relativePath: String, isSelective: Bool, selectedPaths: [String], onlineOnlyPaths: [String] = []
    ) -> Bool {
        guard isSelective, !relativePath.isEmpty else { return false }
        return !SelectiveIgnorePatterns.isSelected(relativePath, selected: selectedPaths, onlineOnly: onlineOnlyPaths)
            || SelectiveIgnorePatterns.hasOnlineOnlyInside(relativePath, onlineOnly: onlineOnlyPaths)
    }

    /// Whether "Remove Download" applies at `relativePath`: a selective folder
    /// this device receives into, and an item chosen for download, or a
    /// directory with something chosen inside (DEC-0032). Removing a chosen item
    /// that has not arrived just stops its download.
    static func canRemoveDownload(
        _ relativePath: String, mode: SyncFolderMode, isSelective: Bool,
        selectedPaths: [String], onlineOnlyPaths: [String]
    ) -> Bool {
        guard isSelective, mode != .sendOnly, !relativePath.isEmpty else { return false }
        return SelectiveIgnorePatterns.isSelected(relativePath, selected: selectedPaths, onlineOnly: onlineOnlyPaths)
            || selectedPaths.contains { $0.hasPrefix(relativePath + "/") }
    }

    /// Whether a directory is a document package. The system flag is used where it
    /// is set; otherwise the extension's declared type decides, which covers iOS,
    /// where Launch Services may not know the package types.
    static func isPackage(_ url: URL, flag: Bool?) -> Bool {
        if flag == true { return true }
        guard !url.pathExtension.isEmpty, let type = UTType(filenameExtension: url.pathExtension, conformingTo: .item) else { return false }
        return type.conforms(to: .package)
    }

    /// Recursive size and file count of one subfolder, with the same rules as a
    /// listing: hidden items and symbolic links are skipped. It stops early when
    /// the calling task is cancelled.
    static func summary(of directory: URL) -> FolderBrowserSummary {
        summary(of: directory, packagesAsFiles: true)
    }

    /// With `packagesAsFiles`, a package inside counts as one file of its total size.
    private static func summary(of directory: URL, packagesAsFiles: Bool) -> FolderBrowserSummary {
        let keys: [URLResourceKey] = [.isRegularFileKey, .isDirectoryKey, .isPackageKey, .isSymbolicLinkKey, .fileSizeKey]
        guard let enumerator = FileManager.default.enumerator(
            at: directory,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles]
        ) else { return FolderBrowserSummary() }
        var summary = FolderBrowserSummary()
        for case let url as URL in enumerator {
            if Task.isCancelled { break }
            guard let values = try? url.resourceValues(forKeys: Set(keys)),
                  values.isSymbolicLink != true else { continue }
            if packagesAsFiles, values.isDirectory == true, isPackage(url, flag: values.isPackage) {
                enumerator.skipDescendants()
                summary.fileCount += 1
                summary.byteCount += Self.summary(of: url, packagesAsFiles: false).byteCount
                continue
            }
            guard values.isRegularFile == true else { continue }
            summary.fileCount += 1
            summary.byteCount += Int64(values.fileSize ?? 0)
        }
        return summary
    }

    /// Filters and sorts one level for display. Folders always come first, as in
    /// a file manager; sizes of folders use their summaries once known.
    static func arranged(
        _ entries: [FolderBrowserEntry],
        sort: FolderBrowserSort,
        ascending: Bool,
        filter: FolderBrowserFilter,
        downloadedOnly: Bool = false,
        tags: Set<FinderTagColor> = [],
        summaries: [URL: FolderBrowserSummary] = [:]
    ) -> [FolderBrowserEntry] {
        let visible = entries.filter { entry in
            // Downloaded only: what is on this device, subfolders included, so
            // downloads deeper down can still be reached.
            if downloadedOnly, !entry.isLocal { return false }
            // Tags pick files and folders alike: an item shows if it carries any
            // chosen color. Unlike the kind chips, an untagged subfolder is hidden.
            if !tags.isEmpty, !entry.tagColors.contains(where: tags.contains) { return false }
            if entry.isDirectory { return true }
            switch filter {
            case .all: return true
            case .folders: return false
            case .audio: return FolderBrowserFileKind(url: entry.url) == .audio
            case .video: return FolderBrowserFileKind(url: entry.url) == .video
            case .images: return FolderBrowserFileKind(url: entry.url) == .image
            case .documents:
                let kind = FolderBrowserFileKind(url: entry.url)
                return kind == .pdf || kind == .document
            }
        }
        func size(_ entry: FolderBrowserEntry) -> Int64 {
            entry.isDirectory ? (summaries[entry.url]?.byteCount ?? 0) : entry.byteCount
        }
        func byName(_ lhs: FolderBrowserEntry, _ rhs: FolderBrowserEntry) -> Bool {
            lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
        return visible.sorted { lhs, rhs in
            if lhs.isDirectory != rhs.isDirectory { return lhs.isDirectory }
            switch sort {
            case .name:
                if lhs.name.localizedStandardCompare(rhs.name) == .orderedSame { return false }
                return ascending ? byName(lhs, rhs) : byName(rhs, lhs)
            case .modified:
                let left = lhs.modifiedAt ?? .distantPast, right = rhs.modifiedAt ?? .distantPast
                if left == right { return byName(lhs, rhs) }
                return ascending ? left < right : left > right
            case .created:
                let left = lhs.createdAt ?? lhs.modifiedAt ?? .distantPast
                let right = rhs.createdAt ?? rhs.modifiedAt ?? .distantPast
                if left == right { return byName(lhs, rhs) }
                return ascending ? left < right : left > right
            case .size:
                let left = size(lhs), right = size(rhs)
                if left == right { return byName(lhs, rhs) }
                return ascending ? left < right : left > right
            }
        }
    }

    /// Merges, filters, sorts and searches one level in a single pass that has
    /// no UI state, so the iPhone/iPad browser runs it off the main thread: a
    /// large folder sorted on the main thread stalled scrolling each time a
    /// swipe chose a download.
    static func arrangement(
        local: [FolderBrowserEntry],
        remote: [RemoteFolderEntry]?,
        directory: URL,
        isSelective: Bool,
        selectedPaths: [String],
        onlineOnlyPaths: [String],
        sort: FolderBrowserSort,
        ascending: Bool,
        filter: FolderBrowserFilter,
        downloadedOnly: Bool,
        tags: Set<FinderTagColor> = [],
        summaries: [URL: FolderBrowserSummary],
        query: String
    ) -> FolderBrowserArrangement {
        let all = merged(
            local: local, remote: remote, directory: directory,
            isSelective: isSelective, selectedPaths: selectedPaths, onlineOnlyPaths: onlineOnlyPaths
        )
        var shown = arranged(all, sort: sort, ascending: ascending, filter: filter, downloadedOnly: downloadedOnly, tags: tags, summaries: summaries)
        let query = query.trimmingCharacters(in: .whitespaces)
        if !query.isEmpty { shown = shown.filter { $0.name.localizedStandardContains(query) } }
        return FolderBrowserArrangement(all: all, shown: shown)
    }

    /// The tag colors used at one level, in Finder's sidebar order, for the
    /// filter chips.
    static func tagColors(in entries: [FolderBrowserEntry]) -> [FinderTagColor] {
        var used = Set<FinderTagColor>()
        for entry in entries { used.formUnion(entry.tagColors) }
        return FinderTagColor.finderOrder.filter(used.contains)
    }

    /// The folders from the shared folder's root down to `directory`, root first.
    static func ancestry(of directory: URL, root: URL) -> [URL] {
        let relative = relativePath(of: directory, root: root).split(separator: "/")
        var url = root
        var result = [root]
        for component in relative {
            url.appendPathComponent(String(component), isDirectory: true)
            result.append(url)
        }
        return result
    }
}

/// One arranged level: every item, and the rows left after filters and search.
struct FolderBrowserArrangement: Sendable {
    var all: [FolderBrowserEntry]
    var shown: [FolderBrowserEntry]
}

/// Plain-text pieces of a folder row, kept testable.
enum FolderRowText {
    static func peers(_ counts: SyncFolderPeerCounts) -> String {
        counts.total == 0 ? "No peers" : "Peers: \(counts.total)"
    }

    /// "a red tag", "a red or blue tag": the chosen tag colors in Finder's order.
    static func tagNames(_ tags: Set<FinderTagColor>) -> String {
        let names = FinderTagColor.finderOrder.filter(tags.contains).map { $0.name.lowercased() }
        guard let last = names.last else { return "a tag" }
        let joined = names.count == 1 ? last : names.dropLast().joined(separator: ", ") + " or " + last
        return "a \(joined) tag"
    }

    /// A folder that only receives downloads; one that only sends uploads.
    static func progressArrow(_ mode: SyncFolderMode) -> String {
        mode == .sendOnly ? "↑" : "↓"
    }
}

/// The colors Finder shows for an item's tags (DEC-0044). Finder keeps tags in
/// the `com.apple.metadata:_kMDItemUserTags` extended attribute as a property
/// list of "Name\nN" strings, where N is the color: 1 gray, 2 green, 3 purple,
/// 4 blue, 5 yellow, 6 red, 7 orange. A tag with no color is left out. Read
/// directly so iPhone and iPad, which have no Finder tag API, use the same code.
enum FinderTagColor: Int, Hashable, Sendable, CaseIterable {
    case gray = 1, green, purple, blue, yellow, red, orange

    var name: String {
        switch self {
        case .gray: "Gray"
        case .green: "Green"
        case .purple: "Purple"
        case .blue: "Blue"
        case .yellow: "Yellow"
        case .red: "Red"
        case .orange: "Orange"
        }
    }

    /// The order of Finder's sidebar Tags section.
    static let finderOrder: [FinderTagColor] = [.red, .orange, .yellow, .green, .blue, .purple, .gray]
}

enum FinderTags {
    static let attributeName = "com.apple.metadata:_kMDItemUserTags"
    /// Tag lists are tiny; anything larger is not read.
    static let maximumAttributeSize = 64 * 1024

    static func colors(of url: URL) -> [FinderTagColor] {
        let size = getxattr(url.path, attributeName, nil, 0, 0, XATTR_NOFOLLOW)
        guard size > 0, size <= maximumAttributeSize else { return [] }
        var data = Data(count: size)
        let read = data.withUnsafeMutableBytes { buffer in
            getxattr(url.path, attributeName, buffer.baseAddress, size, 0, XATTR_NOFOLLOW)
        }
        guard read == size else { return [] }
        return colors(fromAttribute: data)
    }

    static func colors(fromAttribute data: Data) -> [FinderTagColor] {
        guard let tags = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String] else { return [] }
        var result: [FinderTagColor] = []
        for tag in tags {
            guard let newline = tag.lastIndex(of: "\n"),
                  let number = Int(tag[tag.index(after: newline)...]),
                  let color = FinderTagColor(rawValue: number),
                  !result.contains(color) else { continue }
            result.append(color)
        }
        return result
    }
}
