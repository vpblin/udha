import Foundation
import CryptoKit

/// An allowlist, never an encoded ProjectMemory or AppConfig. A restore cannot
/// turn on access, recover transcripts, grant a tool or launch a process.
enum WorkflowRecovery {
    struct Archive: Codable {
        var version = 1
        var date = Date()
        var lessons: [String]
        var mode: TokenMode?
        var tasks: [Workflow.Item]
        var notes: [String]
    }

    static func seal(_ memory: ProjectMemory, project: String, key: SymmetricKey) throws -> Data {
        guard memory.enabled else { throw MemoryFailure("Memory is off.") }
        let tasks = (memory.workflow?.items ?? []).filter { !$0.verified }.map { item in
            // Copy only the user-entered fields, excluding current and future
            // agent progress, session identifiers and measurement fields.
            var copy = Workflow.Item(reference:item.reference,goal:item.goal,acceptance:item.acceptance,
                                     slack:item.slack,pullRequest:item.pullRequest,owner:item.owner)
            copy.id = item.id
            return copy
        }
        let notes = memory.checkpoints.values.filter {
            !$0.text.contains("Recent activity (verify before continuing)") &&
            !$0.text.hasPrefix("Request: ") && !$0.text.hasPrefix("Agent: ") &&
            $0.finished == false && Date().timeIntervalSince($0.date) < 604800
        }.sorted { $0.date > $1.date }.prefix(12).compactMap { try? ProjectMemory.validated($0.text) }
        let archive = Archive(lessons:memory.sharedLessons.map(\.text),mode:memory.tokenMode,tasks:tasks,notes:notes)
        let encoded = try JSONEncoder().encode(archive)
        guard encoded.count <= 4_000_000 - 28 else { throw MemoryFailure("Snapshot too large.") }
        let box = try AES.GCM.seal(encoded,using:key,authenticating:Data(("Udha Workflow 1/" + project).utf8))
        guard let data = box.combined else { throw MemoryFailure("Could not encrypt this snapshot.") }
        return data
    }

    static func read(_ data: Data, project: String, key: SymmetricKey) throws -> Archive {
        guard data.count <= 4_000_000 else { throw MemoryFailure("Invalid backup size.") }
        let plain = try AES.GCM.open(AES.GCM.SealedBox(combined:data),using:key,
                                     authenticating:Data(("Udha Workflow 1/" + project).utf8))
        let archive = try JSONDecoder().decode(Archive.self,from:plain)
        guard archive.version == 1 else { throw MemoryFailure("Unsupported backup version.") }
        return archive
    }

    static func restore(_ archive:Archive, into memory:inout ProjectMemory) throws {
        guard memory.enabled else { throw MemoryFailure("Enable this folder before importing.") }
        var candidate = memory
        for text in archive.lessons {
            let words = ProjectMemory.Lesson(text:text).words
            if !candidate.lessons.contains(where:{ $0.words == words }) {
                try candidate.record(text,session:UUID(),lesson:true)
            }
        }
        candidate.tokenMode = archive.mode
        try candidate.editWorkflow { w in
            for item in archive.tasks.reversed() where !w.items.contains(where: { $0.id == item.id }) {
                if !item.reference.isEmpty && w.items.contains(where:{ !$0.verified && $0.reference.lowercased() == item.reference.lowercased() }) { continue }
                let queued = Workflow.Item(reference:item.reference,goal:item.goal,acceptance:item.acceptance,
                                           slack:item.slack,pullRequest:item.pullRequest,owner:item.owner)
                var restored = queued
                restored.id = item.id
                try w.add(restored)
            }
        }
        memory = candidate
    }

    static func directory(_ file: ProjectFile) -> URL {
        file.url.deletingLastPathComponent().appendingPathComponent("Recovery",isDirectory:true)
            .appendingPathComponent(file.key,isDirectory:true)
    }

    static func list(_ file:ProjectFile) -> [URL] {
        let folder = directory(file)
        guard folder.resolvingSymlinksInPath().standardizedFileURL.path == folder.path else { return [] }
        return ((try? FileManager.default.contentsOfDirectory(at:folder,includingPropertiesForKeys:nil)) ?? [])
            .filter { $0.pathExtension == "udhabackup" && $0.resolvingSymlinksInPath().path == $0.path }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
    }

    static func write(_ memory:ProjectMemory,file:ProjectFile,key:SymmetricKey,now:Date = Date()) throws {
        let dir = directory(file)
        let fm = FileManager.default
        guard dir.resolvingSymlinksInPath().standardizedFileURL.path == dir.path else {
            throw MemoryFailure("The recovery directory must be local and cannot be a symbolic link.")
        }
        try fm.createDirectory(at:dir,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        let out = dir.appendingPathComponent("\(Int(now.timeIntervalSince1970 * 1000))-\(UUID().uuidString).udhabackup")
        let encrypted = try seal(memory,project:file.key,key:key)
        try encrypted.write(to:out,options:.atomic)
        try fm.setAttributes([.posixPermissions:0o600],ofItemAtPath:out.path)
        _ = try read(Data(contentsOf:out),project:file.key,key:key)
        for old in list(file).dropFirst(7) { try fm.removeItem(at:old) }
    }
}
