import CryptoKit
import Foundation
import PeerSyncKit

/// What enrollment needs to know about a folder a share is bound to. The Mac
/// helper and the app model folders differently, so neither type crosses this
/// boundary.
struct ShareEnrollmentFolderFacts: Sendable, Hashable {
    var name: String
    /// Empty when the record has no local path, as the helper's PUT always did.
    var path: String
    /// Syncthing's folder type for the source side: `sendonly` or `sendreceive`.
    var syncthingType: String
    var sharedWithSyncthingDeviceIDs: [String]
}

/// The part of `configuration.json` enrollment reads and changes. The helper's
/// partial mirror and the app's full model both conform, and each keeps its own
/// `flock`-guarded path to the file (`SyncConfigurationStore` in the app).
protocol ShareEnrollmentDocument: Sendable {
    var shares: [ManagedShareRecord] { get set }
    var provisionalShareDevices: [ShareProvisionalDevice] { get set }
    var pairedSyncthingDeviceIDs: Set<String> { get }
    func shareFolderFacts(recordID: UUID) -> ShareEnrollmentFolderFacts?
    mutating func addShareMember(_ deviceID: String, toFolderRecordID recordID: UUID)
    mutating func removeShareMember(_ deviceID: String, fromFolderRecordID recordID: UUID)
}

struct ShareSigningIdentity: Sendable {
    var installationID: UUID
    var privateKey: Curve25519.Signing.PrivateKey
}

protocol ShareEnrollmentConfigurationAccess: Sendable {
    associatedtype Document: ShareEnrollmentDocument
    func load() async -> Document?
    /// Applies `body` under the configuration lock. Must not save when it throws.
    func mutate<Result: Sendable>(_ body: @escaping @Sendable (inout Document) throws -> Result) async throws -> Result
    func signingIdentity() async throws -> ShareSigningIdentity?
}

/// Syncthing's REST surface, as raw JSON bytes so nothing here depends on either
/// side's HTTP client. `method` is `PUT` or `DELETE`.
protocol ShareEnrollmentREST: Sendable {
    func get(_ path: String, query: [URLQueryItem]) async throws -> Data
    func send(_ path: String, query: [URLQueryItem], method: String, body: Data?) async throws
}

/// The REST calls the app and helper both make, against the daemon they own.
struct URLSessionShareEnrollmentREST: ShareEnrollmentREST {
    enum RESTError: Error { case invalidURL, requestFailed }

    var session: URLSession
    var endpoint: @Sendable () async throws -> (baseURL: URL, apiKey: String)

    func get(_ path: String, query: [URLQueryItem]) async throws -> Data {
        let request = try await makeRequest(path, query: query)
        let (data, response) = try await session.data(for: request)
        guard (200..<300).contains((response as? HTTPURLResponse)?.statusCode ?? 0) else {
            throw RESTError.requestFailed
        }
        return data
    }

    func send(_ path: String, query: [URLQueryItem], method: String, body: Data?) async throws {
        var request = try await makeRequest(path, query: query)
        request.httpMethod = method
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = body
        }
        let (_, response) = try await session.data(for: request)
        guard (200..<300).contains((response as? HTTPURLResponse)?.statusCode ?? 0) else {
            throw RESTError.requestFailed
        }
    }

    private func makeRequest(_ path: String, query: [URLQueryItem]) async throws -> URLRequest {
        let (baseURL, apiKey) = try await endpoint()
        guard var components = URLComponents(url: baseURL.appendingPathComponent(path), resolvingAgainstBaseURL: false) else {
            throw RESTError.invalidURL
        }
        if !query.isEmpty { components.queryItems = query }
        guard let URL = components.url else { throw RESTError.invalidURL }
        var request = URLRequest(url: URL, timeoutInterval: 30)
        request.setValue(apiKey, forHTTPHeaderField: "X-API-Key")
        return request
    }
}

/// Runs a share source's enrollment against one Syncthing daemon, on whichever
/// device owns that daemon: the Mac helper or the iPhone/iPad app (DEC-0029).
///
/// Reads pending offers from Syncthing and promotes only a proof that binds the
/// share key, source folder, recipient installation, recipient Syncthing identity,
/// nonce/time, and recipient signature. Share recipients never enter pairedDevices
/// or the control folder.
actor ShareEnrollmentEngine<Access: ShareEnrollmentConfigurationAccess> {
    let access: Access
    let rest: any ShareEnrollmentREST
    /// By share ID, so a member list never looks older than the one before it.
    var lastMemberListIssuedAt: [UUID: Int64] = [:]
    /// Kept once read, so the member pass does not open the Keychain every 5 s.
    var memberListIdentity: ShareSigningIdentity?
    /// An issued proof is replaced once less than this remains (DEC-0029).
    static var recipientProofRefreshMargin: TimeInterval { 5 * 60 }

    init(access: Access, rest: any ShareEnrollmentREST) {
        self.access = access
        self.rest = rest
    }

    // MARK: - Pending offers

    func processPendingShareEnrollments() async throws {
        try await admitProvisionalShareDevices()
        try await recoverPendingShareEnrollments()
        let system = try await getObject("rest/system/status")
        guard let localSyncthingID = system["myID"] as? String,
              SyncthingDeviceIDValidator.isValid(localSyncthingID) else { return }
        let pending = try await getObject("rest/cluster/pending/folders")
        var deviceNames: [String: String]?
        for (folderID, rawContainer) in pending {
            guard let container = rawContainer as? [String: Any],
                  let offeredBy = container["offeredBy"] as? [String: Any] else { continue }
            for (offeringDeviceID, rawOffer) in offeredBy {
                guard let offer = rawOffer as? [String: Any],
                      let label = offer["label"] as? String,
                      let proof = try? ShareJoinProof.decodePendingLabel(label),
                      proof.recipientSyncthingDeviceID == offeringDeviceID,
                      proof.sourceSyncthingDeviceID == localSyncthingID else { continue }
                guard proof.syncthingFolderID == folderID else {
                    try? await rejectPendingShare(folderID: folderID, deviceID: offeringDeviceID)
                    continue
                }
                do {
                    let pendingDevices = (try? await getObject("rest/cluster/pending/devices")) ?? [:]
                    let pendingDevice = pendingDevices[offeringDeviceID] as? [String: Any]
                    // Stage one usually configured the device already, which removes it
                    // from the pending list; Syncthing's configured name holds its hello.
                    if deviceNames == nil { deviceNames = await configuredDeviceNames() }
                    let provisionalName = await access.load()?.provisionalShareDevices
                        .first(where: { $0.syncthingDeviceID == offeringDeviceID })?.name
                    let announced = [pendingDevice?["name"] as? String, deviceNames?[offeringDeviceID], provisionalName]
                        .compactMap { $0 }
                        .first { !$0.isEmpty }
                    let name = ShareRecipientName.displayName(
                        announced: announced,
                        localName: deviceNames?[localSyncthingID]
                    )
                    guard let authorization = try await authorizeShareEnrollment(proof: proof, name: name) else {
                        throw ShareJoinProofError.bindingMismatch
                    }
                    do {
                        try await reconcileAuthorizedShareEnrollment(authorization)
                    } catch let error as ShareJoinProofError {
                        try? await removeShareDeviceFromFolder(authorization)
                        await settleFailedEnrollment(proof: authorization.proof, error: error)
                        throw error
                    }
                } catch is ShareJoinProofError {
                    try? await rejectPendingShare(folderID: folderID, deviceID: offeringDeviceID)
                }
            }
        }
    }

    private func recoverPendingShareEnrollments() async throws {
        guard let configuration = await access.load() else { return }
        let pending = configuration.shares.flatMap { share in
            share.enrollments.compactMap { enrollment -> (ShareJoinProof, String)? in
                guard enrollment.state == .pending, let proof = enrollment.proof else { return nil }
                return (proof, enrollment.recipientName)
            }
        }
        for (proof, name) in pending {
            do {
                guard let authorization = try await authorizeShareEnrollment(proof: proof, name: name) else { continue }
                do {
                    try await reconcileAuthorizedShareEnrollment(authorization)
                } catch let error as ShareJoinProofError {
                    try? await removeShareDeviceFromFolder(proof: proof)
                    await settleFailedEnrollment(proof: proof, error: error)
                } catch {
                    // REST failures leave the durable pending authorization in place
                    // for the next heartbeat/relaunch.
                }
            } catch let error as ShareJoinProofError {
                try? await removeShareDeviceFromFolder(proof: proof)
                await settleFailedEnrollment(proof: proof, error: error)
            }
        }
    }

    private func authorizeShareEnrollment(proof: ShareJoinProof, name: String) async throws -> AuthorizedShareEnrollment? {
        try await access.mutate { latest -> AuthorizedShareEnrollment? in
            guard let shareIndex = latest.shares.firstIndex(where: {
                $0.id == proof.shareID && !$0.isRecipient && $0.syncthingFolderID == proof.syncthingFolderID
            }), let permission = latest.shares[shareIndex].permission(forVariantID: proof.variantID),
                  let invite = latest.shares[shareIndex].invite(for: permission),
                  let folder = latest.shareFolderFacts(recordID: latest.shares[shareIndex].folderRecordID) else {
                throw ShareJoinProofError.bindingMismatch
            }
            let share = latest.shares[shareIndex]
            if share.revokedSyncthingDeviceIDs.contains(proof.recipientSyncthingDeviceID) {
                throw ShareJoinProofError.revokedDevice
            }
            func authorized(enrollmentID: UUID, name: String) -> AuthorizedShareEnrollment {
                AuthorizedShareEnrollment(
                    enrollmentID: enrollmentID, shareID: share.id, folderID: share.syncthingFolderID,
                    folderName: folder.name, folderPath: folder.path, folderType: folder.syncthingType,
                    deviceID: proof.recipientSyncthingDeviceID, name: name, proof: proof
                )
            }
            if let existingIndex = latest.shares[shareIndex].enrollments.firstIndex(where: {
                $0.recipientSyncthingDeviceID == proof.recipientSyncthingDeviceID
            }) {
                let existing = latest.shares[shareIndex].enrollments[existingIndex]
                if existing.state == .active && existing.proof == proof {
                    try proof.verify(invite: invite, expectedSourceSyncthingDeviceID: share.sourceSyncthingDeviceID)
                    return authorized(enrollmentID: existing.id, name: existing.recipientName)
                }
                if existing.state != .pending || existing.proof != proof {
                    throw ShareJoinProofError.recipientNotAllowed
                }
                try SharePolicy.validateEnrollment(proof: proof, invite: invite, share: share)
                return authorized(enrollmentID: existing.id, name: existing.recipientName)
            }
            guard share.canAccept(permission) else { throw ShareJoinProofError.recipientNotAllowed }
            try SharePolicy.validateEnrollment(proof: proof, invite: invite, share: share)
            let enrollmentID = UUID()
            latest.shares[shareIndex].enrollments.append(ShareEnrollment(
                id: enrollmentID,
                recipientInstallationID: proof.recipientInstallationID,
                recipientName: name,
                recipientPublicKey: proof.recipientPublicKey,
                recipientSyncthingDeviceID: proof.recipientSyncthingDeviceID,
                intendedPermission: permission,
                state: .pending,
                joinedAt: nil,
                revokedAt: nil,
                lastProofNonce: proof.nonce,
                lastUpdatedAt: Date(),
                proof: proof
            ))
            return authorized(enrollmentID: enrollmentID, name: name)
        }
    }

    private func reconcileAuthorizedShareEnrollment(_ authorization: AuthorizedShareEnrollment) async throws {
        // An empty name lets Syncthing fill in the device's own hello name.
        let syncthingName = [ShareRecipientName.unnamed, ShareRecipientName.legacyPlaceholder]
            .contains(authorization.name) ? "" : authorization.name
        try await ensureShareDevice(deviceID: authorization.deviceID, name: syncthingName)
        let configuredFolders = (try await getArray("rest/config/folders"))
        let existingFolder = configuredFolders.first(where: { $0["id"] as? String == authorization.folderID })
        let existingDeviceIDs = Set((existingFolder?["devices"] as? [[String: Any]] ?? []).compactMap { $0["deviceID"] as? String })
        try await putFolder(
            id: authorization.folderID,
            label: authorization.folderName,
            path: authorization.folderPath,
            type: authorization.folderType,
            deviceIDs: Array(existingDeviceIDs.union([authorization.deviceID])).sorted(),
            // A whole-record PUT must not resume a folder the user paused.
            paused: existingFolder?["paused"] as? Bool ?? false,
            keeping: existingFolder
        )
        try await activateAuthorizedShareEnrollment(authorization)
    }

    private func activateAuthorizedShareEnrollment(_ authorization: AuthorizedShareEnrollment) async throws {
        try await access.mutate { latest in
            guard let shareIndex = latest.shares.firstIndex(where: { $0.id == authorization.shareID }),
                  let permission = latest.shares[shareIndex].permission(forVariantID: authorization.proof.variantID),
                  let invite = latest.shares[shareIndex].invite(for: permission),
                  latest.shareFolderFacts(recordID: latest.shares[shareIndex].folderRecordID) != nil,
                  let enrollmentIndex = latest.shares[shareIndex].enrollments.firstIndex(where: { $0.id == authorization.enrollmentID }) else {
                throw ShareJoinProofError.bindingMismatch
            }
            let share = latest.shares[shareIndex]
            guard !share.revokedSyncthingDeviceIDs.contains(authorization.deviceID) else { throw ShareJoinProofError.revokedDevice }
            let enrollment = share.enrollments[enrollmentIndex]
            guard enrollment.state == .pending ||
                    (enrollment.state == .active && enrollment.proof == authorization.proof) else {
                throw ShareJoinProofError.bindingMismatch
            }
            if enrollment.state == .pending {
                // This is the final policy gate. It must observe the same locked,
                // current share state as activation so stop-accepting, revocation,
                // or a permission downgrade racing this step cannot be bypassed.
                try SharePolicy.validateEnrollment(
                    proof: authorization.proof,
                    invite: invite,
                    share: share
                )
            } else {
                // An already-active enrollment is idempotent even when the source
                // has stopped accepting new recipients; keep it bound to its proof.
                try authorization.proof.verify(invite: invite, expectedSourceSyncthingDeviceID: share.sourceSyncthingDeviceID)
            }
            latest.shares[shareIndex].enrollments[enrollmentIndex].state = .active
            latest.shares[shareIndex].enrollments[enrollmentIndex].joinedAt = latest.shares[shareIndex].enrollments[enrollmentIndex].joinedAt ?? Date()
            latest.shares[shareIndex].enrollments[enrollmentIndex].lastUpdatedAt = Date()
            latest.addShareMember(authorization.deviceID, toFolderRecordID: latest.shares[shareIndex].folderRecordID)
            latest.provisionalShareDevices.removeAll { $0.syncthingDeviceID == authorization.deviceID }
        }
    }

    /// A proof that merely aged out says nothing against the device: the source
    /// phone may simply have been closed. Its pending record is removed so a
    /// fresh proof can get the full check, because `rejected` blocks the device
    /// from this share permanently (DEC-0029). Every other failure rejects.
    private func settleFailedEnrollment(proof: ShareJoinProof, error: ShareJoinProofError) async {
        // `.expired` also covers a malformed proof, so check the date itself.
        let dropOnly = error == .expired && proof.expiresAt <= Date()
        _ = try? await access.mutate { latest in
            for shareIndex in latest.shares.indices where latest.shares[shareIndex].id == proof.shareID {
                if dropOnly {
                    latest.shares[shareIndex].enrollments.removeAll { $0.state == .pending && $0.proof == proof }
                    continue
                }
                for enrollmentIndex in latest.shares[shareIndex].enrollments.indices where
                    latest.shares[shareIndex].enrollments[enrollmentIndex].state == .pending &&
                    latest.shares[shareIndex].enrollments[enrollmentIndex].proof == proof {
                    latest.shares[shareIndex].enrollments[enrollmentIndex].state = .rejected
                    latest.shares[shareIndex].enrollments[enrollmentIndex].lastUpdatedAt = Date()
                }
            }
        }
    }

    private func removeShareDeviceFromFolder(proof: ShareJoinProof) async throws {
        guard let configuration = await access.load(),
              let share = configuration.shares.first(where: { $0.id == proof.shareID }),
              let folder = configuration.shareFolderFacts(recordID: share.folderRecordID) else { return }
        let configuredFolders = try await getArray("rest/config/folders")
        guard let raw = configuredFolders.first(where: { $0["id"] as? String == share.syncthingFolderID }) else { return }
        let deviceIDs = ((raw["devices"] as? [[String: Any]]) ?? [])
            .compactMap { $0["deviceID"] as? String }
            .filter { $0 != proof.recipientSyncthingDeviceID }
        try await putFolder(
            id: share.syncthingFolderID, label: folder.name, path: folder.path, type: folder.syncthingType,
            deviceIDs: deviceIDs, paused: raw["paused"] as? Bool ?? false, keeping: raw
        )
    }

    private func removeShareDeviceFromFolder(_ authorization: AuthorizedShareEnrollment) async throws {
        let configuredFolders = try await getArray("rest/config/folders")
        guard let raw = configuredFolders.first(where: { $0["id"] as? String == authorization.folderID }) else { return }
        let deviceIDs = ((raw["devices"] as? [[String: Any]]) ?? [])
            .compactMap { $0["deviceID"] as? String }
            .filter { $0 != authorization.deviceID }
        try await putFolder(
            id: authorization.folderID, label: authorization.folderName, path: authorization.folderPath,
            type: authorization.folderType, deviceIDs: deviceIDs, paused: raw["paused"] as? Bool ?? false, keeping: raw
        )
    }

    // MARK: - Provisional devices

    /// Stage one of bootstrap. Syncthing can discover a device before it has a folder
    /// offer. We admit that device with zero folders, remember the bounded observation,
    /// and wait for the proof-bearing offer before adding any share folder.
    private func admitProvisionalShareDevices() async throws {
        let pending = try await getObject("rest/cluster/pending/devices")
        let pendingFolders = (try? await getObject("rest/cluster/pending/folders")) ?? [:]
        guard let configuration = await access.load() else { return }
        let now = Date()
        let timeout: TimeInterval = 15 * 60
        // A joined share's other members are known devices too (DEC-0047).
        let pairedIDs = configuration.pairedSyncthingDeviceIDs
            .union(configuration.shares.flatMap { $0.memberDeviceIDs ?? [] })
        let enrolledIDs = Set(configuration.shares.flatMap { share in
            share.enrollments.compactMap { $0.state == .active ? $0.recipientSyncthingDeviceID : nil }
        })
        let activeSourceShareCount = configuration.shares.filter { share in
            !share.isRecipient && share.acceptsNewRecipients && configuration.shareFolderFacts(recordID: share.folderRecordID) != nil
        }.count
        var expired: Set<String> = []
        var provisionalIDs = Set(configuration.provisionalShareDevices.map(\.syncthingDeviceID))

        // A successful PUT of a provisional device removes it from Syncthing's
        // pending-devices endpoint. Sweep persisted observations independently
        // of that endpoint so they cannot remain configured forever.
        for provisional in configuration.provisionalShareDevices where !pairedIDs.contains(provisional.syncthingDeviceID) {
            let hasActiveEnrollment = enrolledIDs.contains(provisional.syncthingDeviceID)
            guard ShareBootstrapPolicy.shouldSweep(
                provisional,
                now: now,
                timeout: timeout,
                isPaired: false,
                hasActiveEnrollment: hasActiveEnrollment
            ) else { continue }
            let deviceID = provisional.syncthingDeviceID
            expired.insert(deviceID)
            provisionalIDs.remove(deviceID)
            try? await rejectPendingDevice(deviceID: deviceID)
            for (folderID, rawContainer) in pendingFolders {
                guard let container = rawContainer as? [String: Any],
                      let offeredBy = container["offeredBy"] as? [String: Any],
                      offeredBy[deviceID] != nil else { continue }
                try? await rejectPendingShare(folderID: folderID, deviceID: deviceID)
            }
            try? await removeConfiguredShareDevice(deviceID: deviceID)
        }

        var discovered: [ShareProvisionalDevice] = []
        for (deviceID, raw) in pending {
            guard SyncthingDeviceIDValidator.isValid(deviceID) else {
                try? await rejectPendingDevice(deviceID: deviceID)
                continue
            }
            if pairedIDs.contains(deviceID) { continue }
            let pendingDevice = raw as? [String: Any]
            // The raw hello name; an empty one lets Syncthing fill it in on connect.
            let name = pendingDevice?["name"] as? String ?? ""
            if let previous = configuration.provisionalShareDevices.first(where: { $0.syncthingDeviceID == deviceID }),
               !expired.contains(deviceID) {
                discovered.append(ShareProvisionalDevice(
                    syncthingDeviceID: deviceID,
                    name: name,
                    discoveredAt: previous.discoveredAt,
                    lastSeenAt: now
                ))
            } else {
                guard ShareBootstrapPolicy.canAdmitUnknownDevice(
                    activeSourceShareCount: activeSourceShareCount,
                    provisionalDeviceCount: provisionalIDs.count,
                    isTrusted: false
                ) else {
                    try? await rejectPendingDevice(deviceID: deviceID)
                    continue
                }
                try await ensureShareDevice(deviceID: deviceID, name: name)
                provisionalIDs.insert(deviceID)
                discovered.append(ShareProvisionalDevice(
                    syncthingDeviceID: deviceID,
                    name: name,
                    discoveredAt: now,
                    lastSeenAt: now
                ))
            }
        }
        let sweptIDs = expired
        let observed = discovered
        try await access.mutate { latest in
            latest.provisionalShareDevices.removeAll { sweptIDs.contains($0.syncthingDeviceID) }
            for device in observed {
                if let index = latest.provisionalShareDevices.firstIndex(where: { $0.syncthingDeviceID == device.syncthingDeviceID }) {
                    latest.provisionalShareDevices[index] = device
                } else {
                    latest.provisionalShareDevices.append(device)
                }
            }
        }
    }

    // MARK: - Revocation

    func reconcileRevokedSharePeers() async throws {
        guard let configuration = await access.load() else { return }
        let rawFolders = (try? await getArray("rest/config/folders")) ?? []
        for share in configuration.shares where !share.isRecipient {
            guard let folder = configuration.shareFolderFacts(recordID: share.folderRecordID),
                  let raw = rawFolders.first(where: { $0["id"] as? String == share.syncthingFolderID }),
                  let rawDevices = raw["devices"] as? [[String: Any]] else { continue }
            let configured = rawDevices.compactMap { $0["deviceID"] as? String }
            let rejectedIDs = share.enrollments.compactMap { enrollment in
                enrollment.state == .rejected ? enrollment.recipientSyncthingDeviceID : nil
            }
            let blockedIDs = Set(share.revokedSyncthingDeviceIDs + rejectedIDs)
            let desired = configured.filter { !blockedIDs.contains($0) }
            if Set(desired) != Set(configured) {
                try await putFolder(
                    id: share.syncthingFolderID, label: folder.name, path: folder.path, type: folder.syncthingType,
                    deviceIDs: desired, paused: raw["paused"] as? Bool ?? false, keeping: raw
                )
            }
            for blockedID in blockedIDs {
                let usedElsewhere = isShareDeviceInUse(blockedID, in: configuration, besides: share.id)
                if !usedElsewhere {
                    try? await removeConfiguredShareDevice(deviceID: blockedID)
                }
            }
        }
    }

    /// Whether a paired device record, or a share other than `shareID`, still needs
    /// the engine to know this device.
    func isShareDeviceInUse(_ deviceID: String, in configuration: Access.Document, besides shareID: UUID? = nil) -> Bool {
        configuration.pairedSyncthingDeviceIDs.contains(deviceID) || configuration.shares.contains { share in
            guard share.id != shareID else { return false }
            if share.enrollments.contains(where: {
                $0.recipientSyncthingDeviceID == deviceID && ($0.state == .active || $0.state == .pending)
            }) { return true }
            return configuration.shareFolderFacts(recordID: share.folderRecordID)?
                .sharedWithSyncthingDeviceIDs.contains(deviceID) == true
        }
    }

    // MARK: - Recipient labels

    /// Keeps source-side recipient labels meaningful. A fresh hello name from a
    /// `DeviceConnected` event replaces the label; enrollments that older helpers
    /// stored as "Shared Mac" are repaired from Syncthing's configured name.
    func relabelShareRecipients(announcedNames: [String: String]) async throws {
        guard let configuration = await access.load() else { return }
        let enrollments = configuration.shares.filter { !$0.isRecipient }.flatMap(\.enrollments)
        guard enrollments.contains(where: {
            $0.recipientName == ShareRecipientName.legacyPlaceholder || announcedNames[$0.recipientSyncthingDeviceID] != nil
        }) else { return }
        let deviceNames = await configuredDeviceNames()
        let localID = try await getObject("rest/system/status")["myID"] as? String
        let localName = localID.flatMap { deviceNames[$0] }
        var changes: [UUID: (from: String, to: String)] = [:]
        for enrollment in enrollments {
            let deviceID = enrollment.recipientSyncthingDeviceID
            let announced = announcedNames[deviceID]
                ?? (enrollment.recipientName == ShareRecipientName.legacyPlaceholder ? deviceNames[deviceID] ?? "" : nil)
            guard let announced,
                  let label = ShareRecipientName.refreshed(current: enrollment.recipientName, announced: announced, localName: localName)
            else { continue }
            changes[enrollment.id] = (enrollment.recipientName, label)
        }
        guard !changes.isEmpty else { return }
        let settled = changes
        try await access.mutate { latest in
            for shareIndex in latest.shares.indices where !latest.shares[shareIndex].isRecipient {
                for index in latest.shares[shareIndex].enrollments.indices {
                    let enrollment = latest.shares[shareIndex].enrollments[index]
                    guard let change = settled[enrollment.id], enrollment.recipientName == change.from else { continue }
                    latest.shares[shareIndex].enrollments[index].recipientName = change.to
                }
            }
        }
    }

    // MARK: - Recipient proofs

    /// A join proof lasts 15 minutes, and a source that was closed for longer
    /// ignores it. This replaces an aging proof with a fresh one, in the same
    /// signed format, once the source is connected and reports that it does not
    /// share the folder yet. That report is the only trigger, so an admitted
    /// recipient's folder is never touched and nothing runs while the source is
    /// away (DEC-0029). The source verifies the new proof in full.
    func refreshRecipientProofs(now: Date = Date()) async throws {
        guard let configuration = await access.load() else { return }
        let waiting = configuration.shares.filter { $0.isRecipient && $0.acceptedInvite != nil }
        guard !waiting.isEmpty else { return }
        let system = try await getObject("rest/system/status")
        guard let localID = system["myID"] as? String, SyncthingDeviceIDValidator.isValid(localID) else { return }
        let rawFolders = try await getArray("rest/config/folders")
        for share in waiting {
            guard let invite = share.acceptedInvite,
                  (try? invite.validateForJoining(now: now)) != nil,
                  var raw = rawFolders.first(where: { $0["id"] as? String == invite.syncthingFolderID }),
                  raw["paused"] as? Bool != true else { continue }
            let label = raw["label"] as? String ?? ""
            let current = try? ShareJoinProof.decodePendingLabel(label, now: .distantPast)
            if let current, current.expiresAt.timeIntervalSince(now) >= Self.recipientProofRefreshMargin { continue }
            // One folder's failure must not stop the others from refreshing.
            guard let completion = try? await getObject("rest/db/completion", query: [
                URLQueryItem(name: "folder", value: invite.syncthingFolderID),
                URLQueryItem(name: "device", value: invite.sourceSyncthingDeviceID)
            ]), completion["remoteState"] as? String == "notSharing" else { continue }
            guard let identity = try await access.signingIdentity() else { return }
            let fresh = try ShareJoinProof.make(
                invite: invite,
                recipientInstallationID: identity.installationID,
                recipientSyncthingDeviceID: localID,
                recipientPrivateKey: identity.privateKey,
                issuedAt: now
            )
            // Syncthing does not re-announce a folder when only its label changes,
            // so the source would keep the old proof. Pausing re-announces it with
            // the new label. Nothing is transferring, because the source is not
            // sharing this folder. If the resume is lost, the reconciler restores
            // it from the record, which still says the folder is not paused.
            raw["label"] = try fresh.encodedPendingLabel()
            let path = "rest/config/folders/\(invite.syncthingFolderID.shareEnrollmentPathEncoded)"
            raw["paused"] = true
            let announce = try JSONSerialization.data(withJSONObject: raw, options: [.sortedKeys])
            raw["paused"] = false
            let resume = try JSONSerialization.data(withJSONObject: raw, options: [.sortedKeys])
            guard (try? await rest.send(path, query: [], method: "PUT", body: announce)) != nil else { continue }
            try? await rest.send(path, query: [], method: "PUT", body: resume)
        }
    }

    // MARK: - Syncthing calls

    func ensureShareDevice(deviceID: String, name: String) async throws {
        let existing = try await getArray("rest/config/devices")
        if existing.contains(where: { $0["deviceID"] as? String == deviceID }) { return }
        let body = try JSONSerialization.data(
            withJSONObject: [
                "deviceID": deviceID, "name": name, "addresses": ["dynamic"], "paused": false, "introducer": false
            ] as [String: Any],
            options: [.sortedKeys]
        )
        try await rest.send("rest/config/devices/\(deviceID.shareEnrollmentPathEncoded)", query: [], method: "PUT", body: body)
    }

    private func putFolder(
        id: String, label: String, path: String, type: String, deviceIDs: [String], paused: Bool, keeping existing: [String: Any]?
    ) async throws {
        var folder: [String: Any] = [
            "id": id,
            "label": label,
            "path": path,
            "type": type,
            "devices": deviceIDs.map { ["deviceID": $0] },
            "paused": paused,
            "rescanIntervalS": 3600,
            "fsWatcherEnabled": true
        ]
        // A project folder's longer quiet time (DEC-0040) must survive a rewrite.
        for key in ["fsWatcherDelayS", "fsWatcherTimeoutS"] { folder[key] = existing?[key] }
        // So do Finder tags (DEC-0045); a PUT without them would turn them off.
        folder.merge(FinderTagSync.engineFields(folderType: type)) { _, new in new }
        let body = try JSONSerialization.data(withJSONObject: folder, options: [.sortedKeys])
        try await rest.send("rest/config/folders/\(id.shareEnrollmentPathEncoded)", query: [], method: "PUT", body: body)
    }

    private func rejectPendingDevice(deviceID: String) async throws {
        try await rest.send(
            "rest/cluster/pending/devices",
            query: [URLQueryItem(name: "device", value: deviceID)],
            method: "DELETE",
            body: nil
        )
    }

    func removeConfiguredShareDevice(deviceID: String) async throws {
        try await rest.send("rest/config/devices/\(deviceID.shareEnrollmentPathEncoded)", query: [], method: "DELETE", body: nil)
    }

    private func rejectPendingShare(folderID: String, deviceID: String) async throws {
        try await rest.send(
            "rest/cluster/pending/folders",
            query: [URLQueryItem(name: "folder", value: folderID), URLQueryItem(name: "device", value: deviceID)],
            method: "DELETE",
            body: nil
        )
    }

    /// Syncthing's configured device names by device ID. Syncthing fills an empty
    /// name from the device's hello when it first connects.
    private func configuredDeviceNames() async -> [String: String] {
        let devices = (try? await getArray("rest/config/devices")) ?? []
        var names: [String: String] = [:]
        for device in devices {
            guard let id = device["deviceID"] as? String, let name = device["name"] as? String else { continue }
            names[id] = name
        }
        return names
    }

    func getObject(_ path: String, query: [URLQueryItem] = []) async throws -> [String: Any] {
        let data = try await rest.get(path, query: query)
        return try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
    }

    func getArray(_ path: String) async throws -> [[String: Any]] {
        let data = try await rest.get(path, query: [])
        return try JSONSerialization.jsonObject(with: data) as? [[String: Any]] ?? []
    }
}

private struct AuthorizedShareEnrollment: Sendable {
    var enrollmentID: UUID
    var shareID: UUID
    var folderID: String
    var folderName: String
    var folderPath: String
    var folderType: String
    var deviceID: String
    var name: String
    var proof: ShareJoinProof
}

extension String {
    var shareEnrollmentPathEncoded: String {
        addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? self
    }
}
