import Foundation

// Synthetic fixtures only. The live transport and macOS Keychain are never called.
func check(_ condition: @autoclosure () throws -> Bool, _ label: String) throws {
    if try !condition() { fatalError(label) }
}
func rejected(_ action: () throws -> Void) {
    do { try action(); fatalError("Expected refusal") } catch {}
}
let fm = FileManager.default
let root = URL(fileURLWithPath: fm.currentDirectoryPath).appendingPathComponent("build/test-\(UUID())")
try fm.createDirectory(at: root, withIntermediateDirectories: true)
defer { try? fm.removeItem(at: root) }
for folder in ["One","Two"] {
    try fm.createDirectory(at: root.appendingPathComponent(folder), withIntermediateDirectories: true)
}
let one = try ProjectFile(root.path+"/One",root:root)
let two = try ProjectFile(root.path+"/Two",root:root)
try fm.createSymbolicLink(at:root.appendingPathComponent("alias"), withDestinationURL:fm.homeDirectoryForCurrentUser.appendingPathComponent("Library"))
rejected { _ = try ProjectFile(root.path+"/alias",root:root) }
rejected { _ = try ProjectFile(fm.homeDirectoryForCurrentUser.path,root:root) }
for path in ["/fixtures/x/Projects/One", "/fixtures/x/Projects/One/tools", "/fixtures/x/Projects/library/One"] {
    try check(ProjectFile.permits(path,home:"/fixtures/x"), "allowed folder: " + path)
}
for path in ["/fixtures/x", "/fixtures/x/Projects", "/fixtures/x/Library/One", "/fixtures/x/library/One", "/fixtures/y/Work/One", "/fixtures/xy/Work/One"] {
    try check(!ProjectFile.permits(path,home:"/fixtures/x"), "blocked folder: " + path)
}
let session = UUID()
rejected { try one.update { try $0.record("sample",session:session,lesson:false) } }
try one.update {
    $0.enabled = true
    try $0.record("Goal and next step",session:session,lesson:false)
    try $0.record("Always run tests",session:session,lesson:true)
    try $0.record("Always run tests",session:session,lesson:true)
}
try one.update { try $0.milestone("Waiting for a choice", session:session, completed:false) }
try one.update { try $0.milestone("Tests passed", session:session, completed:true) }
let latest = try one.read().checkpoints[session]!.text
try check(latest.contains("Goal and next step") && latest.contains("Tests passed") && !latest.contains("Waiting"),"milestone")
try check(try !two.read().enabled, "folder isolation")
try check(try one.read().checkpoints[UUID()] == nil, "session isolation")
try check(try one.read().lessons.count == 1 && !one.read().markdown.contains("Always"), "approval")
try one.update {
    $0.lessons[0].approved = true
    $0.lessons[0].created = .distantPast
    $0.lessons[0].lastReviewed = Date()
    $0.checkpoints[session]?.date = .distantPast
}
try check(try one.read().reviewDue && one.read().checkpoints.isEmpty, "expiry")
try check(try one.read().markdown.contains("Always") && !one.read().markdown.contains("Goal"), "export")
for sample in ["token=secret","patient ID 23","client_id: 1","xoxb-sample","me@example.org",""] {
    rejected { _ = try ProjectMemory.validated(sample) }
}
rejected { _ = try ProjectLive.github.request(scope:"../owner",item:"4",token:"fake") }
rejected { _ = try ProjectLive.slack.request(scope:"C12345678",item:"&channel=OTHER",token:"fake") }
rejected { _ = try ProjectLive.linear.request(scope:"ABC",item:"1/2",token:"fake") }
let git = try ProjectLive.github.request(scope:"owner/repo",item:"12",token:"fake")
try check(git.url?.absoluteString == "https://api.github.com/repos/owner/repo/issues/12","GitHub")
let linear = try ProjectLive.linear.request(scope:"ABC",item:"12",token:"fake")
try check(linear.httpMethod == "POST" && linear.url?.host == "api.linear.app","Linear")
let slack = try ProjectLive.slack.request(scope:"C12345678",item:"",token:"fake")
try check(slack.url?.path == "/api/conversations.history","Slack")
rejected { _ = try ProjectLive.slack.extract(["ok":false],scope:"C12345678",item:"") }
rejected { _ = try ProjectLive.linear.extract(["data":["issue":["identifier":"OTHER-12"]]],scope:"ABC",item:"12") }
print("Project memory and live request checks passed")

// Simulate real pane redraws without reading transcripts or launching agents.
var tracker = RecoveryTracker()
let instant = Date()
let old = ["› old task", "• Old response", "› secret input still being typed"]
try check(tracker.observe(lines:old,claude:false,busy:false,limited:false) == nil, "ignore old idle output")
let running = ["› Solve LANTERN-742", "• Running git status", "  └ raw command output", "• Working (2s • esc to interrupt)", "› unsent text"]
let first = tracker.observe(lines:running,claude:false,busy:true,limited:false,now:instant)!
try check(first.request == "Solve LANTERN-742" && first.response == nil, "skip output and unfinished input")
let done = ["› Solve LANTERN-742", "• Ran git status", "• LANTERN-742 = 50", "• Worked for 48s", "› Ask Codex to do anything"]
let last = tracker.observe(lines:done,claude:false,busy:false,limited:false,now:instant.addingTimeInterval(2))!
try check(last.response == "LANTERN-742 = 50", "final answer despite debounce")
try check(tracker.observe(lines:done,claude:false,busy:false,limited:false) == nil,"ignore repeat")
var recovery = ProjectMemory()
recovery.enabled = true
try recovery.record("Reviewed goal", session:session, lesson:false)
recovery.saveDraft(last,session:session)
try check(recovery.drafts == nil, "private capture off by default")
recovery.captureRecovery = true
let prior = recovery
recovery.saveDraft(last,session:session)
try check(!prior.sameReview(as:recovery,session:session), "stale review detection")
try check(recovery.reviewText(session).contains("LANTERN-742 = 50") && recovery.checkpoints[session]?.text == "Reviewed goal","draft isolated from MCP")
try check(recovery.reviewText(UUID()).isEmpty && !recovery.markdown.contains("LANTERN"), "no draft leak")
try recovery.record("Reviewed result", session:session, lesson:false)
try check(recovery.drafts?[session] == nil,"replace draft")
var claude = RecoveryTracker()
let prompt = ["❯ Continue task", "⏺ Checking tests", "❯ "]
let start = claude.observe(lines:prompt,claude:true,busy:true,limited:false,now:instant)!
let limit = claude.observe(lines:prompt,claude:true,busy:true,limited:true,now:instant.addingTimeInterval(1))!
try check(limit.status.contains("limit") && limit.response == start.response, "limit before completion")
let end = claude.observe(lines:["❯ Continue task","⏺ ORCHID-91: 43 [50 - 7 = 43]", "❯ suggestion"],claude:true,busy:false,limited:false)!
try check(end.response?.contains("43") == true, "Claude completion")
for raw in ["Bearer abcd","hello@example.org","password=abc123","https://example.org","Read project_context via Udha MCP. Stop"] {
    try check(RecoveryDraft.excerpt(raw,bytes:500) == nil,"redaction")
}
recovery.forget(session)
try check(recovery.reviewText(session).isEmpty,"forget")
let stored = try one.update { value in
    value.captureRecovery = true
    value.saveDraft(RecoveryDraft(request:"Expired",status:"Stopped",date:.distantPast.addingTimeInterval(1)),session:session)
}
try check(stored.drafts?[session] != nil && one.read().drafts?[session] == nil,"draft expiry")
print("Recovery draft and freshness checks passed")

var quota = RecoveryTracker()
_ = quota.observe(lines:prompt,claude:true,busy:true,limited:false)
let blocked = quota.observe(lines:["Usage limit reached"],claude:true,busy:false,limited:true)
try check(blocked?.request == "Continue task" && blocked?.response == "Checking tests","quota banner preserves progress")
try check(quota.observe(lines:["Usage limit reached"],claude:true,busy:false,limited:true) == nil,"quota deduplication")
var quick = RecoveryTracker()
let overlay = ["❯ Triple 14", "⏺ BIRCH-82: 42", "  Teach auto mode about your environment?", "  ❯ 1. Yes", "  enter to confirm · esc to cancel", "❯ suggestion"]
let beforeDialog = RecoveryTracker.beforeSetupDialog(overlay)!
quick.startFresh()
let reply = quick.observe(lines:beforeDialog,claude:true,busy:false,limited:false)!
try check(reply.request == "Triple 14" && reply.response == "BIRCH-82: 42", "short turn underneath setup dialog")
try check(quick.observe(lines:beforeDialog,claude:true,busy:false,limited:false) == nil, "do not repeat prompt")
var restored = RecoveryTracker()
try check(restored.observe(lines:beforeDialog,claude:true,busy:false,limited:false) == nil,"do not capture historical dialog")
try check(RecoveryTracker.beforeSetupDialog(["❯ 1. Yes","enter to confirm"]) == nil,"ignore permission menu")
print("Short-turn and dialog checks passed")

let storage = root.appendingPathComponent("Connections.json")
let slackOne = LiveConnection(service:.slack,scope:"C12345678")
let repo = LiveConnection(service:.github,scope:"example/repo")
var library = ConnectionLibrary(folders:[one.path,two.path],sources:[slackOne,repo])
try check(library.available(.brain,folder:one.path).isEmpty,"default deny")
try library.grant(repo.id,folder:one.path,client:.claude,enabled:true)
try library.grant(slackOne.id,folder:two.path,client:.brain,enabled:true)
try library.persist(to:storage)
let restoredLibrary = try ConnectionLibrary.load(from:storage)
try check(restoredLibrary == library && restoredLibrary.available(.claude,folder:one.path).first?.id == repo.id,"save scoped access")
try check(library.available(.codex,folder:one.path).isEmpty && library.available(.claude,folder:two.path).isEmpty,"separate agents and folders")
try library.grant(repo.id,folder:one.path,client:.claude,enabled:false)
try check(library.available(.claude,folder:one.path).isEmpty,"revoke")
rejected { try library.grant(repo.id,folder:"unknown",client:.brain,enabled:true) }
let slackPage = try slackOne.parse(["ok":true,"has_more":true,"messages":[["ts":"1700000000.123456","text":"Blue Pallet","reply_count":2]]])
try check(slackPage.matching("pallet BLUE").hits.count == 1 && slackPage.coverage.contains("partial"),"partial Slack results")
try check(slackPage.matching("unrelated").hits.isEmpty,"empty search")
rejected { _ = try slackOne.parse(["ok":false,"messages":[]]) }
rejected { _ = try slackOne.parse(["ok":true,"messages":[["ts":"1700000000.123456"]]],item:"1700000000.123457") }
let githubPage = try repo.parse([["number":17,"title":"Merge","pull_request":[:]] as [String:Any]])
try check(githubPage.hits.first?.link == "https://github.com/example/repo/pull/17","PR links")
let linearSource = LiveConnection(service:.linear,scope:"DEV")
let issueData = ["data":["issues":["nodes":[["identifier":"DEV-123","title":"Fix issue"]]]]]
try check(try linearSource.parse(issueData).matching("DEV-123").hits.count == 1,"team search")
rejected { _ = try LiveConnection(service:.linear,scope:"OTHER").parse(issueData) }
let todo = LiveConnection(service:.todoist,scope:"proj")
try check(try todo.parse(["results":[["project_id":"other","content":"hidden"],["project_id":"proj","id":"item","content":"visible"]]]).hits.map(\.title) == ["visible"],"Todoist isolation")
let toggl = LiveConnection(service:.toggl,scope:"41")
try check(try toggl.parse([["project_id":42,"description":"hidden"],["project_id":41,"description":"visible"]]).hits.map(\.title) == ["visible"],"Toggl isolation")
let notion = LiveConnection(service:.notion,scope:String(repeating:"b",count:32))
let block:[String:Any] = ["type":"paragraph","id":"abc","paragraph":["rich_text":[["plain_text":"hello"]]]]
try check(try notion.parse(["results":[block]]).hits.first?.title == "hello","Notion page")
for source in [slackOne,repo,linearSource,todo,toggl,notion] {
    let req = try source.request(token:"fakecredential")
    try check(req.url?.scheme == "https" && req.url?.absoluteString.contains("fakecredential") == false,"credential not in URL")
    rejected { _ = try LiveConnection(service:source.service,scope:"../other?").request(token:"fakecredential") }
}
rejected { _ = try LiveConnection(service:.meetily,scope:"meeting").request(token:"fake") }
print("Shared access, revocation, result filtering and request checks passed")

let notes = root.appendingPathComponent("Notes")
try fm.createDirectory(at:notes,withIntermediateDirectories:true)
let reviewed = try two.update { memory in
    memory.enabled = true
    memory.mirror = .init(directory:notes.path)
    try memory.record("Always run unit tests",session:session,lesson:true)
    try memory.record("always RUN unit tests!",session:session,lesson:true)
    try memory.record("Never run unit tests",session:session,lesson:true)
    try memory.record("Internal checkpoint",session:session,lesson:false)
    try memory.approve(memory.lessons[0].id,true)
}
let note = notes.appendingPathComponent("Udha Lessons " + two.key.prefix(12) + ".md")
try check(reviewed.lessons.count == 2 && reviewed.lessons[0].repeats == 1,"recurrence")
try check(reviewed.warnings(for:reviewed.lessons[0]).count == 2,"conflict warning")
rejected { try two.update { try $0.approve(reviewed.lessons[1].id,true) } }
try check(try String(contentsOf:note,encoding:.utf8) == "# Approved project lessons\n\n- Always run unit tests","approved-only sync")
let rated = try two.update {
    $0.rate(reviewed.lessons[0].id,helpful:true)
    $0.rate(reviewed.lessons[0].id,helpful:false)
}
try check(rated.lessons[0].helpful == 1 && rated.lessons[0].missed == 1,"feedback")
try two.update { $0.lessons[0].lastReviewed = .distantPast }
try check(try two.read().sharedLessons.isEmpty && !String(contentsOf:note,encoding:.utf8).contains("Always"),"stale pause")
try two.update { try $0.approve(reviewed.lessons[0].id,true) }
try "User edit".write(to:note,atomically:true,encoding:.utf8)
let paused = try two.update { try $0.approve(reviewed.lessons[0].id,false) }
try check(try paused.mirror?.problem != nil && String(contentsOf:note,encoding:.utf8) == "User edit","preserve edits")
var limitMemory = reviewed
rejected { _ = try limitMemory.automaticCheckpoint(session) }
limitMemory.autoSwitch = true
try check(try limitMemory.automaticCheckpoint(session) == "Internal checkpoint","fresh automatic switch")
rejected { _ = try limitMemory.automaticCheckpoint(session,now:Date().addingTimeInterval(1801)) }
try limitMemory.milestone("Finished",session:session,completed:true)
rejected { _ = try limitMemory.automaticCheckpoint(session) }
try check(ProjectMemory.codexLimit(["■ You’ve hit your usage limit. Upgrade to continue."]),"limit")
try check(!ProjectMemory.codexLimit(["› You've hit your usage limit. Upgrade","• You’ve hit your usage limit. Upgrade"]),"quoted banner")
let restrictedTeam = LiveConnection(service:.linear,scope:"ABC",existing:.restrictedLinear)
for item in ["","123"] {
    let request = try restrictedTeam.request(token:"fixture",item:item)
    let body = String(decoding:request.httpBody!,as:UTF8.self)
    try check(!body.contains("title") && !body.contains("url") && !body.contains("description"),"minimal Linear request")
}
let isolated = try restrictedTeam.parse(["data":["issue":["identifier":"ABC-123","state":["type":"started"],"title":"hidden","url":"https://linear.app/hidden"]]],item:"123")
try check(isolated.hits[0].title == "ABC-123" && isolated.hits[0].detail == "started" && isolated.hits[0].link == nil,"minimal Linear result")
print("Lesson review, sync protection, handoff eligibility and restricted Linear passed")

import SQLite3

// No calls to a provider. Test the same serializer, numerical SQLite query,
// status snapshot reader and local Git check as the app.
try check(TokenMode.automatic.resolve("quick status") == .economy, "routine automation")
try check(TokenMode.automatic.resolve("debug security migration") == .deep, "complex automation")
try check(TokenMode.automatic.resolve("") == .balanced, "balanced fallback")
try check(TokenMode.balanced.resolve("debug crash") == .balanced, "manual override")
var prefs = ProjectMemory()
prefs.enabled = true
let fixtureNotes: [ProjectMemory.Lesson] = [
    .init(text:"Always verify permissions",approved:true,alwaysInclude:true),
    .init(text:"SQLite example one",approved:true,helpful:2),
    .init(text:"SQLite example two",approved:true,missed:1),
    .init(text:"unrelated guidance",approved:true),
    .init(text:"SQLite unapproved"),
    .init(text:"SQLite stale",created:Date().addingTimeInterval(-100*86400),approved:true,alwaysInclude:true)
]
prefs.lessons = fixtureNotes
let ranked = prefs.rankedLessons(topic:"sqlite")
try check(ranked.pinned == ["Always verify permissions"] && ranked.ranked == ["SQLite example one","SQLite example two"], "pin / rating / review")
try prefs.approve(fixtureNotes[0].id,false)
try check(prefs.rankedLessons(topic:"sqlite").pinned.isEmpty, "revoke pinned")
try check(try ProjectMemory.checkpointText(["text":"task","files":"A.swift","checks":"suite passed","next":"ship"]).contains("Next step — ship"), "structured checkpoint")
rejected { _ = try ProjectMemory.checkpointText(["text":"task","checks":"password=secret"]) }
rejected { _ = try ProjectMemory.checkpointText(["text":"task","next":String(repeating:"🍂",count:700)]) }
let rows = (0..<30).map { ["id":String($0),"title":String(repeating:"sample ",count:80),"link":"https://example.com/\($0)"] }
let payload: [String:Any] = ["hits":[rows[0]] + rows, "coverage":"Partial sample"]
for mode in [TokenMode.economy,.balanced,.deep] {
    let first = try TokenPage([:],mode:mode).live(payload)
    let shown = first["hits"] as! [[String:Any]]
    try check(shown.count == mode.results && first["nextOffset"] as? Int == mode.results && first["matchesInWindow"] as? Int == 30,"mode and dedup")
    try check(first["coverage"] as? String == "Partial sample" && shown[0]["link"] as? String == rows[0]["link"],"links and coverage preserved")
    let second = try TokenPage(["offset":mode.results],mode:mode).live(payload)
    try check((second["hits"] as! [[String:Any]])[0]["id"] as? String == String(mode.results),"next page")
}
let full = try TokenPage(["expand":true],mode:.economy).live(payload)
try check((full["hits"] as! [[String:Any]])[0]["title"] as? String == rows[0]["title"], "full excerpt")
let legacy = try TokenPage([:],mode:.balanced).live(["messages":rows,"more":true])
try check((legacy["messages"] as! [[String:Any]]).count == 3 && legacy["more"] as? Bool == true,"legacy Slack boundary")
rejected { _ = try TokenPage(["offset":-1],mode:.balanced) }
rejected { _ = try TokenPage(["offset":100],mode:.deep) }
let safeReport = try TokenPage(["expand":true],mode:.deep).live(["hits":[["title":"Slack message","detail":"2 replies","id":"42"]]])
try check((safeReport["hits"] as! [[String:Any]])[0]["title"] as? String == "Slack message","expansion cannot unmask text")
let short = try TokenPage([:],mode:.balanced).live(payload)
var counters = TokenStats()
counters.measure("Codex", mode:.balanced, before:["hits":Array(rows.prefix(20))], after:short)
counters.sample("Claude",total:700)
counters.sample("Claude",total:800)
counters.sample("Claude",total:800)
try check(counters.readings["Claude"]?.baseline == 700 && counters.readings["Claude"]?.latest == 800,"baseline idempotent")
counters.sample("Claude",total:100)
try check(counters.readings["Claude"]?.baseline == 100,"lower totals reset comparison")
try counters.save(one)
let savedStats = try TokenStats.load(one)
let measured = savedStats.agents["Codex"]!
try check(measured.calls == 1 && measured.sent < measured.before, "smaller live payload")
let serializedStats = try String(contentsOf:TokenStats.url(for:one),encoding:.utf8)
try check(!serializedStats.contains("sample") && !serializedStats.contains("example.com") && !serializedStats.contains(root.path),"numeric stats privacy")
try check(try TokenStats.load(two).agents.isEmpty,"per-project isolation")
print("Token Saver policy passed. Synthetic response bytes \(measured.before) to \(measured.sent)")

let meter = TokenMeter(codexHome:root,statusFile:{ root.appendingPathComponent($0.uuidString.lowercased()+".status.json") })
let ids = [UUID(),UUID(),UUID(),UUID()]
try check(meter.read(folder:one.path,sessions:ids).codex == nil,"missing provider")
var db: OpaquePointer?
try check(sqlite3_open(root.appendingPathComponent("state_5.sqlite").path,&db) == SQLITE_OK,"fixture database")
let statements = """
CREATE TABLE threads (cwd TEXT, tokens_used INTEGER);
INSERT INTO threads VALUES ('sample',81),('sample',9),('sample/child',11),('other',54321),('sample',-5);
"""
try check(sqlite3_exec(db,statements,nil,nil,nil) == SQLITE_OK,"fixture counters")
sqlite3_close(db)
try check(meter.read(folder:"sample",sessions:[]).codex == 90, "exact folder")
try check(meter.read(folder:"' or 1=1 --",sessions:[]).codex == nil, "bound parameter")
for (i,id) in ids.enumerated() {
    let object: [String:Any] = ["session_id":i < 2 ? "resumed" : "other\(i)", "cwd": i == 3 ? two.path : one.path,
        "context_window":["total_input_tokens":100+i,"total_output_tokens":10]]
    try JSONSerialization.data(withJSONObject:object).write(to:root.appendingPathComponent(id.uuidString.lowercased()+".status.json"))
}
try check(meter.read(folder:one.path,sessions:ids).claude == 223,"resumed sessions counted once and wrong cwd excluded")
try Data().write(to:root.appendingPathComponent("state_99.sqlite"))
try check(meter.read(folder:"sample",sessions:[]).codex == nil,"unknown schema")
try check(TokenMeter.gitChanges(one.path) == nil, "no ancestor repo")
let gitFixture = Process()
gitFixture.executableURL = URL(fileURLWithPath:"/usr/bin/git")
gitFixture.arguments = ["init","-q",one.path]
try gitFixture.run()
gitFixture.waitUntilExit()
try check(TokenMeter.gitChanges(one.path) == 0,"clean fixture")
try Data().write(to:URL(fileURLWithPath:one.path).appendingPathComponent("new file"))
try check(TokenMeter.gitChanges(one.path) == 1,"local Git count")
print("Provider metadata, baseline, privacy, schema fallback and Git checks passed")
let priorities = LivePage(hits:[LiveHit(id:"23",title:"refer to 42"),LiveHit(id:"42",title:"target")],coverage:"window")
try check(priorities.matching("42").hits.first?.id == "42" && priorities.matching("").hits.first?.id == "23","exact identifiers and source order")
rejected { _ = try ProjectMemory.validated(ProjectMemory.handoffTemplate) }

import CryptoKit

// Only synthetic tasks, disposable on-disk stores and random in-memory keys.
do {
    let agent = UUID(), reviewer = UUID(), next = UUID()
    var board = Workflow()
    let ticket = Workflow.Item(reference:"ABC-42",goal:"Update sqlite migration",acceptance:"Check schema and rollback",
                               slack:"C12345678/1711111111.000001",pullRequest:"example/project#3",owner:.claude)
    try board.add(ticket)
    rejected { try board.add(ticket) }
    for bad in ["https://example.com","ABC-0","abc-2","ABC-1\n","token=unsafe"] {
        var copy = ticket
        copy.reference = bad
        rejected { try board.add(copy) }
    }
    try board.assign(ticket.id,session:agent,provider:.claude,mode:.deep,tokens:100,branch:"demo")
    rejected { try board.assign(ticket.id,session:agent,provider:.claude,mode:.deep,tokens:105,branch:nil) }
    board.items[0].reviewer = reviewer
    board.event(session:reviewer,summary:"Looks fine",completed:true)
    try check(board.items[0].reviewerFinished && board.items[0].stage == .active, "review cannot verify or complete")
    board.event(session:UUID(),summary:"Other session",completed:true)
    try check(board.items[0].stage == .active, "unassigned session")
    try board.items[0].checkpoint(text:"Changes",fields:["status":"completed","files":"Demo.swift","blockers":"Need decision"])
    board.event(session:agent,summary:"Done",completed:true)
    try check(board.items[0].stage == .waiting, "completion cannot bypass blocker")
    rejected { try board.items[0].markVerified(tokens:110) }
    try board.items[0].checkpoint(text:"Resolved",fields:["status":"completed","checks":"suite passed"])
    try check(board.items[0].stage == .review && board.items[0].brief.contains("example/project#3"),"owner completion requests review")
    rejected { try board.items[0].markVerified(tokens:110) }
    var first = board.items[0]
    first.setChecks(.pass)
    try first.markVerified(tokens:125)
    try check(Workflow.Quality(items:[first]).firstPass == 1 && first.tokenDelta == 25,"verified measured sample")
    board.items[0].setChecks(.fail)
    rejected { try board.items[0].markVerified(tokens:130) }
    board.items[0].setChecks(.pass)
    try board.items[0].markVerified(tokens:135)
    try check(Workflow.Quality(items:board.items).firstPass == 0,"failed check disqualifies first pass")
    board.items[0].corrected(missed:true)
    board.handoff(agent,to:next)
    try check(board.items[0].owner == .codex && board.items[0].pendingResume, "transfer pending")
    board.event(session:next,summary:"Reported",completed:true)
    board.event(session:next,summary:"Reported",completed:true)
    board.items[0].setChecks(.waived)
    try board.items[0].markVerified(tokens:160)
    let quality = Workflow.Quality(items:board.items)
    try check(quality.corrections == 1 && quality.missed == 1 && quality.averageTokens == nil && board.items[0].resumed == 1,"handoff and corrections")
    let probes = TokenMode.allCases.map(Workflow.probe)
    try check(probes[1].passed < probes[2].passed && probes[2].passed < probes[3].passed &&
              probes[3].passed == probes[3].total && probes[1].bytes < probes[3].bytes,"synthetic recall comparison")
    var reminder = Workflow.Schedule()
    var clock = Calendar(identifier:.gregorian)
    clock.timeZone = TimeZone(secondsFromGMT:0)!
    let now = Date(timeIntervalSince1970:86400*21000+8*3600)
    try check(!reminder.due(now,calendar:clock),"scheduling disabled")
    reminder.enabled = true
    try check(!reminder.due(now.addingTimeInterval(-60),calendar:clock) && reminder.due(now,calendar:clock),"daily start")
    reminder.lastRun = now
    try check(!reminder.due(now.addingTimeInterval(600),calendar:clock) && reminder.due(now.addingTimeInterval(86400),calendar:clock),"once a day")
    reminder.channels = "Workspace:#example, C12345678, Workspace:#example"
    try check(try reminder.hints() == ["Workspace:#example","C12345678"],"explicit channels")
    for hint in ["*","Workspace:*","#bad name","https://example.org","D12345678"] {
        reminder.channels = hint
        rejected { _ = try reminder.hints() }
    }
    print("Task verification, corrections, owner isolation, retrieval and daily scheduling passed")

    var m = ProjectMemory()
    rejected { try m.editWorkflow { $0 = board } }
    m.enabled = true
    m.tokenMode = .balanced
    m.allowCheckpointTools = true
    m.autoSwitch = true
    m.scopes["sample"] = "hidden-scope"
    try m.record("Always test sqlite rollback",session:agent,lesson:true)
    try m.approve(m.lessons[0].id,true)
    try m.record("Always test sqlite rollback",session:agent,lesson:true)
    try m.record("Pending suggestion",session:agent,lesson:true)
    try check(m.lessons[0].repeatsAfterApproval == 1 && !m.warnings(for:m.lessons[0]).isEmpty,"recurrence after approval")
    m.lessons.append(.init(text:"Expired",created:.distantPast,approved:true))
    m.checkpoints[agent] = .init(text:"Reviewed checkpoint",finished:false)
    m.checkpoints[reviewer] = .init(text:"Completed checkpoint",finished:true)
    m.checkpoints[next] = .init(text:"Request: terminal excerpt",finished:false)
    try m.editWorkflow { w in
        w.access = .independent
        w.schedule.enabled = true
        w.backupEnabled = true
        try w.add(ticket)
        try w.assign(ticket.id,session:agent,provider:.claude,mode:.deep,tokens:11,branch:"hidden-branch")
        w.items[0].lastUpdate = "hidden-agent-update"
        w.items.append(.init(reference:"",goal:"Closed item",acceptance:"Done",owner:.claude,stage:.verified))
    }
    let key = SymmetricKey(size:.bits256)
    let data = try WorkflowRecovery.seal(m,project:one.key,key:key)
    try check(data.range(of:Data(ticket.goal.utf8)) == nil,"encrypted data")
    rejected { _ = try WorkflowRecovery.read(data,project:two.key,key:key) }
    rejected { _ = try WorkflowRecovery.read(data,project:one.key,key:SymmetricKey(size:.bits256)) }
    var tampered = data
    tampered[18] ^= 1
    rejected { _ = try WorkflowRecovery.read(tampered,project:one.key,key:key) }
    let archive = try WorkflowRecovery.read(data,project:one.key,key:key)
    try check(archive.lessons == ["Always test sqlite rollback"] && archive.notes == ["Reviewed checkpoint"],"approved and current content only")
    let contents = String(decoding:try JSONEncoder().encode(archive),as:UTF8.self)
    try check(archive.tasks.count == 1 && !contents.contains("hidden-") && !contents.contains(agent.uuidString),"backup allowlist")
    var dest = ProjectMemory()
    rejected { try WorkflowRecovery.restore(archive,into:&dest) }
    dest.enabled = true
    try WorkflowRecovery.restore(archive,into:&dest)
    try WorkflowRecovery.restore(archive,into:&dest)
    try check(dest.workflow?.items.count == 1 && dest.workflow?.items.first?.session == nil && dest.workflow?.items.first?.id == ticket.id &&
              dest.sharedLessons.isEmpty && dest.lessons.count == 1 && dest.tokenMode == .balanced &&
              dest.workflow?.access == nil && dest.workflow?.schedule.enabled == false && dest.autoSwitch != true &&
              dest.checkpoints.isEmpty && dest.allowCheckpointTools != true && dest.scopes.isEmpty,"idempotent unprivileged restore")
    for i in 0..<9 { try WorkflowRecovery.write(m,file:one,key:key,now:now.addingTimeInterval(Double(i))) }
    let copies = WorkflowRecovery.list(one)
    try check(copies.count == 7 && WorkflowRecovery.list(two).isEmpty,"private retention")
    try check((try fm.attributesOfItem(atPath:copies[0].path)[.posixPermissions] as? NSNumber)?.intValue == 0o600,"private backup")
    var snapshots = 0
    try one.update { $0 = m }
    ProjectFile.beforeMajorChange = { _,old in
        try check(old.workflow?.items.count == 2,"snapshot is before change")
        snapshots += 1
    }
    try one.update { $0.workflow?.items.removeLast() }
    try check(snapshots == 1,"major change protection")
    ProjectFile.beforeMajorChange = { _,_ in throw MemoryFailure("Simulated disk error") }
    rejected { try one.update { $0.checkpoints[UUID()] = .init(text:"Transfer",incoming:true) } }
    try one.update { $0.workflow?.access = nil }
    try check(try one.read().workflow?.backupProblem == true,"failed backup cannot block revocation")
    try one.update { $0.enabled = false }
    let off = try one.read()
    try check(off.workflow?.schedule.enabled == false && off.workflow?.backupEnabled == false,"disable scheduled work")
    ProjectFile.beforeMajorChange = nil
    print("Encrypted snapshots, retention, authentication, safe restore, recurrence and recovery failure checks passed")
}
