#if os(macOS)
import Foundation
import UniformTypeIdentifiers

/// Folders dragged in from Finder.
enum FolderDrop {
    static func hasFiles(_ providers: [NSItemProvider]) -> Bool {
        providers.contains { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }
    }

    /// The folders among what was dropped, in order; files are left out.
    static func folders(from providers: [NSItemProvider]) async -> [URL] {
        let found = await urls(from: providers)
        return await Task.detached(priority: .userInitiated) { found.filter(FolderImportScan.isFolder) }.value
    }

    /// A Mississipeer export file among what was dropped (DEC-0051).
    static func exportFile(from providers: [NSItemProvider]) async -> URL? {
        await urls(from: providers).first { $0.pathExtension.lowercased() == FolderExportFile.fileExtension }
    }

    private static func urls(from providers: [NSItemProvider]) async -> [URL] {
        var urls: [URL] = []
        for provider in providers where provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            let url: URL? = await withCheckedContinuation { continuation in
                _ = provider.loadObject(ofClass: URL.self) { url, _ in continuation.resume(returning: url) }
            }
            if let url { urls.append(url) }
        }
        return urls
    }
}

/// A row of the Add Folders sheet (DEC-0048).
struct FolderImportCandidate: Hashable, Identifiable, Sendable {
    var url: URL
    var isProject = false
    /// Folders inside, when this one only holds several projects.
    var inner: [URL] = []
    /// Files next to those folders, which adding them one by one leaves out.
    var looseFiles = 0
    /// Why it cannot be added.
    var problem: String?
    var id: URL { url }
    var name: String { url.lastPathComponent }
}

/// What was dropped or chosen, looked at off the main thread. Reads only.
enum FolderImportScan {
    static func candidate(_ url: URL, synced: [URL]) -> FolderImportCandidate {
        let url = SyncPathValidator.canonical(url)
        var candidate = FolderImportCandidate(url: url)
        candidate.isProject = ProjectFolderRules.looksLikeProject(url)
        if candidate.isProject, !ProjectFolderRules.isProjectRoot(url) {
            let (folders, files) = contents(of: url)
            if folders.count > 1, folders.lazy.filter(ProjectFolderRules.looksLikeProject).prefix(2).count == 2 {
                candidate.inner = folders
                candidate.looseFiles = files
            }
        }
        do { try SyncPathValidator.validate(url, against: synced) } catch SyncConfigurationError.duplicateFolder {
            candidate.problem = "Already synced"
        } catch {
            candidate.problem = "Overlaps a synced folder"
        }
        return candidate
    }

    /// The rows for what was dropped. A place that only holds projects is
    /// opened into them, because an agent or a pause always holds a whole folder.
    static func rows(for urls: [URL], synced: [URL], opensContainers: Bool = true) -> [FolderImportCandidate] {
        var seen = Set<URL>()
        return urls.flatMap { url -> [FolderImportCandidate] in
            let row = candidate(url, synced: synced)
            guard opensContainers, !row.inner.isEmpty else { return [row] }
            return row.inner.map { candidate($0, synced: synced) }
        }.filter { seen.insert($0.url).inserted }
    }

    /// Two chosen folders where one is inside the other cannot both sync.
    static func overlaps(_ urls: [URL]) -> Bool {
        let paths = urls.map(\.path).sorted()
        return zip(paths, paths.dropFirst()).contains { $1.hasPrefix($0 + "/") }
            || paths.contains { path in paths.contains { $0 != path && $0.hasPrefix(path + "/") } }
    }

    static func isFolder(_ url: URL) -> Bool {
        let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
        return values?.isDirectory == true && values?.isPackage != true
    }

    private static func contents(of url: URL) -> (folders: [URL], files: Int) {
        let children = (try? FileManager.default.contentsOfDirectory(
            at: url, includingPropertiesForKeys: [.isDirectoryKey, .isPackageKey], options: [.skipsHiddenFiles]
        )) ?? []
        let folders = children.filter(isFolder).map(SyncPathValidator.canonical)
        // Finder's custom-icon file is not something the owner put there.
        let files = children.filter { !isFolder($0) && $0.lastPathComponent != "Icon\r" }.count
        return (folders.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }, files)
    }
}

/// Where offered folders go when they are accepted together (DEC-0048).
struct FolderAcceptPlan: Hashable, Identifiable, Sendable {
    var folder: PendingFolder
    var destination: URL
    /// The destination already holds files, which are used instead of downloaded.
    var hasExistingFiles: Bool
    var isProject: Bool
    var problem: String?
    var id: String { folder.id }

    static func plans(for folders: [PendingFolder], in parent: URL, synced: [URL]) -> [FolderAcceptPlan] {
        let parent = SyncPathValidator.canonical(parent)
        var taken = Set<String>()
        return folders.map { folder in
            // The exact name first: it is what finds a copy that is already here.
            let exact = parent.appendingPathComponent(folder.name, isDirectory: true)
            let usesExact = isPlainName(folder.name) && FileManager.default.fileExists(atPath: exact.path)
            let destination = SyncPathValidator.canonical(
                usesExact ? exact : parent.appendingPathComponent(ManagedFolderRoot.directoryName(for: folder.name), isDirectory: true)
            )
            var isDirectory: ObjCBool = false
            let exists = FileManager.default.fileExists(atPath: destination.path, isDirectory: &isDirectory)
            let contents = exists ? (try? FileManager.default.contentsOfDirectory(atPath: destination.path)) ?? [] : []
            var plan = FolderAcceptPlan(
                folder: folder, destination: destination,
                hasExistingFiles: contents.contains { $0 != ".DS_Store" && $0 != ProjectFolderRules.ignoreFileName },
                isProject: exists && ProjectFolderRules.looksLikeProject(destination)
            )
            if exists, !isDirectory.boolValue {
                plan.problem = "A file has this name"
            } else if destination.deletingLastPathComponent().path != parent.path {
                plan.problem = "The folder here is a link to another place"
            } else if !taken.insert(destination.path.lowercased()).inserted {
                plan.problem = "Another folder in this list has the same name"
            } else {
                do { try SyncPathValidator.validate(destination, against: synced) } catch { plan.problem = "Overlaps a synced folder" }
            }
            return plan
        }
    }

    /// One path component, exactly as the other device named it.
    private static func isPlainName(_ name: String) -> Bool {
        !name.isEmpty && !name.hasPrefix(".") && !name.contains("/")
            && !name.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
    }
}
#endif
