import Foundation
import CryptoKit
import Observation
import UserNotifications

/// Runs only in the Mac process. Notification bodies contain no project,
/// channel, terminal, issue or task text.
@MainActor @Observable
final class WorkflowService {
    struct Source: Identifiable {
        var id = UUID()
        let label: String
        let result: String
        let failed: Bool
    }
    struct Brief {
        let date: Date
        let sources: [Source]
        let review: Int
        let waiting: Int
        let completed: Int
        let active: Int
        let attention: Int
        let hosts: Int
        let capacity: Int?
    }
    private(set) var reports = [String:Brief]()
    private(set) var running = Set<String>()
    private(set) var issues = [String:String]()
    private(set) var warnings = [String:[String]]()
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var lastAlert = [String:Set<String>]()
    @ObservationIgnored private var busy = false

    static func paths(_ core: AppCore) throws -> [String] {
        let sources = try ConnectionLibrary.load()
        let hints = sources.folders + core.config.config.sessions.map(\.directory)
        return Set(hints.compactMap { path -> String? in
            guard let file = try? ProjectFile(path), (try? file.tokenPreferences().enabled) == true else { return nil }
            return file.path
        }).sorted()
    }

    func start(_ core: AppCore) {
        ProjectFile.beforeMajorChange = { [weak core] file, memory in
            guard let core else { throw MemoryFailure("Recovery is unavailable.") }
            let key = try Self.key(core.keychain,file:file,create:false)
            try WorkflowRecovery.write(memory,file:file,key:key)
        }
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval:60,repeats:true) { [weak core, weak self] _ in
            Task { @MainActor in if let core { await self?.tick(core) } }
        }
        Task { await tick(core) }
    }
    func stop() { timer?.invalidate(); timer = nil; ProjectFile.beforeMajorChange = nil }

    static func key(_ store:KeychainStore, file:ProjectFile, create:Bool) throws -> SymmetricKey {
        let account = "workflow-recovery-" + file.key
        if let encoded = store.get(account:account), let data = Data(base64Encoded:encoded), data.count == 32 {
            return SymmetricKey(data:data)
        }
        // Never replace a missing/inaccessible key for an existing archive.
        guard create, WorkflowRecovery.list(file).isEmpty, !store.has(account:account) else {
            throw MemoryFailure("The backup key is unavailable. Check Keychain access. Existing snapshots are unchanged.")
        }
        let key = SymmetricKey(size:.bits256)
        let encoded = key.withUnsafeBytes { Data($0).base64EncodedString() }
        try store.set(encoded,account:account)
        guard store.get(account:account) == encoded else { throw MemoryFailure("Could not verify the backup key.") }
        return key
    }

    func backup(_ file:ProjectFile, core:AppCore, enable:Bool = false) throws {
        let memory = try file.read()
        guard memory.enabled else { throw MemoryFailure("Memory disabled.") }
        let key = try Self.key(core.keychain,file:file,create:true)
        try WorkflowRecovery.write(memory,file:file,key:key)
        try file.update { value in
            try value.editWorkflow {
                if enable { $0.backupEnabled = true }
                $0.lastBackup = Date()
                $0.backupProblem = false
            }
        }
    }

    func preview(_ url:URL, file:ProjectFile, core:AppCore) throws -> WorkflowRecovery.Archive {
        guard try file.tokenPreferences().enabled, WorkflowRecovery.list(file).contains(url) else {
            throw MemoryFailure("This snapshot is no longer available.")
        }
        let key = try Self.key(core.keychain,file:file,create:false)
        return try WorkflowRecovery.read(Data(contentsOf:url),project:file.key,key:key)
    }

    func authorizeNotifications() async -> Bool {
        (try? await UNUserNotificationCenter.current().requestAuthorization(options:[.alert,.sound])) == true
    }
    private func notify(_ body:String) async {
        let content = UNMutableNotificationContent()
        content.title = "Udha"
        content.body = body
        try? await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier:UUID().uuidString,content:content,trigger:nil))
    }

    private func tick(_ core:AppCore) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        let paths = (try? Self.paths(core)) ?? []
        reports = reports.filter { paths.contains($0.key) }
        warnings = warnings.filter { paths.contains($0.key) }
        for path in paths {
            guard let file = try? ProjectFile(path), let memory = try? file.read(),
                  memory.enabled, let board = memory.workflow else { continue }
            if board.backupEnabled && Date().timeIntervalSince(board.lastBackup ?? .distantPast) >= 86400 && !board.backupProblem {
                do { try backup(file,core:core) }
                catch { _ = try? file.update { $0.workflow?.backupProblem = true } }
            }
            var notices = Set<String>()
            for item in board.items where item.stage == .active || item.stage == .waiting {
                if let session = item.session, let warning = core.sessionManager.workflowStatus(session) {
                    notices.insert(warning)
                }
            }
            if board.backupProblem { notices.insert("Recovery copy failed") }
            if core.remoteHosts.all.contains(where:{ $0.state != .connected }) { notices.insert("Machine connection needs attention") }
            warnings[path] = notices.sorted()
            let new = notices.subtracting(lastAlert[path] ?? [])
            lastAlert[path] = notices
            if board.schedule.alerts && !new.isEmpty {
                await notify("An assigned session, backup or connection needs attention. Open Workflow to review.")
            }
            if board.schedule.due(Date()) { await refreshBrief(file,core:core,scheduled:true) }
        }
    }

    static func summarize(_ report:LiveReport) -> Source {
        let title = report.source + " · " + report.scope
        guard let page = report.page else {
            return Source(label:title,result:"Source unavailable. No archived results substituted.",failed:true)
        }
        let formatter = ISO8601DateFormatter()
        let threshold = Date().addingTimeInterval(-86400)
        let precise = ISO8601DateFormatter()
        precise.formatOptions = [.withInternetDateTime,.withFractionalSeconds]
        let dates = page.hits.compactMap { hit in
            hit.updated.flatMap { formatter.date(from:$0) ?? precise.date(from:$0) }
        }
        let recent = dates.filter { $0 > threshold }.count
        let timing = dates.count == page.hits.count ? "\(recent) in the last 24 hours" : "Some update times unavailable"
        // Never cache external titles, Slack text or descriptions. Only
        // validated identifier formats can be shown beside aggregate counts.
        let ids = page.hits.compactMap { hit -> String? in
            switch report.source {
            case "Linear": return hit.id.range(of:#"^[A-Z][A-Z0-9]{0,19}-[0-9]+$"#,options:.regularExpression) != nil ? hit.id : nil
            case "GitHub": return hit.id.range(of:#"^[0-9]+$"#,options:.regularExpression) != nil ? "#" + hit.id : nil
            default: return nil
            }
        }.prefix(3)
        return Source(label:title,result:([timing,page.coverage] + ids).joined(separator:" · "),failed:false)
    }

    func refreshBrief(_ file:ProjectFile, core:AppCore, scheduled:Bool = false) async {
        let path = file.path
        guard running.insert(path).inserted else { return }
        defer { running.remove(path) }
        reports[path] = nil
        issues[path] = nil
        do {
            let state = try file.read()
            guard state.enabled else { throw MemoryFailure("Project access disabled.") }
            let settings = state.workflow?.schedule ?? Workflow.Schedule()
            let hints = try settings.hints()
            let allowed = try ConnectionLibrary.load().available(.brain,folder:path)
            let sources = allowed.filter { $0.service == .github || $0.service == .linear || ($0.service == .slack && !$0.allChannels) }
            func check() throws {
                let latest = try file.read()
                guard latest.enabled, !Task.isCancelled,
                      (latest.workflow?.schedule ?? .init()) == settings,
                      !scheduled || settings.enabled,
                      try ConnectionLibrary.load().available(.brain,folder:path) == allowed else {
                    throw MemoryFailure("Access or briefing settings changed. Refresh to check current sources.")
                }
            }
            var results = [Source]()
            for source in sources {
                try check()
                let response = await source.lookup(folder:path,client:.brain,query:"")
                results.append(Self.summarize(response))
            }
            for hint in hints {
                try check()
                do {
                    let report = try await LiveConnection.slackLookup(hint,in:allowed,folder:path,client:.brain,query:"",item:"")
                    results.append(Self.summarize(report))
                } catch {
                    results.append(Source(label:"Slack · " + hint,result:"Channel unavailable or ambiguous. Check workspace and access.",failed:true))
                }
            }
            try check()
            let tasks = try file.read().workflow?.items ?? []
            let sessions = core.stateStore.visible
            let capacity = core.sessionManager.poolOverviews().filter { $0.covers(path) }.flatMap(\.members)
                .compactMap { $0.usage?.usedPercent() }.min()
            let report = Brief(date:Date(),sources:results,review:tasks.filter { $0.stage == .review }.count,
                waiting:tasks.filter { $0.stage == .waiting }.count,
                completed:tasks.filter { $0.verified && Date().timeIntervalSince($0.updated) < 86400 }.count,
                active:sessions.filter { $0.attention() == .working }.count,
                attention:sessions.filter { $0.attention() == .needsYou }.count,
                hosts:core.remoteHosts.connectedHosts.count,
                capacity:capacity.map { max(0,100-$0) })
            if scheduled {
                try file.update { try $0.editWorkflow { $0.schedule.lastRun = report.date } }
                if settings.notify { await notify("Your morning briefing is ready in Workflow.") }
            }
            reports[path] = report
        } catch { issues[path] = (error as? MemoryFailure)?.message ?? "Live check failed. No archived results substituted." }
    }
}
