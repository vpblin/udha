import SwiftUI

/// Who you work for, and the folder words that send a prompt's time to each
/// client. Saved to `timeTracking.clients`; the meeting, calendar and app
/// rules config.json may hold are kept as they are.
struct TimeClientsSheet: View {
    let config: ConfigStore
    /// Called after the clients are saved.
    let onSave: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var rows: [TimeClientDraft]
    @State private var errorMessage: String?

    init(config: ConfigStore, onSave: @escaping () -> Void) {
        self.config = config
        self.onSave = onSave
        _rows = State(initialValue: config.config.timeTracking.clients.map { TimeClientDraft($0) })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Clients")
                .font(UdhaTheme.text(17, .bold))
                .foregroundStyle(UdhaTheme.label)
            Text("A prompt counts for a client when its project folder contains one of that client’s folder words. The first match from the top wins. Org is what the week adds up into, like Work or Personal.")
                .font(UdhaTheme.text(11.5, .regular))
                .foregroundStyle(UdhaTheme.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if rows.isEmpty {
                Text("No clients yet.")
                    .font(UdhaTheme.text(13, .regular))
                    .foregroundStyle(UdhaTheme.secondary)
            } else {
                HStack(spacing: 8) {
                    Eyebrow("Name").frame(width: 160, alignment: .leading)
                    Eyebrow("Org").frame(width: 110, alignment: .leading)
                    Eyebrow("Folder words, comma-separated").frame(maxWidth: .infinity, alignment: .leading)
                    Color.clear.frame(width: 28, height: 1)
                }
                ScrollView {
                    VStack(spacing: 8) {
                        ForEach($rows) { $row in
                            HStack(spacing: 8) {
                                UdhaField(placeholder: "Client", text: $row.name)
                                    .frame(width: 160)
                                    .accessibilityLabel("Client name")
                                UdhaField(placeholder: "Optional", text: $row.org)
                                    .frame(width: 110)
                                    .accessibilityLabel("Org for \(row.name)")
                                UdhaField(placeholder: "Words in the folder path", text: $row.folders)
                                    .accessibilityLabel("Folder words for \(row.name)")
                                UdhaIconButton(symbol: "trash", size: 12, help: "Remove client") {
                                    rows.removeAll { $0.id == row.id }
                                }
                                .accessibilityLabel("Remove \(row.name)")
                            }
                        }
                    }
                }
                // 30-point fields with 8 between them; scrolls past seven rows.
                .frame(height: min(CGFloat(rows.count) * 38 - 8, 278))
            }

            Button("Add client", systemImage: "plus") { rows.append(TimeClientDraft()) }
                .udhaButton(.ghost)

            if let errorMessage {
                Text(errorMessage)
                    .font(UdhaTheme.text(12, .regular))
                    .foregroundStyle(UdhaTheme.badInk)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 8) {
                Spacer()
                Button("Cancel") { dismiss() }
                    .udhaButton(.ghost)
                    .keyboardShortcut(.cancelAction)
                Button("Save", action: save)
                    .udhaButton(.primary)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 620)
        .background(UdhaTheme.canvas)
    }

    private func save() {
        do {
            let clients = try TimeClientDraft.clients(from: rows)
            config.mutate { $0.timeTracking.clients = clients }
            onSave()
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
