import SwiftUI

struct LiveBrainView: View {
    @Bindable var shell: UdhaShellModel
    @State private var library = ConnectionLibrary()
    @State private var folder = ""
    @State private var channel = ""
    @State private var query = ""
    @State private var reports: [LiveReport] = []
    @State private var searching = false
    @State private var message = ""
    @State private var runID = UUID()
    @State private var tasks: [Task<Void, Never>] = []
    @State private var lastSearch = ""
    private var sources: [LiveConnection] { library.available(.brain,folder:folder) }

    var body: some View {
        VStack(alignment:.leading,spacing:12) {
            HStack {
                Label("Live search",systemImage:"antenna.radiowaves.left.and.right").font(.title3.bold())
                Spacer()
                Button("Connections",systemImage:"link") { shell.liveFolder = folder; shell.go(.connections) }
            }
            if !library.folders.isEmpty {
                Picker("Folder",selection:$folder) {
                    ForEach(library.folders,id:\.self) { Text(verbatim:($0 as NSString).abbreviatingWithTildeInPath).tag($0) }
                }.onChange(of:folder) { reset(); query = ""; channel = ""; shell.liveFolder = folder }
            }
            if sources.isEmpty {
                Text("Choose a personal folder and turn on Brain for a source in Connections. Search never falls back to historical notes.")
                    .foregroundStyle(.secondary)
            } else {
                if sources.contains(where: { $0.allChannels }) {
                    TextField("Slack · channel ID, #name, Workspace:#name",text:$channel)
                        .textFieldStyle(.roundedBorder).onSubmit { search() }
                }
                HStack {
                    TextField("Keywords or ticket ID · leave blank for recent activity",text:$query)
                        .textFieldStyle(.roundedBorder).onSubmit { search() }
                    Button(searching ? "Stop" : "Search now") { if searching { reset() } else { search() } }
                        .udhaButton(.primary,height:30,hPadding:12)
                }
                Text("Enter a workspace and channel for Slack. Leave it blank to search other sources. Results can include partial history.").foregroundStyle(.secondary)
            }
            if searching { ProgressView("Checking live sources…").controlSize(.small) }
            if !message.isEmpty { Text(message).foregroundStyle(.secondary) }
            if !reports.isEmpty {
                Text(verbatim:lastSearch).font(.headline)
                let total = reports.compactMap(\.page).reduce(0) { $0 + $1.hits.count }
                let unavailable = reports.filter { $0.failure != nil }.count
                Text("\(total) results shown · \(reports.count - unavailable) sources checked · \(unavailable) unavailable")
                    .foregroundStyle(.secondary)
                ForEach(reports) { report in section(report) }
            }
        }
        .onAppear {
            do {
                library = try ConnectionLibrary.load()
                folder = library.folders.contains(shell.liveFolder) ? shell.liveFolder : library.folders.first ?? ""
            } catch { message = "Connection settings unavailable." }
        }.onDisappear { reset() }
    }

    private func section(_ report: LiveReport) -> some View {
        VStack(alignment:.leading,spacing:8) {
            HStack {
                Text(report.source).font(.headline)
                Text(verbatim:report.scope).foregroundStyle(.secondary)
                Spacer()
                Text(report.retrieved).font(.caption.monospacedDigit())
            }
            if let error = report.failure { Label(error,systemImage:"exclamationmark.triangle").foregroundStyle(.orange) }
            if let page = report.page {
                Text(page.coverage).font(.caption).foregroundStyle(.secondary)
                ForEach(page.hits) { hit in
                    Divider()
                    Text(verbatim:hit.title).textSelection(.enabled)
                    if !hit.detail.isEmpty { Text(verbatim:hit.detail).font(.callout).foregroundStyle(.secondary).textSelection(.enabled) }
                    HStack {
                        if let date = hit.updated { Text(verbatim:date).font(.caption).foregroundStyle(.secondary) }
                        Spacer()
                        if report.source == "Slack", hit.detail.hasPrefix("Thread "), let ts = hit.detail.split(separator:" ").dropFirst().first {
                            Button("Read thread") { search(thread:(report.id,String(ts))) }.disabled(searching)
                        }
                        if let link = hit.link, let url = URL(string:link), url.scheme == "https" { Link("Open source ↗",destination:url) }
                    }
                }
            }
        }.padding(14).udhaWell(radius:10)
    }

    private func reset() {
        tasks.forEach { $0.cancel() }
        tasks = []; runID = UUID(); reports = []; searching = false; message = ""
    }

    private func search(thread: (UUID,String)? = nil) {
        guard !searching else { return }
        let previous = thread.flatMap { request in reports.first { $0.id == request.0 }?.scope }
        reset()
        let id = runID, path = folder, terms = thread == nil ? query.trimmingCharacters(in:.whitespacesAndNewlines) : ""
        let dynamic = sources.filter { $0.allChannels }
        let hint = thread == nil ? channel : previous ?? ""
        if !dynamic.isEmpty && (thread.map { task in dynamic.contains { $0.id == task.0 } } ?? !hint.isEmpty) {
            searching = true
            lastSearch = thread == nil ? "Live Slack search" : "Slack thread"
            tasks = [Task { @MainActor in
                defer { if id == runID { searching = false; tasks = [] } }
                do {
                    let parts = hint.trimmingCharacters(in:.whitespacesAndNewlines).components(separatedBy:":")
                    let matches = dynamic.filter { source in
                        if let thread { return source.id == thread.0 }
                        return parts.count == 1 || (parts.count == 2 && source.workspace?.lowercased() == parts[0].lowercased())
                    }
                    guard matches.count == 1, let source = matches.first, let name = parts.last, !name.isEmpty else {
                        throw MemoryFailure("Select a workspace with Workspace:#channel.")
                    }
                    let report = try await LiveConnection.slackLookup(name, in: [source], folder: path, client: .brain, query: terms, item: thread?.1 ?? "")
                    guard !Task.isCancelled, id == runID else { return }
                    reports = [report]
                } catch {
                    if id == runID { message = (error as? MemoryFailure)?.message ?? "Slack lookup failed. Check workspace access." }
                }
            }]
            return
        }
        let targets = sources.filter { !$0.allChannels && (thread == nil || thread?.0 == $0.id) }
        guard !targets.isEmpty else { message = "Enter a Slack channel ID or #name."; return }
        searching = true
        lastSearch = thread != nil ? "Slack thread" : terms.isEmpty ? "Recent activity" : "Results for “\(terms)”"
        tasks = targets.map { source in
            Task { @MainActor in
                guard !Task.isCancelled else { return }
                let report = await source.lookup(folder:path,client:.brain,query:terms,item:thread?.1 ?? "")
                guard !Task.isCancelled, id == runID, folder == path else { return }
                reports.append(report)
                let pending = targets.count - reports.count
                message = pending > 0 ? "\(pending) remaining" : ""
                if pending == 0 { searching = false; tasks = [] }
            }
        }
    }
}
