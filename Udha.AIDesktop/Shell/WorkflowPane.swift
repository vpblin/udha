import SwiftUI

struct WorkflowPane: View {
    let core: AppCore
    @Bindable var shell: UdhaShellModel
    @State private var paths: [String] = []
    @State private var selected = ""
    @State private var memory = ProjectMemory()
    @State private var tab = "Tasks"
    @State private var notice = ""
    @State private var failure = ""
    @State private var editing: Workflow.Item?
    @State private var confirmation: Launch?
    @State private var correcting: Workflow.Item?
    @State private var includeVerified = false
    @State private var snapshot: WorkflowRecovery.Archive?
    @State private var archives = [URL]()
    @State private var schedule = Workflow.Schedule()
    @State private var remove: Workflow.Item?
    @State private var modeTrials = [(String,Int,Int,Int)]()
    @State private var pendingLevel: Workflow.Access?
    @State private var refreshing = false
    private var service: WorkflowService { core.workflows }
    private var board: Workflow { memory.workflow ?? Workflow() }
    private var level: Workflow.Access { board.access ?? .observer }
    private var openItems: [Workflow.Item] { board.items.filter { !$0.verified || includeVerified } }
    private var localSessions: [SessionSnapshot] {
        core.stateStore.all.filter { $0.hostName == nil && ($0.tool == .claude || $0.tool == .codex) &&
            (try? ProjectFile($0.directory).path) == selected && ![.exited,.crashed].contains($0.state) }
    }
    struct Launch: Identifiable {
        let id = UUID()
        var item: Workflow.Item
        var review: Bool
        var isolated: Bool
        var access: Workflow.Access
    }

    var body: some View {
        ScrollView {
            VStack(alignment:.leading,spacing:16) {
                header
                if !failure.isEmpty {
                    Label(failure,systemImage:"exclamationmark.triangle").foregroundStyle(.orange)
                }
                if !notice.isEmpty { Label(notice,systemImage:"checkmark.circle").foregroundStyle(.secondary) }
                if paths.isEmpty {
                    ContentUnavailableView {
                        Label("No projects connected",systemImage:"folder.badge.plus")
                    } description: { Text("Start with an eligible personal folder in Memory.") }
                    actions: { Button("Open Memory") { shell.go(.memory) } }
                } else if memory.enabled {
                    Picker("Section",selection:$tab) {
                        ForEach(["Tasks","Quality","Recovery","Briefing","Access"],id:\.self) { Text($0) }
                    }.pickerStyle(.segmented).labelsHidden().frame(maxWidth:600)
                    if let messages = service.warnings[selected], !messages.isEmpty {
                        Label(messages.joined(separator:" · "),systemImage:"exclamationmark.circle").foregroundStyle(.orange)
                    }
                    switch tab {
                    case "Quality": quality
                    case "Recovery": recovery
                    case "Access": access
                    case "Briefing": briefing
                    default: tasks
                    }
                }
            }.padding(.horizontal,UdhaTheme.contentInset).padding(.vertical,18)
        }
        .udhaScroll()
        .frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading)
        .task {
            refresh(reset:true)
            while !Task.isCancelled {
                try? await Task.sleep(for:.seconds(5))
                guard !Task.isCancelled else { return }
                refresh(reset:false,quiet:true)
            }
        }
        .sheet(item:$editing) { item in
            WorkflowTaskEditor(draft:item,existing:board.items.contains { $0.id == item.id }) { draft in
                saveTask(draft,original:item)
            }
        }
        .sheet(item:$correcting) { item in
            WorkflowCorrection { text,missed in
                change { value in
                    if !text.isEmpty { try value.record(text,session:item.session ?? UUID(),lesson:true) }
                    try value.editWorkflow { work in
                        guard let i = work.items.firstIndex(where:{ $0.id == item.id }) else { throw MemoryFailure("Task removed.") }
                        work.items[i].corrected(missed:missed)
                    }
                }
            }
        }
        .confirmationDialog("Start this agent?",isPresented:presented($confirmation),presenting:confirmation) { action in
            Button(action.review ? "Start read-only review" : "Start task") { launch(action) }
        } message: { action in
            let name = action.review ? action.item.owner.other.rawValue : action.item.owner.rawValue
            let location = action.isolated ? "Use a separate branch from committed HEAD. Uncommitted edits stay in the original folder. Only the task goal and criteria are passed to the new worktree." : "Use this project’s current files and allowed context."
            Text("\(name) will start a turn and may consume usage. \(location) \(action.review ? Workflow.Access.observer.guidance : action.access.guidance)")
        }
        .confirmationDialog("Remove this local task?",isPresented:presented($remove),presenting:remove) { item in
            Button("Remove task",role:.destructive) {
                _ = change { try $0.editWorkflow { $0.items.removeAll { $0.id == item.id } } }
            }
        } message: { _ in Text("The session, branch and issue remain unchanged.") }
        .confirmationDialog("Change this project’s launch permissions?",isPresented:presented($pendingLevel),presenting:pendingLevel) { new in
            Button("Use " + new.rawValue) { _ = change { try $0.editWorkflow { $0.access = new } } }
        } message: { new in Text(new.guidance + " Applies to new local Claude and Codex launches. Current terminals keep their existing permissions.") }
    }

    private var header: some View {
        HStack {
            Label("Workflow",systemImage:"checklist.checked").font(.title2.bold())
            if !paths.isEmpty {
                Picker("Project",selection:Binding(get:{ selected },set:{ path in
                    selected = path; shell.liveFolder = path; refresh(reset:true)
                })) {
                    ForEach(paths,id:\.self) { path in Text(verbatim:(path as NSString).abbreviatingWithTildeInPath).tag(path) }
                }.labelsHidden().frame(maxWidth:450)
            }
            Spacer()
            Button("Refresh",systemImage:"arrow.clockwise") { refresh(reset:true) }
        }
    }

    private var tasks: some View {
        VStack(alignment:.leading,spacing:14) {
            HStack {
                Label(board.access?.rawValue ?? "Observer for new tasks",systemImage:"shield").foregroundStyle(.secondary)
                Button("Manage access") { tab = "Access" }.buttonStyle(.link)
                Spacer()
                Toggle("Show verified",isOn:$includeVerified)
                Button("New task",systemImage:"plus") {
                    editing = Workflow.Item(reference:"",goal:"",acceptance:"",owner:.claude)
                }.buttonStyle(.borderedProminent)
            }
            HStack(spacing:12) {
                metric("Ready",board.items.filter { $0.stage == .queued }.count,.secondary)
                metric("In progress",board.items.filter { $0.stage == .active }.count,.blue)
                metric("Waiting",board.items.filter { $0.stage == .waiting }.count,.orange)
                metric("Review",board.items.filter { $0.stage == .review }.count,.purple)
                metric("Verified",board.items.filter(\.verified).count,.green)
            }
            if openItems.isEmpty {
                ContentUnavailableView("No open tasks",systemImage:"checkmark.circle",
                    description:Text("Create a task with acceptance criteria, then link a session or start a new agent."))
            }
            ForEach(openItems) { item in taskCard(item) }
        }
    }

    private func taskCard(_ item:Workflow.Item) -> some View {
        VStack(alignment:.leading,spacing:10) {
            HStack {
                if !item.reference.isEmpty { Text(verbatim:item.reference).font(.callout.bold().monospaced()) }
                Text(item.owner.rawValue).foregroundStyle(.secondary)
                Text(item.stage.rawValue).font(.caption.bold()).padding(.horizontal,8).padding(.vertical,4)
                    .background(.quaternary,in:Capsule())
                if item.isolated { Label("Isolated",systemImage:"arrow.triangle.branch").font(.caption) }
                Spacer()
                Text(item.updated,style:.relative).font(.caption).foregroundStyle(.secondary)
                Menu {
                    Button("Edit details") { editing = item }
                    if !item.verified {
                        Button("Record correction") { correcting = item }
                        Button("Mark waiting") { edit(item) { $0.stage = .waiting } }
                        if item.blockers == nil {
                            Button("Ready for review") { edit(item) { $0.stage = .review } }
                        }
                    }
                    if let reviewer = item.reviewer {
                        Button("Open reviewer") { shell.select(session:reviewer) }.disabled(core.stateStore.snapshot(id:reviewer) == nil)
                    }
                    Button("Remove task…",role:.destructive) { remove = item }
                } label: { Image(systemName:"ellipsis.circle") }.menuStyle(.borderlessButton).fixedSize()
            }
            Text(verbatim:item.goal).font(.headline).textSelection(.enabled)
            Text(verbatim:item.acceptance).foregroundStyle(.secondary).textSelection(.enabled)
            if let branch = item.branch { Label(branch,systemImage:"arrow.triangle.branch").font(.callout.monospaced()) }
            if let blocker = item.blockers { Label(blocker,systemImage:"pause.circle").foregroundStyle(.orange) }
            if let next = item.next { Text("Next · \(next)") }
            if let sid = item.session, !item.verified, let status = core.sessionManager.workflowStatus(sid) {
                Label(status,systemImage:"waveform.path.ecg").foregroundStyle(.orange)
            }
            DisclosureGroup("Progress and references") {
                VStack(alignment:.leading,spacing:6) {
                    Text(verbatim:item.lastUpdate ?? "No checkpoint received yet.")
                    if let files = item.changedFiles { Text("Changed files · \(files)") }
                    if let checks = item.testSummary { Text("Reported checks · \(checks)") }
                    if !item.pullRequest.isEmpty { Text("Pull request · \(item.pullRequest)") }
                    if !item.slack.isEmpty { Text("Slack thread · \(item.slack)") }
                    Text("\(item.corrections) corrections · \(item.resumed) of \(item.transfers) transfers resumed")
                    if item.reviewer != nil { Text(item.reviewerFinished ? "Reviewer reported completion" : "Review requested") }
                }.textSelection(.enabled).frame(maxWidth:.infinity,alignment:.leading)
            }
            if !item.verified {
                Divider()
                HStack {
                    if let id = item.session, core.stateStore.snapshot(id:id) != nil {
                        Button("Open owner") { shell.select(session:id) }
                    }
                    if item.session == nil || item.session.flatMap({ core.sessionManager.session(for:$0)?.isAlive() }) != true {
                        Button(item.session == nil ? "Start \(item.owner.rawValue)…" : "Resume task…") {
                            request(item,review:false,isolated:item.isolated || level == .independent)
                        }
                        if !item.isolated && level != .independent {
                            Button("Isolated branch…") { request(item,review:false,isolated:true) }
                        }
                        let available = localSessions.filter { snap in
                            !board.items.contains { (!$0.verified && $0.session == snap.id) || $0.reviewer == snap.id } &&
                            !FileManager.default.fileExists(atPath:AttentionAgent.mailbox(snap.id).appendingPathComponent("workflow.review").path)
                        }
                        if !available.isEmpty && !item.isolated {
                            Menu("Link session") {
                                ForEach(available,id:\.id) { snap in
                                    Button(snap.label) { link(item,snap) }
                                }
                            }.fixedSize()
                        }
                    } else {
                        Button("Review with \(item.owner.other.rawValue)…") {
                            request(item,review:true,isolated:item.isolated)
                        }.disabled(item.reviewer.flatMap { core.sessionManager.session(for:$0)?.isAlive() } == true)
                    }
                    Spacer()
                    Button("Correction") { correcting = item }
                    if item.blockers != nil {
                        Button("Resolve blocker") { edit(item) { $0.blockers = nil; $0.stage = .active; $0.checks = .unknown } }
                    } else if item.stage != .review {
                        Button("Review result") { edit(item) { $0.stage = .review } }
                    }
                }.controlSize(.small)
                if item.stage == .review {
                    HStack {
                        Picker("Your checks",selection:Binding(get:{ item.checks },set:{ value in edit(item) { $0.setChecks(value) } })) {
                            ForEach(Workflow.Checks.allCases,id:\.self) { Text($0.rawValue) }
                        }.frame(maxWidth:245)
                        Spacer()
                        Button("Verify acceptance criteria") { verify(item) }.buttonStyle(.borderedProminent)
                            .disabled(refreshing || (item.checks != .pass && item.checks != .waived) || item.blockers != nil)
                    }
                }
            }
        }.padding(16).udhaCard()
    }

    private func metric(_ title:String,_ count:Int,_ color:Color) -> some View {
        VStack(alignment:.leading,spacing:6) {
            Text(title).foregroundStyle(color).font(.callout.weight(.medium))
            Text(count,format:.number).font(.title2.bold().monospacedDigit())
        }.frame(maxWidth:.infinity,alignment:.leading).padding(14).udhaCard()
    }


    private var quality: some View {
        let all = Workflow.Quality(items:board.items)
        return VStack(alignment:.leading,spacing:14) {
            HStack {
                metric("First pass",all.firstPass,.green)
                metric("Verified",all.verified.count,.blue)
                metric("Corrections",all.corrections,.orange)
                metric("Missed context",all.missed,.purple)
            }
            VStack(alignment:.leading,spacing:10) {
                Text("Task outcomes by mode").font(.headline)
                Grid(alignment:.leading,horizontalSpacing:18,verticalSpacing:9) {
                    GridRow {
                        ForEach(["Mode","Verified","First pass","Corrections","Missed","Avg. tokens"],id:\.self) { title in
                            Text(title).foregroundStyle(.secondary).frame(maxWidth:.infinity,alignment:.leading)
                        }
                    }
                    ForEach([TokenMode.economy,.balanced,.deep]) { mode in
                        let group = Workflow.Quality(items:board.items.filter { $0.mode == mode })
                        GridRow {
                            Text(mode.rawValue)
                            Text("\(group.verified.count)"); Text("\(group.firstPass)")
                            Text("\(group.corrections)"); Text("\(group.missed)")
                            Text(group.averageTokens?.formatted() ?? "—")
                        }
                    }
                }.font(.callout.monospacedDigit())
                let passed = board.items.filter { $0.checks == .pass }.count
                let failed = board.items.reduce(0) { $0 + ($1.failedChecks ?? 0) }
                let resumed = board.items.reduce(0) { $0 + $1.resumed }
                let transfers = board.items.reduce(0) { $0 + $1.transfers }
                Text("Your checks · \(passed) currently passed · \(failed) failures recorded     Handoffs · \(resumed) of \(transfers) resumed")
                Text("First pass means verified without recorded failures or corrections. Resume requires a new milestone. Estimates use changes to project counters during each task and may include other sessions. Missing readings and transfers are excluded.")
                    .font(.caption).foregroundStyle(.secondary)
            }.padding(16).udhaCard()
            VStack(alignment:.leading,spacing:12) {
                HStack {
                    Text("Retrieval checks").font(.headline)
                    Spacer()
                    Button("Compare modes") {
                        modeTrials = TokenMode.allCases.map {
                            let test = Workflow.probe($0)
                            return ($0.rawValue,test.passed,test.total,test.bytes)
                        }
                    }
                }
                Text("Uses synthetic tasks on this Mac. Checks relevant lessons, pinned instructions and unapproved content. No model calls or quality claims about generated answers.").foregroundStyle(.secondary)
                ForEach(modeTrials.indices,id:\.self) { i in
                    let result = modeTrials[i]
                    Text("\(result.0) · \(result.1) of \(result.2) checks passed · \(result.3) bytes")
                }
            }.padding(16).udhaCard()
            let flagged = memory.lessons.filter { !memory.warnings(for:$0).isEmpty }
            HStack {
                Label("\(flagged.count) lessons flagged for review", systemImage:"flag")
                Spacer()
                Button("Review in Memory") { shell.liveFolder = selected; shell.go(.memory) }
            }.padding(16).udhaCard()
        }
    }

    private var access: some View {
        VStack(alignment:.leading,spacing:12) {
            Text("Choose a launch profile").font(.headline)
            Text("Workflow starts in Observer. Choosing a profile also sets an upper limit for standard new Claude and Codex launches in this exact folder. Existing sessions keep their launch settings.").foregroundStyle(.secondary)
            ForEach(Workflow.Access.allCases,id:\.self) { profile in
                HStack(spacing:14) {
                    Image(systemName:level == profile ? "checkmark.circle.fill" : "circle").foregroundStyle(level == profile ? Color.accentColor : .secondary)
                    VStack(alignment:.leading,spacing:5) {
                        Text(profile.rawValue).font(.headline)
                        Text(profile.guidance).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if board.access != profile { Button("Use…") { pendingLevel = profile } }
                    else { Text("Selected").foregroundStyle(.secondary) }
                }.padding(16).udhaCard()
            }
            if board.access != nil {
                Button("Return to standard session settings") { _ = change { try $0.editWorkflow { $0.access = nil } } }
            }
            Text("Profiles use Claude planning and prompt settings or Codex sandbox and approval flags. Independent tasks start on a local branch. These controls do not govern separate CLIs, plain shells, remote hosts or unrelated MCP tools. No profile grants production access or bypasses approvals.").font(.callout).foregroundStyle(.secondary)
        }
    }

    private var recovery: some View {
        VStack(alignment:.leading,spacing:14) {
            VStack(alignment:.leading,spacing:10) {
                Label("Encrypted recovery",systemImage:"lock.shield").font(.headline)
                Text("Keep up to seven local snapshots using a key in this Mac’s Keychain. Includes open task definitions, current approved lessons, active checkpoints and Token Saver selection. Credentials, grants, terminal drafts and transcripts are excluded. Losing this key or disk makes these copies unavailable.").foregroundStyle(.secondary)
                Toggle("Back up daily and before major project changes",isOn:Binding(get:{ board.backupEnabled },set:{ on in
                    if on { makeBackup(enable:true) }
                    else { _ = change { try $0.editWorkflow { $0.backupEnabled = false } } }
                }))
                HStack {
                    Button("Back up now",systemImage:"lock.rotation") { makeBackup(enable:false) }
                    if let last = board.lastBackup { Text("Last copy · \(last.formatted())").foregroundStyle(.secondary) }
                }
                if board.backupProblem { Text("Backup failed. Check Keychain and disk access, then retry.").foregroundStyle(.orange) }
            }.padding(16).udhaCard()
            if !archives.isEmpty {
                VStack(alignment:.leading,spacing:10) {
                    Text("Recovery points").font(.headline)
                    ForEach(archives,id:\.self) { url in
                        HStack {
                            let date = (try? url.resourceValues(forKeys:[.creationDateKey]))?.creationDate
                            Text(date?.formatted(date:.abbreviated,time:.standard) ?? "Recovery point")
                            Spacer()
                            Button("Inspect") {
                                do { snapshot = try service.preview(url,file:ProjectFile(selected),core:core); failure = "" }
                                catch { failure = "Could not verify this copy. Check Keychain and file access." }
                            }
                        }
                    }
                    if let snapshot {
                        Divider()
                        Text("Snapshot from \(snapshot.date.formatted())").font(.headline)
                        Text("\(snapshot.tasks.count) open tasks · \(snapshot.lessons.count) approved lessons · \(snapshot.notes.count) checkpoint notes")
                        ForEach(snapshot.notes.indices,id:\.self) { i in
                            DisclosureGroup("Review checkpoint \(i+1)") { Text(verbatim:snapshot.notes[i]).textSelection(.enabled) }
                        }
                        Text("Import missing tasks as unassigned, add missing lessons for approval and restore the saved Token Saver preference. Current tasks and permissions stay intact. Checkpoint notes are for manual review only.").font(.callout).foregroundStyle(.secondary)
                        HStack {
                            Button("Import missing items") {
                                if change({ try WorkflowRecovery.restore(snapshot,into:&$0) }) { self.snapshot = nil; notice = "Recovered missing items. Review proposed lessons in Memory." }
                            }
                            Button("Close preview") { self.snapshot = nil }
                        }
                    }
                }.padding(16).udhaCard()
            }
            Text("After a restart, surviving terminals reconnect automatically. Use Resume task for a missing session. Udha asks before launching an agent.").foregroundStyle(.secondary)
        }
    }

    private var briefing: some View {
        VStack(alignment:.leading,spacing:14) {
            VStack(alignment:.leading,spacing:10) {
                HStack {
                    Label("Morning briefing",systemImage:"sunrise").font(.headline)
                    Spacer()
                    Button(service.running.contains(selected) ? "Checking…" : "Check live now") {
                        guard let file = try? ProjectFile(selected) else { return }
                        Task { await service.refreshBrief(file,core:core) }
                    }.disabled(service.running.contains(selected) || schedule != board.schedule)
                }
                Text("Uses Brain grants for GitHub, Linear and individually enabled Slack channels in this folder. For all-channel connections, enter the specific channels below. Results show counts and IDs only.").foregroundStyle(.secondary)
                TextField("Workspace:#channel or channel ID, separated by commas",text:$schedule.channels).textFieldStyle(.roundedBorder)
                HStack {
                    Toggle("Daily on this Mac",isOn:$schedule.enabled)
                    DatePicker("Time",selection:Binding(get:{
                        Calendar.current.date(bySettingHour:schedule.hour,minute:schedule.minute,second:0,of:Date()) ?? Date()
                    },set:{ date in
                        schedule.hour = Calendar.current.component(.hour,from:date)
                        schedule.minute = Calendar.current.component(.minute,from:date)
                    }),displayedComponents:.hourAndMinute).labelsHidden().disabled(!schedule.enabled)
                    Toggle("Notify when ready",isOn:$schedule.notify).disabled(!schedule.enabled)
                    Spacer()
                    Button("Save settings") { saveSchedule() }.disabled(schedule == board.schedule)
                }
                Toggle("Alert me about stopped tasks, prolonged silence and connection problems",isOn:$schedule.alerts)
                Text("Runs when Udha is open, including after a missed time on the same day. Notifications omit project details.").font(.caption).foregroundStyle(.secondary)
                if let date = board.schedule.lastRun { Text("Last scheduled run · \(date.formatted())").font(.caption) }
            }.padding(16).udhaCard()
            if let issue = service.issues[selected] { Label(issue,systemImage:"exclamationmark.triangle").foregroundStyle(.orange) }
            if let report = service.reports[selected] {
                VStack(alignment:.leading,spacing:10) {
                    Text("Checked \(report.date.formatted())").font(.headline)
                    Text("This project · \(report.completed) verified in 24 hours · \(report.review) to review · \(report.waiting) waiting")
                    Text("All sessions · \(report.active) working · \(report.attention) need input · \(report.hosts) remote machines connected")
                    Text("Claude headroom \(report.capacity.map { "\($0)% last observed" } ?? "unknown")")
                    if report.sources.isEmpty { Text("No live sources selected. Review Connections to add Brain access.").foregroundStyle(.secondary) }
                    ForEach(report.sources) { source in
                        Divider()
                        Text(verbatim:source.label).font(.callout.bold())
                        Text(verbatim:source.result).foregroundStyle(source.failed ? Color.orange : .secondary)
                    }
                }.padding(16).udhaCard()
            }
        }
    }


    private func presented<T>(_ value:Binding<T?>) -> Binding<Bool> {
        Binding(get:{ value.wrappedValue != nil },set:{ if !$0 { value.wrappedValue = nil } })
    }

    private func refresh(reset:Bool,quiet:Bool = false) {
        do {
            let list = try WorkflowService.paths(core)
            paths = list
            let old = selected
            if !paths.contains(selected) {
                selected = paths.contains(shell.liveFolder) ? shell.liveFolder : paths.first ?? ""
            }
            if reset || old != selected {
                snapshot = nil; editing = nil; correcting = nil; confirmation = nil
                remove = nil; pendingLevel = nil; notice = ""; failure = ""
            }
            guard !selected.isEmpty else { memory = ProjectMemory(); archives = []; return }
            let file = try ProjectFile(selected)
            let wasSynced = schedule == board.schedule
            memory = try file.read()
            if reset || old != selected || wasSynced { schedule = board.schedule }
            archives = WorkflowRecovery.list(file)
            if !quiet { failure = ""; notice = "" }
        } catch { memory = ProjectMemory(); failure = "Could not load project settings. Check folder access." }
    }

    @discardableResult private func change(_ body:(inout ProjectMemory)throws->Void) -> Bool {
        do {
            let file = try ProjectFile(selected)
            // Remember the path even if the last linked terminal is removed.
            // Registering a folder does not grant any connection.
            var library = try ConnectionLibrary.load()
            if !library.folders.contains(file.path) {
                library.folders.append(file.path)
                try library.persist()
            }
            memory = try file.update { latest in
                guard latest.enabled, latest.workflow == memory.workflow else { throw MemoryFailure("Task settings changed. Refresh before editing.") }
                try body(&latest)
            }
            archives = WorkflowRecovery.list(file)
            notice = ""; failure = ""
            return true
        } catch { failure = error.localizedDescription; return false }
    }

    private func saveTask(_ draft:Workflow.Item,original:Workflow.Item) -> Bool {
        change { value in
            try value.editWorkflow { work in
                if let index = work.items.firstIndex(where:{ $0.id == draft.id }) {
                    guard work.items[index] == original else { throw MemoryFailure("This task changed. Reopen it to edit.") }
                    var item = draft
                    try item.validate()
                    guard item.reference.isEmpty || !work.items.contains(where:{ $0.id != item.id && !$0.verified && $0.reference.lowercased() == item.reference.lowercased() }) else {
                        throw MemoryFailure("Another task has that reference.")
                    }
                    if item.goal != original.goal || item.acceptance != original.acceptance {
                        item.checks = .unknown
                        item.reviewerFinished = false
                        item.startingTokens = nil
                        item.tokenDelta = nil
                        item.stage = item.session == nil ? .queued : .active
                    }
                    item.updated = Date()
                    work.items[index] = item
                } else { try work.add(draft) }
            }
        }
    }

    private func edit(_ item:Workflow.Item,_ body:(inout Workflow.Item)->Void) {
        _ = change { value in
            try value.editWorkflow { w in
                guard let i = w.items.firstIndex(where:{ $0.id == item.id }) else { throw MemoryFailure("Task unavailable.") }
                body(&w.items[i]); w.items[i].updated = Date()
            }
        }
    }

    private func request(_ item:Workflow.Item, review:Bool, isolated:Bool) {
        confirmation = Launch(item:item,review:review,isolated:isolated,access:level)
    }
    private func count(_ provider: Workflow.Provider) -> Int64? {
        let row = core.tokenMonitor.rows.first { $0.path == selected }
        return provider == .claude ? row?.sample.claude : row?.sample.codex
    }
    private func launch(_ request: Launch) {
        do {
            let file = try ProjectFile(selected)
            if board.backupEnabled { try service.backup(file,core:core) }
            let id = try core.sessionManager.launchTask(file:file,id:request.item.id,review:request.review,
                isolate:request.isolated,expected:request.item,expectedAccess:request.access,baseline:count(request.item.owner))
            shell.liveFolder = selected
            shell.select(session:id)
        } catch { refresh(reset:false,quiet:true); failure = error.localizedDescription }
    }
    private func link(_ item:Workflow.Item,_ session:SessionSnapshot) {
        guard localSessions.contains(where:{ $0.id == session.id }) else { failure = "Session no longer available."; return }
        let provider:Workflow.Provider = session.tool == .claude ? .claude : .codex
        let tokens = count(provider)
        if change({ value in
            let mode = (value.tokenMode ?? .automatic).resolve(item.goal)
            try value.editWorkflow { try $0.assign(item.id,session:session.id,provider:provider,mode:mode,tokens:tokens,branch:session.branch) }
        }) { notice = "Linked. Ask the existing agent to read project_context. Its current permissions stay in effect." }
    }
    private func verify(_ item: Workflow.Item) {
        let path = selected
        refreshing = true
        Task {
            defer { refreshing = false }
            await core.tokenMonitor.refresh(core.config)
            guard path == selected else { return }
            let tokens = count(item.owner)
            _ = change { value in
                try value.editWorkflow { work in
                    guard let i = work.items.firstIndex(where:{ $0 == item }) else { throw MemoryFailure("Review the latest task status first.") }
                    try work.items[i].markVerified(tokens:tokens)
                }
            }
        }
    }
    private func makeBackup(enable:Bool) {
        do {
            try service.backup(ProjectFile(selected),core:core,enable:enable)
            refresh(reset:false)
            notice = "Encrypted and verified a local recovery point."
        } catch { failure = "Backup unavailable. Check Keychain and disk access. Previous snapshots remain intact." }
    }
    private func saveSchedule() {
        do { _ = try schedule.hints() } catch { failure = error.localizedDescription; return }
        let path = selected, draft = schedule
        Task {
            if draft.alerts || (draft.enabled && draft.notify) {
                guard await service.authorizeNotifications() else { failure = "Notifications unavailable. Turn off alerts or allow notifications for Udha."; return }
            }
            guard selected == path, schedule == draft else { return }
            if change({ value in
                try value.editWorkflow { work in
                    let last = work.schedule.lastRun
                    work.schedule = draft
                    work.schedule.lastRun = last
                }
            }) {
                schedule = board.schedule
                notice = "Briefing settings saved."
            }
        }
    }
}

private struct WorkflowTaskEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State var draft: Workflow.Item
    let existing: Bool
    let save: (Workflow.Item) -> Bool
    @State private var error = ""
    var body: some View {
        VStack(alignment:.leading,spacing:14) {
            Text(existing ? "Edit task" : "New task").font(.title2.bold())
            Text("Use short, non-sensitive details. Leave out client names, secrets and production data.").foregroundStyle(.secondary)
            TextField("Goal",text:$draft.goal,axis:.vertical).lineLimit(1...3)
            TextField("Acceptance criteria",text:$draft.acceptance,axis:.vertical).lineLimit(2...5)
            Picker("Owner",selection:$draft.owner) {
                ForEach(Workflow.Provider.allCases,id:\.self) { Text($0.rawValue) }
            }.pickerStyle(.segmented).disabled(draft.session != nil)
            Divider()
            Text("Optional references").font(.headline)
            TextField("Linear ID or GitHub issue · ABC-123 or owner/repo#123",text:$draft.reference)
            TextField("Pull request · owner/repo#123",text:$draft.pullRequest)
            TextField("Slack thread · C12345678/1711111111.000001",text:$draft.slack)
            Text("Saving a task does not contact any service or start a turn.").font(.caption).foregroundStyle(.secondary)
            if !error.isEmpty { Text(error).foregroundStyle(.orange) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(existing ? "Save" : "Create task") {
                    do {
                        try draft.validate()
                        guard save(draft) else { error = "Could not save. Check for a duplicate ticket or newer changes."; return }
                        dismiss()
                    } catch { self.error = error.localizedDescription }
                }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
            }
        }.textFieldStyle(.roundedBorder).padding(22).frame(width:530)
    }
}

private struct WorkflowCorrection: View {
    @Environment(\.dismiss) private var dismiss
    let save: (String,Bool) -> Bool
    @State private var note = ""
    @State private var missed = false
    @State private var error = ""
    var body: some View {
        VStack(alignment:.leading,spacing:14) {
            Text("Record a correction").font(.title2.bold())
            Toggle("The agent missed relevant context",isOn:$missed)
            TextField("Optional reusable lesson",text:$note,axis:.vertical).lineLimit(2...5).textFieldStyle(.roundedBorder)
            Text("Reopens the task. A new lesson needs approval in Memory. Repeated suggestions count toward the existing lesson.").foregroundStyle(.secondary)
            if !error.isEmpty { Text(error).foregroundStyle(.orange) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Record") {
                    if save(note.trimmingCharacters(in:.whitespacesAndNewlines),missed) { dismiss() }
                    else { error = "Check for sensitive details and refresh the task before retrying." }
                }.buttonStyle(.borderedProminent)
            }
        }.padding(22).frame(width:460)
    }
}
