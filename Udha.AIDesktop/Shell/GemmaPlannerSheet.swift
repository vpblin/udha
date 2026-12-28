import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Drafts the plan on the local model: Slack, Linear, your files, rules and
/// notes go in; a task list comes out and is reviewed in this same window
/// (a second sheet opened from this one's dismissal came up empty).
struct GemmaPlannerSheet: View {
    let core: AppCore
    let days: [String]
    @Binding var notes: String
    let onImport: (Int, Int) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var result: GemmaPlanner.Draft?
    @State private var useSlack = true
    @State private var useLinear = true
    @State private var hasLinearKey = false
    @State private var rules = GemmaPlanner.loadRules()
    @State private var files: [(name: String, text: String)] = []
    @State private var progress = ""
    @State private var errorText = ""
    @State private var job: Task<Void, Never>?

    private var slackWorkspaceCount: Int {
        core.config.config.slack.workspaces.filter(\.enabled).count
    }

    var body: some View {
        if let result {
            PlannerImportSheet(days: days, store: core.planner, onImport: onImport,
                               initial: result.tasks, note: result.report.joined(separator: "\n"))
        } else {
            form
        }
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Draft with Gemma")
                .font(UdhaTheme.text(17, .bold))
                .foregroundStyle(UdhaTheme.label)
                .padding(18)
            HRule()
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    sourcesSection
                    filesSection
                    editor("Planning rules", text: $rules, height: 120,
                           hint: "Saved for next time.")
                    editor("Notes for this plan", text: $notes, height: 70,
                           hint: "Priorities, deadlines, availability.")
                }
                .padding(18)
            }
            .udhaScroll()
            HRule()
            footer
                .padding(.horizontal, 18)
                .padding(.vertical, 12)
        }
        .frame(width: 620, height: 660)
        .background(UdhaTheme.canvas)
        .onAppear {
            hasLinearKey = core.keychain.has(.linearAPIKey)
            Log.app.info("Draft with Gemma opened: Linear key \(hasLinearKey ? "found" : "not found"), \(slackWorkspaceCount) Slack workspaces")
        }
        .onDisappear { job?.cancel() }
    }

    private var sourcesSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            UdhaSectionHead(title: "Sources")
            VStack(alignment: .leading, spacing: 9) {
                Toggle("Slack: every conversation you can read in \(slackWorkspaceCount) "
                       + (slackWorkspaceCount == 1 ? "workspace" : "workspaces")
                       + ", since " + GemmaPlanner.windowStart(now: Date()).formatted(date: .abbreviated, time: .shortened),
                       isOn: $useSlack)
                    .disabled(slackWorkspaceCount == 0)
                Toggle("Linear: open issues assigned to you", isOn: $useLinear)
                    .disabled(!hasLinearKey)
                if !hasLinearKey {
                    Text("Add a Linear API key in Settings → Keys to include Linear.")
                        .font(UdhaTheme.text(11.5, .regular))
                        .foregroundStyle(UdhaTheme.secondary)
                }
                Text("Everything selected goes to \(core.config.config.localModel.model) on the Ollama server at \(core.config.config.localModel.baseURL).")
                    .font(UdhaTheme.text(11.5, .regular))
                    .foregroundStyle(UdhaTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .font(UdhaTheme.text(13, .regular))
            .foregroundStyle(UdhaTheme.label)
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .udhaCard()
        }
    }

    private var filesSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            UdhaSectionHead(title: "Your files")
            VStack(alignment: .leading, spacing: 7) {
                ForEach(Array(files.enumerated()), id: \.offset) { index, file in
                    HStack(spacing: 8) {
                        Image(systemName: "doc.text")
                            .foregroundStyle(UdhaTheme.secondary)
                        Text(file.name)
                            .font(UdhaTheme.text(13, .medium))
                            .lineLimit(1)
                        Text("\(file.text.count) characters")
                            .font(UdhaTheme.text(11.5, .regular))
                            .foregroundStyle(UdhaTheme.secondary)
                        Spacer()
                        UdhaIconButton(symbol: "xmark", size: 11, help: "Remove \(file.name)") {
                            files.remove(at: index)
                        }
                        .accessibilityLabel("Remove \(file.name)")
                    }
                }
                Button("Add files…", systemImage: "plus", action: addFiles)
                    .udhaButton(.ghost)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .udhaCard()
        }
    }

    private func editor(_ title: String, text: Binding<String>, height: CGFloat, hint: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            UdhaSectionHead(title: title)
            TextEditor(text: text)
                .font(UdhaTheme.text(13, .regular))
                .foregroundStyle(UdhaTheme.label)
                .scrollContentBackground(.hidden)
                .padding(8)
                .frame(height: height)
                .udhaCard()
                .accessibilityLabel(title)
            Text(hint)
                .font(UdhaTheme.text(11.5, .regular))
                .foregroundStyle(UdhaTheme.secondary)
        }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !errorText.isEmpty {
                Text(errorText)
                    .font(UdhaTheme.text(12, .regular))
                    .foregroundStyle(UdhaTheme.badInk)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            } else if !progress.isEmpty {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(progress)
                        .font(UdhaTheme.text(12, .regular))
                        .foregroundStyle(UdhaTheme.secondary)
                }
            }
            HStack(spacing: 8) {
                Button(job == nil ? "Close" : "Cancel") {
                    if let job {
                        job.cancel()
                        self.job = nil
                        progress = ""
                    } else {
                        dismiss()
                    }
                }
                .udhaButton(.ghost)
                .keyboardShortcut(.cancelAction)
                Spacer()
                Button("Draft plan", action: draft)
                    .udhaButton(.primary)
                    .disabled(job != nil)
            }
        }
    }

    private func addFiles() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.plainText] + [UTType(filenameExtension: "md")].compactMap { $0 }
        guard panel.runModal() == .OK else { return }
        for url in panel.urls {
            guard let text = try? String(contentsOf: url, encoding: .utf8) else {
                errorText = "Couldn't read \(url.lastPathComponent) as text."
                continue
            }
            files.append((name: url.lastPathComponent, text: text))
        }
    }

    private func draft() {
        GemmaPlanner.saveRules(rules)
        errorText = ""
        progress = "Starting"
        let workspaces: [SlackDigest.Workspace] = useSlack
            ? core.config.config.slack.workspaces.filter(\.enabled).compactMap { workspace in
                core.keychain.get(account: workspace.keychainAccount).map {
                    SlackDigest.Workspace(name: workspace.teamName, token: $0, selfID: workspace.userID)
                }
            }
            : []
        let inputs = GemmaPlanner.Inputs(
            days: days, rules: rules, notes: notes,
            tasks: core.planner.tasks.filter { days.contains($0.day) },
            slack: workspaces,
            linearKey: useLinear && hasLinearKey ? core.keychain.get(.linearAPIKey) : nil,
            files: files)
        let model = core.config.config.localModel
        job = Task { @MainActor in
            do {
                let draft = try await GemmaPlanner.run(inputs, model: model) { progress = $0 }
                job = nil
                progress = ""
                Log.app.info("Draft with Gemma: \(draft.tasks.count) tasks. " + draft.report.joined(separator: " | "))
                guard !draft.tasks.isEmpty else {
                    errorText = (["Gemma found nothing to plan."] + draft.report).joined(separator: " ")
                    return
                }
                result = draft
            } catch {
                job = nil
                progress = ""
                Log.app.error("Draft with Gemma failed: \(error.localizedDescription)")
                if !Task.isCancelled { errorText = error.localizedDescription }
            }
        }
    }
}
