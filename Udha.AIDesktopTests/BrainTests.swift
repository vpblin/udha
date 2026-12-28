import Foundation
import Testing
@testable import Udha_AIDesktop

struct BrainTests {
    /// The shape `shctx.py ask --json` prints.
    private let sample = """
    {"question": "What is the status of DEMO-3?", "asked_at": "2026-12-12T10:00:00Z",
     "search": {"tickets": ["DEMO-3"], "words": []},
     "sources": [
       {"n": 1, "id": "linear-DEMO-3", "title": "DEMO-3: Calendar", "path": "/tmp/notes/linear-DEMO-3.md",
        "url": "https://linear.app/example/issue/DEMO-3", "source_type": "linear-issue", "date": "2026-12-11"},
       {"n": 2, "id": "worklog-2026-12-11-x", "title": "Work log 2026-12-11: x", "path": "/tmp/notes/w.md",
        "url": "archive:~/Projects/memory/logs/exampleco/2026-12-11.md", "source_type": "work-log",
        "date": "2026-12-11"}],
     "freshness": {"linear": null}, "model": "haiku",
     "answer": "In Code Review [1].", "answered": true, "used": [1],
     "usage": {"input": 5544, "output": 823, "cost_usd": 0.0015, "seconds": 4.7, "note_words": 1381}}
    """

    @Test func decodesTheToolsAnswer() throws {
        let a = try BrainClient.decode(Data(sample.utf8))
        #expect(a.answer == "In Code Review [1].")
        #expect(a.usedSources.map(\.id) == ["linear-DEMO-3"])
        #expect(a.otherSources.map(\.n) == [2])
        #expect(a.usage?.input == 5544)
        #expect(a.usage?.costUSD == 0.0015)
    }

    @Test func webSourcesOpenOnTheWebAndOthersOpenTheNote() throws {
        let a = try BrainClient.decode(Data(sample.utf8))
        #expect(a.sources[0].link?.absoluteString == "https://linear.app/example/issue/DEMO-3")
        #expect(a.sources[1].link == URL(fileURLWithPath: "/tmp/notes/w.md"))
        #expect(a.sources[0].kindLabel == "Linear")
        #expect(a.sources[1].kindLabel == "Work log")
    }

    @Test func aNoMatchAnswerWithoutUsageDecodes() throws {
        let json = """
        {"question": "q", "sources": [], "answer": "No notes match.", "answered": false, "used": [], "usage": null}
        """
        let a = try BrainClient.decode(Data(json.utf8))
        #expect(a.answered == false)
        #expect(a.usage == nil)
    }

    @Test func proposedTodoistActionsDecodeAndGoBackUnchanged() throws {
        let json = """
        {"question": "q", "sources": [], "answer": "Adding it.", "answered": true, "used": [],
         "refreshed": {"ran": true, "ok": true, "seconds": 26.0, "last_sync": "2026-12-12T11:56:07Z"},
         "actions": [{"op": "add", "summary": "Add “Review PR #12” to Work @ Workspace › ExampleCo, due monday",
                      "content": "Review PR #12", "project_id": "P1", "section_id": "S1",
                      "labels": ["exampleco"], "due": "monday", "priority": "", "description": ""}],
         "actions_dropped": [], "todoist_error": null}
        """
        let a = try BrainClient.decode(Data(json.utf8))
        #expect(a.refreshed?.ran == true)
        let action = try #require(a.actions?.first)
        #expect(action.sectionId == "S1")
        let sent = try JSONSerialization.jsonObject(with: JSONEncoder().encode([action])) as? [[String: Any]]
        #expect(sent?.first?["section_id"] as? String == "S1")
        #expect(sent?.first?["op"] as? String == "add")
    }

    @Test func unreadableOutputSaysWhatCameBack() {
        #expect(throws: BrainError.self) { try BrainClient.decode(Data("Traceback: boom".utf8)) }
    }
}
