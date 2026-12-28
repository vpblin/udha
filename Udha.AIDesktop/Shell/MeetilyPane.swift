import SwiftUI
import AppKit

/// Meetings when Meetily is the recorder: the meeting picked in the list,
/// with Meetily's summary or its transcript. Read-only; recording happens in Meetily.
struct MeetilyPane: View {
    let core: AppCore

    @State private var tab: Tab = .summary

    enum Tab: String, CaseIterable { case summary = "Summary", transcript = "Transcript" }

    private var store: MeetilyStore { core.meetily }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: UdhaTheme.cardGap) {
                if let m = store.selected {
                    header(m)
                    Picker("View", selection: $tab) {
                        ForEach(Tab.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 220)
                    switch tab {
                    case .summary: summary(m)
                    case .transcript: transcript(m)
                    }
                } else {
                    empty
                }
            }
            .frame(maxWidth: 880, alignment: .leading)
            .padding(.horizontal, UdhaTheme.contentInset)
            .padding(.top, 18)
            .padding(.bottom, 26)
        }
        .udhaScroll()
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .task {
            // Meetily adds meetings while Udha is open: reload every minute while this is on screen.
            while !Task.isCancelled {
                await store.refresh()
                try? await Task.sleep(for: .seconds(60))
            }
        }
        .onChange(of: store.selected?.id) { _, id in
            if tab == .transcript, let id { Task { await store.loadTranscript(for: id) } }
        }
        .onChange(of: tab) { _, t in
            if t == .transcript, let id = store.selected?.id { Task { await store.loadTranscript(for: id) } }
        }
    }

    private func header(_ m: MeetilyMeeting) -> some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(m.title)
                    .font(UdhaTheme.text(18, .bold))
                    .foregroundStyle(UdhaTheme.label)
                    .textSelection(.enabled)
                Text([m.createdAt.formatted(date: .complete, time: .shortened),
                      m.seconds > 0 ? UdhaFormat.elapsed(m.seconds) : nil,
                      "Meetily"].compactMap { $0 }.joined(separator: " · "))
                    .font(UdhaTheme.text(12, .regular))
                    .foregroundStyle(UdhaTheme.secondary)
            }
            Spacer()
            if MeetilyStore.appURL != nil {
                Button("Open in Meetily", systemImage: "arrow.up.right.square") { MeetilyStore.openMeetily() }
                    .udhaButton(.ghost, height: 28)
            }
            Button("Copy summary", systemImage: "doc.on.doc") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(m.summaryMarkdown ?? "", forType: .string)
            }
            .udhaButton(.ghost, height: 28)
            .disabled(m.summaryMarkdown == nil)
        }
    }

    @ViewBuilder
    private func summary(_ m: MeetilyMeeting) -> some View {
        if let md = m.summaryMarkdown {
            UdhaMarkdown(text: md, size: 13.5)
                .padding(18)
                .frame(maxWidth: .infinity, alignment: .leading)
                .udhaCard()
        } else {
            note(m.summaryStatus == nil
                 ? "Meetily has no summary for this meeting yet. Open it in Meetily and generate one."
                 : "Meetily's summary is \(m.summaryStatus ?? "not ready"). It shows here once it's done.")
        }
    }

    @ViewBuilder
    private func transcript(_ m: MeetilyMeeting) -> some View {
        if let lines = store.transcripts[m.id] {
            if lines.isEmpty {
                note("This meeting has no transcript.")
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(lines) { line in
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Mono(UdhaFormat.clock(line.at), size: 10.5, color: UdhaTheme.tertiary)
                                .frame(width: 52, alignment: .leading)
                            if let s = line.speaker, !s.isEmpty {
                                Text(s)
                                    .font(UdhaTheme.text(11.5, .semibold))
                                    .foregroundStyle(UdhaTheme.accentInk)
                            }
                            Text(line.text)
                                .font(UdhaTheme.text(13, .regular))
                                .foregroundStyle(UdhaTheme.label)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
                .padding(16)
                .udhaCard()
            }
        } else {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Reading the transcript…").foregroundStyle(UdhaTheme.secondary)
            }
            .task(id: m.id) { await store.loadTranscript(for: m.id) }
        }
    }

    private var empty: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(store.loadError ?? (store.loadedAt == nil ? "Reading Meetily…" : "No meetings in Meetily yet."))
                .font(UdhaTheme.text(13, .regular))
                .foregroundStyle(store.loadError == nil ? UdhaTheme.secondary : UdhaTheme.badInk)
            Button("Record in Meetily", systemImage: "record.circle") { MeetilyStore.openMeetily() }
                .udhaButton(.primary)
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .udhaCard()
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(UdhaTheme.text(12.5, .regular))
            .foregroundStyle(UdhaTheme.secondary)
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .udhaCard()
    }
}
