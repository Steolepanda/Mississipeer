import Foundation

struct BookmarkResolution: Sendable {
    var URL: URL
    var isStale: Bool
}

protocol SecurityScopedBookmarkCoding: Sendable {
    func makeBookmark(for URL: URL) throws -> Data
    func resolve(_ bookmark: Data, fallbackURL: URL?) throws -> BookmarkResolution
    func startAccessing(_ URL: URL) -> Bool
    func stopAccessing(_ URL: URL)
}

struct SystemSecurityScopedBookmarkCoder: SecurityScopedBookmarkCoding {
    func makeBookmark(for URL: URL) throws -> Data {
        #if os(macOS)
        return try URL.bookmarkData(
            options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess],
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        )
        #else
        // A folder inside the app container needs no scope; its stored path is
        // rebased onto the current container on load (DEC-0021). A folder from
        // the Files app (iCloud Drive, another app, an external drive) keeps an
        // iOS bookmark so access survives relaunch.
        if Self.isInsideCurrentContainer(URL) { return Data() }
        return try URL.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
        #endif
    }

    func resolve(_ bookmark: Data, fallbackURL: URL?) throws -> BookmarkResolution {
        #if os(macOS)
        var isStale = false
        let URL = try URL(
            resolvingBookmarkData: bookmark,
            options: [.withSecurityScope],
            relativeTo: nil,
            bookmarkDataIsStale: &isStale
        )
        return BookmarkResolution(URL: URL, isStale: isStale)
        #else
        if bookmark.isEmpty {
            guard let fallbackURL = ApplicationContainerPath.rebasedForCurrentContainer(fallbackURL) else {
                throw LibraryAccessError.missingLocation
            }
            return BookmarkResolution(URL: fallbackURL, isStale: false)
        }
        var isStale = false
        let URL = try URL(resolvingBookmarkData: bookmark, options: [], relativeTo: nil, bookmarkDataIsStale: &isStale)
        return BookmarkResolution(URL: URL, isStale: isStale)
        #endif
    }

    func startAccessing(_ URL: URL) -> Bool {
        #if os(macOS)
        return URL.startAccessingSecurityScopedResource()
        #else
        if Self.isInsideCurrentContainer(URL) { return true }
        return URL.startAccessingSecurityScopedResource()
        #endif
    }

    func stopAccessing(_ URL: URL) {
        #if os(macOS)
        URL.stopAccessingSecurityScopedResource()
        #else
        guard !Self.isInsideCurrentContainer(URL) else { return }
        URL.stopAccessingSecurityScopedResource()
        #endif
    }

    #if os(iOS)
    private static func isInsideCurrentContainer(_ URL: URL) -> Bool {
        guard let home = ApplicationContainerPath.currentHome,
              let target = ApplicationContainerPath.containerComponents(of: home),
              let source = ApplicationContainerPath.containerComponents(of: URL) else { return false }
        return source.containerID == target.containerID
    }
    #endif
}

enum LibraryAccessError: LocalizedError {
    case missingBookmark
    case missingLocation
    case accessDenied

    var errorDescription: String? {
        switch self {
        case .missingBookmark: "The folder permission is missing. Choose the folder again."
        case .missingLocation: "The selected folder could not be found."
        case .accessDenied: "Mississipeer no longer has permission to read this folder."
        }
    }
}

actor SecurityScopedLibraryAccess {
    private struct ActiveAccess {
        var URL: URL
        var count: Int
        var needsStop: Bool
    }

    private let coder: any SecurityScopedBookmarkCoding
    private var libraries: [UUID: Library] = [:]
    private var activeAccess: [UUID: ActiveAccess] = [:]

    init(coder: any SecurityScopedBookmarkCoding = SystemSecurityScopedBookmarkCoder()) {
        self.coder = coder
    }

    func bookmark(for URL: URL) throws -> Data {
        let didStart = coder.startAccessing(URL)
        defer { if didStart { coder.stopAccessing(URL) } }
        return try coder.makeBookmark(for: URL)
    }

    func register(_ library: Library) throws -> Library {
        var resolvedLibrary = library
        if library.source == .localFolder {
            guard let bookmark = library.securityScopedBookmark else {
                throw LibraryAccessError.missingBookmark
            }
            let resolution = try coder.resolve(bookmark, fallbackURL: library.rootURL)
            resolvedLibrary.rootURL = resolution.URL
            if resolution.isStale {
                let didStart = coder.startAccessing(resolution.URL)
                defer { if didStart { coder.stopAccessing(resolution.URL) } }
                resolvedLibrary.securityScopedBookmark = try coder.makeBookmark(for: resolution.URL)
            }
        }
        libraries[library.id] = resolvedLibrary
        return resolvedLibrary
    }

    func acquire(libraryID: UUID) throws -> URL {
        if var active = activeAccess[libraryID] {
            active.count += 1
            activeAccess[libraryID] = active
            return active.URL
        }
        guard let library = libraries[libraryID], let URL = library.rootURL else {
            throw LibraryAccessError.missingLocation
        }
        let needsScope = library.source == .localFolder
        let didStart = needsScope ? coder.startAccessing(URL) : false
        if needsScope && !didStart { throw LibraryAccessError.accessDenied }
        activeAccess[libraryID] = ActiveAccess(URL: URL, count: 1, needsStop: didStart)
        return URL
    }

    func release(libraryID: UUID) {
        guard var active = activeAccess[libraryID] else { return }
        active.count -= 1
        if active.count > 0 {
            activeAccess[libraryID] = active
        } else {
            if active.needsStop { coder.stopAccessing(active.URL) }
            activeAccess.removeValue(forKey: libraryID)
        }
    }

    func unregister(libraryID: UUID) {
        if let active = activeAccess.removeValue(forKey: libraryID), active.needsStop {
            coder.stopAccessing(active.URL)
        }
        libraries.removeValue(forKey: libraryID)
    }
}
