import Foundation
import SQLite3
import CryptoKit

struct InboxLine: Codable, Hashable, Identifiable {
    let ts: String
    let author: String
    let text: String
    var id: String { ts }
    var date: Date { Date(timeIntervalSince1970: Double(ts) ?? 0) }
}
struct InboxThread: Codable, Identifiable {
    let team: String, domain: String, channel: String, parent: String
    let updated: Date
    let messages: [InboxLine]
    var id: String { [team,channel,parent].joined(separator: "/") }
    var title: String { String(messages.first?.text.prefix(72) ?? "Slack thread") }
    func link(_ ts: String) -> URL? {
        guard SlackAddress.validTS(ts), domain.range(of: #"^[a-z0-9-]+(?:[.]slack[.]com)?$"#, options: .regularExpression) != nil,
              channel.range(of: "^[A-Z0-9]+$", options: .regularExpression) != nil else { return nil }
        let domain = self.domain.hasSuffix(".slack.com") ? self.domain : self.domain + ".slack.com"
        return URL(string: "https://\(domain)/archives/\(channel)/p\(ts.replacingOccurrences(of: ".", with: ""))") }
    var revision: String {
        let data = (try? JSONEncoder.sorted.encode(messages)) ?? Data()
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
private extension JSONEncoder {
    static var sorted: JSONEncoder { let e = JSONEncoder(); e.outputFormatting = .sortedKeys; return e }
}
struct InboxClaim: Codable { let text: String; let sources: [Int] }
struct InboxAnswer: Identifiable, Codable {
    var id = UUID()
    let question: String, revision: String
    let claims: [InboxClaim]
    let timestamps: [String]
    var date = Date()
}

final class InboxStore {
    private let db: OpaquePointer
    init(directory: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        let file = directory.appendingPathComponent("inbox.sqlite")
        var ptr: OpaquePointer?
        guard sqlite3_open(file.path, &ptr) == SQLITE_OK, let ptr else { sqlite3_close(ptr); throw AskInboxError(message: "Cannot open the Inbox database.") }
        db = ptr
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        _ = try rows("PRAGMA secure_delete=ON")
        _ = try rows("CREATE TABLE IF NOT EXISTS threads(id TEXT PRIMARY KEY, payload TEXT NOT NULL)")
        _ = try rows("CREATE VIRTUAL TABLE IF NOT EXISTS messages USING fts5(scope UNINDEXED, ts UNINDEXED, body)")
        _ = try rows("CREATE TABLE IF NOT EXISTS answers(id TEXT PRIMARY KEY, scope TEXT NOT NULL, payload TEXT NOT NULL)")
    }
    deinit { sqlite3_close(db) }

    @discardableResult
    private func rows(_ sql: String, _ args: [String] = []) throws -> [String] {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { throw AskInboxError(message: "Could not prepare Inbox storage.") }
        defer { sqlite3_finalize(statement) }
        for (n,arg) in args.enumerated() {
            guard sqlite3_bind_text(statement, Int32(n+1), arg, Int32(arg.utf8.count), unsafeBitCast(-1, to: sqlite3_destructor_type.self)) == SQLITE_OK else { throw AskInboxError(message: "Could not bind Inbox data.") }
        }
        var result: [String] = []
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_DONE: return result
            case SQLITE_ROW: if let value = sqlite3_column_text(statement,0) { result.append(String(cString:value)) }
            default: throw AskInboxError(message: "Could not read or write Inbox storage.")
            }
        }
    }
    private func transaction(_ change: () throws -> Void) throws {
        try rows("BEGIN IMMEDIATE")
        do { try change(); try rows("COMMIT") }
        catch { _ = try? rows("ROLLBACK"); throw error }
    }
    func save(_ thread: InboxThread) throws {
        try transaction {
            try rows("INSERT OR REPLACE INTO threads VALUES(?,?)",[thread.id, String(decoding:try JSONEncoder().encode(thread),as:UTF8.self)])
            try rows("DELETE FROM messages WHERE scope=?",[thread.id])
            for m in thread.messages { try rows("INSERT INTO messages VALUES(?,?,?)",[thread.id,m.ts,m.author+" "+m.text]) }
        }
    }
    func threads() throws -> [InboxThread] {
        try rows("SELECT payload FROM threads").map { try JSONDecoder().decode(InboxThread.self,from:Data($0.utf8)) }.sorted { $0.updated > $1.updated }
    }
    func forget(_ scope: String) throws {
        try transaction {
            try rows("DELETE FROM answers WHERE scope=?",[scope]); try rows("DELETE FROM messages WHERE scope=?",[scope]); try rows("DELETE FROM threads WHERE id=?",[scope])
        }
    }
    func evidence(_ question: String, in thread: InboxThread) throws -> [InboxLine] {
        let tokens = question.lowercased().split { !$0.isLetter && !$0.isNumber }.prefix(24)
        let query = tokens.map { "\"\($0)\"" }.joined(separator:" OR ")
        let hits = query.isEmpty ? [] : try rows("SELECT ts FROM messages WHERE scope=? AND messages MATCH ? ORDER BY bm25(messages) LIMIT 8",[thread.id,query])
        var wanted = Set(hits)
        if let root = thread.messages.first { wanted.insert(root.ts) }
        wanted.formUnion(thread.messages.suffix(5).map(\.ts))
        return thread.messages.filter { wanted.contains($0.ts) }
    }
    func save(_ answer: InboxAnswer, scope: String) throws {
        try rows("INSERT INTO answers VALUES(?,?,?)",[answer.id.uuidString,scope,String(decoding:try JSONEncoder().encode(answer),as:UTF8.self)])
    }
    func answers(_ scope: String) throws -> [InboxAnswer] {
        try rows("SELECT payload FROM answers WHERE scope=? ORDER BY rowid DESC",[scope]).map { try JSONDecoder().decode(InboxAnswer.self,from:Data($0.utf8)) }
    }
}


struct AskInboxError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}
