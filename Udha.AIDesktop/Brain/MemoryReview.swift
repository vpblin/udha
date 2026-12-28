import Foundation
import CryptoKit

extension ProjectMemory.Lesson {
    var words: [String] {
        text.lowercased().replacingOccurrences(of:"’",with:"'")
            .replacingOccurrences(of:"don't",with:"do not")
            .split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }
    var negative: Bool { !Set(words).isDisjoint(with:["no","never","not","avoid","disable","without","skip"]) }
    var topic: Set<String> {
        Set(words).subtracting(["no","never","not","avoid","disable","without","skip","enable","do","always",
                                 "please","the","a","an","to","should","must","use","using","for","in","on","and","with"])
    }
    func conflicts(with other: Self) -> Bool {
        guard id != other.id, negative != other.negative else { return false }
        let a = topic, b = other.topic
        return !a.isEmpty && (a == b || (a.intersection(b).count >= 2 &&
            Double(a.intersection(b).count) / Double(a.union(b).count) >= 0.75))
    }
    var stale: Bool { Date().timeIntervalSince(lastReviewed ?? lastSeen ?? created) >= 90 * 86400 }
    var repeats: Int { max(0,(occurrences ?? 1) - 1) }
}

extension ProjectMemory {
    struct Mirror: Codable, Equatable {
        let directory: String
        var digest: String?
        var problem: String?
    }
    var sharedLessons: [Lesson] { lessons.filter { $0.approved && !$0.stale } }
    func warnings(for lesson: Lesson) -> [String] {
        var result: [String] = []
        if lesson.stale { result.append("Review overdue · sharing paused") }
        if let count = lesson.repeatsAfterApproval, count > 0 {
            result.append("Suggested again after approval · \(count) times. Check whether the rule is clear.")
        }
        if (lesson.missed ?? 0) >= 2 && (lesson.missed ?? 0) > (lesson.helpful ?? 0) {
            result.append("More misses than helpful ratings. Consider revising this lesson.")
        }
        if lesson.repeats > 0 { result.append("Repeated \(lesson.repeats)×") }
        if let conflict = lessons.first(where:{ lesson.conflicts(with:$0) }) {
            result.append("Possible conflict with “\(conflict.text.prefix(100))”")
        }
        return result
    }
    mutating func approve(_ id: UUID, _ on: Bool) throws {
        guard let i = lessons.firstIndex(where:{ $0.id == id }) else { throw MemoryFailure("Lesson no longer exists.") }
        if on {
            _ = try Self.validated(lessons[i].text)
            guard !lessons.contains(where:{ $0.approved && lessons[i].conflicts(with:$0) })
            else { throw MemoryFailure("Revoke the conflicting lesson first.") }
            lessons[i].lastReviewed = Date()
            lessons[i].repeatsAfterApproval = 0
        }
        lessons[i].approved = on
        if !on { lessons[i].alwaysInclude = nil }
    }
    mutating func rate(_ id: UUID, helpful: Bool) {
        guard let i = lessons.firstIndex(where:{ $0.id == id && $0.approved }) else { return }
        if helpful { lessons[i].helpful = (lessons[i].helpful ?? 0) + 1 }
        else { lessons[i].missed = (lessons[i].missed ?? 0) + 1 }
        lessons[i].lastReviewed = Date()
    }

    func automaticCheckpoint(_ session: UUID, now: Date = Date()) throws -> String {
        guard enabled, autoSwitch == true, let note = checkpoints[session],
              (0...1800).contains(now.timeIntervalSince(note.date)),
              note.finished == false, note.handedOff != true,
              note.text.range(of:#"(?im)^\s*(?:Latest update:\s*)?(?:completed|done|finished|waiting|blocked)\b"#,options:.regularExpression) == nil,
              now.timeIntervalSince(lastSwitch ?? .distantPast) > 600 else {
            throw MemoryFailure("Review a fresh, unfinished checkpoint before switching.")
        }
        return try Self.validated(note.text)
    }

    static func codexLimit(_ lines: [String]) -> Bool {
        lines.suffix(6).contains {
            $0.range(of:#"(?i)^\s*(?:■|⚠)\s+you['’]ve hit your usage limit[. ]+(?:upgrade|visit|try again|to get more)"#,options:.regularExpression) != nil
        }
    }

    mutating func syncMirror(key:String) {
        guard var target = mirror, enabled else { return }
        defer { mirror = target }
        do {
            let directory = URL(fileURLWithPath:target.directory,isDirectory:true)
            guard directory.resolvingSymlinksInPath().standardizedFileURL.path == target.directory,
                  try directory.resourceValues(forKeys:[.isDirectoryKey]).isDirectory == true else {
                throw MemoryFailure("Choose the notes folder again.")
            }
            let file = directory.appendingPathComponent("Udha Lessons " + key.prefix(12) + ".md")
            func hash(_ data:Data) -> String { SHA256.hash(data:data).map { String(format:"%02x",$0) }.joined() }
            guard (try? FileManager.default.destinationOfSymbolicLink(atPath:file.path)) == nil else {
                throw MemoryFailure("Sync paused because the note is a symbolic link.")
            }
            let bytes = Data(markdown.utf8)
            if let prior = target.digest {
                guard let old = try? Data(contentsOf:file), hash(old) == prior else {
                    throw MemoryFailure("Sync paused. The note was edited or removed. Preserve your edits and choose a new folder.")
                }
                if old != bytes { try bytes.write(to:file,options:.atomic) }
            } else {
                try bytes.write(to:file,options:.withoutOverwriting)
            }
            target.digest = hash(bytes)
            try FileManager.default.setAttributes([.posixPermissions:0o600],ofItemAtPath:file.path)
            target.problem = nil
        } catch {
            target.problem = (error as? MemoryFailure)?.message ?? "Sync paused. Check folder access or choose a folder without an existing note."
        }
    }
}
