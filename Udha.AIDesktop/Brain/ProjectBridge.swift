import Foundation

extension SessionManager {
    func projectReply(_ snap: SessionSnapshot, _ action: String, _ command: [String:Any]) async -> [String:Any] {
        do {
            let file = try ProjectFile(snap.directory)
            let project = try file.read()
            let marker = AttentionAgent.mailbox(snap.id).appendingPathComponent("project.enabled")
            guard snap.hostName == nil, snap.tool == .claude || snap.tool == .codex,
                  project.enabled, let grant = try? Data(contentsOf: marker),
                  let created = command["createdAt"] as? Double, abs(Date().timeIntervalSince1970 - created) < 25
            else { throw MemoryFailure("Project access disabled or request expired.") }
            if (action == "project_context" || action == "project_checkpoint"),
               !grant.isEmpty && project.allowCheckpointTools != true {
                throw MemoryFailure("Automatic access was revoked. Start a new session to use normal approvals.")
            }
            let client: LiveClient = snap.tool == .claude ? .claude : .codex
            let library = (try? ConnectionLibrary.load()) ?? ConnectionLibrary()
            let allowed = library.available(client, folder:file.path)
            let checkpoint = project.checkpoints[snap.id]
            let topic = (command["topic"] as? String ?? "").trimmingCharacters(in:.whitespacesAndNewlines)
            guard topic.utf8.count <= 1024 else { throw MemoryFailure("Shorten the topic.") }
            let assignment = project.workflow?.items.first { !$0.verified && ($0.session == snap.id || $0.reviewer == snap.id) }
            let reviewing = assignment?.reviewer == snap.id ||
                FileManager.default.fileExists(atPath:AttentionAgent.mailbox(snap.id).appendingPathComponent("workflow.review").path)
            let hint = topic.isEmpty ? (assignment?.goal ?? checkpoint?.text ?? "") : topic
            let preferred = project.tokenMode ?? .automatic
            let mode: TokenMode
            if preferred != .automatic { mode = preferred }
            else if action == "project_context" {
                mode = preferred.resolve(hint)
                taskModes[snap.id] = mode
            } else {
                mode = taskModes[snap.id] ?? preferred.resolve(command["query"] as? String ?? hint)
            }
            let selection = try TokenPage(command, mode:mode)
            func measured(_ original: [String:Any], _ reply: [String:Any]) -> [String:Any] {
                // Failure to update optional accounting must never block a handoff.
                if var stats = try? TokenStats.load(file) {
                    stats.measure(client.rawValue,mode:mode,before:original,after:reply)
                    try? stats.save(file)
                }
                return reply
            }
            func compactLive(_ original: [String:Any]) throws -> [String:Any] {
                guard let data = original["untrustedData"] as? [String:Any],
                      try file.read().enabled, FileManager.default.fileExists(atPath:marker.path)
                else { throw MemoryFailure("Live access changed or response was incomplete.") }
                var reply = original
                reply["untrustedData"] = selection.live(data)
                var previous = original
                // The previous Udha client capped a search at 20 records.
                if let hits = data["hits"] as? [[String:Any]], hits.count > 20 {
                    var limited = data
                    limited["hits"] = Array(hits.prefix(20))
                    previous["untrustedData"] = limited
                }
                return measured(previous,reply)
            }
            func reportReply(_ report: LiveReport) throws -> [String:Any] {
                guard let page = report.page else { throw MemoryFailure(report.failure ?? "Live lookup failed.") }
                return try compactLive(["ok":true,"source":report.source,"scope":report.scope,"retrieved":report.retrieved,
                    "untrustedData":try JSONSerialization.jsonObject(with:JSONEncoder().encode(page))])
            }
            switch action {
            case "project_context":
                let baseline: [String:Any] = ["ok":true, "lessons":project.sharedLessons.map(\.text),
                        "connections":allowed.map { source -> [String:String] in
                            var row = ["source":source.service.rawValue,"scope":source.scope]
                            row["workspace"] = source.workspace
                            if source.allChannels { row["scope"] = "Public channels · supply ID or #name" }
                            return row
                        }, "checkpoint":checkpoint?.text ?? "", "scopes":project.scopes]
                var result = baseline
                let matches = project.rankedLessons(topic:selection.expanded ? "" : hint)
                let page = matches.ranked.dropFirst(selection.offset).prefix(selection.expanded ? 20 : mode.lessons)
                result["lessons"] = matches.pinned + page
                let next = selection.offset + page.count
                if matches.ranked.count > next { result["nextOffset"] = next }
                if let assignment {
                    result["task"] = assignment.brief
                    result["role"] = assignment.reviewer == snap.id ? "Independent read-only review" : "Assigned owner"
                }
                if reviewing { result["workflow"] = Workflow.Access.observer.guidance }
                else if let access = project.workflow?.effectiveAccess(for:snap.id) { result["workflow"] = access.guidance }
                result["mode"] = mode.rawValue
                result["guidance"] = mode.guidance
                if let checkpoint {
                    result["handoff"] = checkpoint.incoming == true
                    result["checkpointState"] = checkpoint.finished == false ? "active" : "review"
                }
                return measured(baseline,result)
            case "project_checkpoint", "project_suggest":
                guard !reviewing else { throw MemoryFailure("Read-only review. Report findings in the review session.") }
                try file.update { memory in
                    let text = action == "project_checkpoint" ? try ProjectMemory.checkpointText(command) : command["text"] as? String ?? ""
                    try memory.record(text, session: snap.id, lesson: action == "project_suggest")
                    if action == "project_checkpoint" {
                        let blockers = (command["blockers"] as? String ?? "").trimmingCharacters(in:.whitespacesAndNewlines)
                        memory.checkpoints[snap.id]?.finished = command["status"] as? String != "active" || !blockers.isEmpty
                        if let index = memory.workflow?.items.firstIndex(where:{ $0.session == snap.id && !$0.verified }) {
                            try memory.workflow?.items[index].checkpoint(text:command["text"] as? String ?? "",fields:command)
                        }
                    }
                }
                return ["ok":true]
            case "project_live", "project_search":
                let name = command["source"] as? String ?? ""
                let scope = command["scope"] as? String ?? ""
                if name == "Slack", allowed.contains(where: { $0.allChannels }) {
                    let report = try await LiveConnection.slackLookup(scope, in:allowed, folder:file.path, client:client,
                        query:command["query"] as? String ?? "",item:command["item"] as? String ?? "")
                    return try reportReply(report)
                }
                let matches = allowed.filter { $0.service.rawValue == name && (scope.isEmpty || $0.scope == scope) }
                if matches.count > 1 { throw MemoryFailure("Specify a scope from project_context.") }
                if let source = matches.first {
                    let report = await source.lookup(folder:file.path,client:client,query:command["query"] as? String ?? "",item:command["item"] as? String ?? "")
                    return try reportReply(report)
                }
                guard action == "project_live", scope.isEmpty, project.scopes[name] != nil
                else { throw MemoryFailure("Connection disabled for this project or agent.") }
                if let service = ProjectLive(rawValue: command["source"] as? String ?? "") {
                    return try compactLive(await service.fetch(file, item: command["item"] as? String ?? ""))
                }
                fallthrough
            default: throw MemoryFailure("Unknown project request.")
            }
        } catch {
            return ["ok":false, "message":(error as? MemoryFailure)?.message ?? "Lookup failed. No saved notes were used."]
        }
    }

    func switchAtLimit(_ source: SessionSnapshot) throws -> UUID {
        let memory = try ProjectFile(source.directory).read()
        let text = try memory.automaticCheckpoint(source.id)
        return try transfer(source,text:text,automatic:true)
    }

    func transfer(_ source: SessionSnapshot, text: String, automatic: Bool = false) throws -> UUID {
        let file = try ProjectFile(source.directory)
        guard source.hostName == nil, source.tool == .claude || source.tool == .codex,
              let live = stateStore.snapshot(id: source.id), live.directory == source.directory,
              [.idle,.completed,.exited,.errored,.crashed,.needsInput].contains(live.state),
              !stateStore.all.contains(where: {
                $0.id != source.id && $0.hostName == nil && (try? ProjectFile($0.directory).key) == file.key &&
                session(for: $0.id)?.isAlive() == true
              }) else { throw MemoryFailure("Wait for work to stop and close other sessions in this folder first.") }
        let previousBoard = try file.read().workflow
        guard !FileManager.default.fileExists(atPath:AttentionAgent.mailbox(source.id).appendingPathComponent("workflow.review").path),
              previousBoard?.items.contains(where:{ $0.reviewer == source.id }) != true else {
            throw MemoryFailure("A review session cannot take over implementation. Switch the owner session instead.")
        }
        let target = source.tool == .claude ? "codex" : "claude"
        for executable in [target, "python3"] {
            guard TmuxSession.loginPath.split(separator: ":").contains(where: {
                $0.hasPrefix("/") && FileManager.default.isExecutableFile(atPath: String($0) + "/" + executable)
            }) else { throw MemoryFailure("Cannot find \(executable). The current session is still running.") }
        }
        let saved = config.config.sessions.first { $0.id == source.id }
        let access = try Workflow.carriedPermissions(saved?.args ?? [], from: source.tool)
        var next = SessionConfig(label: "\(source.label) → \(target)", directory: file.path, command: target, args: access)
        next.folderID = config.config.sessions.first { $0.id == source.id }?.folderID
        let originalEnabled = config.config.sessions.first { $0.id == source.id }?.enabled ?? false
        // Verify the bridge can be installed before ending the old process.
        _ = try AttentionAgent.arguments(for: next.tool, sessionID: next.id)
        try file.update {
            if automatic {
                guard try $0.automaticCheckpoint(source.id) == text else { throw MemoryFailure("Checkpoint changed.") }
                $0.lastSwitch = Date()
                $0.checkpoints[source.id]?.handedOff = true
            } else {
                try $0.record(text, session: source.id, lesson: false)
            }
            try $0.record(text, session: next.id, lesson: false)
            $0.checkpoints[next.id]?.handedOff = automatic
            $0.checkpoints[next.id]?.incoming = true
            $0.workflow?.handoff(source.id,to:next.id)
        }
        if let old = session(for: source.id), old.isAlive() {
            old.kill()
            guard !old.isAlive() else {
                _ = try? file.update {
                    $0.workflow = previousBoard
                    $0.checkpoints[next.id] = nil
                    $0.checkpoints[source.id]?.handedOff = false
                }
                throw MemoryFailure("Could not stop the previous session.")
            }
        }
        config.mutate { cfg in
            if let index = cfg.sessions.firstIndex(where: { $0.id == source.id }) { cfg.sessions[index].enabled = false }
            cfg.sessions.append(next)
        }
        do { return try spawn(sessionConfig: next, continuation: true) }
        catch {
            config.mutate { cfg in
                cfg.sessions.removeAll { $0.id == next.id }
                if let index = cfg.sessions.firstIndex(where: { $0.id == source.id }) {
                    cfg.sessions[index].enabled = originalEnabled
                }
            }
            _ = try? file.update {
                $0.checkpoints[next.id] = nil
                $0.workflow = previousBoard
                $0.checkpoints[source.id]?.handedOff = false
            }
            throw MemoryFailure("Launch failed. Your reviewed checkpoint is saved in the previous session.")
        }
    }
}

extension Notification.Name {
    static let projectLimit = Notification.Name("udha.project.limit")
}
