import Foundation

/// iOS moves an app's data container to a new
/// `…/Containers/Data/Application/<UUID>/` path on updates, reinstalls, and
/// restores, so an absolute URL saved by an earlier install no longer exists.
/// Stored file URLs are rebased onto the current container when they are read
/// (DEC-0021). macOS paths never match the pattern and pass through unchanged.
enum ApplicationContainerPath {
    private static let marker = ["Containers", "Data", "Application"]

    /// The current container home on iOS; `nil` on macOS, where stored paths
    /// are user-chosen and stable.
    static var currentHome: URL? {
        #if os(iOS)
        URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
        #else
        nil
        #endif
    }

    /// Splits a path into its container root identifier and the components
    /// that follow it, or returns `nil` when the path is not inside an iOS app
    /// data container.
    static func containerComponents(of url: URL) -> (containerID: UUID, relative: [String])? {
        guard url.isFileURL else { return nil }
        let components = url.standardizedFileURL.pathComponents
        guard components.count >= marker.count + 1 else { return nil }
        for index in 0...(components.count - marker.count - 1)
        where Array(components[index..<(index + marker.count)]) == marker {
            let identifierIndex = index + marker.count
            guard let identifier = UUID(uuidString: components[identifierIndex]) else { continue }
            return (identifier, Array(components[(identifierIndex + 1)...]))
        }
        return nil
    }

    static func rebase(_ url: URL, toContainerHome home: URL) -> URL {
        guard let source = containerComponents(of: url),
              let target = containerComponents(of: home),
              target.relative.isEmpty,
              source.containerID != target.containerID else { return url }
        var rebased = home.standardizedFileURL
        for (offset, component) in source.relative.enumerated() {
            let isLast = offset == source.relative.count - 1
            rebased.appendPathComponent(component, isDirectory: isLast ? url.hasDirectoryPath : true)
        }
        return rebased
    }

    static func rebasedForCurrentContainer(_ url: URL?) -> URL? {
        guard let url, let home = currentHome else { return url }
        return rebase(url, toContainerHome: home)
    }

    /// A location label that never exposes the opaque container path. Inside
    /// the container it reads "On this device › Documents/Music"; elsewhere on
    /// iOS only the folder name is shown. macOS keeps the full path.
    static func displayLabel(for url: URL?, home: URL? = currentHome) -> String? {
        guard let url else { return nil }
        guard let home else { return url.path }
        if let source = containerComponents(of: url),
           let target = containerComponents(of: home),
           source.containerID == target.containerID {
            return source.relative.isEmpty
                ? "On this device"
                : "On this device › " + source.relative.joined(separator: "/")
        }
        return url.lastPathComponent
    }
}
