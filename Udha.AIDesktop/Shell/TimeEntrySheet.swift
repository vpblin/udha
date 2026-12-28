import SwiftUI

/// Time added by hand: a day, from–to, and whom it was for. Those minutes
/// count for that client, replacing whatever Udha recorded then.
struct TimeEntrySheet: View {
    let tracker: TimeTracker
    let clients: [String]
    /// Called with the new entry's start once it's saved.
    let onAdded: (Date) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var day: Date
    @State private var from: Date
    @State private var to: Date
    @State private var client = ""
    @State private var note = ""
    @State private var errorMessage: String?

    init(tracker: TimeTracker, clients: [String], day: Date, onAdded: @escaping (Date) -> Void) {
        self.tracker = tracker
        self.clients = clients
        self.onAdded = onAdded
        let calendar = Calendar.current
        let start = calendar.startOfDay(for: day)
        _day = State(initialValue: start)
        _from = State(initialValue: calendar.date(bySettingHour: 9, minute: 0, second: 0, of: start) ?? start)
        _to = State(initialValue: calendar.date(bySettingHour: 10, minute: 0, second: 0, of: start) ?? start)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Add time")
                .font(UdhaTheme.text(17, .bold))
                .foregroundStyle(UdhaTheme.label)

            VStack(alignment: .leading, spacing: 5) {
                Eyebrow("Client")
                HStack(spacing: 8) {
                    UdhaField(placeholder: "Who was this for?", text: $client)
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

            DatePicker("Day", selection: $day, displayedComponents: .date)
            HStack(spacing: 18) {
                DatePicker("From", selection: $from, displayedComponents: .hourAndMinute)
                DatePicker("To", selection: $to, displayedComponents: .hourAndMinute)
            }

            VStack(alignment: .leading, spacing: 5) {
                Eyebrow("Note")
                UdhaField(placeholder: "What you worked on (optional)", text: $note)
                    .accessibilityLabel("Note")
            }

            Text("These minutes count for this client, replacing whatever Udha recorded at that time.")
                .font(UdhaTheme.text(11.5, .regular))
                .foregroundStyle(UdhaTheme.secondary)
                .fixedSize(horizontal: false, vertical: true)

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
                Button("Add time", action: save)
                    .udhaButton(.primary)
                    .keyboardShortcut(.defaultAction)
                    .disabled(client.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 440)
        .background(UdhaTheme.canvas)
    }

    private func save() {
        guard let start = Self.time(from, on: day), let end = Self.time(to, on: day) else {
            errorMessage = "That time doesn’t exist on this day. Pick another."
            return
        }
        do {
            try tracker.addEntry(start: start, end: end, client: client, note: note)
            onAdded(start)
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// `time`'s hour and minute on `day`.
    private static func time(_ time: Date, on day: Date) -> Date? {
        let calendar = Calendar.current
        let parts = calendar.dateComponents([.hour, .minute], from: time)
        return calendar.date(bySettingHour: parts.hour ?? 0, minute: parts.minute ?? 0, second: 0, of: day)
    }
}
