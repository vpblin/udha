import SwiftUI

private typealias InboxState<T> = SwiftUI.State<T>

struct InboxView: View {
    let conversation: SlackThread?
    let core: AppCore
    @InboxState private var store: InboxStore?
    @InboxState private var threads: [InboxThread] = []
    @InboxState private var selected: String?
    @InboxState private var history: [InboxAnswer] = []
    @InboxState private var question = ""
    @InboxState private var candidates: [InboxLine] = []
    @InboxState private var included = Set<String>()
    @InboxState private var link = ""
    @InboxState private var slack = ""
    @InboxState private var connection = ""
    @InboxState private var settings = false
    @InboxState private var checkingConnection = false
    @InboxState private var adding = false
    @InboxState private var forgetting = false
    @InboxState private var busy = false
    @InboxState private var error = ""
    private var thread: InboxThread? { threads.first { $0.id == selected } }
    private var excerpt: [InboxLine] { candidates.filter { included.contains($0.id) } }

    var body: some View {
        VStack(alignment:.leading,spacing:12) {
            HStack {
                Button("Add Slack thread…") { link=""; slack=""; error=""; adding=true }
                if let t=thread {
                    if t.parent != "local-inbox" { Button("Refresh") { run { try await sync(t.link(t.parent)!.absoluteString, current:t) } } }
                    Button("Forget…") { forgetting=true }
                }
                Spacer()
                Button("Claude connection…") { connection=""; settings=true }
            }
            if busy { ProgressView().controlSize(.small) }
            if !error.isEmpty { Text(error).foregroundStyle(.red).textSelection(.enabled) }
            if let t=thread {
                Picker("Thread",selection:$selected) {
                    ForEach(threads) { row in Text("\(row.domain) · \(row.title)").tag(Optional(row.id)) }
                }
                HSplitView {
                    ScrollView {
                        VStack(alignment:.leading,spacing:12) {
                            Text(t.parent == "local-inbox" ? "Messages seen by Udha" : "Saved replies").font(.headline)
                            Text("Updated \(t.updated.formatted())").font(.caption).foregroundStyle(.secondary)
                            ForEach(t.messages) { m in
                                VStack(alignment:.leading,spacing:3) {
                                    if let url=t.link(m.ts) { Link("\(m.author) · \(m.date.formatted())",destination:url).font(.caption) }
                                    Text(verbatim:m.text).textSelection(.enabled)
                                }
                                Divider()
                            }
                        }.frame(maxWidth:.infinity,alignment:.leading).padding(8)
                    }.frame(minWidth:170)
                    ScrollView {
                        VStack(alignment:.leading,spacing:10) {
                            Text("Ask Inbox").font(.title2.bold())
                            TextField("Ask about this thread",text:$question,axis:.vertical).textFieldStyle(.roundedBorder)
                            Button("Find relevant messages") { do {
                                candidates = try store?.evidence(question,in:t).map {
                                    InboxLine(ts:$0.ts,author:$0.author,text:String($0.text.prefix(2000)))
                                } ?? []
                                included=Set(candidates.map(\.ts))
                            } catch { self.error=error.localizedDescription } }.disabled(question.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
                            if !candidates.isEmpty {
                                Text("Claude Code will use your subscription for this question and the checked excerpts.").font(.caption)
                                ForEach(candidates) { m in
                                    Toggle(isOn:Binding(get:{included.contains(m.id)},set:{ if $0 { included.insert(m.id) } else { included.remove(m.id) } })) {
                                        VStack(alignment:.leading) { Text("\(m.author) · \(m.date.formatted())").font(.caption); Text(verbatim:m.text).font(.callout) }
                                    }
                                }
                                Button("Ask Claude · Haiku") { ask(t) }.buttonStyle(.borderedProminent).disabled(excerpt.isEmpty)
                            }
                            Divider()
                            Text("Saved answers").font(.headline)
                            if history.isEmpty { Text("Your answers will appear here.").foregroundStyle(.secondary) }
                            ForEach(history) { a in
                                Text(verbatim:a.question).bold()
                                if a.revision != t.revision { Text("Thread changed since this answer.").font(.caption).foregroundStyle(.orange) }
                                if a.claims.isEmpty { Text("The selected messages do not establish an answer.") }
                                ForEach(Array(a.claims.enumerated()),id:\.offset) { _,claim in
                                    Text(verbatim:claim.text).textSelection(.enabled)
                                    ForEach(Array(Set(claim.sources)).sorted(),id:\.self) { n in
                                        if a.timestamps.indices.contains(n-1), let url=t.link(a.timestamps[n-1]) { Link("Slack message [\(n)]",destination:url).font(.caption) }
                                    }
                                }
                                Divider()
                            }
                        }.padding(8).frame(maxWidth:.infinity,alignment:.leading)
                    }.frame(minWidth:220)
                }
            } else {
                ContentUnavailableView("No saved Slack threads",systemImage:"tray",description:Text("Add a Slack message link to keep its conversation on this Mac."))
            }
        }.disabled(busy)
        .onAppear {
            do {
                let base=try FileManager.default.url(for:.applicationSupportDirectory,in:.userDomainMask,appropriateFor:nil,create:true)
                store=try InboxStore(directory:base.appendingPathComponent("Udha.AI/Inbox"))
                if let c = conversation {
                    let domain = c.workspaceDomain.lowercased()
                    let snapshot = InboxThread(team:c.workspaceID, domain:domain, channel:c.channelID, parent:"local-inbox", updated:c.lastActivity,
                        messages:c.messages.filter { SlackAddress.validTS($0.ts) }.sorted { $0.ts < $1.ts }.map { InboxLine(ts:$0.ts, author:$0.from, text:$0.text) })
                    try store?.save(snapshot)
                    try reload(snapshot.id)
                } else { try reload(nil) }
            } catch { self.error=error.localizedDescription }
        }
        .onChange(of:selected) { resetPreview(); question=""; loadAnswers() }
        .onChange(of:question) { resetPreview() }
        .sheet(isPresented:$adding) {
            VStack(alignment:.leading,spacing:14) {
                Text("Add Slack thread").font(.headline)
                TextField("Slack message link",text:$link)
                SecureField("Workspace token (if not already connected)",text:$slack)
                Text("Udha reads this thread and its replies from Slack. The token is stored in this Mac’s Keychain.").font(.caption)
                if !error.isEmpty { Text(error).foregroundStyle(.red) }
                HStack { Button("Cancel") { adding=false }; Spacer(); Button("Save thread") { run { try await sync(link,current:nil); adding=false } }.disabled(link.isEmpty) }
            }.padding().frame(width:400).disabled(busy).interactiveDismissDisabled(busy).onDisappear { slack="" }
        }
        .sheet(isPresented:$settings) {
            VStack(alignment:.leading,spacing:12) {
                Text("Claude Code subscription").font(.headline)
                Text(connection.isEmpty ? "Checking this Mac’s Claude Code login…" : connection)
                HStack {
                    Button("Sign in with Claude Code") {
                        Task {
                            do {
                                try await InboxService.openSubscriptionSignIn()
                                connection = "Finish the Claude Code sign-in in Terminal and your browser, then return to Udha."
                            } catch { connection = "Could not open sign-in: " + error.localizedDescription }
                        }
                    }
                    Button("Check connection") { Task { await checkConnection() } }
                    Button("Done") { settings = false }
                }
            }.padding().frame(width:460).task { await checkConnection() }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                Task { await checkConnection() }
            }
        }
        .alert("Forget this saved thread and its answers?",isPresented:$forgetting) {
            Button("Forget",role:.destructive) { if let t=thread { do { try store?.forget(t.id); try reload(nil) } catch { self.error=error.localizedDescription } } }
            Button("Cancel",role:.cancel) {}
        }
    }
    private func checkConnection() async {
        guard !checkingConnection else { return }
        checkingConnection = true
        defer { checkingConnection = false }
        do { connection = "Connected to Claude " + (try await InboxService.subscription()) + "." }
        catch { connection = error.localizedDescription }
    }

    private func resetPreview() { candidates=[]; included=[] }
    private func loadAnswers() {
        do { history=try selected.flatMap { try store?.answers($0) } ?? [] } catch { history=[]; self.error=error.localizedDescription }
    }
    private func reload(_ pick:String?) throws {
        threads=try store?.threads() ?? []
        selected=pick ?? threads.first?.id
        resetPreview(); loadAnswers()
    }
    private func run(_ action:@escaping @MainActor () async throws -> Void) {
        guard !busy, store != nil else { return }
        error=""; busy=true
        Task { @MainActor in defer { busy=false }
            do { try await action() } catch { self.error=error.localizedDescription }
        }
    }
    private func sync(_ url:String,current:InboxThread?) async throws {
        let addr=try SlackAddress(url)
        let account="Slack · \(addr.domain)"
        let workspace = core.config.config.slack.workspaces.first { $0.enabled && $0.teamDomain.lowercased() == addr.domain }
        let token = try slack.isEmpty ? InboxKey.get(account) {
            workspace.flatMap { core.keychain.get(account: $0.keychainAccount) }
        } : slack
        do {
            let result=try await InboxService.sync(addr,token:token,expectedTeam:current?.team ?? workspace?.teamID)
            if !slack.isEmpty { try InboxKey.set(account,value:slack) }
            try store?.save(result); try reload(result.id)
        } catch SlackAPIError.slack(let reason) {
            if ["channel_not_found","not_in_channel","thread_not_found","no_permission"].contains(reason),
               let previous=threads.first(where:{$0.domain==addr.domain && $0.channel==addr.channel && $0.parent==addr.parent}) {
                try store?.forget(previous.id); try reload(nil)
            }
            throw SlackAPIError.slack(reason)
        }
    }
    private func ask(_ t:InboxThread) {
        let chosen=excerpt, q=question.trimmingCharacters(in:.whitespacesAndNewlines), times=chosen.map(\.ts), revision=t.revision
        if history.contains(where:{$0.question==q && $0.revision==revision && $0.timestamps==times}) { resetPreview(); return }
        run {
            let claims=try await InboxService.ask(q,evidence:chosen)
            try store?.save(InboxAnswer(question:q,revision:revision,claims:claims,timestamps:times),scope:t.id)
            resetPreview(); loadAnswers()
        }
    }
}
