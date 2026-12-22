import Foundation
import PeerSyncKit

/// Lets the devices that joined a share sync with each other (DEC-0047).
extension ShareEnrollmentEngine {
    func reconcileShareMembers(now: Date = Date()) async throws {
        guard let configuration = await access.load() else { return }
        let system = try await getObject("rest/system/status")
        guard let localID = system["myID"] as? String, SyncthingDeviceIDValidator.isValid(localID) else { return }
        try await announceShareMembers(configuration, localID: localID, now: now)
        try await adoptShareMembers(configuration, localID: localID, now: now)
    }

    // MARK: - Source

    /// Keeps one signed list per share that has members to introduce. The engine
    /// does not tell peers about a new label on an existing folder, so a changed
    /// list is removed and added again.
    private func announceShareMembers(_ configuration: Access.Document, localID: String, now: Date) async throws {
        let announcements = try await getArray("rest/config/folders").filter {
            ($0["id"] as? String)?.hasPrefix(ShareMemberList.folderIDPrefix) == true
        }
        let sources = configuration.shares.filter { !$0.isRecipient }
        guard !sources.isEmpty || !announcements.isEmpty else { return }
        if memberListIdentity == nil { memberListIdentity = try await access.signingIdentity() }
        // Without the key nothing can be compared or signed; keep what is there.
        guard let identity = memberListIdentity else { return }
        let publicKey = identity.privateKey.publicKey.rawRepresentation
        let engineDevices = Set(try await getArray("rest/config/devices").compactMap { $0["deviceID"] as? String })
        var kept = Set<String>()
        for share in sources {
            guard share.sourceInstallationID == identity.installationID,
                  let folder = configuration.shareFolderFacts(recordID: share.folderRecordID) else { continue }
            let members = ShareMemberList.normalized(share.enrollments.compactMap { enrollment in
                let id = enrollment.recipientSyncthingDeviceID
                return enrollment.state == .active && !share.revokedSyncthingDeviceIDs.contains(id)
                    && folder.sharedWithSyncthingDeviceIDs.contains(id) ? id : nil
            })
            // The engine drops a device it does not have from a folder, which would
            // make the announcement look changed on every pass.
            let recipients = engineDevices.intersection(members)
            let id = ShareMemberList.folderID(for: share.syncthingFolderID)
            let existing = announcements.first { $0["id"] as? String == id }
            // A single member has nobody to meet, unless it must forget a removed one.
            guard !recipients.isEmpty, members.count > 1 || existing != nil else { continue }
            let current = (existing?["label"] as? String).flatMap {
                ShareMemberList(
                    label: $0, shareID: share.id, syncthingFolderID: share.syncthingFolderID,
                    sourcePublicKey: publicKey, now: .distantFuture
                )
            }
            if let existing, current?.members == members, existing["paused"] as? Bool == true,
               deviceIDs(of: existing).subtracting([localID]) == recipients {
                kept.insert(id)
                continue
            }
            let previous = max(current?.issuedAt ?? 0, lastMemberListIssuedAt[share.id] ?? 0)
            let list = try ShareMemberList(
                shareID: share.id, syncthingFolderID: share.syncthingFolderID, members: members,
                // Later than the list it replaces, whatever the clock says.
                issuedAt: max(ShareMemberList.milliseconds(now), previous + 1), privateKey: identity.privateKey
            )
            lastMemberListIssuedAt[share.id] = list.issuedAt
            if existing != nil { try await deleteFolder(id: id) }
            let body: [String: Any] = [
                "id": id,
                "label": try list.label(),
                // The engine wants a path, but never creates it for a paused folder.
                "path": PeerSyncNames.mississipeer.syncDirectory
                    .appendingPathComponent("Announcements/\(id)", isDirectory: true).path,
                "type": "sendonly",
                "devices": recipients.sorted().map { ["deviceID": $0] },
                "paused": true,
                "rescanIntervalS": 0,
                "fsWatcherEnabled": false
            ]
            try await putRawFolder(body, id: id)
            kept.insert(id)
        }
        for id in announcements.compactMap({ $0["id"] as? String }) where !kept.contains(id) {
            try? await deleteFolder(id: id)
        }
    }

    // MARK: - Member

    /// Takes a newer list from the share's source, then makes the engine's folder
    /// match. No list at all changes nothing: the source may have stopped sharing
    /// or gone away for good, and the members keep each other.
    private func adoptShareMembers(_ configuration: Access.Document, localID: String, now: Date) async throws {
        let joined = configuration.shares.filter { $0.isRecipient }
        guard !joined.isEmpty else { return }
        let pending = try await getObject("rest/cluster/pending/folders")
        let invites = joined.compactMap(\.acceptedInvite)
        for share in joined {
            // One folder's failure must not stop the others.
            try? await adoptMembers(of: share, invites: invites, pending: pending, localID: localID, now: now)
        }
        try await applyShareMembers(localID: localID)
    }

    private func adoptMembers(
        of share: ManagedShareRecord, invites: [ShareInvite], pending: [String: Any], localID: String, now: Date
    ) async throws {
        let source = share.sourceSyncthingDeviceID
        guard let invite = share.acceptedInvite,
              let container = pending[ShareMemberList.folderID(for: share.syncthingFolderID)] as? [String: Any],
              // Only the source's own offer counts. The engine authenticates who offers.
              let offer = (container["offeredBy"] as? [String: Any])?[source] as? [String: Any],
              let label = offer["label"] as? String,
              // The source may have replaced its signing key since this share began.
              // The newer key counts if it came in another invite accepted here from
              // the same device and installation.
              let list = invites.lazy.filter({
                  $0.sourceSyncthingDeviceID == source && $0.sourceInstallationID == invite.sourceInstallationID
              }).compactMap({
                  ShareMemberList(
                      label: label, shareID: share.id, syncthingFolderID: share.syncthingFolderID,
                      sourcePublicKey: $0.sourcePublicKey, now: now
                  )
              }).first,
              list.members.contains(localID),
              list.issuedAt > share.memberListIssuedAt ?? 0 else { return }
        let members = list.members.filter { $0 != localID && $0 != source }
        // Known to the engine first: a folder cannot list a device it does not have.
        for id in members { try await ensureShareDevice(deviceID: id, name: "") }
        let removed = try await access.mutate { latest -> [String] in
            guard let index = latest.shares.firstIndex(where: { $0.id == share.id && $0.isRecipient }),
                  latest.shareFolderFacts(recordID: latest.shares[index].folderRecordID) != nil,
                  list.issuedAt > latest.shares[index].memberListIssuedAt ?? 0 else { return [] }
            let folderRecordID = latest.shares[index].folderRecordID
            let removed = (latest.shares[index].memberDeviceIDs ?? []).filter { !members.contains($0) }
            for id in removed { latest.removeShareMember(id, fromFolderRecordID: folderRecordID) }
            for id in members { latest.addShareMember(id, toFolderRecordID: folderRecordID) }
            latest.shares[index].memberDeviceIDs = members
            latest.shares[index].memberListIssuedAt = list.issuedAt
            // Members are known devices, not candidates that time out.
            latest.provisionalShareDevices.removeAll { members.contains($0.syncthingDeviceID) }
            return removed
        }
        guard !removed.isEmpty else { return }
        try await applyShareMembers(localID: localID)
        guard let latest = await access.load() else { return }
        for id in removed where !isShareDeviceInUse(id, in: latest) {
            try? await removeConfiguredShareDevice(deviceID: id)
        }
    }

    /// Only the folder's device list changes: its path, type, pause state, join
    /// proof label and options are written back as they were read.
    private func applyShareMembers(localID: String) async throws {
        guard let configuration = await access.load() else { return }
        let shares = configuration.shares.filter { $0.isRecipient && $0.memberListIssuedAt != nil }
        guard !shares.isEmpty else { return }
        let folders = try await getArray("rest/config/folders")
        for share in shares {
            guard let facts = configuration.shareFolderFacts(recordID: share.folderRecordID),
                  var raw = folders.first(where: { $0["id"] as? String == share.syncthingFolderID }) else { continue }
            let wanted = Set(facts.sharedWithSyncthingDeviceIDs).subtracting([localID])
            guard deviceIDs(of: raw).subtracting([localID]) != wanted else { continue }
            for id in wanted where id != share.sourceSyncthingDeviceID {
                try await ensureShareDevice(deviceID: id, name: "")
            }
            let entries = (raw["devices"] as? [[String: Any]]) ?? []
            let present = deviceIDs(of: raw)
            raw["devices"] = entries.filter { entry in
                guard let id = entry["deviceID"] as? String else { return false }
                return id == localID || wanted.contains(id)
            } + wanted.subtracting(present).sorted().map { ["deviceID": $0] }
            try await putRawFolder(raw, id: share.syncthingFolderID)
        }
    }

    // MARK: - Helpers

    private func deviceIDs(of folder: [String: Any]) -> Set<String> {
        Set(((folder["devices"] as? [[String: Any]]) ?? []).compactMap { $0["deviceID"] as? String })
    }

    private func putRawFolder(_ folder: [String: Any], id: String) async throws {
        let body = try JSONSerialization.data(withJSONObject: folder, options: [.sortedKeys])
        try await rest.send("rest/config/folders/\(id.shareEnrollmentPathEncoded)", query: [], method: "PUT", body: body)
    }

    private func deleteFolder(id: String) async throws {
        try await rest.send("rest/config/folders/\(id.shareEnrollmentPathEncoded)", query: [], method: "DELETE", body: nil)
    }
}
