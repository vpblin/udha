import SwiftUI
import Security

struct ConnectionsPane: View {
    let core: AppCore
    @State private var login: ExistingLogin?
    @State private var accounts: [String] = []
    @State private var githubUsers: [String] = []
    @Bindable var shell: UdhaShellModel
    @State private var library = ConnectionLibrary()
    @State private var folder = ""
    @State private var selection: LiveService?
    @State private var scope = ""
    @State private var token = ""
    @State private var message = ""
    @State private var pending: LiveConnection?
    @State private var failed = false

    var body: some View {
        ScrollView {
            VStack(alignment:.leading, spacing:18) {
                HStack {
                    Label("Project access",systemImage:"folder.badge.gearshape").font(.title3.bold())
                    Spacer()
                    Button("Add folder…",systemImage:"folder.badge.plus") { chooseFolder() }
                }
                Text("Select a project folder. Grant read access separately to Brain and each provider. Agent reads send results to that provider and require project memory in a new local session.")
                    .foregroundStyle(.secondary)
                if !shell.liveFolder.isEmpty && !library.folders.contains(shell.liveFolder) {
                    Button("Add current folder · " + shell.liveFolder) {
                        do {
                            let path = try ProjectFile(shell.liveFolder).path
                            if change({ $0.folders.append(path) }) { folder = path; shell.liveFolder = path }
                        } catch { message = error.localizedDescription }
                    }
                }
                if !library.folders.isEmpty {
                    Picker("Folder", selection:$folder) {
                        ForEach(library.folders,id:\.self) { Text(verbatim: ($0 as NSString).abbreviatingWithTildeInPath).tag($0) }
                    }
                }
                if let file = try? ProjectFile(folder), let memory = try? file.read(), !memory.scopes.isEmpty {
                    Text("This folder also has older credentials for " + memory.scopes.keys.sorted().joined(separator:", ") + ". Manage those separately under session memory → Connections.")
                        .foregroundStyle(.orange)
                }
                if !message.isEmpty { Text(message).foregroundStyle(.secondary).textSelection(.enabled) }
                if !library.sources.isEmpty { Text("Saved sources").font(.headline) }
                ForEach(library.sources) { source in
                    VStack(alignment:.leading,spacing:10) {
                        HStack {
                            Text(source.service.rawValue).font(.headline)
                            Text(verbatim:source.channelLabel).foregroundStyle(.secondary).textSelection(.enabled)
                            Spacer()
                            Button("Disconnect…",role:.destructive) { pending = source }
                        }
                        if let existing = source.existing {
                            Text(label(existing)).foregroundStyle(.secondary)
                            if existing.restricted { Text("Links, timestamps and reply counts only").foregroundStyle(.orange) }
                        }
                        if !folder.isEmpty {
                            HStack(spacing:22) {
                                ForEach(LiveClient.allCases) { client in
                                    Toggle(client.rawValue,isOn:Binding(get:{
                                        source.allows(client,folder:folder)
                                    },set:{ on in
                                        change { library in
                                            if on { _ = try ProjectFile(folder) }
                                            try library.grant(source.id,folder:folder,client:client,enabled:on)
                                        }
                                    })).toggleStyle(.switch).controlSize(.small)
                                }
                            }
                        }
                    }.padding(14).udhaWell(radius:10)
                }
                if library.sources.contains(where: { $0.allows(.brain,folder:folder) }) {
                    Button("Search in Brain",systemImage:"magnifyingglass") { shell.liveFolder = folder; shell.go(.brain) }
                }
                Text("Available services").font(.title3.bold())
                Text("Choose what to read from each service. Access starts off for every folder and agent.").foregroundStyle(.secondary)
                VStack(spacing:0) {
                    ForEach(LiveService.allCases) { item in
                        if item != .slack { Divider() }
                        serviceRow(item)
                    }
                }.padding(.horizontal,16).udhaWell(radius:12)
            }.disabled(failed).frame(maxWidth:940,alignment:.leading)
                .frame(maxWidth:.infinity,alignment:.leading)
                .padding(.horizontal,UdhaTheme.contentInset).padding(.vertical,20)
        }.udhaScroll().frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading)
        .sheet(item:$selection,onDismiss:{ token = ""; scope = ""; login = nil }) { item in
            editor(item).onAppear { login = choices(item).first }
        }
        .onAppear {
            do {
                accounts = ExistingLogin.accounts(service:core.keychain.service,protected:KeychainBackend.supportsDataProtection)
                githubUsers = ExistingLogin.accounts(service:"gh:github.com").filter { !$0.isEmpty }
                library = try ConnectionLibrary.load()
                folder = library.folders.contains(shell.liveFolder) ? shell.liveFolder : library.folders.first ?? ""
            } catch { failed = true; message = "Connection settings could not be read. No changes made." }
        }
        .confirmationDialog("Disconnect from every folder?",isPresented:Binding(get:{pending != nil},set:{ if !$0 { pending = nil } }),presenting:pending) { source in
            Button("Disconnect \(source.service.rawValue)",role:.destructive) {
                if change({ $0.sources.removeAll { $0.id == source.id } }), source.service != .meetily, source.existing == nil {
                    let result = SecItemDelete(InboxKey.query(source.account) as CFDictionary)
                    if result != errSecSuccess && result != errSecItemNotFound { message = "Access removed. Credential removal failed in Keychain." }
                }
            }
        } message: { source in Text("This removes \(source.scope) from all folders. Reused logins are kept. Existing exports or provider history are unaffected.") }
    }

    private func choices(_ item: LiveService) -> [ExistingLogin] {
        switch item {
        case .github: return githubUsers.map { .github($0) }
        case .slack:
            return core.config.config.slack.workspaces.filter {
                $0.enabled && accounts.contains($0.keychainAccount)
            }.map { .restrictedSlack($0.teamID) }  // Saved Slack logins are metadata-only.
        default:
            guard let key = item.storedKey, accounts.contains(key.rawValue) else { return [] }
            return item == .linear ? [.restrictedLinear] : [.udha]
        }
    }

    private func label(_ value: ExistingLogin) -> String {
        switch value {
        case .github(let user): "GitHub CLI · " + user
        case .slack(let team), .restrictedSlack(let team): core.config.config.slack.workspaces.first { $0.teamID == team }?.teamDomain ?? "Workspace unavailable"
        case .restrictedLinear: "Saved key · issue IDs and status only"
        case .udha: "Saved Udha key"
        }
    }

    private func serviceRow(_ item: LiveService) -> some View {
        let info: (String,String,Color) = switch item {
        case .slack: ("number","Channel messages and replies",.purple)
        case .github: ("chevron.left.forwardslash.chevron.right","Repository issues and pull requests",.blue)
        case .linear: ("chart.bar.fill","Team issues and status",.indigo)
        case .notion: ("doc.text","Page contents",.gray)
        case .todoist: ("checkmark.circle","Project tasks",.red)
        case .toggl: ("timer","Recent project time entries",.pink)
        case .meetily: ("waveform","Local meeting summaries",.teal)
        }
        let options = choices(item)
        let saved = library.sources.contains { $0.service == item }
        return HStack(spacing:14) {
            Image(systemName:info.0).font(.title3).foregroundStyle(info.2)
                .frame(width:36,height:36).background(info.2.opacity(0.15),in:RoundedRectangle(cornerRadius:9))
            VStack(alignment:.leading,spacing:3) {
                Text(item.rawValue).font(.headline)
                Text(info.1).foregroundStyle(.secondary)
            }
            Spacer()
            Text(item == .slack && options.count > 1 ? "\(options.count) workspaces" :
                 item == .meetily ? "On this Mac" : options.first.map(label) ?? "Key required")
                .foregroundStyle(.secondary)
            Button(saved ? "Add another" : "Set up") {
                scope = ""; token = ""; message = ""; selection = item
            }.accessibilityLabel("Set up " + item.rawValue)
        }.padding(.vertical,12)
    }

    private func editor(_ service: LiveService) -> some View {
        VStack(alignment:.leading,spacing:16) {
            Text("Set up " + service.rawValue).font(.title2.bold())
            let options = choices(service)
            if !options.isEmpty {
                Picker("Login",selection:$login) {
                    ForEach(options,id:\.self) { choice in Text(label(choice)).tag(Optional(choice)) }
                    Text("Enter a separate key").tag(ExistingLogin?.none)
                }.onChange(of:login) { token = ""; message = ""; if service == .slack { scope = "" } }
            }
            if service == .slack, login?.team != nil {
                Text("All public channels").font(.headline)
                Text("Enter a channel ID or #name when searching. DMs, private and externally shared channels are excluded.").foregroundStyle(.secondary)
                if login?.restricted == true {
                    Text("Searches return timestamps, reply counts and links only. Brain also matches your words against message text on this Mac. Agents can’t.").foregroundStyle(.orange)
                }
            } else { TextField(service.hint,text:$scope) }
            if service != .meetily && login == nil {
                SecureField(service == .linear ? "Personal API key" : "Read-only token",text:$token)
                Text("Udha stores this key in macOS Keychain. Saving does not test access.").foregroundStyle(.secondary)
            } else if login != nil {
                Text("Udha uses the existing login for live reads. Disconnecting this source keeps the original login.").foregroundStyle(.secondary)
            }
            if login == .restrictedLinear { Text("Linear titles, descriptions and client details are excluded. Search by issue ID or status.").foregroundStyle(.secondary) }
            if service == .toggl { Text("Toggl returns your recent entries. Udha filters them to the project locally.") }
            if service == .meetily { Text("Only the selected meeting title and summary excerpt are returned.") }
            if !message.isEmpty { Text(message).foregroundStyle(.orange) }
            HStack {
                Spacer()
                Button("Cancel") { message = ""; selection = nil }.keyboardShortcut(.cancelAction)
                Button("Save source") {
                    if service == .slack, let login, login.team != nil {
                        saveWorkspace(login)
                    } else { add(service) }
                }.keyboardShortcut(.defaultAction)
                    .disabled(login?.team == nil && (scope.isEmpty || (service != .meetily && login == nil && token.isEmpty)))
            }
        }.textFieldStyle(.roundedBorder).padding(24).frame(width:480)
    }

    private func saveWorkspace(_ login: ExistingLogin) {
        guard !library.sources.contains(where: { $0.allChannels && $0.existing == login })
        else { message = "Workspace already saved. Review folder access under Saved sources."; return }
        let host = label(login).lowercased()
        let name = host
        let source = LiveConnection(service:.slack,scope:"*",existing:login,workspace:name)
        if change({ $0.sources.append(source) }) { selection = nil }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let path = panel.url?.path else { return }
        do {
            let file = try ProjectFile(path)
            if change({ if !$0.folders.contains(file.path) { $0.folders.append(file.path) } }) { folder = file.path }
        } catch { message = error.localizedDescription }
    }

    @discardableResult private func change(_ edit: (inout ConnectionLibrary) throws -> Void) -> Bool {
        do {
            var next = try ConnectionLibrary.load()
            guard next == library else { library = next; throw MemoryFailure("Settings changed. Review the refreshed list.") }
            try edit(&next)
            try next.persist()
            library = next; message = "Saved"; return true
        } catch { message = error.localizedDescription; return false }
    }

    private func add(_ service: LiveService) {
        let value = scope.trimmingCharacters(in:.whitespacesAndNewlines)
        guard service == .meetily || login != nil || !token.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else {
            message = "Enter a credential."; return
        }
        guard service.accepts(value) else { message = "Expected " + service.hint; return }
        guard !library.sources.contains(where: { $0.service == service && $0.scope == value }) else {
            message = "Already saved. Choose access for this folder below."; return
        }
        let source = LiveConnection(service:service,scope:value,existing:login)
        do {
            if service != .meetily && login == nil { try InboxKey.set(source.account,value:token.trimmingCharacters(in:.whitespacesAndNewlines)) }
            if change({ $0.sources.append(source) }) { selection = nil; token = ""; scope = "" }
            else if service != .meetily && login == nil { SecItemDelete(InboxKey.query(source.account) as CFDictionary) }
        } catch { message = error.localizedDescription }
    }
}
