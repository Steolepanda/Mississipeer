import Foundation

/// Helpers for read-modify-write of the shared `configuration.json`.
///
/// The sync helper mirrors only part of the app's `SyncConfiguration`, so a
/// plain decode-mutate-encode silently deletes every top-level key the helper
/// does not model. That is not hypothetical: it erased
/// `pendingShareOperationErrors` on every admit, enroll, or revoke pass, which
/// reset the app's queued-share failure messages back to "Waiting".
///
/// This lives in `Shared/` because both the app and the helper compile it, and
/// because keeping it out of the helper's private scope makes it testable.
enum ConfigurationDocumentMerge {
    /// Re-attaches top-level keys absent from `modelledKeys` onto a freshly
    /// encoded document.
    ///
    /// The encoded document is authoritative for modelled keys, so a key a
    /// mutation deliberately cleared stays cleared; only keys the typed model
    /// has no opinion about are carried over from the original bytes.
    static func preservingUnmodelledKeys(
        from original: Data,
        in encoded: Data,
        modelledKeys: Set<String>,
        modelledFolderKeys: Set<String>? = nil
    ) throws -> Data {
        // Deliberately `try?`: if the existing document cannot be parsed there is
        // nothing to preserve, and the rewrite must still proceed rather than
        // aborting the helper's pass.
        guard let originalObject = try? JSONSerialization.jsonObject(with: original) as? [String: Any],
              var merged = try? JSONSerialization.jsonObject(with: encoded) as? [String: Any] else {
            return encoded
        }
        for (key, value) in originalObject where !modelledKeys.contains(key) {
            merged[key] = value
        }
        if let modelledFolderKeys,
           let originalFolders = originalObject["folders"] as? [[String: Any]],
           var folders = merged["folders"] as? [[String: Any]] {
            // The same loss happens one level down: the helper's folder model
            // lacks `isPaused`, so a rewrite un-paused the folder and the app
            // then resumed it. Folders are matched by id, so one the mutation
            // removed is not brought back.
            let originalByID = Dictionary(
                originalFolders.compactMap { folder in (folder["id"] as? String).map { ($0, folder) } },
                uniquingKeysWith: { first, _ in first }
            )
            for index in folders.indices {
                guard let id = folders[index]["id"] as? String, let original = originalByID[id] else { continue }
                for (key, value) in original where !modelledFolderKeys.contains(key) {
                    folders[index][key] = value
                }
            }
            merged["folders"] = folders
        }
        return try JSONSerialization.data(withJSONObject: merged, options: [.sortedKeys])
    }
}
