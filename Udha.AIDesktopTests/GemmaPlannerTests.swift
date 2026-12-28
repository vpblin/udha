import Foundation
import Testing
@testable import Udha_AIDesktop

@MainActor
struct GemmaPlannerTests {
    private static let utc: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()

    private func at(_ iso: String) -> Date { ISO8601DateFormatter().date(from: iso)! }

    // MARK: - Slack window

    @Test func slackWindowIsTheLastDayOrSinceFridayOnMondays() {
        #expect(GemmaPlanner.windowStart(now: at("2026-12-01T09:00:00Z"), calendar: Self.utc) == at("2026-11-30T09:00:00Z"))
        #expect(GemmaPlanner.windowStart(now: at("2026-11-30T09:00:00Z"), calendar: Self.utc) == at("2026-11-27T00:00:00Z"))
        #expect(GemmaPlanner.windowStart(now: at("2026-11-29T12:00:00Z"), calendar: Self.utc) == at("2026-11-28T12:00:00Z"))
    }

    // MARK: - Slack text

    @Test func slackMarkupBecomesReadable() {
        let raw = "<@U1> please check <https://x.example/doc|the doc> in <#C2|eng> and <https://y.example>; <@U9> too"
        #expect(SlackDigest.readable(raw, names: ["U1": "Ann"])
                == "@Ann please check the doc in #eng and https://y.example; @U9 too")
    }

    @Test func sectionsArePackedIntoBatchesInOrder() {
        #expect(GemmaPlanner.chunks(["aaaa", "bbb", "cc"], limit: 7) == ["aaaa", "bbb\n\ncc"])
        #expect(GemmaPlanner.chunks([String(repeating: "x", count: 10)], limit: 7) == ["xxxxxxx"])
        #expect(GemmaPlanner.chunks([], limit: 7) == [])
    }

    // MARK: - Linear

    @Test func linearIssuesAreReadFromTheReply() throws {
        let json = """
        {"data":{"viewer":{"assignedIssues":{"nodes":[
          {"identifier":"DEMO-1","title":"Fix login","url":"https://linear.app/t/issue/DEMO-1","priorityLabel":"High",
           "dueDate":"2026-12-03","state":{"name":"In Progress","type":"started"},"team":{"key":"ABC"},"project":{"name":"V1"}},
          {"identifier":"DEMO-2","title":"Write docs","url":"https://linear.app/t/issue/DEMO-2","priorityLabel":"No priority",
           "dueDate":null,"state":{"name":"Todo","type":"unstarted"},"team":{"key":"ABC"},"project":null}
        ]}}}}
        """
        let issues = try LinearClient.issues(from: Data(json.utf8))
        #expect(issues.map(\.line) == [
            "DEMO-1 · Fix login · In Progress · High · due 2026-12-03 · V1",
            "DEMO-2 · Write docs · Todo · No priority",
        ])
    }

    /// Linear keeps a "blocks" link after the blocker is done, so only a
    /// blocker that isn't done or canceled blocks; related links never do.
    @Test func onlyOpenBlockersBlockAnIssue() throws {
        func relation(_ type: String, _ id: String, _ state: String) -> String {
            #"{"type":"\#(type)","issue":{"identifier":"\#(id)","state":{"type":"\#(state)"}}}"#
        }
        let relations = [relation("blocks", "DEMO-13", "unstarted"), relation("blocks", "DEMO-14", "completed"),
                         relation("blocks", "DEMO-15", "canceled"), relation("related", "DEMO-16", "started")]
        let json = """
        {"data":{"viewer":{"assignedIssues":{"nodes":[
          {"identifier":"DEMO-12","title":"Sort the shelf","url":"https://linear.app/t/issue/DEMO-12",
           "priorityLabel":"Medium","dueDate":null,"state":{"name":"Todo","type":"unstarted"},"team":{"key":"ABC"},
           "project":null,"inverseRelations":{"nodes":[\(relations.joined(separator: ","))]}},
          {"identifier":"DEMO-14","title":"Paint the door","url":"https://linear.app/t/issue/DEMO-14",
           "priorityLabel":"High","dueDate":null,"state":{"name":"In Progress","type":"started"},"team":{"key":"ABC"},
           "project":null,"inverseRelations":{"nodes":[\(relation("related", "DEMO-12", "unstarted"))]}}
        ]}}}}
        """
        let issues = try LinearClient.issues(from: Data(json.utf8))
        #expect(issues.map(\.blockedBy) == [["DEMO-13"], []])
        #expect(issues[0].line == "DEMO-12 · Sort the shelf · Todo · Medium · blocked by DEMO-13")
    }

    @Test func linearErrorsAreReported() {
        let json = #"{"errors":[{"message":"Authentication required, not authenticated"}]}"#
        #expect(throws: LinearError.api("Authentication required, not authenticated")) {
            try LinearClient.issues(from: Data(json.utf8))
        }
    }

    // MARK: - The model's reply

    @Test func onlyUsableTasksFromTheReplyReachTheReview() throws {
        let reply = """
        {"tasks":[
          {"title":" Review the PR ","client":"Acme","day":"2026-12-01"},
          {"title":"Out of the period","client":"","day":"2026-12-09"},
          {"title":"   ","client":"","day":"2026-12-01"},
          {"title":"\(String(repeating: "t", count: 300))","client":"","day":"2026-12-02"}
        ]}
        """
        let tasks = try GemmaPlanner.tasks(fromReply: reply, allowedDays: ["2026-12-01", "2026-12-02"])
        #expect(tasks.map(\.title) == ["Review the PR", String(repeating: "t", count: 250)])
        #expect(tasks.map(\.client) == ["Acme", ""])
        #expect(tasks.map(\.day) == ["2026-12-01", "2026-12-02"])
    }

    @Test func aReplyWithoutTasksIsAnError() {
        #expect(throws: (any Error).self) {
            try GemmaPlanner.tasks(fromReply: "Here is your plan: do things.", allowedDays: ["2026-12-01"])
        }
    }

    // MARK: - The plan prompt

    @Test func thePlanPromptCarriesWhatWasGatheredAndNothingEmpty() {
        let prompt = GemmaPlanner.planPrompt(
            days: ["2026-12-01", "2026-12-02"], rules: "Finish before starting.", notes: "",
            openTasks: [], slack: "## #eng\nAnn: can you review DEMO-1 today?",
            linear: ["DEMO-1 · Fix login · In Progress · High"], files: [])
        #expect(prompt.contains("2026-12-01") && prompt.contains("2026-12-02"))
        #expect(prompt.contains("Finish before starting."))
        #expect(prompt.contains("Ann: can you review DEMO-1 today?"))
        #expect(prompt.contains("DEMO-1 · Fix login"))
        #expect(!prompt.contains("Your files"))
        #expect(!prompt.contains("Notes for this plan"))
    }

    // MARK: - A realistic day

    private func reply(_ tasks: [(String, String)]) -> String {
        let items = tasks.map { #"{"title":"\#($0.0)","client":"","day":"\#($0.1)"}"# }
        return #"{"tasks":["# + items.joined(separator: ",") + "]}"
    }

    /// A day takes no more than its room left (8 when not given); the
    /// model's order is its priority, so the first ones are kept.
    @Test func eachDayTakesNoMoreThanItsRoomLeft() throws {
        let a = "2026-12-02", b = "2026-12-03"
        let tasks = (1...6).map { ("A\($0)", a) } + (1...10).map { ("B\($0)", b) }
        let kept = try GemmaPlanner.tasks(fromReply: reply(tasks), allowedDays: [a, b], roomLeft: [a: 3])
        #expect(kept.map(\.title) == ["A1", "A2", "A3", "B1", "B2", "B3", "B4", "B5", "B6", "B7", "B8"])
    }

    /// A task import would skip as a repeat (same day, title and client,
    /// ignoring case and spacing; done tasks too) takes no room.
    @Test func repeatsTakeNoRoom() throws {
        let day = "2026-12-02"
        var sent = PlannerTask(title: "Send the invoice", client: "Acme", day: day)
        sent.isDone = true
        let existing = [PlannerTask(title: "Fix login bug DEMO-1", client: "", day: day), sent]
        let reply = reply([("fix  login bug DEMO-1", day), ("Review PR 12", day), ("Review PR 12", day),
                           ("Write release notes", day), ("Plan the demo", day)])
            .replacingOccurrences(of: #"{"title":"Review PR 12""#,
                                  with: #"{"title":"Send the invoice","client":"acme","day":"2026-12-02"},{"title":"Review PR 12""#,
                                  options: [], range: nil)
        let kept = try GemmaPlanner.tasks(fromReply: reply, allowedDays: [day], roomLeft: [day: 2], existing: existing)
        #expect(kept.map(\.title) == ["Review PR 12", "Write release notes"])
    }

    /// 8 open tasks make a full day; done tasks don't count, today can be
    /// planned, and a day already past takes nothing.
    @Test func roomLeftCountsOpenTasksAndSkipsPastDays() {
        let past = "2026-12-01", today = "2026-12-02", next = "2026-12-03"
        var done = PlannerTask(title: "Done one", client: "", day: today)
        done.isDone = true
        let tasks = (1...5).map { PlannerTask(title: "Today \($0)", client: "", day: today) } + [done]
            + (1...9).map { PlannerTask(title: "Next \($0)", client: "", day: next) }
        #expect(GemmaPlanner.roomLeft(days: [past, today, next], tasks: tasks, today: today)
                == [past: 0, today: 3, next: 0])
    }

    /// With no room left anywhere, nothing is read and the model isn't asked.
    @Test func aFullPeriodStopsBeforeReadingAnything() async {
        let day = "2026-12-02"
        let inputs = GemmaPlanner.Inputs(
            days: [day], rules: "", notes: "",
            tasks: (1...8).map { PlannerTask(title: "Open \($0)", client: "", day: day) },
            slack: [], linearKey: "not-used", files: [])
        let model = LocalModelConfig(baseURL: "http://127.0.0.1:9", model: "none", contextTokens: 1024)
        var steps: [String] = []
        var message = ""
        do {
            // Noon UTC on 12-01 is 12-01 or 12-02 in every time zone, so 12-02 is never past.
            _ = try await GemmaPlanner.run(inputs, model: model, now: at("2026-12-01T12:00:00Z")) { steps.append($0) }
        } catch {
            message = error.localizedDescription
        }
        #expect(message.contains("2026-12-02 already has 8 open tasks"))
        #expect(steps.isEmpty)
    }

    @Test func thePromptAsksForAChosenDayWithinTheRoomLeft() {
        let prompt = GemmaPlanner.planPrompt(
            days: ["2026-12-02", "2026-12-03"], rules: "", notes: "", openTasks: [],
            slack: "", linear: [], files: [], roomLeft: ["2026-12-02": 3, "2026-12-03": 8])
        #expect(prompt.contains("Room left: 2026-12-02: 3 tasks, 2026-12-03: 8 tasks"))
        #expect(prompt.contains("Do not plan blocked work"))
    }

    @Test func blockedIssuesAreListedApart() {
        let prompt = GemmaPlanner.planPrompt(
            days: ["2026-12-02"], rules: "", notes: "", openTasks: [], slack: "",
            linear: ["DEMO-1 · Fix login · Todo · High"],
            blocked: ["DEMO-12 · Sort the shelf · Todo · Medium · blocked by DEMO-13"], files: [])
        #expect(prompt.contains("Open Linear issues assigned to me\n- DEMO-1 · Fix login · Todo · High\n\n"
                                + "Blocked in Linear (do not plan)\n- DEMO-12 · Sort the shelf"))
    }

    /// Drafting again must not re-add, in new words, what is already planned.
    @Test func plannedTasksAreListedAsOnesNotToRepeat() {
        let planned = PlannerTask(title: "Fix the review comment on DEMO-17", client: "Acme", day: "2026-12-02")
        let prompt = GemmaPlanner.planPrompt(
            days: ["2026-12-02"], rules: "", notes: "", openTasks: [planned],
            slack: "", linear: [], files: [])
        #expect(prompt.contains("Already planned (do not repeat)\n- 2026-12-02 [Acme] Fix the review comment on DEMO-17"))
        #expect(prompt.contains("do not repeat or reword them"))
        #expect(!prompt.contains("only if they should stay"))
    }
}
