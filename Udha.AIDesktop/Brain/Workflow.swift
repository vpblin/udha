import Foundation

/// An explicit assignment is required before any session contributes to a
/// task. Completion events request review. Only the person verifies a result.
struct Workflow: Codable, Equatable {
    enum Access: String, Codable, CaseIterable {
        case observer = "Observer", developer = "Developer", independent = "Independent", supervised = "Supervised"
        var guidance: String {
            switch self {
            case .observer: "Read and plan only. Do not edit files, commit or make external changes."
            case .developer: "Make local edits and run checks. Ask before commits or external actions."
            case .independent: "Use a separate worktree. Local commits and a local PR draft are allowed. Never push or publish."
            case .supervised: "Ask before changes. Get explicit approval for each external action."
            }
        }
    }
    enum Stage: String, Codable, CaseIterable {
        case queued = "Ready", active = "In progress", waiting = "Waiting", review = "Review", verified = "Verified"
    }
    enum Checks: String, Codable, CaseIterable {
        case unknown = "Unreported", pass = "Passed", fail = "Failed", waived = "Not applicable"
    }
    enum Provider: String, Codable, CaseIterable {
        case claude = "Claude", codex = "Codex"
        var other: Self { self == .claude ? .codex : .claude }
    }
    struct Item: Codable, Equatable, Identifiable {
        var id = UUID()
        var reference: String
        var goal: String
        var acceptance: String
        var slack = ""
        var pullRequest = ""
        var owner: Provider
        var session: UUID?
        var reviewer: UUID?
        var branch: String?
        var started: Date?
        var updated = Date()
        var stage = Stage.queued
        var checks = Checks.unknown
        var corrections = 0
        var failedChecks: Int?
        var missedContext = false
        var mode: TokenMode?
        var transfers = 0
        var resumed = 0
        var pendingResume = false
        var lastUpdate: String?
        var changedFiles: String?
        var testSummary: String?
        var blockers: String?
        var next: String?
        var launchAccess: Access?
        var startingTokens: Int64?
        var tokenDelta: Int64?
        var isolated = false
        var reviewerFinished = false
        var verified: Bool { stage == .verified }
        var isolatedBranch: String { "udha/task-" + id.uuidString.lowercased().prefix(12) }
        var brief: String {
            [reference,goal,"Acceptance — " + acceptance,
             pullRequest.isEmpty ? nil : "Pull request — " + pullRequest,
             slack.isEmpty ? nil : "Slack thread — " + slack,
             changedFiles.map { "Files — " + $0 }, testSummary.map { "Checks — " + $0 },
             blockers.map { "Blocked — " + $0 }, next.map { "Next — " + $0 }]
                .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator:"\n")
        }
        mutating func validate() throws {
            goal = try ProjectMemory.validated(goal)
            acceptance = try ProjectMemory.validated(acceptance)
            guard goal.utf8.count <= 420, acceptance.utf8.count <= 800 else {
                throw MemoryFailure("Keep the goal under 420 bytes and acceptance criteria under 800 bytes.")
            }
            for (value,pattern) in [
                (reference,#"^(?:[A-Z][A-Z0-9]{0,19}-[1-9][0-9]{0,9}|[A-Za-z0-9._-]{1,80}/[A-Za-z0-9._-]{1,100}#[1-9][0-9]{0,9})$"#),
                (pullRequest,#"^[A-Za-z0-9._-]{1,80}/[A-Za-z0-9._-]{1,100}#[1-9][0-9]{0,9}$"#),
                (slack,#"^C[A-Z0-9]{6,24}/[0-9]{10}\.[0-9]{6}$"#)
            ] where !value.isEmpty {
                guard value.range(of:pattern,options:.regularExpression) != nil, !value.contains("\n") else {
                    throw MemoryFailure("Use a ticket ID, owner/repo#123 or C12345678/1711111111.000001 for the Slack thread.")
                }
                _ = try ProjectMemory.validated(value)
            }
        }

        mutating func markVerified(tokens: Int64?) throws {
            guard stage == .review, checks == .pass || checks == .waived, blockers == nil else {
                throw MemoryFailure("Resolve blockers and review the test outcome before verifying.")
            }
            stage = .verified
            updated = Date()
            if let baseline = startingTokens, let tokens, tokens >= baseline, transfers == 0, !isolated {
                tokenDelta = tokens - baseline
            }
        }

        mutating func setChecks(_ outcome: Checks) {
            if outcome == .fail && checks != .fail { failedChecks = (failedChecks ?? 0) + 1 }
            checks = outcome
        }

        mutating func corrected(missed: Bool) {
            corrections += 1
            missedContext = missedContext || missed
            checks = .unknown
            stage = .active
            reviewerFinished = false
            tokenDelta = nil
            updated = Date()
        }

        mutating func checkpoint(text: String, fields: [String:Any]) throws {
            func field(_ key:String) throws -> String? {
                let raw = (fields[key] as? String ?? "").trimmingCharacters(in:.whitespacesAndNewlines)
                return raw.isEmpty ? nil : try ProjectMemory.validated(raw)
            }
            lastUpdate = try ProjectMemory.validated(text)
            if let files = try field("files") { changedFiles = files }
            if let tests = try field("checks") { testSummary = tests }
            blockers = try field("blockers")
            next = try field("next")
            let status = fields["status"] as? String
            stage = blockers != nil || status == "waiting" ? .waiting : (status == "completed" ? .review : .active)
            checks = .unknown
            if pendingResume { resumed += 1; pendingResume = false }
            updated = Date()
        }
    }

    struct Schedule: Codable, Equatable {
        var enabled = false
        var hour = 8
        var minute = 0
        var channels = ""
        var notify = false
        var lastRun: Date?
        var alerts = false
        func due(_ now:Date, calendar: Calendar = .current) -> Bool {
            guard enabled, (0...23).contains(hour), (0...59).contains(minute),
                  lastRun.map({ $0 < now && !calendar.isDate($0,inSameDayAs:now) }) ?? true else { return false }
            let time = calendar.component(.hour,from:now) * 60 + calendar.component(.minute,from:now)
            return time >= hour * 60 + minute
        }
        func hints() throws -> [String] {
            let values = channels.split(separator:",").map { $0.trimmingCharacters(in:.whitespacesAndNewlines) }
            guard values.count <= 8, values.allSatisfy({
                $0.range(of:#"^(?:[a-zA-Z0-9_-]{1,48}:)?(?:C[A-Z0-9]{6,24}|#[a-z0-9_-]{1,80})$"#,options:.regularExpression) != nil && !$0.contains("\n")
            }) else { throw MemoryFailure("Enter up to eight comma-separated channel IDs or workspace:#name entries.") }
            var seen = Set<String>()
            return values.filter { seen.insert($0).inserted }
        }
    }

    var access: Access?
    var items: [Item] = []
    var schedule = Schedule()
    var backupEnabled = false
    var lastBackup: Date?
    var backupProblem = false

    mutating func add(_ item:Item) throws {
        var value = item
        try value.validate()
        guard items.count < 250 else { throw MemoryFailure("Remove older tasks before adding more.") }
        guard value.reference.isEmpty || !items.contains(where:{ !$0.verified && $0.reference.lowercased() == value.reference.lowercased() })
        else { throw MemoryFailure("This ticket already has an open task.") }
        items.insert(value, at:0)
    }

    /// A transfer may inherit tighter folder settings. It cannot relax a
    /// restriction from the original confirmed Workflow launch.
    func effectiveAccess(for session: UUID) -> Access? {
        if items.contains(where:{ $0.reviewer == session }) { return .observer }
        guard let initial = items.first(where:{ !$0.verified && $0.session == session })?.launchAccess else { return access }
        if initial == .observer || access == .observer { return .observer }
        if initial == .supervised || access == .supervised { return .supervised }
        if initial == .developer || access == .developer { return .developer }
        return initial
    }

    mutating func assign(_ id:UUID, session:UUID, provider:Provider, mode:TokenMode, tokens:Int64?, branch:String?,
                         isolated:Bool = false, launchAccess:Access? = nil) throws {
        guard let i = items.firstIndex(where:{ $0.id == id && !$0.verified }),
              !items.contains(where:{ !$0.verified && ($0.session == session || $0.reviewer == session) }) else {
            throw MemoryFailure("Choose an available session and open task.")
        }
        guard !items[i].isolated || isolated else { throw MemoryFailure("Resume this task in its original worktree.") }
        items[i].session = session
        items[i].launchAccess = launchAccess
        items[i].checks = .unknown
        items[i].reviewerFinished = false
        items[i].owner = provider
        items[i].branch = branch
        items[i].isolated = isolated
        items[i].mode = mode
        items[i].startingTokens = items[i].started == nil ? tokens : nil
        items[i].started = items[i].started ?? Date()
        items[i].updated = Date()
        items[i].stage = .active
    }

    mutating func handoff(_ source:UUID, to target:UUID) {
        guard let i = items.firstIndex(where:{ $0.session == source && !$0.verified }) else { return }
        items[i].owner = items[i].owner.other
        items[i].session = target
        items[i].transfers += 1
        items[i].pendingResume = true
        items[i].startingTokens = nil
        items[i].updated = Date()
    }

    mutating func event(session:UUID, summary:String, completed:Bool) {
        guard let clean = try? ProjectMemory.validated(summary) else { return }
        for i in items.indices where !items[i].verified {
            if items[i].reviewer == session && completed { items[i].reviewerFinished = true }
            guard items[i].session == session else { continue }
            if items[i].pendingResume { items[i].resumed += 1; items[i].pendingResume = false }
            items[i].lastUpdate = clean
            items[i].stage = completed && items[i].blockers == nil ? .review : .waiting
            items[i].updated = Date()
        }
    }

    struct Quality {
        let items: [Item]
        var verified: [Item] { items.filter(\.verified) }
        var firstPass: Int { verified.filter { $0.corrections == 0 && ($0.failedChecks ?? 0) == 0 }.count }
        var corrections: Int { items.reduce(0) { $0 + $1.corrections } }
        var missed: Int { items.filter(\.missedContext).count }
        var averageTokens: Int64? {
            let samples = verified.compactMap(\.tokenDelta)
            return samples.isEmpty ? nil : Int64(samples.reduce(0.0) { $0 + Double($1) } / Double(samples.count))
        }
    }

    /// A repeatable local retrieval check, independent of provider answers.
    static func probe(_ mode:TokenMode) -> (passed:Int, total:Int, bytes:Int) {
        let scenarios = [("sqlite migration","rollback"),("test release","signature"),
                         ("fix button","accessibility"),("sync timing","timeout")]
        var memory = ProjectMemory()
        memory.enabled = true
        // Overlapping topics exercise ranking and truncation. The required
        // evidence is in a different position for each synthetic task.
        let notes = ["sqlite migration schema", "sqlite rollback", "test release build",
                     "release candidate", "release signature", "fix button accessibility",
                     "sync timing trace", "sync retries", "sync window", "sync timeout"]
        let now = Date()
        memory.lessons = notes.enumerated().map {
            .init(text:$0.element,created:now.addingTimeInterval(-Double($0.offset)),approved:true)
        }
        memory.lessons += [.init(text:"Keep work local",approved:true,alwaysInclude:true),
                           .init(text:"sqlite migration do not share")]
        var count = 0, bytes = 0
        for (hint,expected) in scenarios {
            let ranked = memory.rankedLessons(topic:hint)
            let selected = ranked.pinned + ranked.ranked.prefix(mode.resolve(hint).lessons)
            let output = selected.joined(separator:"\n")
            if output.contains(expected) && output.contains("Keep work local") && !output.contains("do not share") { count += 1 }
            bytes += output.utf8.count
        }
        return (count,scenarios.count,bytes)
    }
}

extension ProjectMemory {
    mutating func editWorkflow(_ change: (inout Workflow) throws -> Void) throws {
        guard enabled else { throw MemoryFailure("Enable project memory for this folder first.") }
        var board = workflow ?? Workflow()
        try change(&board)
        workflow = board
    }
}
