#if os(macOS)
import Foundation

/// The text the app hands out so agents hold a folder while they work
/// (DEC-0040). Mississipeer never reads any of it back: agents follow it by
/// running `mississipeerctl`.
enum AgentSetupGuide {
    static let instructionsFileName = "AGENT-SYNC.md"

    static func shellQuoted(_ path: String) -> String {
        "'" + path.replacingOccurrences(of: "'", with: #"'\''"#) + "'"
    }

    /// The `hooks` value for Claude Code's `~/.claude/settings.json`.
    static func claudeCodeSettings(ctl: String) throws -> String {
        let command: [String: Any] = ["type": "command", "command": shellQuoted(ctl) + " claude-hook", "timeout": 30]
        var hooks: [String: Any] = [:]
        for event in AgentHookEvent.installed {
            hooks[event.rawValue] = [["hooks": [command]]]
        }
        let data = try JSONSerialization.data(
            withJSONObject: ["hooks": hooks], options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        )
        return String(decoding: data, as: UTF8.self)
    }

    static func instructions(ctl: String) -> String {
        """
        # Sync instructions for coding agents

        Mississipeer syncs this folder to other devices. Hold it while you work, so
        half-finished changes are not sent and incoming changes do not land under you.

        If `mississipeerctl` is not at the path below, this device does not need these
        steps: carry on without them. If Claude Code's Mississipeer hooks are installed,
        they already do this.

        1. Before your first change, from inside this folder:

           ```sh
           \(shellQuoted(ctl)) hold --path "$PWD" --agent "Your name"
           ```

           Keep the `hold` value it prints. Start only when it says `"applied":true`.

        2. Renew at least every 20 minutes. A hold not renewed for 30 minutes expires:

           ```sh
           \(shellQuoted(ctl)) renew --hold HOLD
           ```

        3. When your work is finished and saved, or if you stop early:

           ```sh
           \(shellQuoted(ctl)) release --hold HOLD
           ```

        If `renew` reports `holdNotFound`, the owner chose to sync now or the hold
        expired. Do not take a new hold for the same piece of work without asking.

        A hold pauses sync. It does not lock files against other programs.
        Git data and generated files are not synced.
        """ + "\n"
    }
}

/// The Claude Code hook events `mississipeerctl claude-hook` acts on.
enum AgentHookEvent: String {
    case userPromptSubmit = "UserPromptSubmit"
    case preToolUse = "PreToolUse"
    case stop = "Stop"
    case sessionEnd = "SessionEnd"

    static let installed: [AgentHookEvent] = [.userPromptSubmit, .preToolUse, .stop, .sessionEnd]
}

/// The fields read from a hook's stdin. Everything else is ignored.
struct AgentHookInput: Decodable {
    var session_id: String
    var cwd: String
    var hook_event_name: String
}
#endif
