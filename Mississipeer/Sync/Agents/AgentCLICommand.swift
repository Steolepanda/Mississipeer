#if os(macOS)
import Foundation
import PeerSyncKit

struct AgentCLICommand: Sendable {
    var name: String
    var folder: UUID?
    var path: String?
    var files: [String] = []
    var peers: [String] = []
    var revision: String?
    var timeout: TimeInterval
    var page = 1
    var localOnly = false
    var hold: String?
    var agent: String?

    static func parse(_ arguments: [String]) throws -> Self {
        guard let name = arguments.first,
              ["status", "revision", "checkpoint", "wait-until-synced", "pause", "resume", "forget-revision",
               "hold", "renew", "release", "claude-hook", "help", "--help"].contains(name) else {
            throw AgentSyncFailure.usage
        }
        var result = Self(name: name, timeout: ["pause", "resume", "hold", "release"].contains(name) ? 30 : AgentSyncService.defaultWaitTimeout)
        var seen = Set<String>()
        var index = 1
        while index < arguments.count {
            let flag = arguments[index]
            index += 1
            if flag == "--json" { continue }
            if flag == "--local-only" {
                guard seen.insert(flag).inserted else { throw AgentSyncFailure.usage }
                result.localOnly = true
                continue
            }
            guard index < arguments.count else { throw AgentSyncFailure.usage }
            let value = arguments[index]
            index += 1
            if !["--file", "--peer"].contains(flag), !seen.insert(flag).inserted { throw AgentSyncFailure.usage }
            switch flag {
            case "--folder":
                guard let id = UUID(uuidString: value) else { throw AgentSyncFailure.usage }
                result.folder = id
            case "--path": result.path = value
            case "--file": result.files.append(value)
            case "--peer": result.peers.append(value)
            case "--revision": result.revision = value
            case "--hold":
                guard AgentHold.isValidSession(value) else { throw AgentSyncFailure.usage }
                result.hold = value
            case "--agent": result.agent = value
            case "--timeout":
                guard let seconds = Double(value), seconds.isFinite, seconds > 0, seconds <= 86400 else {
                    throw AgentSyncFailure.usage
                }
                result.timeout = seconds
            case "--page":
                guard let page = Int(value), page > 0 else { throw AgentSyncFailure.usage }
                result.page = page
            default: throw AgentSyncFailure.usage
            }
        }
        guard result.folder == nil || result.path == nil,
              result.files.count <= 256, Set(result.files).count == result.files.count,
              result.files.allSatisfy(SyncthingRelativePathSafety.isValid),
              result.peers.count <= 256, Set(result.peers).count == result.peers.count,
              result.peers.allSatisfy(AgentSyncKey.isValid) else { throw AgentSyncFailure.usage }
        let selection = result.folder != nil || result.path != nil
        switch name {
        case "revision", "checkpoint":
            guard selection, !result.files.isEmpty else { throw AgentSyncFailure.usage }
        case "pause", "resume", "hold":
            guard selection else { throw AgentSyncFailure.usage }
        case "renew", "release":
            guard result.hold != nil else { throw AgentSyncFailure.usage }
        case "wait-until-synced", "forget-revision":
            guard let id = result.revision, AgentSyncKey.isValid(id) else { throw AgentSyncFailure.usage }
        case "status":
            guard result.files.isEmpty || selection else { throw AgentSyncFailure.usage }
        default: break
        }
        let allowed: Set<String>
        switch name {
        case "status": allowed = ["--folder", "--path", "--file", "--page"]
        case "revision", "checkpoint": allowed = ["--folder", "--path", "--file", "--peer"]
        case "wait-until-synced": allowed = ["--revision", "--timeout", "--local-only"]
        case "pause", "resume": allowed = ["--folder", "--path", "--timeout"]
        case "forget-revision": allowed = ["--revision"]
        case "hold": allowed = ["--folder", "--path", "--hold", "--agent", "--timeout"]
        case "renew": allowed = ["--hold"]
        case "release": allowed = ["--hold", "--timeout"]
        default: allowed = []
        }
        let used = seen.union(result.files.isEmpty ? [] : ["--file"]).union(result.peers.isEmpty ? [] : ["--peer"])
        guard used.isSubset(of: allowed) else { throw AgentSyncFailure.usage }
        return result
    }

    static let help = """
    mississipeerctl — local agent sync coordination (macOS; JSON schema 1)
      status [--folder UUID | --path PATH] [--file RELATIVE_PATH ...] [--page N]
      checkpoint (--folder UUID | --path PATH) --file RELATIVE_PATH ... [--peer KEY ...]
      revision   (--folder UUID | --path PATH) --file RELATIVE_PATH ... [--peer KEY ...]
      wait-until-synced --revision KEY [--local-only] [--timeout SECONDS]
      pause  (--folder UUID | --path PATH) [--timeout SECONDS]
      resume (--folder UUID | --path PATH) [--timeout SECONDS]
      forget-revision --revision KEY
      hold    (--folder UUID | --path PATH) [--agent NAME] [--hold KEY] [--timeout SECONDS]
      renew   --hold KEY
      release --hold KEY [--timeout SECONDS]
      claude-hook   reads a Claude Code hook event on stdin; silent, always exits 0
    All commands emit JSON except help. --json is accepted for compatibility.
    --file paths are relative to the synced folder root, including with --path.
    checkpoint scans and verifies saved bytes; revision observes the global index.
    Wait requires exact local bytes and every captured peer's completed index.
    --local-only waits for incoming files without requiring peer receipt.
    Pause persists until explicitly resumed. It is not a filesystem lock.
    hold keeps a folder still until released; unrenewed, it expires after 30
    minutes and sync resumes once files are quiet. Start work on applied:true.
    Exits: 0 success; 2 timeout; 3 unavailable/blocked; 4 changed revision/unknown hold;
           5 invalid token/unsafe path; 64 usage; 130 cancelled.
    """
}
#endif
