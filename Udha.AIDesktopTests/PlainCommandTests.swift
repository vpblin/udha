import Foundation
import Testing
@testable import Udha_AIDesktop

@MainActor
struct PlainCommandTests {
    /// Runs a typed command the way a session does, on a private tmux server.
    private func withSession(_ script: String, _ check: (URL, ([String]) throws -> Int32) throws -> Void) throws {
        let launch = try #require(UdhaNewSessionSheet.plainCommand(script, remote: false))
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: dir) }
        let session = TmuxSession(id: UUID(), label: "test", directory: dir.path,
                                  command: launch.command, args: launch.args)
        let socket = dir.appendingPathComponent("tmux").path
        func tmux(_ args: [String]) throws -> Int32 {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: TmuxSession.tmuxPath)
            process.arguments = ["-S", socket, "-f", "/dev/null"] + args
            process.currentDirectoryURL = dir
            process.environment = ["PATH": "/usr/bin:/bin", "HOME": dir.path, "ZDOTDIR": dir.path]
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            try process.run()
            process.waitUntilExit()
            return process.terminationStatus
        }
        defer { _ = try? tmux(["kill-server"]) }
        try #require(tmux(["new-session", "-d", "-s", "test", session.launchCommand()]) == 0)
        try check(dir, tmux)
    }

    private func waitFor(_ text: String, in file: URL) -> Bool {
        for _ in 0..<100 {
            if (try? String(contentsOf: file, encoding: .utf8)) == text { return true }
            Thread.sleep(forTimeInterval: 0.05)
        }
        return false
    }

    @Test func runsLocalCommandAsOneScriptAndKeepsAShell() throws {
        let script = #"printf '%s' "two words" | tr a-z A-Z > result && printf '%s' '!' >> result; exit 3"#
        try withSession(script) { dir, tmux throws in
            #expect(waitFor("TWO WORDS!", in: dir.appendingPathComponent("result")))
            #expect(try tmux(["send-keys", "-t", "test", "printf open > shell", "Enter"]) == 0)
            #expect(waitFor("open", in: dir.appendingPathComponent("shell")))
        }
    }

    @Test func interruptStopsTheCommandAndKeepsAShell() throws {
        try withSession("printf ready > result; sleep 30; printf late > result") { dir, tmux throws in
            #expect(waitFor("ready", in: dir.appendingPathComponent("result")))
            #expect(try tmux(["send-keys", "-t", "test", "C-c"]) == 0)
            Thread.sleep(forTimeInterval: 0.5)
            #expect(try tmux(["send-keys", "-t", "test", "printf open > shell", "Enter"]) == 0)
            #expect(waitFor("open", in: dir.appendingPathComponent("shell")))
            #expect(waitFor("ready", in: dir.appendingPathComponent("result")))
        }
    }

    @Test func rejectsInvalidAndRemoteCommands() {
        for input in ["", "  \t\n", "echo\0ignored"] {
            #expect(UdhaNewSessionSheet.plainCommand(input, remote: false) == nil)
        }
        #expect(UdhaNewSessionSheet.plainCommand("echo test", remote: true) == nil)
    }

    @Test func agentRunNeverReplaysAScript() throws {
        let plain = try #require(UdhaNewSessionSheet.plainCommand("echo sample", remote: false))
        let fromScript = SessionManager.agentLaunch(from: SessionConfig(
            label: "example", directory: "/tmp", command: plain.command, args: plain.args))
        #expect(fromScript.command == "claude")
        #expect(fromScript.args == SessionConfig.defaultClaudeArgs)
        let fromCodex = SessionManager.agentLaunch(from: SessionConfig(
            label: "example", directory: "/tmp", command: "codex", args: ["--sandbox", "read-only"]))
        #expect(fromCodex.command == "codex")
        #expect(fromCodex.args == ["--sandbox", "read-only"])
    }
}
