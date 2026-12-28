import SwiftUI
import AppKit

struct PlannerPane: View {
    let core: AppCore
    @Bindable var shell: UdhaShellModel

    @State private var today = Date()
    @State private var editing: PlannerTask?
    @State private var deleting: PlannerTask?
    @State private var showingAssistant = false
    @State private var showingImport = false
    @State private var showingGemma = false
    @State private var importResult: String?
    @State private var actionError: String?

    private var days: [String] {
        shell.plannerScope.days(containing: anchor)
    }

    private var anchor: Date { shell.plannerAnchor ?? today }

    private var isCurrentPeriod: Bool {
        days.contains(PlannerDay.key(for: today))
    }

    private var periodLabel: String {
        let dates = days.compactMap { PlannerDay.date(for: $0) }
        guard let start = dates.first, let end = dates.last else { return "" }
        if start == end { return start.formatted(.dateTime.month(.abbreviated).day().year()) }
        let formatter = DateIntervalFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .none
        return formatter.string(from: start, to: end)
    }

    private var clients: [String] {
        if core.planner.source == .todoist {
            let used = core.planner.tasks.map(\.client).filter { !$0.isEmpty }
            var names = core.planner.todoistClients
            for u in used where !names.contains(u) { names.append(u) }
            return names
        }
        let configured = core.config.config.timeTracking.clients.map(\.name)
        let used = core.planner.tasks.map(\.client).filter { !$0.isEmpty }
        return Set(configured + used).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    private var isTodoist: Bool { core.planner.source == .todoist }

    private var canChangeTasks: Bool {
        isTodoist ? core.planner.syncedAt != nil : core.planner.loadError == nil
    }

    private var todayKey: String { PlannerDay.key(for: today) }

    /// Day groups, plus Overdue (today's view) and No date (Todoist only).
    private var groups: [(key: String, title: String?, tasks: [PlannerTask])] {
        let byDay = Dictionary(grouping: core.planner.tasks, by: \.day)
        var out: [(key: String, title: String?, tasks: [PlannerTask])] = []
        if isTodoist, shell.plannerScope == .day, isCurrentPeriod {
            let overdue = core.planner.tasks.filter { !$0.day.isEmpty && $0.day < todayKey && !$0.isDone }
            if !overdue.isEmpty { out.append(("overdue", "Overdue", overdue)) }
        }
        out += days.map { ($0, nil, byDay[$0, default: []]) }
        if isTodoist {
            let undated = byDay["", default: []]
            if !undated.isEmpty { out.append(("", "No date", undated)) }
        }
        return out
    }

    /// Re-read the token so a change in Settings takes effect when the Planner opens.
    private func connectTodoist() {
        core.planner.connect(token: core.keychain.get(.todoistAPIToken), config: core.config.config.todoist)
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: UdhaTheme.cardGap) {
                toolbar

                LinearIssuesPanel()
                if isTodoist { todoistStatus }
                if let error = (isTodoist ? core.planner.syncError : core.planner.loadError) ?? actionError {
                    HStack(spacing: 8) {
                        Label(error, systemImage: "exclamationmark.triangle")
                            .font(UdhaTheme.text(12, .medium))
                            .foregroundStyle(UdhaTheme.badInk)
                        Spacer()
                        if core.planner.loadError == nil && (actionError != nil) {
                            UdhaIconButton(symbol: "xmark", size: 11, help: "Dismiss error") { actionError = nil }
                                .accessibilityLabel("Dismiss error")
                        }
                    }
                    .padding(.horizontal, 12)
                    .frame(minHeight: 34)
                    .udhaWell(fill: UdhaTheme.badTint)
                }
                if let importResult {
                    HStack(spacing: 8) {
                        Label(importResult, systemImage: "checkmark.circle")
                            .font(UdhaTheme.text(12, .medium))
                            .foregroundStyle(UdhaTheme.goodInk)
                        Spacer()
                        UdhaIconButton(symbol: "xmark", size: 11, help: "Dismiss import result") {
                            self.importResult = nil
                        }
                        .accessibilityLabel("Dismiss import result")
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 4)
                    .udhaWell(fill: UdhaTheme.goodTint)
                }

                ForEach(groups, id: \.key) { group in
                    dayGroup(group.key, title: group.title, tasks: group.tasks)
                }
            }
            .frame(maxWidth: 880, alignment: .leading)
            .padding(.horizontal, UdhaTheme.contentInset)
            .padding(.top, 18)
            .padding(.bottom, 26)
        }
        .udhaScroll()
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onAppear { today = Date() }
        .task {
            connectTodoist()
            while !Task.isCancelled {
                if core.planner.source == .todoist { await core.planner.refresh() }
                try? await Task.sleep(for: .seconds(max(15, core.config.config.todoist.refreshSeconds)))
                connectTodoist()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in today = Date() }
        .onChange(of: shell.plannerScope) { _, _ in shell.plannerAnchor = nil }
        .sheet(item: $editing) { task in
            PlannerTaskEditor(task: task, clients: clients, isNew: !core.planner.tasks.contains { $0.id == task.id },
                              allowsNoDate: isTodoist) {
                try await core.planner.save($0)
                if !$0.day.isEmpty, !days.contains($0.day), let date = PlannerDay.date(for: $0.day) {
                    shell.plannerAnchor = date
                }
            }
        }
        .sheet(isPresented: $showingAssistant) {
            PlannerAssistantSheet(core: core, shell: shell, scope: shell.plannerScope, days: days,
                                  notes: $shell.plannerNotes, isPresented: $showingAssistant)
        }
        .sheet(isPresented: $showingImport) {
            PlannerImportSheet(days: days, store: core.planner, onImport: reportImport)
        }
        .sheet(isPresented: $showingGemma) {
            GemmaPlannerSheet(core: core, days: days, notes: $shell.plannerNotes, onImport: reportImport)
        }
        .alert("Delete task?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
               presenting: deleting) { task in
            Button("Delete", role: .destructive) { perform { try await core.planner.remove(id: task.id) } }
            Button("Cancel", role: .cancel) {}
        } message: { task in
            Text(isTodoist ? "“\(task.title)” will be deleted from Todoist." : "“\(task.title)” will be removed from your planner.")
        }
    }

    private var toolbar: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Picker("Planner view", selection: $shell.plannerScope) {
                    ForEach(PlannerScope.allCases, id: \.self) { scope in
                        Text(scope.rawValue).tag(scope)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 170)

                Spacer()

                Button("Draft with Gemma", systemImage: "cpu") { showingGemma = true }
                    .udhaButton(.ghost)
                    .disabled(!canChangeTasks)
                Button("Draft with AI", systemImage: "sparkles") { showingAssistant = true }
                    .udhaButton(.ghost)
                    .disabled(!canChangeTasks)
                Button("Import draft", systemImage: "square.and.arrow.down") { showingImport = true }
                    .udhaButton(.ghost)
                    .disabled(!canChangeTasks)
                Button("Add task", systemImage: "plus") {
                    addTask(on: PlannerDay.key(for: anchor))
                }
                .udhaButton(.primary)
                .disabled(!canChangeTasks)
            }

            HStack(spacing: 6) {
                UdhaIconButton(symbol: "chevron.left", size: 12, help: previousLabel) { move(by: -1) }
                    .accessibilityLabel(previousLabel)
                Text(periodLabel)
                    .font(UdhaTheme.text(13, .semibold))
                    .foregroundStyle(UdhaTheme.label)
                    .accessibilityAddTraits(.isHeader)
                UdhaIconButton(symbol: "chevron.right", size: 12, help: nextLabel) { move(by: 1) }
                    .accessibilityLabel(nextLabel)
                if !isCurrentPeriod {
                    Button("Go to \(shell.plannerScope.rawValue.lowercased())") { shell.plannerAnchor = nil }
                        .udhaButton(.bare, height: 26)
                }
            }
        }
    }

    private var todoistStatus: some View {
        HStack(spacing: 8) {
            Image(systemName: "checklist")
                .foregroundStyle(UdhaTheme.secondary)
            Text(todoistLine)
                .font(UdhaTheme.text(11.5, .regular))
                .foregroundStyle(UdhaTheme.secondary)
            Spacer()
            if core.planner.isSyncing { ProgressView().controlSize(.mini) }
            Button("Refresh", systemImage: "arrow.clockwise") { Task { await core.planner.refresh() } }
                .udhaButton(.bare, height: 24)
                .disabled(core.planner.isSyncing)
            Button("Open Todoist", systemImage: "arrow.up.right.square") {
                if let url = URL(string: "https://app.todoist.com/app/today") { NSWorkspace.shared.open(url) }
            }
            .udhaButton(.bare, height: 24)
        }
    }

    private var todoistLine: String {
        guard let synced = core.planner.syncedAt else {
            return core.planner.isSyncing ? "Loading from Todoist…" : "Todoist: not loaded yet"
        }
        let open = core.planner.tasks.filter { !$0.isDone }.count
        return "Todoist · \(open) open task\(open == 1 ? "" : "s") · synced \(synced.formatted(date: .omitted, time: .shortened))"
    }

    private var previousLabel: String { shell.plannerScope == .day ? "Previous day" : "Previous week" }
    private var nextLabel: String { shell.plannerScope == .day ? "Next day" : "Next week" }

    private func move(by offset: Int) {
        let component: Calendar.Component = shell.plannerScope == .day ? .day : .weekOfYear
        if let date = Calendar.current.date(byAdding: component, value: offset, to: anchor) {
            shell.plannerAnchor = date
        }
    }

    private func dayGroup(_ day: String, title: String? = nil, tasks: [PlannerTask]) -> some View {
        let name = title ?? PlannerDay.date(for: day)?.formatted(.dateTime.weekday(.wide).month(.abbreviated).day()) ?? day
        let done = tasks.filter(\.isDone).count
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Text(name)
                    .font(UdhaTheme.text(14, .semibold))
                    .foregroundStyle(UdhaTheme.label)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                if !tasks.isEmpty {
                    Mono("\(done)/\(tasks.count) done", size: 11)
                        .accessibilityLabel("\(done) of \(tasks.count) tasks done")
                }
                if shell.plannerScope == .week && title == nil {
                    UdhaIconButton(symbol: "plus", size: 12, help: "Add task for \(name)") { addTask(on: day) }
                        .accessibilityLabel("Add task for \(name)")
                        .disabled(!canChangeTasks)
                }
            }
            .padding(.horizontal, 14)
            .frame(minHeight: 42)

            if tasks.isEmpty && shell.plannerScope == .day && (canChangeTasks || isTodoist) {
                HRule(color: UdhaTheme.hairline)
                Text("No tasks planned for this day.")
                    .font(UdhaTheme.text(13, .regular))
                    .foregroundStyle(UdhaTheme.secondary)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 16)
            }

            ForEach(tasks) { task in
                HRule(color: UdhaTheme.hairline)
                taskRow(task)
            }
        }
        .udhaCard()
    }

    private func taskRow(_ task: PlannerTask) -> some View {
        HStack(spacing: 10) {
            Button {
                var updated = task
                updated.isDone.toggle()
                perform { try await core.planner.save(updated) }
            } label: {
                Image(systemName: task.isDone ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(task.isDone ? UdhaTheme.good : UdhaTheme.secondary)
                    .frame(width: 24, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(task.isDone ? "Mark \(task.title) incomplete" : "Mark \(task.title) done")
            .help(task.isDone ? "Mark incomplete" : "Mark done")
            .disabled(!canChangeTasks)

            Text(task.title)
                .font(UdhaTheme.text(13, .medium))
                .strikethrough(task.isDone)
                .foregroundStyle(task.isDone ? UdhaTheme.secondary : UdhaTheme.label)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)

            if task.client.isEmpty {
                Text("No client")
                    .font(UdhaTheme.text(11, .regular))
                    .foregroundStyle(UdhaTheme.secondary)
            } else {
                UdhaPill(task.client, size: 11, height: 20)
                    .lineLimit(1)
                    .frame(maxWidth: 180, alignment: .trailing)
                    .help(task.client)
            }

            if task.isRecurring == true {
                Image(systemName: "repeat")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(UdhaTheme.secondary)
                    .help("Repeating task: completing it moves it to its next date")
            }
            if let url = task.todoistURL {
                UdhaIconButton(symbol: "arrow.up.right.square", size: 12, help: "Open in Todoist") {
                    NSWorkspace.shared.open(url)
                }
                .accessibilityLabel("Open \(task.title) in Todoist")
            }
            UdhaIconButton(symbol: "pencil", size: 13, help: "Edit task") { editing = task }
                .accessibilityLabel("Edit \(task.title)")
                .disabled(!canChangeTasks)
            UdhaIconButton(symbol: "trash", size: 12, help: "Delete task") { deleting = task }
                .accessibilityLabel("Delete \(task.title)")
                .disabled(!canChangeTasks)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
    }

    private func addTask(on day: String) {
        editing = PlannerTask(title: "", client: isTodoist ? (core.planner.todoistClients.first ?? "") : "", day: day)
    }

    private func reportImport(added: Int, skipped: Int) {
        let addedText = added == 1 ? "Added 1 task." : "Added \(added) tasks."
        let skippedText = skipped == 1 ? " Skipped 1 duplicate." : " Skipped \(skipped) duplicates."
        importResult = addedText + (skipped > 0 ? skippedText : "")
    }

    private func perform(_ action: @escaping () async throws -> Void) {
        Task {
            do {
                try await action()
                actionError = nil
            } catch {
                actionError = "Couldn’t update planner. \(error.localizedDescription)"
            }
        }
    }
}

private struct PlannerTaskEditor: View {
    let task: PlannerTask
    let clients: [String]
    let isNew: Bool
    var allowsNoDate = false
    let onSave: (PlannerTask) async throws -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var title: String
    @State private var client: String
    @State private var day: Date
    @State private var hasDate: Bool
    @State private var saving = false
    @State private var errorMessage: String?

    init(task: PlannerTask, clients: [String], isNew: Bool, allowsNoDate: Bool = false,
         onSave: @escaping (PlannerTask) async throws -> Void) {
        self.task = task
        self.clients = clients
        self.isNew = isNew
        self.allowsNoDate = allowsNoDate
        self.onSave = onSave
        _title = State(initialValue: task.title)
        _client = State(initialValue: task.client)
        _day = State(initialValue: PlannerDay.date(for: task.day) ?? Date())
        _hasDate = State(initialValue: !task.day.isEmpty || !allowsNoDate)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(isNew ? "Add task" : "Edit task")
                .font(UdhaTheme.text(17, .bold))
                .foregroundStyle(UdhaTheme.label)

            VStack(alignment: .leading, spacing: 5) {
                Eyebrow("Task")
                UdhaField(placeholder: "What needs to get done?", text: $title)
                    .accessibilityLabel("Task title")
            }

            VStack(alignment: .leading, spacing: 5) {
                Eyebrow("Client")
                HStack(spacing: 8) {
                    UdhaField(placeholder: "Client name (optional)", text: $client)
                        .accessibilityLabel("Client name")
                    if !clients.isEmpty {
                        Menu("Choose client") {
                            ForEach(clients, id: \.self) { name in
                                Button(name) { client = name }
                            }
                        }
                        .fixedSize()
                    }
                }
            }

            HStack(spacing: 12) {
                DatePicker("Date", selection: $day, displayedComponents: .date)
                    .disabled(!hasDate)
                if allowsNoDate {
                    Toggle("Has a date", isOn: $hasDate)
                        .toggleStyle(.checkbox)
                }
            }
            if task.isRecurring == true {
                Text("This task repeats in Todoist. Changing its date here replaces the repeat.")
                    .font(UdhaTheme.text(11, .regular))
                    .foregroundStyle(UdhaTheme.secondary)
            }

            if let errorMessage {
                Text(errorMessage)
                    .font(UdhaTheme.text(12, .regular))
                    .foregroundStyle(UdhaTheme.badInk)
            }

            HStack(spacing: 8) {
                Spacer()
                Button("Cancel") { dismiss() }
                    .udhaButton(.ghost)
                    .keyboardShortcut(.cancelAction)
                Button(saving ? "Saving…" : (isNew ? "Add task" : "Save changes"), action: save)
                    .udhaButton(.primary)
                    .keyboardShortcut(.defaultAction)
                    .disabled(saving || title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 440)
        .background(UdhaTheme.canvas)
    }

    private func save() {
        var updated = task
        updated.title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        updated.client = client.trimmingCharacters(in: .whitespacesAndNewlines)
        // Keep an untouched date as-is, so saving a title change doesn't reset a repeating task.
        let newDay = hasDate ? PlannerDay.key(for: day) : ""
        updated.day = newDay
        saving = true
        Task {
            do {
                try await onSave(updated)
                dismiss()
            } catch {
                errorMessage = error.localizedDescription
            }
            saving = false
        }
    }
}

struct PlannerImportSheet: View {
    let days: [String]
    let store: PlannerStore
    let onImport: (Int, Int) -> Void
    /// A draft that arrives ready to review (Draft with Gemma), and what it was made from.
    var initial: [PlannerTask] = []
    var note: String?

    @Environment(\.dismiss) private var dismiss
    @State private var draft = ""
    @State private var suggestions: [PlannerTask] = []
    @State private var included = Set<UUID>()
    @State private var errorMessage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(suggestions.isEmpty ? "Import draft" : "Review draft")
                .font(UdhaTheme.text(17, .bold))
                .foregroundStyle(UdhaTheme.label)

            if let note, !note.isEmpty, !suggestions.isEmpty {
                Text(note)
                    .font(UdhaTheme.text(11.5, .regular))
                    .foregroundStyle(UdhaTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if suggestions.isEmpty {
                pasteEditor
            } else {
                reviewList
            }

            if let errorMessage {
                Text(errorMessage)
                    .font(UdhaTheme.text(12, .regular))
                    .foregroundStyle(UdhaTheme.badInk)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 8) {
                if !suggestions.isEmpty, initial.isEmpty {
                    Button("Back to JSON") {
                        suggestions = []
                        errorMessage = nil
                    }
                    .udhaButton(.bare)
                }
                Spacer()
                Button("Cancel") { dismiss() }
                    .udhaButton(.ghost)
                    .keyboardShortcut(.cancelAction)
                if suggestions.isEmpty {
                    Button("Review tasks", action: review)
                        .udhaButton(.primary)
                        .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                } else {
                    Button("Add \(included.count) \(included.count == 1 ? "task" : "tasks")", action: add)
                        .udhaButton(.primary)
                        .disabled(included.isEmpty)
                }
            }
        }
        .padding(20)
        .frame(width: 550)
        .background(UdhaTheme.canvas)
        .onAppear {
            guard suggestions.isEmpty, !initial.isEmpty else { return }
            suggestions = initial
            included = Set(initial.map(\.id))
        }
    }

    private var pasteEditor: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Paste the JSON array from your AI draft. Each task needs a title, a client (which can be empty), and a date in the selected period.")
                .font(UdhaTheme.text(13, .regular))
                .foregroundStyle(UdhaTheme.secondary)
                .fixedSize(horizontal: false, vertical: true)
            TextEditor(text: $draft)
                .font(UdhaTheme.mono(12))
                .foregroundStyle(UdhaTheme.label)
                .scrollContentBackground(.hidden)
                .padding(8)
                .frame(height: 230)
                .udhaWell(fill: UdhaTheme.card)
                .udhaOutline()
                .accessibilityLabel("Draft JSON")
                .onChange(of: draft) { _, _ in errorMessage = nil }
        }
    }

    private var reviewList: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Choose the tasks to add to your planner.")
                .font(UdhaTheme.text(13, .regular))
                .foregroundStyle(UdhaTheme.secondary)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(suggestions) { task in
                        Toggle(isOn: Binding(
                            get: { included.contains(task.id) },
                            set: { if $0 { included.insert(task.id) } else { included.remove(task.id) } }
                        )) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(task.title)
                                    .font(UdhaTheme.text(13, .medium))
                                    .foregroundStyle(UdhaTheme.label)
                                Text(reviewDetail(task))
                                    .font(UdhaTheme.text(11, .regular))
                                    .foregroundStyle(UdhaTheme.secondary)
                            }
                        }
                        .toggleStyle(.checkbox)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        if task.id != suggestions.last?.id { HRule(color: UdhaTheme.hairline) }
                    }
                }
            }
            .frame(height: 230)
            .udhaWell(fill: UdhaTheme.card)
            .udhaOutline()
        }
    }

    private func reviewDetail(_ task: PlannerTask) -> String {
        let date = PlannerDay.date(for: task.day)?.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())
            ?? task.day
        return "\(date) · \(task.client.isEmpty ? "No client" : task.client)"
    }

    private func review() {
        do {
            let parsed = try PlannerDraft.suggestions(from: draft, allowedDays: days)
            guard !parsed.isEmpty else {
                errorMessage = "The draft has no tasks."
                return
            }
            suggestions = parsed
            included = Set(parsed.map(\.id))
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func add() {
        let selected = suggestions.filter { included.contains($0.id) }
        Task {
            do {
                let added = try await store.addSuggestions(selected)
                onImport(added, selected.count - added)
                dismiss()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}

private struct LinearIssuesPanel: View {
    @State private var expanded = true
    @State private var search = ""
    @State private var busy = false
    @State private var result: LivePage?
    @State private var last: Date?
    @State private var failed = false
    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            VStack(alignment:.leading, spacing:8) {
                HStack {
                    Text("Team issues · read-only").foregroundStyle(.secondary)
                    Spacer()
                    if let last { Text(last,style:.time).font(.caption) }
                    if busy { ProgressView().controlSize(.small) }
                    Button("Refresh") { Task { await refresh() } }.disabled(busy)
                }
                if failed { Text("Unavailable. Check connection and folder access.").foregroundStyle(.secondary) }
                if let result {
                    ForEach(result.hits) { hit in
                        HStack { Text(verbatim:hit.title).textSelection(.enabled); Spacer();Text(verbatim:hit.detail).foregroundStyle(.secondary) }
                    }
                    Text(result.coverage).font(.caption).foregroundStyle(.secondary)
                }
            }.padding(.top,8)
        } label: { Label("Linear", systemImage:"list.bullet.rectangle") }
        .padding(14).udhaWell(radius:10)
    }
    private func refresh() async {
        guard !busy else {return}
        busy=true;defer{busy=false}
        do {
            let lib=try ConnectionLibrary.load()
            let sources=lib.sources.filter{$0.service == .linear && $0.existing == .restrictedLinear}
            guard sources.count==1,let src=sources.first,let folder=lib.folders.first(where:{src.allows(.brain,folder:$0)}) else {throw MemoryFailure("No project")}
            guard let page = await src.lookup(folder:folder, client:.brain, query:search).page else { throw MemoryFailure("No results available") }
            result=page
            failed=false;last=Date()
        } catch {failed=true;result=nil}
    }
}
