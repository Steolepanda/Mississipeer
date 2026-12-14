import Foundation
import PeerSyncKit

enum ShareBootstrapPolicy {
    static let maximumConcurrentProvisionalDevices = 32

    static func canAdmitUnknownDevice(
        activeSourceShareCount: Int,
        provisionalDeviceCount: Int,
        isTrusted: Bool
    ) -> Bool {
        isTrusted || (activeSourceShareCount > 0 && provisionalDeviceCount < maximumConcurrentProvisionalDevices)
    }

    static func shouldSweep(
        _ provisional: ShareProvisionalDevice,
        now: Date,
        timeout: TimeInterval,
        isPaired: Bool,
        hasActiveEnrollment: Bool
    ) -> Bool {
        !isPaired && !hasActiveEnrollment && now.timeIntervalSince(provisional.discoveredAt) > timeout
    }
}

/// The helper deliberately separates Syncthing discovery from share admission.
/// A device can be provisionally known with zero folders, but it becomes active
/// only after a proof-bearing folder offer is verified.
enum ShareBootstrapPhase: String, Codable, Hashable, Sendable {
    case provisional
    case proofPending
    case active
    case rejected
}

struct ShareBootstrapState: Codable, Hashable, Sendable {
    var deviceID: String
    var name: String
    var phase: ShareBootstrapPhase
    var discoveredAt: Date
    var lastSeenAt: Date
    var shareID: UUID?
    var variantID: UUID?
    var lastProofNonce: Data?

    init(deviceID: String, name: String, now: Date = Date()) {
        self.deviceID = deviceID
        self.name = name
        self.phase = .provisional
        self.discoveredAt = now
        self.lastSeenAt = now
        self.shareID = nil
        self.variantID = nil
        self.lastProofNonce = nil
    }

    mutating func observeDevice(name: String, now: Date = Date()) {
        self.name = name
        self.lastSeenAt = now
        if phase == .rejected { phase = .provisional }
    }

    mutating func observeProof(_ proof: ShareJoinProof, now: Date = Date()) throws {
        guard proof.recipientSyncthingDeviceID == deviceID else {
            throw ShareJoinProofError.bindingMismatch
        }
        // Compare the nonce, not just the phase. This previously reported
        // `.replayedNonce` while accepting the same proof a second time in the
        // proofPending phase, so the error name did not describe the behaviour
        // and the replay protection was inert.
        guard proof.nonce != lastProofNonce else { throw ShareJoinProofError.replayedNonce }
        guard phase != .active else { throw ShareJoinProofError.replayedNonce }
        shareID = proof.shareID
        variantID = proof.variantID
        lastProofNonce = proof.nonce
        lastSeenAt = now
        phase = .proofPending
    }

    mutating func promote(now: Date = Date()) throws {
        guard phase == .proofPending, lastProofNonce != nil else {
            throw ShareJoinProofError.bindingMismatch
        }
        lastSeenAt = now
        phase = .active
    }

    mutating func reject() {
        phase = .rejected
    }

    mutating func expireIfNeeded(now: Date = Date(), timeout: TimeInterval = 15 * 60) -> Bool {
        guard phase == .provisional || phase == .proofPending,
              now.timeIntervalSince(discoveredAt) > timeout else { return false }
        phase = .rejected
        return true
    }
}
