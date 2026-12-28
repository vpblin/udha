import Foundation

/// Local review material only. Never returned by project_context.
struct RecoveryDraft: Codable, Equatable {
    var request: String?
    var response: String?
    var status: String
    var date: Date

    var text: String {
        [request.map { "Request: " + $0 }, response.map { "Agent: " + $0 }, "Status: " + status]
            .compactMap { $0 }.joined(separator: "\n")
    }

    static func excerpt(_ raw: String?, bytes: Int) -> String? {
        guard let raw, !raw.unicodeScalars.contains(where: { CharacterSet.controlCharacters.subtracting(.newlines).contains($0) }) else { return nil }
        let text = raw.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !text.hasPrefix("Read project_context via Udha MCP"),
              !text.contains("://"), !text.contains("-----BEGIN"),
              let clean = try? ProjectMemory.validated(text) else { return nil }
        if clean.utf8.count <= bytes { return clean }
        return String(decoding: clean.utf8.prefix(bytes - 4), as: UTF8.self) + "…"
    }
}

/// Sample only clearly marked chat lines. Never store terminal grids, tool
/// output, shell commands, approvals, or the editable bottom input line.
struct RecoveryTracker {
    private var initialized = false
    private var lastRequest: String?
    private var lastReply: String?
    private var previousBusy = false
    private var lastSaved = Date.distantPast
    private var lastStatus = ""
    private var lastWrittenReply: String?
    private var active = false

    /// A fresh process has no scrollback to protect. A reattached process
    /// needs one baseline sample, including when the pane is initially empty.
    mutating func startFresh() { initialized = true }

    static func beforeSetupDialog(_ lines: [String]) -> [String]? {
        guard let index = lines.lastIndex(where: {
            $0.trimmingCharacters(in: .whitespaces) == "Teach auto mode about your environment?"
        }), lines[index...].contains(where: { $0.contains("enter to confirm") }),
            lines[..<index].contains(where: { $0.trimmingCharacters(in: .whitespaces).hasPrefix("⏺ ") })
        else { return nil }
        // The input row underneath the overlay may contain a suggestion.
        return Array(lines[..<index]) + ["❯"]
    }

    mutating func observe(lines: [String], claude: Bool, busy: Bool, limited: Bool,
                          now: Date = Date()) -> RecoveryDraft? {
        let prompt = claude ? "❯" : "›"
        let rows = lines.suffix(120).map { $0.trimmingCharacters(in: .whitespaces) }
        guard let input = rows.lastIndex(where: { $0.hasPrefix(prompt) }) else {
            // A quota banner can replace the input box entirely.
            guard limited, lastStatus != "Usage limit reached" else { return nil }
            lastStatus = "Usage limit reached"
            lastSaved = now
            return RecoveryDraft(request: lastRequest, response: lastWrittenReply, status: lastStatus, date: now)
        }
        let history = rows[..<input]
        let question = history.lastIndex { $0.hasPrefix(prompt + " ") }
        let reply = history.lastIndex { row in
            guard row.hasPrefix(claude ? "⏺ " : "• ") || row.hasPrefix("● ") else { return false }
            return row.range(of: #"(?i)^(?:⏺|•|●)\s+(?:Ran|Running|Read|Reading|Edited|Editing|Write|Writing|Edit|Bash|Glob|Grep|Task|Agent|Called|Calling|Worked for|Working|Explored|Searched|Listed|Queued|MCP|Error|API Error|Fetched|WebFetch|Update|Tool)\b|esc to interrupt|[a-z_]+\.[a-z_]+\("#, options: .regularExpression) == nil
        }
        let request = question.flatMap { RecoveryDraft.excerpt(String(rows[$0].dropFirst()), bytes: 460) }
        let answer = reply.flatMap { index -> String? in
            if let question, index <= question { return nil }
            return RecoveryDraft.excerpt(String(rows[index].dropFirst()), bytes: 660)
        }
        let starting = busy && !previousBusy
        let changed = answer != lastReply || (request != nil && request != lastRequest)
        defer { initialized = true; previousBusy = busy; lastReply = answer }
        // On reattach do not re-save old scrollback or a forgotten idle reply.
        if !initialized && !busy && !limited { lastRequest = request; return nil }
        if !busy && !limited && !active && answer == nil {
            lastRequest = request
            return nil
        }
        if starting || (request != nil && request != lastRequest) {
            lastRequest = request
            lastWrittenReply = nil
            active = true
        }
        if changed && answer != nil { active = true }
        guard active || limited else { return nil }
        let status = limited ? "Usage limit reached" : busy ? "Work in progress" : "Turn stopped. Verify the result."
        guard starting || status != lastStatus || (answer != nil && answer != lastWrittenReply) else { return nil }
        if busy && !starting && !limited && now.timeIntervalSince(lastSaved) < 12 { return nil }
        guard lastRequest != nil || answer != nil || limited else { return nil }
        lastWrittenReply = answer ?? lastWrittenReply
        lastSaved = now
        lastStatus = status
        if !busy { active = false }
        return RecoveryDraft(request: lastRequest, response: lastWrittenReply, status: status, date: now)
    }
}
