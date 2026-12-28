import SwiftUI
import AppKit

struct MemoryDashboard: View {
    let folders: [String]
    @Binding var selected: String
    let sessions: [(UUID,String,String)]
    let openSession: (UUID) -> Void
    let connections: () -> Void
    let reset: (String) -> Void
    @State private var paths = [String]()
    @State private var memory = ProjectMemory()
    @State private var proposal = ""
    @State private var error = ""
    @State private var confirmSwitch = false
    @State private var remove: ProjectMemory.Lesson?
    @State private var section = "Lessons"
    @State private var ready = false
    private var current: [(UUID,String,String)] { sessions.filter { $0.2 == selected } }
    private var pending: Int { memory.lessons.filter { !$0.approved }.count }
    private var warnings: Int { memory.lessons.filter { !memory.warnings(for:$0).isEmpty }.count }

    var body: some View {
        ScrollView {
            VStack(alignment:.leading,spacing:18) {
                HStack {
                    Label("Project memory",systemImage:"books.vertical").font(.title2.bold())
                    Spacer()
                    Button("Connections",systemImage:"link",action:connections)
                    Button("Refresh",systemImage:"arrow.clockwise",action:load)
                }
                if paths.isEmpty {
                    Text("Add a project folder in Connections to begin.")
                } else {
                    HStack {
                        Picker("Folder",selection:$selected) {
                            ForEach(paths,id:\.self) { path in Text(verbatim:(path as NSString).abbreviatingWithTildeInPath).tag(path) }
                        }.frame(maxWidth:540)
                        Spacer()
                        Toggle("Memory",isOn:Binding(get:{ memory.enabled },set:{ on in
                            edit { m in
                                m.enabled = on
                                if !on { m.autoSwitch = false; m.captureRecovery = false; m.drafts = nil; m.allowCheckpointTools = false }
                            }
                            reset(selected)
                        })).toggleStyle(.switch).disabled(!ready)
                    }
                    if ready && memory.enabled {
                        HStack(spacing:12) {
                            metric("Shared lessons",memory.sharedLessons.count,"checkmark.seal",.green)
                            metric("Awaiting approval",pending,"tray",.blue)
                            metric("Review flags",warnings,"flag",.orange)
                            metric("Checkpoints",memory.checkpoints.count,"bookmark",.purple)
                        }
                        Picker("View",selection:$section) {
                            ForEach(["Lessons","Recovery","Obsidian"],id:\.self) { Text($0) }
                        }.labelsHidden().pickerStyle(.segmented).fixedSize()
                    } else if ready {
                        Text("Enable memory for new local sessions in this personal folder. Turning it off clears recovery drafts and pauses sharing. Saved lessons and checkpoints remain on this Mac.")
                    }
                }
                if !error.isEmpty { Label(error,systemImage:"exclamationmark.triangle").foregroundStyle(.orange).textSelection(.enabled) }
                if ready && memory.enabled {
                    switch section {
                    case "Recovery": recovery
                    case "Obsidian": notes
                    default: lessons
                    }
                }
            }.frame(maxWidth:960,alignment:.leading).frame(maxWidth:.infinity,alignment:.leading).padding(24)
        }.frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading)
        .onAppear(perform:load)
        .onChange(of:selected) { proposal = ""; remove = nil; confirmSwitch = false; reload() }
        .task(id:selected) {
            while !Task.isCancelled {
                try? await Task.sleep(for:.seconds(4))
                guard !Task.isCancelled, ready else { return }
                do {
                    let fresh = try ProjectFile(selected).read()
                    if fresh != memory { memory = fresh }
                } catch { self.error = error.localizedDescription; ready = false }
            }
        }
        .confirmationDialog("Enable automatic handover for this folder?",isPresented:$confirmSwitch) {
            Button("Enable automatic handover") { edit { $0.autoSwitch = true } }
        } message: {
            Text("At a stable usage limit, Udha may end the stopped terminal and start the other provider with a recent checkpoint and approved lessons. Unsaved terminal input may be lost. Local recovery drafts stay private.")
        }
        .confirmationDialog("Remove this lesson?",isPresented:Binding(get:{ remove != nil },set:{ if !$0 { remove = nil } }),presenting:remove) { lesson in
            Button("Remove",role:.destructive) { edit { $0.lessons.removeAll { $0.id == lesson.id } } }
        } message: { lesson in Text(verbatim:lesson.text) }
    }

    private func metric(_ title:String,_ count:Int,_ icon:String,_ color:Color) -> some View {
        VStack(alignment:.leading,spacing:8) {
            Label(title,systemImage:icon).foregroundStyle(color).font(.callout.weight(.medium))
            Text(String(count)).font(.title.bold()).monospacedDigit()
        }.frame(maxWidth:.infinity,alignment:.leading).padding(15).background(.quaternary.opacity(0.5),in:RoundedRectangle(cornerRadius:12))
    }

    private var lessons: some View {
        VStack(alignment:.leading,spacing:14) {
            HStack {
                Text(memory.reviewDue ? "Weekly review due" : "Project lessons").font(.headline)
                Spacer()
                Button("Finish weekly review") { edit { $0.reviewed = Date() } }.disabled(memory.lessons.isEmpty)
            }
            Text("Only approved lessons are shared. After 90 days without review, sharing pauses. Feedback counts come from your ratings.").foregroundStyle(.secondary)
            HStack {
                TextField("Add a correction or reusable instruction",text:$proposal).textFieldStyle(.roundedBorder)
                Button("Propose") {
                    if edit({ try $0.record(proposal,session:UUID(),lesson:true) }) { proposal = "" }
                }.disabled(proposal.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
            }
            if memory.lessons.isEmpty {
                ContentUnavailableView("No lessons yet",systemImage:"text.book.closed",description:Text("Propose a correction above or review suggestions from Claude and Codex here."))
            }
            ForEach(memory.lessons.reversed()) { lesson in
                Divider()
                VStack(alignment:.leading,spacing:9) {
                    HStack {
                        Text(lesson.approved ? (lesson.stale ? "Paused" : "Approved") : "Proposed").font(.caption.bold()).foregroundStyle(lesson.approved && !lesson.stale ? Color.green : Color.orange)
                        Text(lesson.created,style:.date).font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        if lesson.stale && lesson.approved { Button("Renew") { edit { try $0.approve(lesson.id,true) } } }
                        Button(lesson.approved ? "Revoke" : "Approve") { edit { try $0.approve(lesson.id,!lesson.approved) } }
                        Button("Remove",role:.destructive) { remove = lesson }
                    }
                    Text(verbatim:lesson.text).textSelection(.enabled)
                    ForEach(memory.warnings(for:lesson),id:\.self) { warning in Label(warning,systemImage:"flag").foregroundStyle(.orange) }
                    if lesson.approved && !lesson.stale {
                        HStack {
                            Toggle("Always include", isOn: Binding(get: { lesson.alwaysInclude == true }, set: { on in
                                edit { memory in
                                    guard let i = memory.lessons.firstIndex(where: { $0.id == lesson.id }) else { return }
                                    memory.lessons[i].alwaysInclude = on
                                }
                            })).help("Include this approved lesson even when a search has no matching words.")
                            Button("Helpful · \(lesson.helpful ?? 0)") { edit { $0.rate(lesson.id,helpful:true) } }
                            Button("Missed · \(lesson.missed ?? 0)") { edit { $0.rate(lesson.id,helpful:false) } }
                        }.controlSize(.small)
                    }
                }
            }
        }
    }

    private var recovery: some View {
        VStack(alignment:.leading,spacing:14) {
            Toggle("Keep local recovery drafts for seven days",isOn:Binding(get:{ memory.captureRecovery == true },set:{ on in
                edit { $0.captureRecovery = on; if !on { $0.drafts = nil } }
                reset(selected)
            }))
            Text("Drafts can include private excerpts from visible requests and replies. Review them in Sessions before sharing.").foregroundStyle(.secondary)
            Toggle("Switch between Claude and Codex at a usage limit",isOn:Binding(get:{ memory.autoSwitch == true },set:{ on in
                if on { confirmSwitch = true } else { edit { $0.autoSwitch = false } }
            }))
            Toggle("Allow checkpoint reads and saves without asking",isOn:Binding(get:{ memory.allowCheckpointTools == true },set:{ on in
                edit { $0.allowCheckpointTools = on }
            }))
            Text("New sessions only. This permission covers approved context and checkpoints. Live lookups retain their own permissions.").foregroundStyle(.secondary)
            Text("Automatic handover requires a stopped session and an active checkpoint from the last 30 minutes. A second running session in the folder blocks switching.").foregroundStyle(.secondary)
            Divider()
            Text("Saved checkpoints").font(.headline)
            if memory.checkpoints.isEmpty { Text("No checkpoint in the last seven days. Save one from a session’s Project memory panel.").foregroundStyle(.secondary) }
            ForEach(memory.checkpoints.keys.sorted(by:{ memory.checkpoints[$0]!.date > memory.checkpoints[$1]!.date }),id:\.self) { id in
                if let note = memory.checkpoints[id] {
                    DisclosureGroup {
                        Text(verbatim:note.text).textSelection(.enabled).frame(maxWidth:.infinity,alignment:.leading)
                    } label: {
                        Text(current.first { $0.0 == id }?.1 ?? "Previous session")
                        Text(note.date,style:.relative).foregroundStyle(.secondary)
                    }
                }
            }
            ForEach(current,id:\.0) { row in
                Button("Open " + row.1,systemImage:"terminal") { openSession(row.0) }
            }
        }.toggleStyle(.switch)
    }

    private var notes: some View {
        VStack(alignment:.leading,spacing:14) {
            Label("Approved lessons only",systemImage:"doc.text").font(.headline)
            Text("Udha updates one Markdown note when lessons change. Checkpoints, drafts and pending suggestions stay out. External edits pause sync. Stopping sync leaves the existing note in place.").foregroundStyle(.secondary)
            if let mirror = memory.mirror {
                Text(verbatim:mirror.directory).textSelection(.enabled)
                if let problem = mirror.problem { Text(problem).foregroundStyle(.orange) }
                else { Label("Sync enabled",systemImage:"checkmark.circle").foregroundStyle(.green) }
                HStack {
                    Button("Show folder") { NSWorkspace.shared.open(URL(fileURLWithPath:mirror.directory)) }
                    Button("Retry sync") { edit { value in value.syncMirror(key:try ProjectFile(selected).key) } }
                    Button("Stop sync") { edit { $0.mirror = nil } }
                }
            }
            Button("Choose notes folder…") {
                let panel = NSOpenPanel()
                panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.canCreateDirectories = true
                guard panel.runModal() == .OK, let directory = panel.url?.resolvingSymlinksInPath().path else { return }
                if directory != memory.mirror?.directory { edit { $0.mirror = .init(directory:directory) } }
            }
        }
    }

    private func load() {
        do {
            let library = try ConnectionLibrary.load()
            paths = Array(Set((library.folders + folders).compactMap { try? ProjectFile($0).path })).sorted()
            if !paths.contains(selected) { selected = library.folders.first(where:paths.contains) ?? paths.first ?? "" }
            reload()
        } catch { self.error = error.localizedDescription; ready = false }
    }
    private func reload() {
        ready = false; error = ""; memory = ProjectMemory()
        guard paths.contains(selected) else { return }
        do { memory = try ProjectFile(selected).read(); ready = true }
        catch { self.error = error.localizedDescription }
    }
    @discardableResult private func edit(_ change:(inout ProjectMemory) throws -> Void) -> Bool {
        do {
            memory = try ProjectFile(selected).update { latest in
                guard latest == memory else { throw MemoryFailure("Memory changed. Refresh and review before editing.") }
                try change(&latest)
            }
            error = ""
            return true
        } catch { self.error = error.localizedDescription; return false }
    }
}
