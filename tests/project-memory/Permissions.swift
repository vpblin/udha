import Foundation

enum SessionTool { case claude, codex, other }
enum ClaudeStatusSidecar {
    static var supportDirectory: URL { fatalError("No installation in argument tests") }
}

@main struct Permissions {
    static func main() throws {
        precondition(AttentionAgent.checkpointPermissions(for: nil).isEmpty)
        precondition(AttentionAgent.checkpointPermissions(for: .other).isEmpty)
        for tool in [SessionTool.claude, .codex] {
            let defaults = try AttentionAgent.configurationArguments(for: tool, scriptPath: "/test path/server.py", mailboxPath: "/test path/session")
            precondition(!defaults.joined().contains("approve") && !defaults.contains("--allowedTools"))
            let args = AttentionAgent.checkpointPermissions(for: tool)
            let names = ["project_context","project_checkpoint"]
            if tool == .claude {
                precondition(args == ["--allowedTools"] + names.map { "mcp__udha_attention__" + $0 })
            } else {
                precondition(args == names.flatMap { ["-c","mcp_servers.udha_attention.tools.\($0).approval_mode=\"approve\""] })
            }
            precondition(!args.joined().contains("project_live") && !args.joined().contains("project_suggest"))
        }
        print("Session permission checks passed")
    }
}
