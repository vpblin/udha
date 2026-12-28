import Foundation
import Observation

/// One answer from the configured context tool (`shctx.py ask --json`).
///
/// The tool does the work: a free keyword search over the synced notes (Slack,
/// Linear, GitHub, meetings, local work logs), then one small Haiku
/// call that reads only the top few notes. Udha only asks and shows the answer.
nonisolated struct BrainAnswer: Decodable, Hashable, Sendable {
    nonisolated struct Source: Decodable, Hashable, Identifiable, Sendable {
        var n: Int
        var id: String
        var title: String
        var path: String
        var url: String?
        var sourceType: String?
        var date: String?

        enum CodingKeys: String, CodingKey {
            case n, id, title, path, url, date
            case sourceType = "source_type"
        }

        /// The original source on the web when there is one, else the note file.
        var link: URL? {
            if let url, url.hasPrefix("http://") || url.hasPrefix("https://") { return URL(string: url) }
            return URL(fileURLWithPath: path)
        }

        var kindLabel: String {
            switch sourceType ?? "" {
            case "linear-issue", "linear-project": return "Linear"
            case "github-pr": return "GitHub"
            case "meeting": return "Meeting"
            case "work-log", "agent-ticket-note": return "Work log"
            case "todoist": return "Todoist"
            case let s where s.hasPrefix("slack"): return "Slack"
            default: return "Note"
            }
        }
    }

    nonisolated struct Usage: Decodable, Hashable, Sendable {
        var input: Int
        var output: Int?
        var costUSD: Double?
        var seconds: Double?
        var noteWords: Int?

        enum CodingKeys: String, CodingKey {
            case input, output, seconds
            case costUSD = "cost_usd"
            case noteWords = "note_words"
        }
    }

    /// Whether the tool synced Slack, Linear, GitHub, meetings and work logs before answering.
    nonisolated struct Refresh: Decodable, Hashable, Sendable {
        var ran: Bool
        var ok: Bool?
        var seconds: Double?
        var skipped: String?
    }

    var question: String
    var answer: String
    var answered: Bool
    var used: [Int]
    var sources: [Source]
    var usage: Usage?
    var error: Bool?
    var refreshed: Refresh?
    /// Todoist changes the answer proposes. Nothing happens until Apply.
    var actions: [BrainAction]?
    var actionsDropped: [String]?
    var todoistError: String?

    enum CodingKeys: String, CodingKey {
        case question, answer, answered, used, sources, usage, error, refreshed, actions
        case actionsDropped = "actions_dropped"
        case todoistError = "todoist_error"
    }

    var usedSources: [Source] { sources.filter { used.contains($0.n) } }
    var otherSources: [Source] { sources.filter { !used.contains($0.n) } }
}

/// One proposed Todoist change, already resolved to ids by the tool. Sent back unchanged on Apply.
nonisolated struct BrainAction: Codable, Hashable, Sendable {
    var op: String
    var summary: String
    var taskId: String?
    var content: String?
    var description: String?
    var projectId: String?
    var sectionId: String?
    var labels: [String]?
    var due: String?
    var priority: String?

    enum CodingKeys: String, CodingKey {
        case op, summary, content, description, labels, due, priority
        case taskId = "task_id"
        case projectId = "project_id"
        case sectionId = "section_id"
    }
}

nonisolated struct BrainApplyResult: Decodable, Hashable, Sendable {
    var summary: String
    var ok: Bool
    var error: String?
    var url: String?
}

nonisolated struct BrainError: Error, LocalizedError {
    var message: String
    var errorDescription: String? { message }
}

/// Runs the context tool. Nothing here talks to Claude directly.
enum BrainClient {
    nonisolated static func expand(_ path: String) -> String { (path as NSString).expandingTildeInPath }

    nonisolated static func decode(_ data: Data) throws -> BrainAnswer {
        do {
            return try JSONDecoder().decode(BrainAnswer.self, from: data)
        } catch {
            let text = String(data: data, encoding: .utf8) ?? ""
            throw BrainError(message: "The context tool gave an unreadable answer: \(text.suffix(300))")
        }
    }

    static func ask(_ question: String, config: BrainConfig, todoistToken: String?) async throws -> BrainAnswer {
        let data = try await run(["ask", "--no-refresh", "--json", "--", question], config: config, todoistToken: todoistToken)
        return try decode(data)
    }

    /// Today's daily page (built from the notes, no AI call).
    static func daily(config: BrainConfig, todoistToken: String?) async throws -> (path: String, markdown: String) {
        let data = try await run(["daily", "--json"], config: config, todoistToken: todoistToken)
        struct Page: Decodable { var path: String; var markdown: String }
        guard let page = try? JSONDecoder().decode(Page.self, from: data) else {
            throw BrainError(message: "The daily page gave an unreadable reply: \(String(data: data, encoding: .utf8)?.suffix(300) ?? "")")
        }
        return (page.path, page.markdown)
    }

    /// Applies the actions an answer proposed. Called only from the Apply button.
    static func apply(_ actions: [BrainAction], config: BrainConfig, todoistToken: String?) async throws -> [BrainApplyResult] {
        let payload = try JSONEncoder().encode(actions)
        let data = try await run(["todoist-apply", "-"], config: config, todoistToken: todoistToken, stdin: payload)
        struct Reply: Decodable { var results: [BrainApplyResult]?; var error: String? }
        guard let reply = try? JSONDecoder().decode(Reply.self, from: data) else {
            throw BrainError(message: "Todoist apply gave an unreadable reply: \(String(data: data, encoding: .utf8)?.suffix(300) ?? "")")
        }
        if let e = reply.error { throw BrainError(message: e) }
        return reply.results ?? []
    }

    /// Runs `shctx.py <args>`. The Todoist token goes in through the environment for this run only.
    private static func run(_ args: [String], config: BrainConfig, todoistToken: String?, stdin: Data? = nil) async throws -> Data {
        let folder = expand(config.contextFolder)
        let script = (folder as NSString).appendingPathComponent("shctx.py")
        guard FileManager.default.fileExists(atPath: script) else {
            throw BrainError(message: "The context tool isn't at \(script). Set the folder in config.json under brain.contextFolder.")
        }
        let python = expand(config.python)
        return try await Task.detached(priority: .userInitiated) {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: python)
            process.arguments = [script] + args
            process.currentDirectoryURL = URL(fileURLWithPath: folder)
            let home = FileManager.default.homeDirectoryForCurrentUser.path
            var env = ["HOME": home, "USER": NSUserName(), "LANG": "en_US.UTF-8",
                       "PATH": "/usr/bin:/bin:/usr/sbin:/sbin"]
            if args.first == "todoist-apply", let todoistToken, !todoistToken.isEmpty { env["SHCTX_TODOIST_TOKEN"] = todoistToken }
            process.environment = env
            let out = Pipe(), err = Pipe(), input = Pipe()
            process.standardOutput = out
            process.standardError = err
            process.standardInput = input
            do { try process.run() } catch {
                throw BrainError(message: "Couldn't start \(python): \(error.localizedDescription)")
            }
            if let stdin { input.fileHandleForWriting.write(stdin) }
            try? input.fileHandleForWriting.close()
            // Read before waiting, so a full pipe can't stall the tool.
            let data = out.fileHandleForReading.readDataToEndOfFile()
            let errData = err.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            if data.isEmpty {
                let detail = String(data: errData, encoding: .utf8) ?? ""
                throw BrainError(message: "The context tool stopped (exit \(process.terminationStatus)): \(detail.suffix(300))")
            }
            return data
        }.value
    }

    /// When the last full sync finished (state/last-sync.json), else when the notes were last rebuilt.
    static func notesBuiltAt(config: BrainConfig) -> Date? {
        let folder = expand(config.contextFolder) as NSString
        for (file, key) in [("state/last-sync.json", "finished_at"), ("local/status.json", "built_at")] {
            if let data = FileManager.default.contents(atPath: folder.appendingPathComponent(file)),
               let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let stamp = json[key] as? String,
               let date = ISO8601DateFormatter().date(from: stamp) {
                return date
            }
        }
        return nil
    }
}

/// The Brain section's questions and answers for this run of the app.
@MainActor
@Observable
final class BrainStore {
    struct Turn: Identifiable, Hashable {
        let id = UUID()
        var question: String
        var answer: BrainAnswer?
        var failure: String?
        var applying = false
        var applied: [BrainApplyResult]?
        var applyError: String?
    }

    /// Newest first.
    private(set) var turns: [Turn] = []
    private(set) var daily: (path: String, markdown: String)?
    private(set) var dailyError: String?
    private(set) var loadingDaily = false

    func loadDaily(config: BrainConfig, todoistToken: String?) async {
        guard !loadingDaily else { return }
        loadingDaily = true
        defer { loadingDaily = false }
        do {
            daily = try await BrainClient.daily(config: config, todoistToken: todoistToken)
            dailyError = nil
        } catch {
            dailyError = error.localizedDescription
        }
    }

    func hideDaily() { daily = nil; dailyError = nil }
    private(set) var isAnswering = false
    private(set) var notesBuiltAt: Date?

    func refreshStatus(config: BrainConfig) {
        notesBuiltAt = BrainClient.notesBuiltAt(config: config)
    }

    func ask(_ question: String, config: BrainConfig, todoistToken: String?) async {
        let q = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, !isAnswering else { return }
        isAnswering = true
        defer { isAnswering = false }
        var turn = Turn(question: q)
        do {
            let answer = try await BrainClient.ask(q, config: config, todoistToken: todoistToken)
            turn.answer = answer
            if answer.error == true { turn.failure = answer.answer }
        } catch {
            turn.failure = error.localizedDescription
        }
        turns.insert(turn, at: 0)
        refreshStatus(config: config)
    }

    func apply(turn id: UUID, config: BrainConfig, todoistToken: String?) async {
        guard let i = turns.firstIndex(where: { $0.id == id }), !turns[i].applying,
              turns[i].applied == nil, let actions = turns[i].answer?.actions, !actions.isEmpty else { return }
        turns[i].applying = true
        turns[i].applyError = nil
        let results: [BrainApplyResult]?
        var failure: String?
        do { results = try await BrainClient.apply(actions, config: config, todoistToken: todoistToken) } catch {
            results = nil
            failure = error.localizedDescription
        }
        guard let j = turns.firstIndex(where: { $0.id == id }) else { return }
        turns[j].applying = false
        turns[j].applied = results
        turns[j].applyError = failure
    }

    func clear() { turns.removeAll() }
}
