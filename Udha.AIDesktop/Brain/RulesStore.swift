import CryptoKit
import Foundation
import Observation

struct RulesFailure: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

/// The agent rules in one folder: `CLAUDE.md`, `AGENTS.md`, `HOWTOWORK.md` and
/// the topic files in `howtowork/`, whichever exist. Plain files, so agents read exactly what is saved.
struct RulesFolder {
    static let main = "HOWTOWORK.md"
    static let agentFiles = ["CLAUDE.md", "AGENTS.md"]
    static let topics = "howtowork"
    static let kept = 30

    struct Version: Identifiable, Equatable {
        let url: URL
        let date: Date
        var id: URL { url }
    }

    let root: URL
    let backups: URL

    init(_ root: URL, backups: URL = URL.applicationSupportDirectory.appendingPathComponent("Udha.AI/Rules")) {
        self.root = root.standardizedFileURL
        // One backup folder per rules folder, so two sets never mix.
        self.backups = backups.appendingPathComponent(Self.flat(self.root.path), isDirectory: true)
    }

    /// A short folder name for any path: readable start, then a hash so long or
    /// similar paths stay valid and distinct.
    private static func flat(_ path: String) -> String {
        let hash = SHA256.hash(data: Data(path.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
        let word = (path as NSString).lastPathComponent.filter { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
        return word.prefix(40) + "-" + hash
    }

    /// Strict UTF-8 that keeps a leading byte order mark, so untouched bytes survive a save.
    static func decode(_ data: Data) -> String? { String(validating: data, as: UTF8.self) }

    /// Links are followed, so saving changes the linked file and keeps the link.
    private func url(_ name: String) -> URL { root.appendingPathComponent(name).resolvingSymlinksInPath() }

    func names() -> [String] {
        let files = FileManager.default
        let topics = ((try? files.contentsOfDirectory(atPath: root.appendingPathComponent(Self.topics).path)) ?? [])
            .filter { $0.lowercased().hasSuffix(".md") && !$0.hasPrefix(".") }
            .sorted().map { Self.topics + "/" + $0 }
        return ([Self.main] + Self.agentFiles + topics).filter {
            var directory: ObjCBool = false
            return files.fileExists(atPath: url($0).path, isDirectory: &directory) && !directory.boolValue
        }
    }

    /// Nil when the file is not there. Throws when it is there but not text.
    func read(_ name: String) throws -> String? {
        let file = url(name)
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        guard let text = Self.decode(try Data(contentsOf: file)) else {
            throw RulesFailure("\(name) is not UTF-8 text, so it can't be edited here.")
        }
        return text
    }

    /// Writes only if the file still holds `expected`, the text the edit started from.
    /// `replaceUnreadable` lets a file that is not text be replaced; its bytes are kept too.
    func save(_ name: String, text: String, expected: String?, replaceUnreadable: Bool = false) throws {
        do {
            guard try read(name) == expected else { throw RulesFailure("\(name) changed on disk while you were editing.") }
        } catch {
            let isText = (try? Data(contentsOf: url(name))).map { Self.decode($0) != nil } ?? true
            guard replaceUnreadable, !isText else { throw error }
        }
        let file = url(name)
        let files = FileManager.default
        let mode = (try? files.attributesOfItem(atPath: file.path))?[.posixPermissions]
        if files.fileExists(atPath: file.path) { try keep(name, try Data(contentsOf: file)) }
        try files.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file, options: .atomic)
        if let mode { try files.setAttributes([.posixPermissions: mode], ofItemAtPath: file.path) }
        // Only once the save worked, so failed saves never push out real history.
        for old in versions(name).dropFirst(Self.kept) { try? files.removeItem(at: old.url) }
    }

    /// Earlier texts of one file, newest first.
    func versions(_ name: String) -> [Version] {
        let folder = backups.appendingPathComponent(Self.flat(name))
        return ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).compactMap { item in
            guard item.hasSuffix(".md"), let stamp = Int(item.dropLast(3)) else { return nil }
            return Version(url: folder.appendingPathComponent(item), date: Date(timeIntervalSince1970: Double(stamp) / 1000))
        }.sorted { $0.date > $1.date }
    }

    private func keep(_ name: String, _ data: Data) throws {
        if let newest = versions(name).first, (try? Data(contentsOf: newest.url)) == data { return }
        let folder = backups.appendingPathComponent(Self.flat(name), isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        var stamp = Int(Date().timeIntervalSince1970 * 1000)
        while FileManager.default.fileExists(atPath: folder.appendingPathComponent("\(stamp).md").path) { stamp += 1 }
        try data.write(to: folder.appendingPathComponent("\(stamp).md"), options: .atomic)
    }
}

/// What the Rules section is editing. Lives in AppCore, so unsaved text
/// survives switching sections and closing the window.
@MainActor @Observable
final class RulesEditor {
    struct Draft: Equatable {
        /// The file's text when this edit began; nil when there was no file.
        var base: String?
        var text: String
        /// Agreed to replace a file that is no longer readable text.
        var replaceUnreadable = false
    }

    private(set) var folder: RulesFolder
    private(set) var names: [String] = []
    private(set) var disk: [String: String] = [:]
    private(set) var drafts: [String: Draft] = [:]
    private(set) var unreadable: [String: String] = [:]
    private(set) var versions: [RulesFolder.Version] = []
    var selected = RulesFolder.main { didSet { problem = nil; loadVersions() } }
    var problem: String?

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let backups: URL?
    nonisolated static let key = "rules.folder"

    init(defaults: UserDefaults = .standard, backups: URL? = nil) {
        self.defaults = defaults
        self.backups = backups
        let path = defaults.string(forKey: Self.key) ?? "~/Work"
        folder = Self.open(URL(fileURLWithPath: (path as NSString).expandingTildeInPath), backups)
    }

    private static func open(_ root: URL, _ backups: URL?) -> RulesFolder {
        backups.map { RulesFolder(root, backups: $0) } ?? RulesFolder(root)
    }

    var unsaved: [String] { drafts.keys.sorted() }
    func text(_ name: String) -> String { drafts[name]?.text ?? disk[name] ?? "" }
    func dirty(_ name: String) -> Bool { drafts[name] != nil }
    /// Someone else changed the file after this edit began.
    func conflicted(_ name: String) -> Bool {
        guard let draft = drafts[name] else { return false }
        return unreadable[name] != nil ? !draft.replaceUnreadable : draft.base != disk[name]
    }

    func choose(_ root: URL) {
        guard drafts.isEmpty else { problem = "Save or discard your edits before changing folder."; return }
        defaults.set(root.path, forKey: Self.key)
        folder = Self.open(root, backups)
        selected = RulesFolder.main
        refresh()
    }

    /// Re-reads the folder. Drafts are never touched, only compared.
    func refresh() {
        var texts: [String: String] = [:]
        var failed: [String: String] = [:]
        let found = folder.names()
        for name in found {
            do { texts[name] = try folder.read(name) } catch { failed[name] = error.localizedDescription }
        }
        // A file removed while it was being edited stays listed until its draft is settled.
        let list = found + drafts.keys.filter { !found.contains($0) }.sorted()
        if disk != texts { disk = texts }
        if unreadable != failed { unreadable = failed }
        if names != list { names = list }
        for (name, draft) in drafts where draft.text == texts[name] { drafts[name] = nil }
        if !names.contains(selected), let first = names.first { selected = first }
        loadVersions()
    }

    private func loadVersions() {
        let list = folder.versions(selected)
        if versions != list { versions = list }
    }

    func edit(_ name: String, _ text: String) {
        guard unreadable[name] == nil || drafts[name] != nil, text != self.text(name) else { return }
        if text == disk[name] { drafts[name] = nil }
        else if drafts[name] != nil { drafts[name]?.text = text }
        else { drafts[name] = Draft(base: disk[name], text: text) }
    }

    @discardableResult
    func save(_ name: String) -> Bool {
        guard let draft = drafts[name] else { return true }
        do {
            try folder.save(name, text: draft.text, expected: draft.base, replaceUnreadable: draft.replaceUnreadable)
            drafts[name] = nil
            problem = nil
            refresh()
            return true
        } catch {
            refresh()
            // The conflict banner already says this one.
            problem = conflicted(name) ? nil : error.localizedDescription
            return false
        }
    }

    func discard(_ name: String) {
        drafts[name] = nil
        problem = nil
        refresh()
    }

    /// Keep this edit over the newer file. The newer text is backed up on save.
    func keepMine(_ name: String) {
        guard drafts[name] != nil else { return }
        drafts[name]?.base = disk[name]
        drafts[name]?.replaceUnreadable = unreadable[name] != nil
    }

    /// Puts an earlier text in the editor. Nothing is written until Save.
    func restore(_ version: RulesFolder.Version, to name: String) {
        guard let data = try? Data(contentsOf: version.url), let text = RulesFolder.decode(data) else {
            problem = "That earlier version could not be read."
            return
        }
        // An unreadable file has no text to edit, so the draft starts here.
        if unreadable[name] != nil, drafts[name] == nil { drafts[name] = Draft(base: nil, text: text) }
        else { edit(name, text) }
        problem = nil
    }
}
