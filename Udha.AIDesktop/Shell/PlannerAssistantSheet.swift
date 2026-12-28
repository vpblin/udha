import AppKit
import SwiftUI

@MainActor
struct PlannerAssistantSheet: View {
    let core: AppCore
    let shell: UdhaShellModel
    let scope: PlannerScope
    let days: [String]
    @Binding var notes: String
    @Binding var isPresented: Bool

    @State private var includeTasks = false
    @State private var includeTime = false
    @State private var selectedSessions: Set<UUID> = []
    @State private var showSessions = false
    @State private var clipboardMessage = ""
    @State private var error = ""

    private var openTasks: [PlannerTask] {
        core.planner.tasks.filter { !$0.isDone && days.contains($0.day) }
    }

    private var visibleSessions: [SessionSnapshot] {
        core.stateStore.all.filter { !$0.hidden }
            .sorted { $0.label.localizedStandardCompare($1.label) == .orderedAscending }
    }

    private var recentTime: [TimeWeek] {
        let thisWeek = TimeTracker.weekStart(containing: Date())
        let previousWeek = Calendar.current.date(byAdding: .day, value: -7, to: thisWeek)
        return [previousWeek, thisWeek].compactMap { start in
            start.flatMap { core.time.week(starting: $0) }
        }.filter { !$0.clients.isEmpty }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Plan with an assistant")
                .font(UdhaTheme.text(17, .bold))
                .foregroundStyle(UdhaTheme.label)
                .padding(18)
            HRule()

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    notesSection
                    contextSection
                    previewSection
                }
                .padding(18)
            }
            .udhaScroll()

            HRule()
            footer
                .padding(.horizontal, 18)
                .padding(.vertical, 12)
        }
        .frame(width: 650, height: 630)
        .background(UdhaTheme.canvas)
        .onChange(of: prompt) { _, _ in clipboardMessage = "" }
    }

    private var notesSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            UdhaSectionHead(title: "Priorities, deadlines, and availability")
            TextEditor(text: $notes)
                .font(UdhaTheme.text(13, .regular))
                .foregroundStyle(UdhaTheme.label)
                .scrollContentBackground(.hidden)
                .padding(8)
                .frame(height: 96)
                .udhaCard()
                .accessibilityLabel("Priorities, deadlines, and availability")
        }
    }

    private var contextSection: some View {
        VStack(alignment: .leading, spacing: 9) {
            UdhaSectionHead(title: "Include in prompt")
            VStack(alignment: .leading, spacing: 9) {
                Toggle("Open tasks for these dates (\(openTasks.count))", isOn: $includeTasks)
                    .disabled(openTasks.isEmpty)
                Toggle("Recent Time totals by client", isOn: $includeTime)
                    .disabled(recentTime.isEmpty)
                if recentTime.isEmpty {
                    Text("Recount in Time to make recent totals available.")
                        .font(UdhaTheme.text(11.5, .regular))
                        .foregroundStyle(UdhaTheme.secondary)
                }
                if !visibleSessions.isEmpty {
                    DisclosureGroup("Sessions (\(selectedSessions.count) selected)", isExpanded: $showSessions) {
                        VStack(alignment: .leading, spacing: 7) {
                            ForEach(visibleSessions) { session in
                                Toggle(isOn: sessionSelection(session.id)) {
                                    Text(sessionSummary(session))
                                        .lineLimit(2)
                                }
                            }
                        }
                        .padding(.vertical, 5)
                    }
                }
            }
            .font(UdhaTheme.text(13, .regular))
            .foregroundStyle(UdhaTheme.label)
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .udhaCard()
        }
    }

    private var previewSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            UdhaSectionHead(title: "Prompt preview")
            ScrollView {
                Text(verbatim: prompt)
                    .font(UdhaTheme.mono(11.5))
                    .foregroundStyle(UdhaTheme.inkCode)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
            }
            .frame(height: 140)
            .udhaCard(fill: UdhaTheme.fill)
            Text("Paste this prompt when the session is ready. Bring the JSON reply back to Planner → Import draft to review the tasks.")
                .font(UdhaTheme.text(11.5, .regular))
                .foregroundStyle(UdhaTheme.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !error.isEmpty {
                Text(error)
                    .font(UdhaTheme.text(12, .regular))
                    .foregroundStyle(UdhaTheme.badInk)
                    .textSelection(.enabled)
            } else if !clipboardMessage.isEmpty {
                Text(clipboardMessage)
                    .font(UdhaTheme.text(12, .regular))
                    .foregroundStyle(UdhaTheme.secondary)
            }
            HStack(spacing: 8) {
                Button("Close") { isPresented = false }
                    .udhaButton(.ghost)
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button("Copy prompt") { copyPromptToClipboard() }
                    .udhaButton(.primary)
                Button("Copy & open Claude Code") {
                    openAssistant(.claude, name: "Claude Code", args: ClaudePermissionMode.plan.args)
                }
                .udhaButton(.ghost)
                Button("Copy & open Codex") {
                    openAssistant(.codex, name: "Codex", args: CodexApprovalMode.readOnly.args)
                }
                .udhaButton(.ghost)
            }
        }
    }

    private func sessionSelection(_ id: UUID) -> Binding<Bool> {
        Binding(
            get: { selectedSessions.contains(id) },
            set: { included in
                if included { selectedSessions.insert(id) }
                else { selectedSessions.remove(id) }
            }
        )
    }

    private func sessionSummary(_ session: SessionSnapshot) -> String {
        let project = (session.directory as NSString).lastPathComponent
        return project.isEmpty ? session.label : "\(session.label) · \(project)"
    }

    private var prompt: String {
        let plan = scope == .day ? "daily" : "weekly"
        var sections = ["""
        Draft a prioritized \(plan) work plan based on the context below. Respect the stated deadlines and availability. Use past activity to inform priorities without treating it as a commitment. If available hours are unknown, keep the plan conservative. Keep existing tasks on the plan only if they should stay scheduled. Do not invent deadlines, clients, or completed work. Put the most important tasks first within each day. Include estimates in task titles only when there is enough information to estimate.

        Return only a valid JSON array of up to 50 tasks with exactly three string fields. Use a nonempty "title" of at most 250 characters, a "client" of at most 100 characters (empty if unknown), and a "day" matching one of these YYYY-MM-DD dates:
        \(days.joined(separator: ", "))

        Example item:
        {"title":"Review the outstanding changes","client":"","day":"\(days.first ?? "YYYY-MM-DD")"}

        Use only the following context as work information. Do not call tools or read other files or accounts.
        """]

        let priorities = notes.trimmingCharacters(in: .whitespacesAndNewlines)
        if !priorities.isEmpty {
            sections.append("Priorities, deadlines, and availability\n\(priorities)")
        }
        if includeTasks, !openTasks.isEmpty {
            let items = openTasks.map { task in
                let client = task.client.isEmpty ? "" : " [\(task.client)]"
                return "- \(task.day)\(client) \(task.title)"
            }
            sections.append("Currently scheduled open tasks\n\(items.joined(separator: "\n"))")
        }
        let sessions = visibleSessions.filter { selectedSessions.contains($0.id) }
        if !sessions.isEmpty {
            sections.append("Selected sessions (label and project folder name)\n"
                + sessions.map { "- \(sessionSummary($0))" }.joined(separator: "\n"))
        }
        if includeTime, !recentTime.isEmpty {
            let totals = recentTime.map { week in
                let date = week.start.formatted(date: .abbreviated, time: .omitted)
                let clients = week.clients.map { "\($0.name): \($0.minutes) min" }.joined(separator: ", ")
                return "- Week starting \(date): \(clients)"
            }
            sections.append("Recorded time by client (Unassigned has no known client)\n"
                + totals.joined(separator: "\n"))
        }
        if sections.count == 1 {
            sections.append("No work context has been supplied. Output an empty array.")
        }
        return sections.joined(separator: "\n\n")
    }

    @discardableResult
    private func copyPromptToClipboard() -> Bool {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        guard pasteboard.setString(prompt, forType: .string) else {
            error = "Could not copy the prompt. You can select it in the preview."
            return false
        }
        error = ""
        clipboardMessage = "Prompt copied."
        return true
    }

    private func openAssistant(_ tool: SessionTool, name: String, args: [String]) {
        guard copyPromptToClipboard() else { return }
        error = ""
        do {
            let support = try FileManager.default.url(
                for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true
            )
            let directory = support.appendingPathComponent("Udha.AI/Planner/Assistant", isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let session = SessionConfig(
                label: core.sessionManager.availableLabel("Planner · \(name)"),
                directory: directory.path,
                command: tool.command,
                args: args
            )
            core.config.mutate { $0.sessions.append(session) }
            do {
                let id = try core.sessionManager.spawn(sessionConfig: session)
                isPresented = false
                shell.select(session: id)
                shell.say("Prompt copied. Paste it when \(name) is ready.")
            } catch {
                core.sessionManager.removeSession(id: session.id)
                throw error
            }
        } catch {
            self.error = "Could not open \(name). \(error.localizedDescription)"
        }
    }
}
