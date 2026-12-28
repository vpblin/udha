import SwiftUI
import AppKit

/// The shared agent rules: the files on the left, the selected one's text on
/// the right. Edits are written to the files only on Save.
struct RulesPane: View {
    let core: AppCore
    @Bindable var shell: UdhaShellModel
    @State private var confirmDiscard = false
    private var rules: RulesEditor { core.rules }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            if rules.names.isEmpty {
                ContentUnavailableView {
                    Label("No rules here", systemImage: UdhaSection.rules.symbol)
                } description: {
                    Text("Choose a folder with CLAUDE.md, AGENTS.md, or \(RulesFolder.main) and its \(RulesFolder.topics) folder.")
                } actions: {
                    Button("Choose Folder…", action: choose).buttonStyle(.borderedProminent)
                }
            } else {
                HStack(alignment: .top, spacing: UdhaTheme.cardGap) {
                    list.frame(width: 210)
                    editor
                }
            }
        }
        .padding(.horizontal, UdhaTheme.contentInset).padding(.vertical, 18)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        // Agents and other editors can change these files too.
        .task {
            while !Task.isCancelled {
                rules.refresh()
                try? await Task.sleep(for: .seconds(3))
            }
        }
        .confirmationDialog("Discard your edits to \(rules.selected)?", isPresented: $confirmDiscard) {
            Button("Discard edits", role: .destructive) { rules.discard(rules.selected) }
        } message: { Text("The saved file stays as it is.") }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Rules").font(.title2.bold())
                Spacer()
                Button("Show in Finder", systemImage: "folder") {
                    NSWorkspace.shared.activateFileViewerSelecting([rules.folder.root.appendingPathComponent(rules.selected)])
                }.disabled(rules.names.isEmpty)
                Button("Choose Folder…", action: choose)
                    .disabled(!rules.unsaved.isEmpty)
                    .help(rules.unsaved.isEmpty ? "Use the rules in another folder" : "Save or discard your edits first")
            }
            Text(verbatim: (rules.folder.root.path as NSString).abbreviatingWithTildeInPath)
                .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
        }
    }

    private var list: some View {
        ScrollView {
            VStack(spacing: 2) {
                ForEach(rules.names, id: \.self) { name in
                    let active = rules.selected == name
                    Button { rules.selected = name } label: {
                        HStack(spacing: 6) {
                            Text(title(name)).font(UdhaTheme.text(13, .medium)).lineLimit(1)
                            Spacer(minLength: 4)
                            if rules.dirty(name) {
                                Circle().fill(active ? UdhaTheme.onAccent : UdhaTheme.accent).frame(width: 6, height: 6)
                            }
                        }
                        .foregroundStyle(active ? UdhaTheme.onAccent : UdhaTheme.label)
                        .padding(.horizontal, 10).frame(height: 30)
                        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(active ? UdhaTheme.accent : .clear))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(name)
                    .accessibilityLabel(title(name) + (rules.dirty(name) ? ", unsaved edits" : ""))
                    .accessibilityAddTraits(active ? .isSelected : [])
                }
            }.padding(6)
        }
        .udhaScroll().udhaCard()
    }

    private var editor: some View {
        let name = rules.selected
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(verbatim: name).font(.headline).lineLimit(1).truncationMode(.middle)
                if rules.dirty(name) { Text("Unsaved").font(.caption).foregroundStyle(.secondary) }
                Spacer()
                Menu("Earlier versions") {
                    ForEach(rules.versions) { version in
                        Button(version.date.formatted(date: .abbreviated, time: .standard)) { rules.restore(version, to: name) }
                    }
                }
                .fixedSize().disabled(rules.versions.isEmpty)
                .help("Put an earlier version in the editor. Nothing changes until you save.")
                Button("Discard") { confirmDiscard = true }.disabled(!rules.dirty(name))
                Button("Save") { if rules.save(name) { shell.say("Saved \(name)") } }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut("s", modifiers: .command)
                    .disabled(!rules.dirty(name) || rules.conflicted(name))
            }
            if rules.conflicted(name) {
                HStack {
                    Label(conflict(name),
                          systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                    Spacer()
                    Button("Discard mine") { confirmDiscard = true }
                    Button("Keep mine") { rules.keepMine(name) }.help("You can then save over it. The other version is kept in Earlier versions.")
                }
            }
            if let issue = rules.problem ?? (rules.dirty(name) ? nil : rules.unreadable[name]) {
                Label(issue, systemImage: "exclamationmark.triangle").foregroundStyle(.orange).textSelection(.enabled)
            }
            if rules.unreadable[name] == nil || rules.dirty(name) {
                PlainTextEditor(text: Binding(get: { rules.text(name) }, set: { rules.edit(name, $0) }))
                    // A fresh view per file, so undo never crosses files.
                    .id(rules.folder.root.path + "/" + name)
                    .accessibilityLabel("Text of \(name)")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
        }
        .padding(14).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).udhaCard()
    }

    private func conflict(_ name: String) -> String {
        if rules.unreadable[name] != nil { return "The file on disk can't be read as text. Your edit is still here." }
        return rules.disk[name] == nil ? "This file was removed while you were editing." : "This file changed on disk while you were editing."
    }

    private func title(_ name: String) -> String {
        if name == RulesFolder.main { return "How to work" }
        if RulesFolder.agentFiles.contains(name) { return name }
        let words = (name as NSString).lastPathComponent.dropLast(3).replacingOccurrences(of: "-", with: " ")
        return words.prefix(1).uppercased() + words.dropFirst()
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.directoryURL = rules.folder.root
        panel.prompt = "Use Folder"
        panel.message = "Choose the folder that holds your agent rules."
        if panel.runModal() == .OK, let url = panel.url { rules.choose(url) }
    }
}

/// A plain text view. SwiftUI's TextEditor follows the system's smart quotes
/// and dashes, which would rewrite commands and flags inside Markdown.
private struct PlainTextEditor: NSViewRepresentable {
    @Binding var text: String

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        scroll.drawsBackground = false
        guard let view = scroll.documentView as? NSTextView else { return scroll }
        // TextKit 1: undo in a TextKit 2 view does not report textDidChange, which
        // would leave the draft holding text the user had undone.
        _ = view.layoutManager
        view.isRichText = false
        view.allowsUndo = true
        view.usesFindBar = true
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.isAutomaticTextReplacementEnabled = false
        view.isAutomaticSpellingCorrectionEnabled = false
        view.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
        view.textColor = .labelColor
        view.drawsBackground = false
        view.textContainerInset = NSSize(width: 6, height: 8)
        view.string = text
        view.delegate = context.coordinator
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let view = scroll.documentView as? NSTextView, view.string != text else { return }
        // Through the edit path, so a reload or restore can be undone too.
        context.coordinator.applying = true
        defer { context.coordinator.applying = false }
        let all = NSRange(location: 0, length: (view.string as NSString).length)
        guard view.shouldChangeText(in: all, replacementString: text) else { return }
        view.textStorage?.replaceCharacters(in: all, with: text)
        view.didChangeText()
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: PlainTextEditor
        var applying = false
        /// Its own undo stack, so Undo never reaches the file shown before.
        private let undo = UndoManager()
        init(_ parent: PlainTextEditor) { self.parent = parent }
        func undoManager(for view: NSTextView) -> UndoManager? { undo }
        func textDidChange(_ notification: Notification) {
            guard !applying, let view = notification.object as? NSTextView else { return }
            parent.text = view.string
        }
    }
}
