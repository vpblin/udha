import Foundation

func check(_ ok: Bool, _ label: String) { if !ok { print("FAIL: \(label)"); exit(1) } }
func fails(_ work: () throws -> Void) -> Bool { do { try work(); return false } catch { return true } }

let files = FileManager.default
let base = files.temporaryDirectory.appendingPathComponent("rules-" + UUID().uuidString)
let root = base.appendingPathComponent("work"), saved = base.appendingPathComponent("backups")
defer { try? files.removeItem(at: base) }
try files.createDirectory(at: root.appendingPathComponent("howtowork"), withIntermediateDirectories: true)
func put(_ name: String, _ text: String) throws { try Data(text.utf8).write(to: root.appendingPathComponent(name)) }
func get(_ name: String) throws -> String { try String(contentsOf: root.appendingPathComponent(name), encoding: .utf8) }
try put("HOWTOWORK.md", "one\r\në — `--flag`\n")
try put("howtowork/writing.md", "write"); try put("howtowork/git.md", "git"); try put("howtowork/.hidden.md", "x")
try put("AGENTS.md", "agents")

// Folder: listing, saving, permissions, versions.
let folder = RulesFolder(root, backups: saved)
check(folder.names() == ["HOWTOWORK.md", "AGENTS.md", "howtowork/git.md", "howtowork/writing.md"], "main first, then topics")
try files.setAttributes([.posixPermissions: 0o640], ofItemAtPath: root.appendingPathComponent("howtowork/git.md").path)
try folder.save("howtowork/git.md", text: "git 2", expected: "git")
check(try get("howtowork/git.md") == "git 2", "saved")
check(try files.attributesOfItem(atPath: root.appendingPathComponent("howtowork/git.md").path)[.posixPermissions] as? Int == 0o640, "mode kept")
check(fails { try folder.save("howtowork/git.md", text: "stale", expected: "git") }, "stale save refused")
check(try get("howtowork/git.md") == "git 2", "stale save wrote nothing")
check(folder.versions("howtowork/git.md").count == 1, "one version")
check(try String(contentsOf: folder.versions("howtowork/git.md")[0].url, encoding: .utf8) == "git", "version holds the earlier text")
for i in 2..<40 { try folder.save("howtowork/git.md", text: "git \(i + 1)", expected: "git \(i)") }
check(folder.versions("howtowork/git.md").count == RulesFolder.kept, "versions capped")
check(try String(contentsOf: folder.versions("howtowork/git.md")[0].url, encoding: .utf8) == "git 39", "newest version first")
// Failed saves must not push out history.
let locked = root.appendingPathComponent("howtowork").path
let history = folder.versions("howtowork/git.md")
try files.setAttributes([.posixPermissions: 0o500], ofItemAtPath: locked)
for _ in 0..<5 { check(fails { try folder.save("howtowork/git.md", text: "no", expected: "git 40") }, "locked folder") }
try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: locked)
check(folder.versions("howtowork/git.md").suffix(history.count) == history[...], "failed saves keep history")
check(folder.versions("howtowork/git.md").count <= history.count + 1, "failed saves add at most one copy")
// A byte order mark survives, and very deep folders can be saved.
let mark = root.appendingPathComponent("howtowork/git.md")
try Data([0xef, 0xbb, 0xbf, 0x61]).write(to: mark)
try folder.save("howtowork/git.md", text: folder.read("howtowork/git.md")! + "b", expected: folder.read("howtowork/git.md"))
check(try Data(contentsOf: mark) == Data([0xef, 0xbb, 0xbf, 0x61, 0x62]), "byte order mark kept")
let deep = (0..<6).reduce(base) { url, i in url.appendingPathComponent("folder-\(i)-" + String(repeating: "x", count: 50)) }
try files.createDirectory(at: deep, withIntermediateDirectories: true)
try Data("a".utf8).write(to: deep.appendingPathComponent("HOWTOWORK.md"))
try RulesFolder(deep, backups: saved).save("HOWTOWORK.md", text: "b", expected: "a")
// A linked file is edited in place and stays a link.
try put("real.md", "linked")
try files.createSymbolicLink(at: root.appendingPathComponent("howtowork/link.md"), withDestinationURL: root.appendingPathComponent("real.md"))
try folder.save("howtowork/link.md", text: "linked 2", expected: "linked")
check(try get("real.md") == "linked 2", "link target saved")
check((try? files.destinationOfSymbolicLink(atPath: root.appendingPathComponent("howtowork/link.md").path)) != nil, "link kept")
try files.removeItem(at: root.appendingPathComponent("howtowork/link.md"))

// Editor: drafts, conflicts, removal, restore.
let suite = "rules-test-" + UUID().uuidString
let defaults = UserDefaults(suiteName: suite)!
defer { defaults.removePersistentDomain(forName: suite) }
defaults.set(root.path, forKey: RulesEditor.key)
MainActor.assumeIsolated {
    do {
        let main = RulesFolder.main, topic = "howtowork/writing.md"
        let editor = RulesEditor(defaults: defaults, backups: saved)
        editor.refresh()
        check(editor.text(main) == "one\r\në — `--flag`\n", "text is exact")
        editor.edit(main, "two"); check(editor.unsaved == [main], "draft")
        editor.edit(main, "one\r\në — `--flag`\n"); check(editor.unsaved.isEmpty, "typing back clears the draft")
        editor.edit(main, "two"); editor.selected = topic; editor.refresh()
        check(editor.text(main) == "two", "draft survives switching file and refresh")
        check(try get(main) != "two", "nothing written before save")
        check(try editor.save(main) && get(main) == "two" && editor.unsaved.isEmpty, "save")

        editor.edit(topic, "mine"); try put(topic, "theirs"); editor.refresh()
        check(editor.conflicted(topic) && editor.text(topic) == "mine", "conflict keeps the draft")
        check(!editor.save(topic), "conflict blocks save"); check(try get(topic) == "theirs", "their text intact")
        editor.edit(topic, "mine 2"); check(editor.conflicted(topic), "typing does not clear a conflict")
        editor.keepMine(topic)
        check(try editor.save(topic) && get(topic) == "mine 2", "keep mine")
        check(try String(contentsOf: editor.versions[0].url, encoding: .utf8) == "theirs", "their text is a version")
        editor.restore(editor.versions[0], to: topic)
        check(try editor.text(topic) == "theirs" && get(topic) == "mine 2", "restore waits for save")
        editor.discard(topic); check(editor.text(topic) == "mine 2", "discard")

        editor.edit(topic, "last"); try files.removeItem(at: root.appendingPathComponent(topic)); editor.refresh()
        check(editor.names.contains(topic) && editor.conflicted(topic) && !editor.save(topic), "removed file keeps its draft")
        editor.choose(base); check(editor.folder.root.path == root.standardizedFileURL.path, "no folder change with drafts")
        editor.keepMine(topic); check(try editor.save(topic) && get(topic) == "last", "removed file can be saved again")

        try Data([0xff, 0xfe, 0x00]).write(to: root.appendingPathComponent(topic)); editor.refresh()
        editor.edit(topic, "clobber")
        check(editor.unreadable[topic] != nil && editor.unsaved.isEmpty, "non-text file is not editable")
        check(editor.text(topic) != "clobber", "unreadable file refuses typing")
        guard let good = editor.versions.first else { check(false, "has a version"); return }
        editor.restore(good, to: topic)
        check(editor.dirty(topic) && editor.conflicted(topic) && !editor.save(topic), "restore over unreadable asks first")
        editor.edit(topic, "repaired"); editor.keepMine(topic)
        check(try editor.save(topic) && get(topic) == "repaired", "unreadable file repaired")
        check(try Data(contentsOf: editor.versions[0].url) == Data([0xff, 0xfe, 0x00]), "its bytes are kept")
        editor.edit(topic, "kept draft"); try Data([0xff]).write(to: root.appendingPathComponent(topic)); editor.refresh()
        check(editor.text(topic) == "kept draft" && editor.conflicted(topic), "draft survives the file turning unreadable")
        editor.keepMine(topic); try put(topic, "readable again"); editor.refresh()
        check(!editor.save(topic), "agreement does not cover newer text"); check(try get(topic) == "readable again", "newer text intact")
        editor.discard(topic)
        editor.choose(base.appendingPathComponent("empty")); check(editor.names.isEmpty, "empty folder")
    } catch { print("FAIL: \(error)"); exit(1) }
}
print("Rules checks passed.")
