import Foundation
import PeerSyncHelper
import PeerSyncKit

@main
struct SyncAgentMain {
    static func main() async {
        await HelperSupervisor(
            names: .mississipeer,
            policy: .relayAndDiscovery,
            host: MississipeerHelperHost()
        ).run()
    }
}

/// Mississipeer's own work in the helper. `Scripts/test-sync-agent.py` records its order.
private final class MississipeerHelperHost: HelperHost {
    private let session = URLSession(configuration: .ephemeral)
    /// Forwards the daemon to iPhones and iPads attached by USB (DEC-0037).
    private let cableBridge = USBCableBridge()

    func isBackgroundSyncAllowed() -> Bool {
        AgentConfigurationFile.load()?.preferences.backgroundSyncEnabled == true
    }

    func passes(for engine: EngineConnection) async -> [HelperPass] {
        let rest = URLSessionShareEnrollmentREST(session: session) { (engine.baseURL, engine.apiKey) }
        let enrollment = ShareEnrollmentEngine(access: AgentEnrollmentAccess(), rest: rest)
        let holds = AgentHoldEnforcer(
            store: AgentHoldStore(directory: AgentPaths.syncDirectory),
            rest: rest,
            folders: { AgentConfigurationFile.loadHoldFolderFacts() }
        )
        let manifest = AgentManifestPublisher(engine: engine, session: session)
        let cableBridge = cableBridge
        await cableBridge.start()
        return [
            // First: a held folder should stop syncing soon after start.
            HelperPass("holds") { try? await holds.reconcile() },
            HelperPass("cable") { await cableBridge.reconcile(rest: rest) },
            HelperPass("revoked shares") { try? await enrollment.reconcileRevokedSharePeers() },
            HelperPass("enrollment") { try? await enrollment.processPendingShareEnrollments() },
            HelperPass("share members") { try? await enrollment.reconcileShareMembers() },
            HelperPass("recipient proofs") { try? await enrollment.refreshRecipientProofs() },
            HelperPass("events and labels") {
                let names = await manifest.readEvents()
                try? await enrollment.relabelShareRecipients(announcedNames: names)
            },
            HelperPass("manifest") { await manifest.publishIfDue() }
        ]
    }

    func willStop() async {
        await cableBridge.stop()
    }
}

struct AgentEnrollmentAccess: ShareEnrollmentConfigurationAccess {
    func load() async -> AgentConfiguration? { AgentConfigurationFile.load() }

    func mutate<Result: Sendable>(
        _ body: @escaping @Sendable (inout AgentConfiguration) throws -> Result
    ) async throws -> Result {
        var result: Result?
        try AgentConfigurationFile.mutate { latest in result = try body(&latest) }
        guard let result else { throw AgentError.requestFailed }
        return result
    }

    func signingIdentity() async throws -> ShareSigningIdentity? {
        try IdentityAccess.identity().map {
            ShareSigningIdentity(installationID: $0.id, privateKey: $0.privateKey)
        }
    }
}
