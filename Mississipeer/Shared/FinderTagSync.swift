import Foundation

/// How Finder color tags reach other devices (DEC-0045).
///
/// On a Mac, a folder that can send scans one extended attribute, the tag list,
/// announces it with each version, and applies it from versions it receives.
/// Applying is required, not optional: a Mac that scanned but did not apply
/// would find its copy different from the version it just received and
/// announce a version without the tags, and two Macs would undo each other.
///
/// iPhone and iPad ask the engine for neither. The pinned engine, built for
/// iOS, keeps no attributes from a scan and applies none it receives (it would
/// remove the local tag list instead). They copy the tag list from the engine's
/// record of the newest version onto their own copy (`FinderTagMirror`), which
/// the engine does not compare there because it scans no attributes.
///
/// Shared so the helper's share enrollment writes the same folder options as
/// the app's reconcile; a whole-record PUT that left them out would turn them
/// off until the next reconcile.
enum FinderTagSync {
    static let attributeName = "com.apple.metadata:_kMDItemUserTags"
    /// Name plus value, in bytes, for the one permitted attribute and in total.
    /// A tag list is a small property list of strings; one this large holds
    /// dozens of tags. A larger list is not announced at all.
    static let maximumEntrySize = 4096

    /// Permit the tag list, deny every other name. The engine uses the first
    /// entry whose glob matches, so order matters.
    static let filterEntries: [(match: String, permit: Bool)] = [
        (attributeName, true),
        ("*", false)
    ]

    struct FolderOptions: Equatable, Sendable {
        var sendXattrs: Bool
        var syncXattrs: Bool
    }

    /// Only a Mac folder that can send scans and applies the attribute. A
    /// receive-only folder does neither: tagging a file there would otherwise
    /// count as a local change and offer **Revert Local Changes**.
    static func options(folderType: String) -> FolderOptions {
        #if os(macOS)
        let canSend = folderType == "sendreceive" || folderType == "sendonly"
        return FolderOptions(sendXattrs: canSend, syncXattrs: canSend)
        #else
        return FolderOptions(sendXattrs: false, syncXattrs: false)
        #endif
    }

    /// The folder record's attribute keys, as the engine's JSON names them.
    static func engineFields(folderType: String) -> [String: Any] {
        let options = options(folderType: folderType)
        return [
            "sendXattrs": options.sendXattrs,
            "syncXattrs": options.syncXattrs,
            "xattrFilter": [
                "entries": filterEntries.map { ["match": $0.match, "permit": $0.permit] as [String: Any] },
                "maxSingleEntrySize": maximumEntrySize,
                "maxTotalSize": maximumEntrySize
            ] as [String: Any]
        ]
    }
}
