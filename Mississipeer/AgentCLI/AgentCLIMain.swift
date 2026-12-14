import Darwin
import Foundation
import PeerSyncKit

@main
struct AgentCLIMain {
    struct Receipt: Encodable { var schemaVersion = 1; var revision: String }
    struct Forgotten: Encodable { var schemaVersion = 1; var forgotten: String }
    struct Failure: Encodable {
        var schemaVersion = 1
        var error: AgentSyncFailure
        var pauseRequested: Bool?
        var applied: Bool?
    }

    static func emit<T: Encodable>(_ value: T) throws {
        var bytes = try JSONEncoder.agentJSON.encode(value)
        bytes.append(10)
        try FileHandle.standardOutput.write(contentsOf: bytes)
    }

    static func main() async {
        var command: AgentCLICommand?
        do {
            let parsed = try AgentCLICommand.parse(Array(CommandLine.arguments.dropFirst()))
            command = parsed
            if ["help", "--help"].contains(parsed.name) {
                print(AgentCLICommand.help)
                return
            }
            var directory = SyncPaths.syncDirectory()
            #if DEBUG
            // Private integration harnesses must never touch the owner's state.
            if let scratch = ProcessInfo.processInfo.environment["MISSISSIPEER_AGENT_SYNC_DIRECTORY"] {
                directory = URL(fileURLWithPath: scratch, isDirectory: true)
            }
            #endif
            let configuration = SyncConfigurationStore(fileURL: directory.appendingPathComponent("configuration.json"))
            let manager = SyncthingServiceManager(names: .mississipeer,
                                                 runtimeFileURL: directory.appendingPathComponent("runtime.json"),
                                                 heartbeatFileURL: directory.appendingPathComponent("heartbeat.json"))
            let client = SyncthingRESTClient { try await manager.runtime() }
            let service = AgentSyncService(configurationStore: configuration, api: client,
                revisions: AgentSyncRevisionStore(directory: directory.appendingPathComponent("AgentRevisions")))
            if parsed.name == "claude-hook" {
                // Claude Code treats some exit codes as "block this", and adds
                // printed text to the conversation. Sync must do neither.
                let data = FileHandle.standardInput.readData(ofLength: 4 << 20)
                if let input = try? JSONDecoder().decode(AgentHookInput.self, from: data) {
                    try? await service.handleHook(
                        input, projectDirectory: ProcessInfo.processInfo.environment["CLAUDE_PROJECT_DIR"]
                    )
                }
                return
            }
            let folder: UUID?
            if let path = parsed.path { folder = try await service.resolveFolder(path: path) }
            else { folder = parsed.folder }
            switch parsed.name {
            case "status":
                try emit(try await service.status(folder: folder, paths: parsed.files, page: parsed.page))
            case "checkpoint", "revision":
                try emit(Receipt(revision: try await service.capture(folder: folder!, paths: parsed.files,
                    peers: parsed.peers, checkpoint: parsed.name == "checkpoint")))
            case "wait-until-synced":
                try emit(try await service.wait(id: parsed.revision!, localOnly: parsed.localOnly, timeout: parsed.timeout))
            case "pause", "resume":
                try emit(try await service.setPaused(folder: folder!, paused: parsed.name == "pause", timeout: parsed.timeout))
            case "hold":
                let session = parsed.hold ?? UUID().uuidString.lowercased()
                guard let report = try await service.hold(folder: folder!, session: session,
                    agent: parsed.agent ?? "Agent", timeout: parsed.timeout) else { throw AgentSyncFailure.folderHeld }
                try emit(report)
                // The hold is saved either way, so its key must reach the caller.
                if let error = report.error { exit(error.exitCode) }
            case "renew":
                try emit(try await service.renew(session: parsed.hold!))
            case "release":
                let report = try await service.release(session: parsed.hold!, timeout: parsed.timeout)
                try emit(report)
                if !report.applied { exit(AgentSyncFailure.unavailable.exitCode) }
            case "forget-revision":
                try await service.forget(id: parsed.revision!)
                try emit(Forgotten(forgotten: parsed.revision!))
            default: throw AgentSyncFailure.usage
            }
        } catch {
            let failure: AgentSyncFailure
            if error is CancellationError { failure = .cancelled }
            else { failure = (error as? AgentSyncFailure) ?? .unavailable }
            let pauseCommand = command?.name == "pause" || command?.name == "resume"
            try? emit(Failure(error: failure, pauseRequested: pauseCommand ? command?.name == "pause" : nil,
                              applied: pauseCommand ? false : nil))
            exit(failure.exitCode)
        }
    }
}
