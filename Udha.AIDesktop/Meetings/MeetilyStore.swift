import Foundation
import Observation
import SQLite3
import AppKit

/// One meeting recorded by Meetily, with its summary (made locally by Meetily).
nonisolated struct MeetilyMeeting: Identifiable, Hashable, Sendable {
    var id: String
    var title: String
    var createdAt: Date
    /// Seconds of speech in the transcript.
    var seconds: Double
    var segments: Int
    /// "completed", "processing", "failed", or nil when no summary was asked for.
    var summaryStatus: String?
    var summaryMarkdown: String?
}

nonisolated struct MeetilyLine: Identifiable, Hashable, Sendable {
    var id: String
    var at: Double
    var speaker: String?
    var text: String
}

/// Reads Meetily's database. Meetily keeps it open while it runs, so Udha
/// copies the file (and its WAL) to a temp folder and reads the copy: Meetily's
/// own file is never opened.
nonisolated enum MeetilyDatabase {
    static var defaultURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appending(path: "Library/Application Support/com.meetily.ai/meeting_minutes.sqlite")
    }

    nonisolated struct Failure: Error, LocalizedError {
        var message: String
        var errorDescription: String? { message }
    }

    /// Runs `body` against a fresh copy of the database, then deletes the copy.
    static func withCopy<T>(of source: URL = defaultURL, _ body: (OpaquePointer) throws -> T) throws -> T {
        let fm = FileManager.default
        guard fm.fileExists(atPath: source.path) else {
            throw Failure(message: "Meetily's database isn't at \(source.path). Is Meetily installed?")
        }
        let dir = fm.temporaryDirectory.appending(path: "udha-meetily-\(UUID().uuidString)")
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }
        let copy = dir.appending(path: source.lastPathComponent)
        for suffix in ["", "-wal", "-shm"] {
            let from = URL(fileURLWithPath: source.path + suffix)
            if fm.fileExists(atPath: from.path) {
                try fm.copyItem(at: from, to: URL(fileURLWithPath: copy.path + suffix))
            }
        }
        var db: OpaquePointer?
        guard sqlite3_open_v2(copy.path, &db, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK, let db else {
            sqlite3_close(db)
            throw Failure(message: "Couldn't open the copy of Meetily's database.")
        }
        defer { sqlite3_close(db) }
        return try body(db)
    }

    static func rows(_ db: OpaquePointer, _ sql: String, bind: [String] = []) throws -> [[String?]] {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw Failure(message: "Meetily query failed: \(String(cString: sqlite3_errmsg(db)))")
        }
        defer { sqlite3_finalize(stmt) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (i, value) in bind.enumerated() { sqlite3_bind_text(stmt, Int32(i + 1), value, -1, transient) }
        var out: [[String?]] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            out.append((0..<sqlite3_column_count(stmt)).map { col in
                sqlite3_column_text(stmt, col).map { String(cString: $0) }
            })
        }
        return out
    }

    static func meetings(from source: URL = defaultURL) throws -> [MeetilyMeeting] {
        try withCopy(of: source) { db in
            try rows(db, """
                select m.id, m.title, m.created_at, sp.status, sp.result,
                       (select count(*) from transcripts t where t.meeting_id = m.id),
                       (select coalesce(sum(t.duration), 0) from transcripts t where t.meeting_id = m.id)
                from meetings m left join summary_processes sp on sp.meeting_id = m.id
                order by m.created_at desc
                """).compactMap { r in
                guard let id = r[0], let created = r[2].flatMap(parseDate) else { return nil }
                return MeetilyMeeting(id: id, title: r[1] ?? "Untitled meeting", createdAt: created,
                                      seconds: Double(r[6] ?? "") ?? 0, segments: Int(r[5] ?? "") ?? 0,
                                      summaryStatus: r[3], summaryMarkdown: summary(status: r[3], result: r[4]))
            }
        }
    }

    static func transcript(meetingID: String, from source: URL = defaultURL) throws -> [MeetilyLine] {
        try withCopy(of: source) { db in
            try rows(db, """
                select id, coalesce(audio_start_time, 0), speaker, transcript from transcripts
                where meeting_id = ? order by coalesce(audio_start_time, 0), timestamp
                """, bind: [meetingID]).compactMap { r in
                guard let id = r[0], let text = r[3] else { return nil }
                return MeetilyLine(id: id, at: Double(r[1] ?? "") ?? 0, speaker: r[2], text: text)
            }
        }
    }

    /// Meetily's summary Markdown: the English copy when there is one.
    static func summary(status: String?, result: String?) -> String? {
        guard status == "completed", let data = result?.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let english = (json["english_cache"] as? [String: Any])?["markdown"] as? String
        let text = readable(english ?? (json["markdown"] as? String) ?? "")
        return text.isEmpty ? nil : text
    }

    /// Meetily repeats the title as a heading and lists action items as a table;
    /// Udha's Markdown view shows neither well. Tables become "- **Owner**: task (due …)".
    static func readable(_ markdown: String) -> String {
        var lines = markdown.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: "\n")
        if let first = lines.first, first.hasPrefix("# ") { lines.removeFirst() }
        var out: [String] = []
        for line in lines {
            let t = line.trimmingCharacters(in: .whitespaces)
            guard t.hasPrefix("|") else { out.append(line); continue }
            let cells = t.trimmingCharacters(in: CharacterSet(charactersIn: "|"))
                .components(separatedBy: "|")
                .map { $0.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "*")) }
            let joined = cells.joined()
            if joined.allSatisfy({ "-: ".contains($0) }) || cells.first == "Owner" || joined.contains("None noted") { continue }
            let owner = cells.first.flatMap { $0.isEmpty ? nil : $0 } ?? "Someone"
            let task = cells.count > 1 ? cells[1] : ""
            let due = cells.count > 2 && !["", "Not specified"].contains(cells[2]) ? " (due \(cells[2]))" : ""
            out.append("- **\(owner)**: \(task)\(due)")
        }
        return out.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func parseDate(_ s: String) -> Date? {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: s) { return d }
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: s)
    }
}

/// The Meetings section's list when Meetily is the recorder.
@MainActor
@Observable
final class MeetilyStore {
    private(set) var meetings: [MeetilyMeeting] = []
    private(set) var loadError: String?
    private(set) var loadedAt: Date?
    private(set) var transcripts: [String: [MeetilyLine]] = [:]
    var selectedID: String?

    var selected: MeetilyMeeting? { meetings.first { $0.id == selectedID } ?? meetings.first }

    func refresh() async {
        do {
            let list = try await Task.detached(priority: .userInitiated) { try MeetilyDatabase.meetings() }.value
            meetings = list
            loadError = nil
            loadedAt = Date()
            transcripts = [:]
        } catch {
            loadError = error.localizedDescription
        }
    }

    func loadTranscript(for id: String) async {
        guard transcripts[id] == nil else { return }
        do {
            transcripts[id] = try await Task.detached(priority: .userInitiated) {
                try MeetilyDatabase.transcript(meetingID: id)
            }.value
        } catch {
            loadError = error.localizedDescription
        }
    }

    static var appURL: URL? {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.meetily.ai")
            ?? (FileManager.default.fileExists(atPath: "/Applications/meetily.app") ? URL(fileURLWithPath: "/Applications/meetily.app") : nil)
    }

    /// Brings Meetily to the front, where recording starts.
    static func openMeetily() {
        guard let url = appURL else { return }
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
    }
}
