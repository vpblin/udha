import Foundation
import SQLite3

/// Inputs are restricted to enabled canonical project folders by the caller.
/// Use numerical metadata only. No transcript traversal or model request.
nonisolated struct TokenMeter: Sendable {
    let codexHome: URL
    let statusFile: @Sendable (UUID) -> URL

    struct Sample: Sendable {
        var claude: Int64?
        var codex: Int64?
    }

    func read(folder: String, sessions: [UUID]) -> Sample {
        Sample(claude: claudeTotal(folder:folder, sessions:sessions), codex: codexTotal(folder:folder))
    }

    private struct Status: Decodable {
        let session_id: String
        let cwd: String?
        let workspace: Workspace?
        let context_window: Window
        struct Workspace: Decodable { let project_dir: String? }
        struct Window: Decodable { let total_input_tokens: Int64; let total_output_tokens: Int64 }
    }

    private func claudeTotal(folder: String, sessions: [UUID]) -> Int64? {
        var totals = [String:Int64]()
        for id in sessions {
            let file = statusFile(id)
            guard let attrs = try? file.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey]),
                  attrs.isRegularFile == true, attrs.isSymbolicLink != true, (attrs.fileSize ?? .max) <= 256 * 1024,
                  let data = try? Data(contentsOf:file), let status = try? JSONDecoder().decode(Status.self,from:data),
                  !status.session_id.isEmpty, let dir = status.workspace?.project_dir ?? status.cwd,
                  URL(fileURLWithPath:dir).standardizedFileURL.resolvingSymlinksInPath().path == folder else { continue }
            let window = status.context_window
            guard window.total_input_tokens >= 0, window.total_output_tokens >= 0 else { continue }
            let (sum, overflow) = window.total_input_tokens.addingReportingOverflow(window.total_output_tokens)
            guard !overflow else { continue }
            // --resume and login rotation can have two snapshots for one conversation.
            totals[status.session_id] = max(totals[status.session_id] ?? 0,sum)
        }
        guard !totals.isEmpty else { return nil }
        var result: Int64 = 0
        for count in totals.values {
            guard count <= Int64.max - result else { return nil }
            result += count
        }
        return result
    }

    private func codexTotal(folder: String) -> Int64? {
        // This is a local CLI implementation detail. Do not guess when the
        // schema changes, the DB is inaccessible, or a folder has no readings.
        guard let files = try? FileManager.default.contentsOfDirectory(at:codexHome,includingPropertiesForKeys:nil),
              let dbURL = files.filter({ $0.lastPathComponent.range(of:#"^state_[0-9]+\.sqlite$"#,options:.regularExpression) != nil })
                .max(by: { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }),
              let attrs = try? dbURL.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey]),
              attrs.isRegularFile == true, attrs.isSymbolicLink != true else { return nil }
        var db: OpaquePointer?
        guard sqlite3_open_v2(dbURL.path,&db,SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX,nil) == SQLITE_OK else {
            sqlite3_close(db)
            return nil
        }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db,150)
        var stmt: OpaquePointer?
        let query = "SELECT SUM(tokens_used) FROM threads WHERE cwd = ? COLLATE BINARY AND typeof(tokens_used) = 'integer' AND tokens_used > 0"
        guard sqlite3_prepare_v2(db,query,-1,&stmt,nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_bind_text(stmt,1,folder,-1,unsafeBitCast(-1,to:sqlite3_destructor_type.self)) == SQLITE_OK,
              sqlite3_step(stmt) == SQLITE_ROW, sqlite3_column_type(stmt,0) == SQLITE_INTEGER else { return nil }
        return sqlite3_column_int64(stmt,0)
    }

    /// No names, patch, command output or branch names leave this function.
    /// Never run a repository command for an ancestor or a configured remote.
    static func gitChanges(_ folder: String) -> Int? {
        guard FileManager.default.fileExists(atPath:folder + "/.git") else { return nil }
        let task = Process(), pipe = Pipe()
        task.executableURL = URL(fileURLWithPath:"/usr/bin/git")
        task.currentDirectoryURL = URL(fileURLWithPath:folder)
        task.environment = ["PATH":"/usr/bin:/bin","GIT_TERMINAL_PROMPT":"0","GIT_CONFIG_NOSYSTEM":"1",
                            "GIT_CONFIG_GLOBAL":"/dev/null","GIT_NO_LAZY_FETCH":"1"]
        task.arguments = ["--no-optional-locks","-c","core.fsmonitor=false","status","--porcelain=v1","-z",
                          "--no-renames","--untracked-files=normal","--ignore-submodules=all","--","."]
        task.standardOutput = pipe
        task.standardError = FileHandle.nullDevice
        task.standardInput = FileHandle.nullDevice
        do { try task.run() } catch { return nil }
        let deadline = DispatchWorkItem { if task.isRunning { task.terminate() } }
        DispatchQueue.global().asyncAfter(deadline:.now() + 4, execute:deadline)
        defer { deadline.cancel() }
        var count = 0
        while true {
            let chunk = pipe.fileHandleForReading.availableData
            if chunk.isEmpty { break }
            count += chunk.reduce(0) { $0 + ($1 == 0 ? 1 : 0) }
        }
        task.waitUntilExit()
        return task.terminationStatus == 0 ? count : nil
    }
}
