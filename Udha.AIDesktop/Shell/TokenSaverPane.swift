import SwiftUI

struct TokenSaverPane: View {
    let core: AppCore
    @Bindable var shell: UdhaShellModel
    private var monitor: TokenMonitor { core.tokenMonitor }
    @State private var gitCounts = [String:String]()
    @State private var resetPath: String?
    private var traffic: [TokenStats.Traffic] { monitor.rows.flatMap { $0.stats.agents.values } }

    var body: some View {
        ScrollView {
            VStack(alignment:.leading,spacing:16) {
                HStack {
                    Text("Token Saver").font(.title2.bold())
                    Spacer()
                    if monitor.refreshing { ProgressView().controlSize(.small) }
                    if let date = monitor.refreshed {
                        Text(date,style:.time).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                    Button("Refresh",systemImage:"arrow.clockwise") {
                        Task { await monitor.refresh(core.config) }
                    }.disabled(monitor.refreshing)
                }
                if let issue = monitor.problem {
                    Label(issue,systemImage:"exclamationmark.triangle").foregroundStyle(.orange)
                }
                if monitor.rows.isEmpty {
                    if !monitor.refreshing {
                        ContentUnavailableView {
                            Label("No enabled projects",systemImage:"books.vertical")
                        } description: {
                            Text("Enable Memory for an eligible folder and start a local Claude or Codex session there.")
                        } actions: {
                            Button("Open Memory") { shell.go(.memory) }.buttonStyle(.borderedProminent)
                        }
                    }
                } else {
                    totals
                    Text("Auto starts with Balanced, uses Economy for routine lookups and Deep for complex work. A manual choice applies to both agents in that folder. Modes tune Udha’s responses and guidance. They do not change your model or permissions.")
                        .font(.callout).foregroundStyle(.secondary)
                    ForEach(monitor.rows) { row in project(row) }
                    footnote
                }
            }
            .padding(.horizontal,UdhaTheme.contentInset).padding(.vertical,18)
        }
        .udhaScroll()
        .frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading)
        .task { await monitor.refresh(core.config) }
        .confirmationDialog("Reset this folder’s comparison and response counts?",isPresented:Binding(get:{ resetPath != nil },set:{ if !$0 { resetPath = nil } }),presenting:resetPath) { path in
            Button("Reset counters",role:.destructive) {
                do {
                    let file = try ProjectFile(path)
                    guard try file.read().enabled else { return }
                    try TokenStats().save(file)
                    Task { await monitor.refresh(core.config) }
                } catch { monitor.problem = "Unable to reset these counters." }
            }
        } message: { _ in
            Text("Provider history, lessons and handoff checkpoints stay unchanged.")
        }
    }

    private var totals: some View {
        let before = traffic.reduce(0) { $0 + $1.before }
        let sent = traffic.reduce(0) { $0 + $1.sent }
        return LazyVGrid(columns:Array(repeating: GridItem(.flexible(minimum:120),spacing:12), count:4),spacing:12) {
            metric("Claude tokens",aggregate(monitor.rows.compactMap { $0.sample.claude }),"text.bubble",.orange)
            metric("Codex tokens",aggregate(monitor.rows.compactMap { $0.sample.codex }),"terminal",.blue)
            metric("Udha replies",traffic.reduce(0) { $0 + $1.calls }.formatted(),"arrow.left.arrow.right",.purple)
            metric("Reply size change",before == 0 ? "—" : (Double(sent)/Double(before) - 1).formatted(.percent.precision(.fractionLength(1)).sign(strategy:.always())), "arrow.up.arrow.down",sent > before ? .orange : .green)
        }
    }

    private func aggregate(_ totals: [Int64]) -> String {
        guard !totals.isEmpty else { return "—" }
        return totals.reduce(0.0) { $0 + Double($1) }.formatted(.number.precision(.fractionLength(0)))
    }

    private func metric(_ title: String, _ value: String, _ icon: String, _ color: Color) -> some View {
        VStack(alignment:.leading,spacing:10) {
            Label(title,systemImage:icon).font(.callout.weight(.medium)).foregroundStyle(color)
            Text(value).font(.title2.bold().monospacedDigit()).lineLimit(1).minimumScaleFactor(0.6)
        }.frame(maxWidth:.infinity,alignment:.leading).padding(14).udhaCard()
    }

    private func project(_ row: TokenMonitor.Row) -> some View {
        VStack(alignment:.leading,spacing:12) {
            HStack {
                Label(URL(fileURLWithPath:row.path).lastPathComponent,systemImage:"folder").font(.headline)
                Spacer()
                Button("New session here",systemImage:"plus") {
                    guard (try? ProjectFile(row.path).tokenPreferences().enabled) == true else {
                        monitor.problem = "Memory is off for this folder. Refresh the dashboard."
                        return
                    }
                    shell.newSessionSeed = .init(host:nil,folderID:nil,directory:row.path)
                    shell.newSessionOpen = true
                }
                Button("Memory") { shell.liveFolder = row.path; shell.go(.memory) }
                Menu {
                    Button("Check local Git changes") { git(row.path) }
                    Button("Reset counters…",role:.destructive) { resetPath = row.path }
                } label: { Image(systemName:"ellipsis.circle") }.menuStyle(.borderlessButton).fixedSize()
                .accessibilityLabel("Project actions")
            }
            Text(verbatim:(row.path as NSString).abbreviatingWithTildeInPath)
                .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            Picker("Mode",selection:Binding(get:{ row.mode },set:{ monitor.setMode($0,path:row.path) })) {
                ForEach(TokenMode.allCases) { mode in Text(mode.rawValue).tag(mode) }
            }.pickerStyle(.segmented).frame(maxWidth:520,alignment:.leading)
            if row.mode != .automatic { Text(row.mode.guidance).foregroundStyle(.secondary) }
            if let message = gitCounts[row.path] { Label(message,systemImage:"arrow.triangle.branch").font(.callout) }
            if row.sample.claude == nil && row.sample.codex == nil {
                Label("No readings yet. Start Claude or Codex in this exact folder to begin tracking.",systemImage:"info.circle")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Divider()
            Grid(alignment:.leading,horizontalSpacing:16,verticalSpacing:10) {
                GridRow {
                    ForEach(["Agent","Tokens","Since baseline","Last mode","Replies","Size"],id:\.self) { label in
                        Text(label).frame(maxWidth:.infinity,alignment:.leading)
                    }
                }.font(.caption.weight(.medium)).foregroundStyle(.secondary)
                provider("Claude",row.sample.claude,row.stats)
                provider("Codex",row.sample.codex,row.stats)
            }.font(.callout.monospacedDigit()).textSelection(.enabled)
        }.padding(16).udhaCard()
    }

    private func provider(_ name: String, _ total: Int64?, _ stats: TokenStats) -> some View {
        let traffic = stats.agents[name]
        let reading = stats.readings[name]
        return GridRow {
            Text(name).fontWeight(.medium).foregroundStyle(name == "Claude" ? Color.orange : Color.blue)
            Text(total?.formatted() ?? "—")
            Text(total == nil ? "—" : reading.map { "+" + ($0.latest - $0.baseline).formatted() } ?? "—")
            Text(traffic?.lastMode?.rawValue ?? "—")
            Text((traffic?.calls ?? 0).formatted())
            Text(traffic.map { ByteCountFormatter.string(fromByteCount:Int64($0.sent), countStyle:.file) } ?? "—")
        }
    }

    private var footnote: some View {
        VStack(alignment:.leading,spacing:6) {
            Label("How to read these numbers",systemImage:"info.circle").font(.callout.bold())
            Text("Claude uses Udha status snapshots. Codex includes all local threads in this exact folder. A dash means no reading. The first count sets a baseline, which resets if the total drops.")
            Text("Reply size compares Udha context and live results with the previous format in bytes. Billing and quota savings may differ. Start a fresh session to get the new tools.")
            Text("Counters stay on this Mac and refresh every 90 seconds for folders with Memory enabled. Remote terminals are excluded.")
        }.font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
    }

    private func git(_ path:String) {
        guard (try? ProjectFile(path).read().enabled) == true else { return }
        gitCounts[path] = "Checking this folder…"
        Task {
            let count = await Task.detached(priority:.utility) { TokenMeter.gitChanges(path) }.value
            gitCounts[path] = count.map { $0 == 0 ? "Working tree clean" : "\($0) changed entries in the working tree" } ?? "No Git status available for this folder"
        }
    }
}
