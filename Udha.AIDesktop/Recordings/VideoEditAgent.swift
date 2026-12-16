import Foundation

/// "Edit with AI": turns a video into a `udha-video` project folder and opens
/// a Claude session in it, so the person edits by chatting — no timeline.
///
/// The tools live in the repo's `video-agent/` (a uv script symlinked to
/// `~/.local/bin/udha-video`); the session's instructions are that folder's
/// `AGENT.md`, copied into the project as `CLAUDE.md` by `udha-video init`.
/// This is the second user-approved LLM feature after Meetings: the editing
/// model is the Claude Code session itself, nothing is called from the app.
@MainActor
enum VideoEditAgent {
    enum Failure: LocalizedError {
        case toolMissing
        case initFailed(String)
        case spawnFailed
        case alreadyStarting

        var errorDescription: String? {
            switch self {
            case .alreadyStarting: return "The editor is already starting"
            case .toolMissing: return "udha-video isn't installed — symlink video-agent/udha-video into ~/.local/bin"
            case .initFailed(let why): return "Couldn't prepare the video: \(why)"
            case .spawnFailed: return "Couldn't start the editing session"
            }
        }
    }

    private static var opening: Set<String> = []

    static var toolURL: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin/udha-video")
    }

    /// The project sits beside the recording's own files, so deleting the
    /// recording takes its edits with it.
    static func projectURL(folder: URL) -> URL {
        folder.appendingPathComponent("ai-edit", isDirectory: true)
    }

    /// The live editing session for a project, if one is running on this Mac.
    static func session(for project: URL, in store: SessionStateStore) -> SessionSnapshot? {
        let path = project.standardizedFileURL.path
        return store.all.first {
            $0.hostName == nil && URL(fileURLWithPath: $0.directory).standardizedFileURL.path == path
                && $0.state != .exited && $0.state != .crashed
        }
    }

    /// Prepares (or reopens) the project and starts the session. Returns its id.
    /// An editor already running for this video is reused, not doubled.
    static func open(video: URL, title: String, folder: URL, sessions: SessionManager,
                     store: SessionStateStore) async throws -> UUID {
        guard FileManager.default.isExecutableFile(atPath: toolURL.path) else { throw Failure.toolMissing }
        let project = projectURL(folder: folder)
        if let live = session(for: project, in: store) { return live.id }
        // A second click while the first is still transcribing must not start
        // a second editor on the same files.
        guard !opening.contains(project.path) else { throw Failure.alreadyStarting }
        opening.insert(project.path)
        defer { opening.remove(project.path) }
        // Every run, not just the first: init is idempotent, and it is what links the raw
        // screen and camera into a project made before the editor could use them.
        try await runInit(video: video, project: project, sources: rawSources(folder: folder))
        let agent = Agent(
            slug: "video-editor",
            name: "Video editor",
            description: "Edits a video by chat",
            icon: "film",
            prompt: """
            You're editing "\(title)". Get to know it (info, transcript, a contact sheet), then tell me in \
            two lines what it is and the three edits you'd make first. Wait for me before you edit anything.
            """
        )
        pretrust(project)
        // Bypass: the editor only touches its own project folder through
        // udha-video, and a prompt before every cut made chatting with it a chore.
        guard let id = sessions.runAgent(agent, directory: project.path,
                                         extraArgs: ["--permission-mode", "bypassPermissions"])
        else { throw Failure.spawnFailed }
        return id
    }

    /// Marks the project folder trusted in `~/.claude.json`, so the session
    /// doesn't open on Claude's trust dialog (which reads as "Starting").
    /// Only adds a missing entry, and writes atomically: live Claude sessions
    /// rewrite this file too.
    private static func pretrust(_ project: URL) {
        let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude.json")
        guard let data = try? Data(contentsOf: url),
              var root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return }
        var projects = root["projects"] as? [String: Any] ?? [:]
        var entry = projects[project.path] as? [String: Any] ?? [:]
        guard entry["hasTrustDialogAccepted"] as? Bool != true else { return }
        entry["hasTrustDialogAccepted"] = true
        projects[project.path] = entry
        root["projects"] = projects
        guard let out = try? JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted]) else { return }
        try? out.write(to: url, options: .atomic)
    }

    /// The take's separate recordings, so the editor can choose what fills the frame
    /// and lay the camera over the screen however it likes, instead of only cropping
    /// the composited video. A joined or camera-only recording simply has fewer.
    private static func rawSources(folder: URL) -> [(name: String, url: URL)] {
        [("screen", "raw/screen.mov"), ("camera", "raw/camera.mov")].compactMap { name, rel in
            let url = folder.appendingPathComponent(rel)
            return FileManager.default.fileExists(atPath: url.path) ? (name, url) : nil
        }
    }

    private static func runInit(video: URL, project: URL, sources: [(name: String, url: URL)]) async throws {
        _ = try await runTool(["init", video.path, "--dir", project.path]
                              + sources.flatMap { ["--source", "\($0.name)=\($0.url.path)"] }, project: nil)
    }

    /// Runs `udha-video` (in `project` when given) and returns its stdout.
    @discardableResult
    static func runTool(_ args: [String], project: URL?) async throws -> String {
        let tool = toolURL
        guard FileManager.default.isExecutableFile(atPath: tool.path) else { throw Failure.toolMissing }
        return try await Task.detached {
            let p = Process()
            p.executableURL = tool
            p.arguments = (project.map { ["-C", $0.path] } ?? []) + args
            var env = ProcessInfo.processInfo.environment
            let home = FileManager.default.homeDirectoryForCurrentUser.path
            // A GUI app's PATH has neither Homebrew (ffmpeg, uv) nor ~/.local/bin.
            env["PATH"] = ["/opt/homebrew/bin", "/usr/local/bin", "\(home)/.local/bin", env["PATH"] ?? "/usr/bin:/bin"]
                .joined(separator: ":")
            p.environment = env
            let err = Pipe(), out = Pipe()
            p.standardError = err
            p.standardOutput = out
            try p.run()
            // Read before waiting: a chatty tool fills the pipe and never exits otherwise.
            let stdout = out.fileHandleForReading.readDataToEndOfFile()
            let stderr = err.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            if p.terminationStatus != 0 {
                let why = String(data: stderr, encoding: .utf8) ?? ""
                throw Failure.initFailed(why.trimmingCharacters(in: .whitespacesAndNewlines))
            }
            return String(data: stdout, encoding: .utf8) ?? ""
        }.value
    }
}
