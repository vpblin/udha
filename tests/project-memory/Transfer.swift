import Foundation

// Exercise the production transfer coordinator without starting, killing or
// logging in to an actual agent. All paths are temporary test directories.
let fixture = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("build/transfer-\(UUID())")
struct ProjectFile {
    let underlying: FixtureStore
    var path: String { underlying.path }
    var key: String { underlying.key }
    var url: URL { underlying.url }
    init(_ path: String) throws { underlying = try FixtureStore(path, root: fixture) }
    func read() throws -> ProjectMemory { try underlying.read() }
    @discardableResult func update(_ body: (inout ProjectMemory) throws -> Void) throws -> ProjectMemory { try underlying.update(body) }
}
enum Tool: String { case claude, codex }
enum State { case idle, completed, exited, errored, crashed, needsInput, working }
struct SessionConfig {
    var id = UUID()
    var label: String
    var directory: String
    var command: String
    var args: [String]
    var tool: Tool? { Tool(rawValue: command) }
    var enabled = true
    var folderID: UUID?
    var state = State.idle
    var hostName: String?
}
typealias SessionSnapshot = SessionConfig
final class TmuxSession {
    static var loginPath = ""
    var running = true
    func isAlive() -> Bool { running }
    func kill() { running = false }
}
enum AttentionAgent {
    static func mailbox(_ id: UUID) -> URL { fixture }
    static func arguments(for tool: Tool?, sessionID: UUID) throws -> [String] { [] }
}
extension LiveConnection {
    static func slackLookup(_ hint:String, in allowed:[LiveConnection],folder:String,client:LiveClient,query:String,item:String) async throws -> LiveReport { fatalError() }
    func lookup(folder:String,client:LiveClient,query:String,item:String) async -> LiveReport { fatalError() }
}
extension ProjectLive {
    func fetch(_ file: ProjectFile, item: String) async throws -> [String:Any] { fatalError() }
}
extension Workflow {
    static func carriedPermissions(_ args: [String], from source: Tool?) throws -> [String] {
        if args == ["custom"] { throw MemoryFailure("custom") }
        return ["carried"]
    }
}
final class SessionManager {
    var taskModes: [UUID:TokenMode] = [:]
    var sessions: [SessionConfig] = []
    var all: [SessionConfig] { sessions }
    var stateStore: SessionManager { self }
    var config: SessionManager { self }
    var terminal = TmuxSession()
    var fail = false
    func session(for id: UUID) -> TmuxSession? { terminal }
    func snapshot(id: UUID) -> SessionConfig? { sessions.first { $0.id == id } }
    func mutate(_ body: (SessionManager) -> Void) { body(self) }
    func spawn(sessionConfig: SessionConfig, continuation: Bool) throws -> UUID {
        precondition(continuation && !terminal.running && sessionConfig.args == ["carried"])
        if fail { throw MemoryFailure("Simulated failure") }
        return sessionConfig.id
    }
}
@main struct TransferTest {
    static func main() async throws {
        let fm = FileManager.default
        try fm.createDirectory(at: fixture, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: fixture) }
        let project = try ProjectFile(fixture.path)
        try project.update { $0.enabled = true }
        for command in ["claude","codex"] {
            let host = SessionManager()
            let source = SessionConfig(label: "Example", directory: fixture.path, command:command,args:[])
            host.sessions = [source]
            let marker = fixture.appendingPathComponent("project.enabled")
            try Data([1]).write(to: marker)
            let request: [String:Any] = ["createdAt":Date().timeIntervalSince1970,"text":"synthetic"]
            try project.update { $0.allowCheckpointTools = true; $0.captureRecovery = true }
            let accepted = await host.projectReply(source,"project_checkpoint",request)
            precondition(accepted["ok"] as? Bool == true)
            for status in ["active","completed","waiting"] {
                var progress = request
                progress["status"] = status
                let result = await host.projectReply(source,"project_checkpoint",progress)
                let savedStatus = try project.read().checkpoints[source.id]?.finished
                precondition(result["ok"] as? Bool == true && savedStatus == (status != "active"))
            }
            try project.update { project in
                project.saveDraft(RecoveryDraft(request:"local only",status:"private",date:Date()),session:source.id)
            }
            let context = await host.projectReply(source,"project_context",request)
            precondition(context["checkpoint"] as? String == "synthetic")
            var keywords = request
            keywords["topic"] = "debug security issue"
            let deep = await host.projectReply(source,"project_context",keywords)
            precondition(deep["mode"] as? String == "Deep" && !deep.description.contains("local only"))
            try project.update { $0.tokenMode = .economy }
            let fixed = await host.projectReply(source,"project_context",keywords)
            precondition(fixed["mode"] as? String == "Economy")
            var blocked = request
            blocked["files"] = "Example.swift"
            blocked["checks"] = "Suite passed"
            blocked["blockers"] = "Awaiting approval"
            blocked["status"] = "active"
            let savedNote = await host.projectReply(source,"project_checkpoint",blocked)
            let note = try project.read().checkpoints[source.id]
            precondition(savedNote["ok"] as? Bool == true && note?.finished == true && note?.text.contains("Example.swift") == true)
            blocked["checks"] = "password=secret"
            let refusedNote = await host.projectReply(source,"project_checkpoint",blocked)
            precondition(refusedNote["ok"] as? Bool == false)
            let afterFailure = try project.read().checkpoints[source.id]
            precondition(afterFailure == note)
            try project.update { $0.tokenMode = .automatic }
            try project.update { $0.allowCheckpointTools = false }
            for tool in ["project_context","project_checkpoint"] {
                let denied = await host.projectReply(source,tool,request)
                precondition(denied["ok"] as? Bool == false)
            }
            try Data().write(to: marker)
            let normal = await host.projectReply(source,"project_context",request)
            precondition(normal["ok"] as? Bool == true)
            TmuxSession.loginPath = ""
            func refuse() {
                do { _ = try host.transfer(source,text:"Test checkpoint"); fatalError("Allowed unsafe handoff") } catch {}
                precondition(host.terminal.running)
            }
            refuse()
            TmuxSession.loginPath = fixture.path
            for name in ["claude","codex","python3"] {
                try fm.createSymbolicLink(at:fixture.appendingPathComponent(name),withDestinationURL:URL(fileURLWithPath:"/usr/bin/true"))
            }
            host.sessions[0].state = .working
            refuse()
            host.sessions[0].state = .idle
            var other = source; other.id = UUID()
            host.sessions.append(other)
            refuse()
            host.sessions.removeLast()
            host.fail = true
            do { _ = try host.transfer(source,text:"Saved"); fatalError() } catch {}
            precondition(host.sessions.count == 1 && host.sessions[0].enabled)
            let saved = try project.read().checkpoints[source.id]?.text
            precondition(saved == "Saved")
            host.fail = false
            host.terminal.running = true
            let id = try host.transfer(source,text:"Reviewed")
            let transferred = try project.read().checkpoints[id]?.text
            precondition(host.sessions.last?.command == (command == "claude" ? "codex" : "claude"))
            precondition(transferred == "Reviewed" && !host.sessions[0].enabled)
            let auto = SessionManager()
            auto.sessions = [source]
            try project.update { p in
                p.workflow = Workflow()
                let task = Workflow.Item(reference:"ABC-12",goal:"Check fixture",acceptance:"All checks pass",owner:command == "claude" ? .claude : .codex)
                try p.editWorkflow { w in
                    w.access = .developer
                    try w.add(task)
                    try w.assign(task.id,session:source.id,provider:task.owner,mode:.balanced,tokens:123,branch:nil,launchAccess:.observer)
                    w.items[0].reviewer = other.id
                }
                p.autoSwitch = true
                p.lastSwitch = nil
                try p.record("Safe checkpoint",session:source.id,lesson:false)
                p.saveDraft(RecoveryDraft(request:"never sent",status:"paused",date:Date().addingTimeInterval(1)),session:source.id)
            }
            let review = await auto.projectReply(other,"project_context",request)
            precondition(review["workflow"] as? String == Workflow.Access.observer.guidance && review["task"] != nil)
            for tool in ["project_checkpoint","project_suggest"] {
                let blocked = await auto.projectReply(other,tool,request)
                precondition(blocked["ok"] as? Bool == false)
            }
            var outsider = other
            outsider.id = UUID()
            let unrelated = await auto.projectReply(outsider,"project_context",request)
            precondition(unrelated["task"] == nil)
            let target = try auto.switchAtLimit(source)
            let after = try project.read()
            precondition(after.checkpoints[target]?.incoming == true)
            precondition(after.checkpoints[target]?.text == "Safe checkpoint" && after.drafts?[source.id]?.request == "never sent")
            do { _ = try after.automaticCheckpoint(target,now:Date().addingTimeInterval(720)); fatalError("switch loop") } catch {}
            precondition(!auto.terminal.running && auto.sessions.last?.command != command)
            precondition(after.workflow?.items.first?.session == target && after.workflow?.items.first?.transfers == 1)
            let transferredContext = await auto.projectReply(auto.sessions.last!,"project_context",request)
            precondition(after.workflow?.effectiveAccess(for:target) == .observer)
            precondition(transferredContext["workflow"] as? String == Workflow.Access.observer.guidance)
            precondition((transferredContext["task"] as? String)?.contains("All checks pass") == true)
            var progress = request
            progress["status"] = "completed"
            progress["files"] = "Fixture.swift"
            let milestone = await auto.projectReply(auto.sessions.last!,"project_checkpoint",progress)
            let updated = try project.read().workflow!.items[0]
            precondition(milestone["ok"] as? Bool == true && updated.resumed == 1 && updated.stage == .review && updated.changedFiles == "Fixture.swift")
            for name in ["claude","codex","python3"] { try fm.removeItem(at:fixture.appendingPathComponent(name)) }
        }
        print("Transfer checks passed in both directions")
    }
}
