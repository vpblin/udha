import Foundation
import CryptoKit

struct MemoryFailure: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

struct ProjectMemory: Codable, Equatable {
    struct Lesson: Codable, Identifiable, Equatable {
        var id = UUID()
        var text: String
        var created = Date()
        var approved = false
        var occurrences: Int?
        var lastSeen: Date?
        var lastReviewed: Date?
        var alwaysInclude: Bool?
        var repeatsAfterApproval: Int?
        var helpful: Int?
        var missed: Int?
    }
    struct Checkpoint: Codable, Equatable {
        var text: String
        var date = Date()
        var finished: Bool?
        var handedOff: Bool?
        var incoming: Bool?
    }
    var enabled = false
    var workflow: Workflow?
    var tokenMode: TokenMode?
    var autoSwitch: Bool?
    var lastSwitch: Date?
    var mirror: Mirror?
    var captureRecovery: Bool?
    var allowCheckpointTools: Bool?
    var drafts: [UUID:RecoveryDraft]?

    mutating func saveDraft(_ draft: RecoveryDraft, session: UUID) {
        guard enabled, captureRecovery == true,
              draft.date > (checkpoints[session]?.date ?? .distantPast),
              draft.date > (drafts?[session]?.date ?? .distantPast) else { return }
        if drafts == nil { drafts = [:] }
        drafts?[session] = draft
    }

    func reviewText(_ session: UUID) -> String {
        let checkpoint = checkpoints[session]?.text ?? ""
        guard captureRecovery == true, let draft = drafts?[session] else { return checkpoint }
        let separator = "\n\nRecent activity (verify before continuing):\n"
        let base = checkpoint.components(separatedBy: separator).first ?? ""
        let combined = base.isEmpty ? draft.text : base + separator + draft.text
        // Never truncate a reviewed checkpoint. The editor shows the full text.
        return combined
    }

    func sameReview(as other: ProjectMemory, session: UUID) -> Bool {
        enabled == other.enabled && checkpoints[session] == other.checkpoints[session]
            && drafts?[session] == other.drafts?[session]
    }

    mutating func forget(_ session: UUID) {
        checkpoints[session] = nil
        drafts?[session] = nil
    }
    var scopes = [String:String]()
    var checkpoints = [UUID:Checkpoint]()
    var lessons = [Lesson]()
    var reviewed: Date?
    var reviewDue: Bool {
        !lessons.isEmpty && Date().timeIntervalSince(reviewed ?? lessons.map(\.created).min() ?? Date()) >= 604800
    }
    var markdown: String {
        "# Approved project lessons\n\n" + sharedLessons.map { "- " + $0.text.replacingOccurrences(of:"\n",with:" ") }.joined(separator: "\n")
    }

    static func validated(_ raw: String) throws -> String {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, value.utf8.count <= 2400, value != handoffTemplate.trimmingCharacters(in:.whitespacesAndNewlines),
              value.range(of: #"(?i)(client[\s_-]*id|patient[\s_-]*id|bearer\s|password\s*[:=]|token\s*[:=]|api[_-]?key\s*[:=]|private key|xox[a-z]-|github_pat_|gh[pousr]_|sk-[a-z0-9]|[^\s@]+@[^\s@]+\.\w+|[a-z0-9+/=_-]{36,})"#, options: .regularExpression) == nil
        else { throw MemoryFailure("Use a short summary without identifiers, credentials or sensitive data (up to 2,400 bytes).") }
        return value
    }

    mutating func milestone(_ text: String, session: UUID, completed: Bool) throws {
        let previous = checkpoints[session]?.text.components(separatedBy: "Latest update: ").first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let prefix = String(decoding: previous.utf8.prefix(1900), as: UTF8.self)
        let summary = String(decoding: (try Self.validated(text)).utf8.prefix(440), as: UTF8.self)
        try record(prefix + "\nLatest update: " + (completed ? "Completed — " : "Waiting — ") + summary,
                   session: session, lesson: false)
        checkpoints[session]?.finished = true
        workflow?.event(session:session,summary:summary,completed:completed)
    }

    mutating func record(_ text: String, session: UUID, lesson: Bool) throws {
        guard enabled else { throw MemoryFailure("Project memory is off.") }
        let value = try Self.validated(text)
        if lesson {
            let candidate = Lesson(text:value)
            if let i = lessons.firstIndex(where:{ $0.words == candidate.words && !$0.words.isEmpty }) {
                lessons[i].occurrences = (lessons[i].occurrences ?? 1) + 1
                if lessons[i].approved {
                    lessons[i].repeatsAfterApproval = (lessons[i].repeatsAfterApproval ?? 0) + 1
                }
                lessons[i].lastSeen = Date()
                return
            }
            guard lessons.count < 50 else { throw MemoryFailure("Review or remove older lessons first.") }
            lessons.append(candidate)
        } else {
            drafts?[session] = nil
            checkpoints[session] = Checkpoint(text: value,finished:false)
            checkpoints = checkpoints.filter { Date().timeIntervalSince($0.value.date) < 604800 }
        }
    }
}

struct ProjectFile {
    let path: String
    let key: String
    let url: URL
    static var beforeMajorChange: ((Self,ProjectMemory) throws -> Void)?
    /// `canonical` must already have its symlinks resolved.
    static func permits(_ canonical: String, home: String) -> Bool {
        guard canonical.hasPrefix(home + "/"),
              canonical.dropFirst(home.count + 1).contains("/"),
              !canonical.lowercased().hasPrefix(home.lowercased() + "/library/")
        else { return false }
        return true
    }

    init(_ directory: String, root: URL = URL.applicationSupportDirectory.appendingPathComponent("Udha.AI/Memory")) throws {
        let expanded = (directory as NSString).expandingTildeInPath
        let folder = URL(fileURLWithPath: expanded).standardizedFileURL.resolvingSymlinksInPath()
        let canonical = folder.path
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        guard expanded.hasPrefix("/"), Self.permits(canonical, home: home),
              (try? folder.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
        else { throw MemoryFailure("Choose a project folder at least two levels inside your home folder, outside Library.") }
        path = canonical
        key = SHA256.hash(data: Data(canonical.utf8)).map { String(format: "%02x", $0) }.joined()
        url = root.appendingPathComponent(key + ".json")
    }
    /// The meter must not trigger mirror sync, expiry writes or other edits.
    func tokenPreferences() throws -> (enabled:Bool, mode:TokenMode) {
        struct Preferences: Decodable {
            let enabled: Bool
            let tokenMode: TokenMode?
        }
        guard FileManager.default.fileExists(atPath:url.path) else { return (false,.automatic) }
        let prefs = try JSONDecoder().decode(Preferences.self,from:Data(contentsOf:url))
        return (prefs.enabled,prefs.tokenMode ?? .automatic)
    }

    func read() throws -> ProjectMemory {
        guard FileManager.default.fileExists(atPath: url.path) else { return ProjectMemory() }
        var value = try JSONDecoder().decode(ProjectMemory.self, from: Data(contentsOf: url))
        let before = value.checkpoints.count
        let oldMirror = value.mirror
        if let mirror = oldMirror, value.enabled, mirror.problem == nil {
            let expected = SHA256.hash(data:Data(value.markdown.utf8)).map { String(format:"%02x",$0) }.joined()
            if expected != mirror.digest { value.syncMirror(key:key) }
        }
        let oldDrafts = value.drafts?.count
        value.drafts = value.drafts?.filter { Date().timeIntervalSince($0.value.date) < 604800 }
        value.checkpoints = value.checkpoints.filter { Date().timeIntervalSince($0.value.date) < 604800 }
        if oldMirror != value.mirror || value.checkpoints.count != before || oldDrafts != value.drafts?.count {
            try JSONEncoder().encode(value).write(to: url, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        }
        return value
    }
    @discardableResult
    func update(_ change: (inout ProjectMemory) throws -> Void) throws -> ProjectMemory {
        var value = try read()
        let previous = value
        try change(&value)
        if previous.enabled && value.enabled && previous.workflow?.backupEnabled == true &&
           value.workflow?.backupEnabled == true && (previous.lessons != value.lessons ||
             previous.workflow?.access != value.workflow?.access ||
             previous.workflow?.items.map(\.id) != value.workflow?.items.map(\.id) ||
             previous.workflow?.items.map(\.goal) != value.workflow?.items.map(\.goal) ||
             previous.workflow?.items.map(\.acceptance) != value.workflow?.items.map(\.acceptance) ||
             previous.tokenMode != value.tokenMode ||
             previous.checkpoints.keys.contains(where: { previous.checkpoints[$0]?.handedOff != value.checkpoints[$0]?.handedOff }) ||
             value.checkpoints.values.filter({ $0.incoming == true }).count > previous.checkpoints.values.filter({ $0.incoming == true }).count),
           let protect = Self.beforeMajorChange {
            do {
                try protect(self,previous)
                value.workflow?.lastBackup = Date()
                value.workflow?.backupProblem = false
            } catch {
                // Never prevent revocations, disabling memory or local edits.
                value.workflow?.backupProblem = true
                if value.checkpoints.values.contains(where:{ $0.incoming == true }) && value.checkpoints != previous.checkpoints {
                    throw MemoryFailure("The recovery copy failed. Review backups before switching agents.")
                }
            }
        }
        if !value.enabled {
            value.workflow?.schedule.enabled = false
            value.workflow?.schedule.alerts = false
            value.workflow?.backupEnabled = false
        }
        if value.mirror != nil && (previous.markdown != value.markdown || previous.mirror != value.mirror || previous.enabled != value.enabled) {
            value.syncMirror(key:key)
        }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                                               attributes: [.posixPermissions: 0o700])
        try JSONEncoder().encode(value).write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        return value
    }
}
