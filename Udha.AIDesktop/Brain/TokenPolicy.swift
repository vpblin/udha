import Foundation

/// One policy for the two local MCP clients. This only tunes Udha's output.
/// The CLI's model, context window, credentials and permissions stay unchanged.
enum TokenMode: String, CaseIterable, Codable, Identifiable {
    case automatic = "Auto", economy = "Economy", balanced = "Balanced", deep = "Deep"
    var id: String { rawValue }

    var results: Int {
        switch self { case .economy: 1; case .deep: 10; default: 3 }
    }
    var lessons: Int {
        switch self { case .economy: 1; case .deep: 8; default: 3 }
    }
    var excerpt: Int {
        switch self { case .economy: 140; case .deep: 1800; default: 320 }
    }
    var guidance: String {
        switch self {
        case .automatic: "Choose by task. Use Balanced when the task is unclear."
        case .economy: "Answer briefly. Start with one targeted lookup. Expand when evidence is incomplete."
        case .balanced: "Focus on relevant changes, verify them and summarize results concisely."
        case .deep: "Investigate dependencies and edge cases, test thoroughly and explain key tradeoffs."
        }
    }
    func resolve(_ hint: String) -> Self {
        guard self == .automatic else { return self }
        let words = Set(hint.lowercased().split { !$0.isLetter }.map(String.init))
        if !words.isDisjoint(with: ["architecture","migration","security","concurrency","regression",
                                    "debug","debugging","race","deadlock","crash","investigate","audit"]) { return .deep }
        if words.count <= 16 && !words.isDisjoint(with: ["typo","rename","formatting","lookup","status","list","quick","count"]) {
            return .economy
        }
        return .balanced
    }
}

extension ProjectMemory {
    /// Preserve reviewed text verbatim. New callers can send short fields,
    /// while earlier agents keep using their single text checkpoint.
    static let handoffTemplate = "Goal — \nChanged files — \nVerified — \nBlockers — \nNext step — "

    static func checkpointText(_ command: [String:Any]) throws -> String {
        let goal = try validated(command["text"] as? String ?? "")
        var lines = [String]()
        for (key, label) in [("files","Changed files"),("checks","Verified"),("blockers","Blockers"),("next","Next step")] {
            guard let raw = command[key] else { continue }
            guard let value = raw as? String else { throw MemoryFailure("Use short text for each checkpoint field.") }
            let cleaned = value.split(whereSeparator: \.isWhitespace).joined(separator:" ")
            guard !cleaned.isEmpty else { continue }
            lines.append(label + " — " + cleaned)
        }
        guard !lines.isEmpty else { return goal }
        return try validated((["Goal and progress — " + goal] + lines).joined(separator:"\n"))
    }

    /// Rank on this Mac, after the approval and freshness checks. Pinned rules
    /// never compete for space. Feedback only breaks ties between relevant notes.
    func rankedLessons(topic: String) -> (pinned: [String], ranked: [String]) {
        let approved = sharedLessons
        let pins = approved.filter { $0.alwaysInclude == true }.map(\.text)
        let terms = Lesson(text: topic).topic
        let candidates = approved.compactMap { note -> (Lesson, Int, Int)? in
            guard note.alwaysInclude != true else { return nil }
            let overlap = terms.intersection(note.topic).count
            guard terms.isEmpty || overlap > 0 else { return nil }
            return (note, overlap, (note.helpful ?? 0) - (note.missed ?? 0))
        }.sorted { lhs, rhs in
            if lhs.1 != rhs.1 { return lhs.1 > rhs.1 }
            if lhs.2 != rhs.2 { return lhs.2 > rhs.2 }
            if lhs.0.created != rhs.0.created { return lhs.0.created > rhs.0.created }
            return lhs.0.id.uuidString < rhs.0.id.uuidString
        }
        return (pins, candidates.map { $0.0.text })
    }
}

/// Offsets always refer to a freshly authorized window. No live text or
/// continuation tokens are stored. The service can change between calls.
struct TokenPage {
    let mode: TokenMode
    let offset: Int
    let expanded: Bool

    init(_ command: [String:Any], mode: TokenMode) throws {
        self.mode = mode
        guard command["offset"] == nil || command["offset"] is Int,
              command["expand"] == nil || command["expand"] is Bool,
              (0...99).contains(command["offset"] as? Int ?? 0)
        else { throw MemoryFailure("Use a result offset between 0 and 99.") }
        offset = command["offset"] as? Int ?? 0
        expanded = command["expand"] as? Bool ?? false
    }

    func live(_ data: [String:Any]) -> [String:Any] {
        let field = data["hits"] != nil ? "hits" : "messages"
        guard let hits = data[field] as? [[String:Any]] else { return data }
        var seen = Set<String>()
        let unique = hits.filter { row in
            guard let key = (row["id"] ?? row["timestamp"]) as? String, !key.isEmpty else { return true }
            return seen.insert(key).inserted
        }
        let rows = unique.dropFirst(offset).prefix(expanded ? 20 : mode.results)
        var reply = data
        var clipped = false
        reply[field] = rows.map { item -> [String:Any] in
            guard !expanded else { return item }
            var row = item
            for key in ["title","detail","text"] {
                if let value = item[key] as? String, value.count > mode.excerpt {
                    row[key] = String(value.prefix(mode.excerpt)) + "…"
                    clipped = true
                }
            }
            return row
        }
        if clipped { reply["excerpts"] = true }
        if unique.count > offset + rows.count { reply["nextOffset"] = offset + rows.count }
        reply["matchesInWindow"] = unique.count
        return reply
    }
}

/// Local measurements only. Never write prompts, returned content, scopes,
/// credential identifiers, or file names to the statistics file.
struct TokenStats: Codable, Equatable {
    struct Traffic: Codable, Equatable {
        var calls = 0
        var before = 0
        var sent = 0
        var lastMode: TokenMode?
    }
    var since = Date()
    var agents: [String:Traffic] = [:]
    var readings: [String:ProviderReading] = [:]

    struct ProviderReading: Codable, Equatable {
        var baseline: Int64
        var latest: Int64
        var date: Date
    }

    static func url(for file: ProjectFile) -> URL {
        file.url.deletingLastPathComponent().appendingPathComponent("Counters", isDirectory:true)
            .appendingPathComponent(file.key + ".json")
    }

    static func load(_ file: ProjectFile) throws -> Self {
        let path = url(for: file)
        guard FileManager.default.fileExists(atPath:path.path) else { return Self() }
        return try JSONDecoder().decode(Self.self, from:Data(contentsOf:path))
    }

    func save(_ file: ProjectFile) throws {
        let path = Self.url(for:file)
        try FileManager.default.createDirectory(at:path.deletingLastPathComponent(),withIntermediateDirectories:true,
                                                attributes:[.posixPermissions:0o700])
        try JSONEncoder().encode(self).write(to:path,options:.atomic)
        try FileManager.default.setAttributes([.posixPermissions:0o600],ofItemAtPath:path.path)
    }

    mutating func measure(_ agent: String, mode: TokenMode, before: [String:Any], after: [String:Any]) {
        guard let a = try? JSONSerialization.data(withJSONObject:before, options:.withoutEscapingSlashes),
              let b = try? JSONSerialization.data(withJSONObject:after, options:.withoutEscapingSlashes) else { return }
        var traffic = agents[agent] ?? Traffic()
        traffic.calls += 1
        traffic.before += a.count
        traffic.sent += b.count
        traffic.lastMode = mode
        agents[agent] = traffic
    }

    mutating func sample(_ agent: String, total: Int64, now: Date = Date()) {
        guard total >= 0 else { return }
        // A lost sidecar or archived thread may shrink the visible total.
        // Start a fresh comparison instead of reporting a negative saving.
        let old = readings[agent]
        if old?.latest == total { return }
        readings[agent] = ProviderReading(baseline: old.map { total < $0.latest ? total : $0.baseline } ?? total,
                                         latest: total, date: now)
    }
}
