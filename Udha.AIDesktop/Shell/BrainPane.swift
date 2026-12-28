import SwiftUI
import AppKit

/// Live reads are separate from the explicitly opened historical archive.
struct BrainPane: View {
    let core: AppCore
    @Bindable var shell: UdhaShellModel

    @State private var draft = ""
    @State private var archiveOpen = true

    private var config: BrainConfig { core.config.config.brain }
    private var todoistToken: String? { core.keychain.get(.todoistAPIToken) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: UdhaTheme.cardGap) {
                if !config.contextFolder.isEmpty { DisclosureGroup("Local context tool", isExpanded: $archiveOpen) {
                    Text("Uses your configured context tool. Only run tools you trust.").foregroundStyle(.secondary)
                    askBar
                    dailyCard
                    if core.brain.isAnswering {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text("Searching…")
                                .font(UdhaTheme.text(12, .regular))
                                .foregroundStyle(UdhaTheme.secondary)
                        }
                        .padding(.vertical, 6)
                    }
                    ForEach(core.brain.turns) { turn in
                        turnCard(turn)
                    }
                }
                Divider()
                }
                LiveBrainView(shell:shell)
            }
            .frame(maxWidth: 880, alignment: .leading)
            .padding(.horizontal, UdhaTheme.contentInset)
            .padding(.top, 18)
            .padding(.bottom, 26)
        }
        .udhaScroll()
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onAppear { core.brain.refreshStatus(config: config) }
    }

    // MARK: Ask bar

    private var askBar: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 8) {
                UdhaField(placeholder: "Ask about a project or ticket…", text: $draft, height: 32) { submit(draft) }
                Button("Ask") { submit(draft) }
                    .udhaButton(.primary, height: 32, hPadding: 14)
                    .disabled(core.brain.isAnswering || draft.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            HStack(spacing: 6) {
                Spacer(minLength: 0)
                Button(core.brain.loadingDaily ? "Building…" : "Daily brief", systemImage: "sun.max") {
                    Task { await core.brain.loadDaily(config: config, todoistToken: todoistToken) }
                }
                .udhaButton(.ghost, height: 24, hPadding: 9)
                .disabled(core.brain.loadingDaily)
                if !core.brain.turns.isEmpty {
                    Button("Clear") { core.brain.clear() }
                        .udhaButton(.ghost, height: 24, hPadding: 9)
                }
            }
            Text(freshness)
                .font(UdhaTheme.text(10.5, .regular))
                .foregroundStyle(UdhaTheme.tertiary)
        }
    }

    private var freshness: String {
        guard let built = core.brain.notesBuiltAt else { return "Notes: sync status unknown" }
        let relative = RelativeDateTimeFormatter().localizedString(for: built, relativeTo: Date())
        return "Synced \(relative) · Last index"
    }

    private func submit(_ text: String) {
        let q = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, !core.brain.isAnswering else { return }
        draft = ""
        Task { await core.brain.ask(q, config: config, todoistToken: todoistToken) }
    }

    @ViewBuilder
    private var dailyCard: some View {
        if let e = core.brain.dailyError {
            Label(e, systemImage: "exclamationmark.triangle")
                .font(UdhaTheme.text(12, .medium))
                .foregroundStyle(UdhaTheme.badInk)
        }
        if let page = core.brain.daily {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Spacer()
                    Button("Open file", systemImage: "doc.text") {
                        NSWorkspace.shared.open(URL(fileURLWithPath: page.path))
                    }
                    .udhaButton(.bare, height: 22)
                    Button("Hide", systemImage: "xmark") { core.brain.hideDaily() }
                        .udhaButton(.bare, height: 22)
                }
                UdhaMarkdown(text: page.markdown, size: 13)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .udhaWell(radius: 10)
        }
    }

    // MARK: Answers

    private func turnCard(_ turn: BrainStore.Turn) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(turn.question)
                .font(UdhaTheme.text(13.5, .semibold))
                .foregroundStyle(UdhaTheme.label)
                .textSelection(.enabled)
            if let failure = turn.failure {
                Label(failure, systemImage: "exclamationmark.triangle")
                    .font(UdhaTheme.text(12, .medium))
                    .foregroundStyle(UdhaTheme.badInk)
                    .textSelection(.enabled)
            } else if let answer = turn.answer {
                Text(answer.answer)
                    .font(UdhaTheme.text(13.5, .regular))
                    .lineSpacing(3)
                    .foregroundStyle(answer.answered ? UdhaTheme.label : UdhaTheme.secondary)
                    .textSelection(.enabled)
                if let actions = answer.actions, !actions.isEmpty {
                    actionBox(turn, actions)
                }
                if let dropped = answer.actionsDropped, !dropped.isEmpty {
                    Text("Not proposed: " + dropped.joined(separator: "; "))
                        .font(UdhaTheme.text(11, .regular))
                        .foregroundStyle(UdhaTheme.secondary)
                }
                if !answer.usedSources.isEmpty {
                    sourceList("Sources", answer.usedSources, strong: true)
                }
                if !answer.otherSources.isEmpty {
                    sourceList("Also searched", answer.otherSources, strong: false)
                }
                if let u = answer.usage {
                    Mono(usageLine(u), size: 10, color: UdhaTheme.tertiary)
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .udhaWell(radius: 10)
    }

    private func actionBox(_ turn: BrainStore.Turn, _ actions: [BrainAction]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Todoist changes")
                .font(UdhaTheme.text(11, .semibold))
                .foregroundStyle(UdhaTheme.secondary)
            if let results = turn.applied {
                ForEach(Array(results.enumerated()), id: \.offset) { _, r in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Image(systemName: r.ok ? "checkmark.circle.fill" : "xmark.circle.fill")
                            .foregroundStyle(r.ok ? UdhaTheme.accentInk : UdhaTheme.badInk)
                        Text(r.ok ? r.summary : "\(r.summary): \(r.error ?? "failed")")
                            .font(UdhaTheme.text(12, .regular))
                            .foregroundStyle(UdhaTheme.label)
                            .textSelection(.enabled)
                        if r.ok, let u = r.url, let url = URL(string: u) {
                            Button("Open") { NSWorkspace.shared.open(url) }
                                .udhaButton(.bare, height: 20, hPadding: 6)
                        }
                    }
                }
            } else {
                ForEach(Array(actions.enumerated()), id: \.offset) { _, a in
                    Text("• " + a.summary)
                        .font(UdhaTheme.text(12, .regular))
                        .foregroundStyle(UdhaTheme.label)
                        .textSelection(.enabled)
                }
                HStack(spacing: 8) {
                    Button(turn.applying ? "Applying…" : "Apply") {
                        Task { await core.brain.apply(turn: turn.id, config: config, todoistToken: todoistToken) }
                    }
                    .udhaButton(.primary, height: 26, hPadding: 12)
                    .disabled(turn.applying)
                    Text("Nothing changes in Todoist until you click Apply.")
                        .font(UdhaTheme.text(10.5, .regular))
                        .foregroundStyle(UdhaTheme.tertiary)
                }
            }
            if let e = turn.applyError {
                Label(e, systemImage: "exclamationmark.triangle")
                    .font(UdhaTheme.text(11.5, .medium))
                    .foregroundStyle(UdhaTheme.badInk)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .udhaWell(radius: 8)
    }

    private func sourceList(_ title: String, _ sources: [BrainAnswer.Source], strong: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(UdhaTheme.text(11, .semibold))
                .foregroundStyle(UdhaTheme.secondary)
            ForEach(sources) { s in
                Button {
                    if let link = s.link { NSWorkspace.shared.open(link) }
                } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Mono("[\(s.n)]", size: 10.5, color: UdhaTheme.tertiary)
                        Text(s.kindLabel)
                            .font(UdhaTheme.text(10.5, .semibold))
                            .foregroundStyle(UdhaTheme.accentInk)
                        Text(s.title)
                            .font(UdhaTheme.text(12, strong ? .medium : .regular))
                            .foregroundStyle(strong ? UdhaTheme.label : UdhaTheme.secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        if let date = s.date, !date.isEmpty {
                            Mono(date, size: 10, color: UdhaTheme.tertiary)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(s.url ?? s.path)
            }
        }
    }

    private func usageLine(_ u: BrainAnswer.Usage) -> String {
        var parts = ["\(u.input) tokens in"]
        if let out = u.output { parts.append("\(out) out") }
        if let words = u.noteWords { parts.append("\(words) words of notes") }
        if let s = u.seconds { parts.append(String(format: "%.1fs", s)) }
        if let c = u.costUSD { parts.append(String(format: "≈ $%.4f", c)) }
        return parts.joined(separator: " · ")
    }
}
