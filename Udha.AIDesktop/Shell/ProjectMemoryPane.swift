import SwiftUI
import Security
import UniformTypeIdentifiers

struct ProjectMemoryPane: View {
    let core: AppCore
    let snap: SessionSnapshot
    let manage: (String) -> Void
    let select: (UUID) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var file: ProjectFile?
    @State private var project = ProjectMemory()
    @State private var tab = "Checkpoint"
    @State private var note = ""
    @State private var baseline = ProjectMemory()
    @State private var newer = false
    @State private var proposal = ""
    @State private var shared: [LiveConnection] = []
    @State private var message = ""
    @State private var confirm = false
    private var destination: String { snap.tool == .claude ? "Codex" : "Claude" }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("Project memory", systemImage: "brain").font(.title2.bold())
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Text(file?.path ?? snap.directory).foregroundStyle(.secondary).textSelection(.enabled)
            if let file {
                Toggle("Enable for this personal folder", isOn: Binding(get: { project.enabled }, set: { enabled in
                    save {
                        $0.enabled = enabled
                        if !enabled { $0.autoSwitch = false }
                        if !enabled { $0.drafts = nil; $0.allowCheckpointTools = false; $0.captureRecovery = false }
                    }
                    core.sessionManager.resetRecovery(for: snap.directory)
                    reload()
                })).toggleStyle(.switch)
                Text("For non-sensitive projects only. New local Claude and Codex sessions can read approved lessons and connected sources. Turning this off clears recovery drafts and keeps saved checkpoints and lessons.").foregroundStyle(.secondary)
                if project.enabled {
                    Picker("Section", selection: $tab) {
                        ForEach(["Checkpoint","Connections","Lessons","Preferences"], id: \.self) { Text($0) }
                    }.pickerStyle(.segmented).labelsHidden()
                    ScrollView {
                        VStack(alignment: .leading, spacing: 12) {
                            switch tab {
                            case "Connections": connections(file)
                            case "Lessons": lessons
                            case "Preferences": preferences
                            default: checkpoint
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading).padding(4)
                    }
                }
            }
            Spacer(minLength: 0)
            Text(message).foregroundStyle(.secondary).textSelection(.enabled)
        }
        .padding(22).frame(width: 600, height: 610)
        .onAppear {
            do {
                let store = try ProjectFile(snap.directory)
                project = try store.read()
                file = store
                setReview(project)
                shared = try ConnectionLibrary.load().available(snap.tool == .claude ? .claude : .codex, folder:store.path)
                if project.reviewDue { tab = "Lessons" }
            } catch { message = error.localizedDescription }
        }
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled, let file, let latest = try? file.read() else { continue }
                if !latest.enabled { project = latest; setReview(latest); continue }
                if !baseline.sameReview(as: latest, session: snap.id) {
                    if !confirm && note == baseline.reviewText(snap.id) {
                        project = latest
                        setReview(latest)
                    } else { newer = true }
                }
            }
        }
        .confirmationDialog("Stop \(snap.label) and start \(destination)?", isPresented: $confirm) {
            Button("Stop and continue with \(destination)", role: .destructive) {
                do {
                    guard let file, try baseline.sameReview(as: file.read(), session: snap.id) else {
                        newer = true
                        throw MemoryFailure("New activity arrived. Review it before switching.")
                    }
                    let id = try core.sessionManager.transfer(snap, text: note)
                    dismiss()
                    select(id)
                } catch { message = error.localizedDescription }
            }
        } message: {
            Text("This ends the current terminal process. Unsaved work may be lost. The other provider can read the reviewed checkpoint, approved lessons, files and enabled live sources.")
        }
    }

    private var preferences: some View {
        VStack(alignment: .leading, spacing: 12) {
            Picker("Token Saver", selection: Binding(get: { project.tokenMode ?? .automatic }, set: { mode in
                save { $0.tokenMode = mode }
            })) {
                ForEach(TokenMode.allCases) { mode in Text(mode.rawValue).tag(mode) }
            }.pickerStyle(.segmented)
            Text((project.tokenMode ?? .automatic).guidance).foregroundStyle(.secondary)
            Divider()
            Toggle("Keep local recovery drafts", isOn: Binding(get: { project.captureRecovery == true }, set: { on in
                save {
                    $0.captureRecovery = on
                    if !on { $0.drafts = nil }
                }
                core.sessionManager.resetRecovery(for: snap.directory)
                if !on { setReview(project) }
            }))
            Text("Keep brief excerpts of visible requests and replies for up to seven days. They can contain private information. Review before saving or switching. Turning this off clears the folder’s drafts.")
                .foregroundStyle(.secondary)
            Divider()
            Toggle("Allow checkpoint reads and saves without asking", isOn: Binding(get: {
                project.allowCheckpointTools == true
            }, set: { on in save { $0.allowCheckpointTools = on } }))
            Text("For new Claude and Codex sessions in this folder only. Context includes approved lessons and source names. This does not authorize live lookups, lesson approvals, or agent switches. Turning this off blocks automatic access immediately. Start a new session to restore normal prompts.")
                .foregroundStyle(.secondary)
        }
    }

    private func setReview(_ value: ProjectMemory) {
        baseline = value
        note = value.reviewText(snap.id)
        newer = false
    }

    private var checkpoint: some View {
        Group {
            Text("Continue with \(destination)").font(.headline)
            Text("Review the goal, changes, tests and next step. Leave out secrets and client details. Checkpoints expire after seven days.")
            if let date = project.checkpoints[snap.id]?.date {
                Text("Saved \(date.formatted())").foregroundStyle(.secondary)
            }
            if let draft = baseline.drafts?[snap.id] {
                Label("Local draft · " + draft.date.formatted() + " · Check for missing or private details", systemImage: "clock")
                    .foregroundStyle(.secondary)
            } else if project.captureRecovery != true {
                Button("Set up recovery drafts and permissions") { tab = "Preferences" }.buttonStyle(.link)
            }
            if newer { Text("New activity arrived. Copy your edits before reloading.").foregroundStyle(.orange) }
            if note.utf8.count > 2400 { Text("Shorten by at least \(note.utf8.count - 2400) bytes to continue.").foregroundStyle(.orange) }
            HStack {
                Button("Use handoff template") {
                    note = ProjectMemory.handoffTemplate
                }.disabled(!note.isEmpty || newer)
                Spacer()
                Text("\(note.utf8.count) / 2,400 bytes").monospacedDigit().foregroundStyle(.secondary)
            }
            TextEditor(text: $note).font(.body.monospaced()).frame(height: 146)
                .overlay(RoundedRectangle(cornerRadius: 5).stroke(.secondary.opacity(0.4)))
            HStack {
                Button("Save checkpoint") {
                    save { current in
                        guard baseline.sameReview(as: current, session: snap.id) else { throw MemoryFailure("Reload to review newer activity.") }
                        try current.record(note, session: snap.id, lesson: false)
                    }
                    if message == "Saved" { setReview(project) }
                }.disabled(newer || note.isEmpty || note == ProjectMemory.handoffTemplate || note.utf8.count > 2400)
                Button("Reload") { reload() }
                Button("Forget") {
                    save { $0.forget(snap.id) }
                    core.sessionManager.resetRecovery(for: snap.directory)
                    setReview(project)
                }
                Spacer()
                Button("Switch to \(destination)…") { confirm = true }.disabled(newer || note.isEmpty || note == ProjectMemory.handoffTemplate || note.utf8.count > 2400)
            }
        }
    }

    private func connections(_ file: ProjectFile) -> some View {
        VStack(alignment:.leading,spacing:12) {
            Text("Shared with this agent").font(.headline)
            if shared.isEmpty { Text("No shared sources for this agent and folder.").foregroundStyle(.secondary) }
            ForEach(shared) { source in
                Text(verbatim:source.service.rawValue + " · " + source.scope)
            }
            Button("Manage connections…") { dismiss(); manage(file.path) }
            Text("Start a new session after enabling memory to discover the live search tools.").foregroundStyle(.secondary)
            if !project.scopes.isEmpty {
                Divider()
                Text("Earlier folder credentials").font(.headline)
                Text("These still allow both agents to read their original scope. Disconnect them before replacing them with shared sources.").foregroundStyle(.secondary)
                ForEach(ProjectLive.allCases) { service in
                    if let active = project.scopes[service.rawValue] {
                        HStack {
                            Text(verbatim:service.rawValue + " · " + active)
                            Spacer()
                            Button("Disconnect") {
                                save { $0.scopes[service.rawValue] = nil }
                                if project.scopes[service.rawValue] == nil {
                                    let code = SecItemDelete(InboxKey.query(service.account(file,active)) as CFDictionary)
                                    if code != errSecSuccess && code != errSecItemNotFound { message = "Access removed. Check Keychain for the old credential." }
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    private var lessons: some View {
        Group {
            Text(project.reviewDue ? "Weekly review due" : "Review project lessons").font(.headline)
            Text("Token Saver ranks approved lessons by task. In Memory, choose Always include for standing instructions.")
            HStack {
                TextField("Propose a reusable lesson", text: $proposal)
                Button("Add") { save { try $0.record(proposal, session: snap.id, lesson: true) }; if message == "Saved" { proposal = "" } }
                Button("Refresh") { reload() }
            }
            ForEach(project.lessons) { lesson in
                Divider()
                Text(verbatim: lesson.text).textSelection(.enabled)
                ForEach(project.warnings(for:lesson),id:\.self) { warning in Text(warning).foregroundStyle(.orange) }
                HStack {
                    Text(lesson.created.formatted()).foregroundStyle(.secondary)
                    Spacer()
                    Button(lesson.approved ? "Revoke" : "Approve") {
                        save { p in
                            try p.approve(lesson.id,!lesson.approved)
                        }
                    }
                    Button("Remove") { save { $0.lessons.removeAll { $0.id == lesson.id } } }
                }
            }
            Divider()
            HStack {
                Button("Finish weekly review") { save { $0.reviewed = Date() } }
                Button("Export approved Markdown…") {
                    let panel = NSSavePanel()
                    panel.nameFieldStringValue = "Project lessons.md"
                    if panel.runModal() == .OK, let url = panel.url {
                        do { try project.markdown.write(to: url, atomically: true, encoding: .utf8); message = "Exported for Obsidian" }
                        catch { message = error.localizedDescription }
                    }
                }.disabled(!project.lessons.contains(where: \.approved))
            }
        }
    }

    private func reload() {
        guard let file else { return }
        do { project = try file.read(); setReview(project); message = "Refreshed" }
        catch { message = error.localizedDescription }
    }

    private func save(_ change: (inout ProjectMemory) throws -> Void) {
        guard let file else { return }
        do { project = try file.update(change); message = "Saved" }
        catch { message = error.localizedDescription }
    }
}
