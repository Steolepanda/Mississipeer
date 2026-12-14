import Foundation

actor SignedManifestRepository {
    private let directoryURL: URL
    private let sequenceStateURL: URL
    private var accepted: [UUID: AcceptedManifestState]

    /// The last manifest accepted from a device. `emittedAt` is tracked beside
    /// the sequence so a device whose sequence counter was lost can recover.
    private struct AcceptedManifestState: Codable {
        var sequence: UInt64
        var emittedAt: Date
    }

    /// Legacy on-disk shape, which stored only the sequence per device.
    private struct LegacyAcceptedManifestState: Codable {
        var sequence: UInt64
    }

    init(
        directoryURL: URL = SyncPaths.manifestDirectory(),
        sequenceStateURL: URL = SyncPaths.syncDirectory().appendingPathComponent("accepted-manifest-sequences.json")
    ) {
        self.directoryURL = directoryURL
        self.sequenceStateURL = sequenceStateURL
        self.accepted = Self.loadState(from: sequenceStateURL)
    }

    private static func loadState(from url: URL) -> [UUID: AcceptedManifestState] {
        guard let data = try? Data(contentsOf: url) else { return [:] }
        // The encoder writes ISO-8601 dates; the decoder must match or every
        // load silently yields an empty state and replay protection is lost.
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let stored = try? decoder.decode([String: AcceptedManifestState].self, from: data) {
            return Dictionary(uniqueKeysWithValues: stored.compactMap { key, value in
                UUID(uuidString: key).map { ($0, value) }
            })
        }
        // A file written before emittedAt was tracked: keep the sequences and
        // treat the timestamp as unknown so the next manifest is accepted.
        if let legacy = try? decoder.decode([String: LegacyAcceptedManifestState].self, from: data) {
            return Dictionary(uniqueKeysWithValues: legacy.compactMap { key, value in
                UUID(uuidString: key).map { ($0, AcceptedManifestState(sequence: value.sequence, emittedAt: .distantPast)) }
            })
        }
        return [:]
    }

    func write(_ signedManifest: SignedDeviceManifest) throws {
        try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let URL = directoryURL.appendingPathComponent("\(signedManifest.manifest.installationID.uuidString.lowercased()).json")
        try encoder.encode(signedManifest).write(to: URL, options: [.atomic])
    }

    func readValidManifests(
        localInstallationID: UUID?,
        pinnedKeys: [UUID: Data],
        now: Date = Date()
    ) -> [SignedDeviceManifest] {
        guard let URLs = try? FileManager.default.contentsOfDirectory(
            at: directoryURL,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else { return [] }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        var valid: [SignedDeviceManifest] = []
        for URL in URLs where URL.pathExtension.lowercased() == "json" {
            guard let data = try? Data(contentsOf: URL),
                  let signed = try? decoder.decode(SignedDeviceManifest.self, from: data),
                  signed.manifest.installationID != localInstallationID,
                  (try? DeviceIdentityStore.verify(
                    signed,
                    expectedPublicKey: pinnedKeys[signed.manifest.installationID]
                  )) != nil else { continue }
            let id = signed.manifest.installationID
            if let previous = accepted[id] {
                // Order lexicographically by (emittedAt, sequence), so the pair is
                // a true high-water mark. The timestamp leads because it is what
                // makes recovery from a lost counter possible: a reset restarts
                // the sequence at 1, which a purely monotonic sequence gate would
                // reject for days. Keeping the sequence as a tiebreaker still
                // accepts several manifests emitted in the same second.
                //
                // Replay stays blocked. A captured manifest is behind on the
                // timestamp, so it is refused even when its sequence exceeds the
                // reset device's current one; consumers additionally reject
                // anything older than 180 seconds.
                let isNewer = signed.manifest.emittedAt > previous.emittedAt
                    || (signed.manifest.emittedAt == previous.emittedAt && signed.manifest.sequence > previous.sequence)
                guard isNewer else { continue }
            }
            accepted[id] = AcceptedManifestState(
                sequence: signed.manifest.sequence,
                emittedAt: signed.manifest.emittedAt
            )
            persistState()
            valid.append(signed)
        }
        return valid
    }

    private func persistState() {
        let stored = Dictionary(uniqueKeysWithValues: accepted.map { ($0.key.uuidString, $0.value) })
        try? FileManager.default.createDirectory(at: sequenceStateURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try? encoder.encode(stored).write(to: sequenceStateURL, options: [.atomic])
    }
}
