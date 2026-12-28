import Foundation
import Testing
@testable import Udha_AIDesktop

@MainActor
struct SessionIsolationTests {
    /// A `tmux kill-server` run inside a session must not reach the server the
    /// session lives on. The outer server is a private one, addressed by socket.
    @Test func killServerInsideASessionLeavesItsServerAlone() throws {
        let dir = URL(fileURLWithPath: "/private/tmp/udha-iso-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let socket = dir.appendingPathComponent("outer").path

        func outer(_ args: [String]) throws -> Int32 {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: TmuxSession.tmuxPath)
            p.arguments = ["-S", socket, "-f", "/dev/null"] + args
            p.environment = ["PATH": "/usr/bin:/bin", "HOME": dir.path]
            p.standardInput = FileHandle.nullDevice
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            try p.run()
            p.waitUntilExit()
            return p.terminationStatus
        }
        defer { _ = try? outer(["kill-server"]) }

        // The inner folder is overridden so the test never uses the real one.
        let inner = dir.appendingPathComponent("inner")
        try FileManager.default.createDirectory(at: inner, withIntermediateDirectories: true)
        let script = "printf '%s|%s' \"$TMUX\" \"$TMUX_TMPDIR\" > seen; "
            + "test -z \"$TMUX\" && test \"$TMUX_TMPDIR\" = '\(inner.path)' && \(TmuxSession.tmuxPath) kill-server; "
            + "touch done; sleep 30"
        let session = TmuxSession(id: UUID(), label: "iso", directory: dir.path,
                                  command: "/bin/sh", args: ["-c", script],
                                  env: ["TMUX_TMPDIR": inner.path])
        try #require(outer(["new-session", "-d", "-s", "iso", "-c", dir.path, session.launchCommand()]) == 0)
        let done = dir.appendingPathComponent("done").path
        for _ in 0..<100 where !FileManager.default.fileExists(atPath: done) { Thread.sleep(forTimeInterval: 0.05) }

        #expect(FileManager.default.fileExists(atPath: done))
        #expect(try String(contentsOf: dir.appendingPathComponent("seen"), encoding: .utf8) == "|\(inner.path)")
        #expect(try outer(["has-session", "-t", "iso"]) == 0)
    }

    @Test func sessionsGetTheirOwnTmuxFolderByDefault() {
        let line = TmuxSession(id: UUID(), label: "a", directory: "/tmp", command: "claude", args: []).launchCommand()
        #expect(line.contains("TMUX='' TMUX_PANE='' TMUX_TMPDIR="))
        #expect(line.contains("/inner-tmux"))
    }

    @Test func resumeReopensTheConversationAndNeverReplaysACommand() {
        #expect(SessionManager.resumeArgs(tool: .claude, args: ["--resume", "/old", "--permission-mode", "plan"],
                                          transcript: "/new")
                == ["--permission-mode", "plan", "--resume", "/new"])
        #expect(SessionManager.resumeArgs(tool: .claude, args: ["--permission-mode", "plan"], transcript: nil)
                == ["--permission-mode", "plan"])
        #expect(SessionManager.resumeArgs(tool: .codex, args: ["--sandbox", "read-only"], transcript: nil)
                == ["--sandbox", "read-only", "resume"])
        #expect(SessionManager.resumeArgs(tool: nil, args: ["-c", "deploy"], transcript: nil) == nil)
    }

    /// Sessions launched before the move out of /tmp keep writing there.
    @Test func anOldStatusFeedIsStillFound() throws {
        let id = UUID(), old = URL(fileURLWithPath: "/tmp/udha/status")
        #expect(!ClaudeStatusSidecar.usesLegacyFeed(id))
        try FileManager.default.createDirectory(at: old, withIntermediateDirectories: true)
        let feed = old.appendingPathComponent(id.uuidString.lowercased() + ".jsonl")
        try Data("{}\n".utf8).write(to: feed)
        defer { try? FileManager.default.removeItem(at: feed) }
        #expect(ClaudeStatusSidecar.usesLegacyFeed(id) && ClaudeStatusSidecar.eventsFile(for: id).path == feed.path)
    }
}
