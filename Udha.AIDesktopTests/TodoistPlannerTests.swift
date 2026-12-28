import Foundation
import Testing
@testable import Udha_AIDesktop

struct TodoistPlannerTests {
    private let projectsJSON = """
    {"results": [{"id": "inbox", "name": "Inbox", "inbox_project": true},
                 {"id": "work", "name": "Work"},
                 {"id": "home", "name": "Personal"},
                 {"id": "inx", "name": "Work @ Example 🎯"}], "next_cursor": null}
    """
    private let sectionsJSON = """
    {"results": [{"id": "s-a", "name": "ExampleCo", "project_id": "work"},
                 {"id": "s-b", "name": "ExampleClient", "project_id": "work"},
                 {"id": "s-r", "name": "Routines 🔁", "project_id": "work"}], "next_cursor": null}
    """

    private func map() throws -> TodoistPlannerMap {
        let p = try TodoistClient.decoder.decode(TodoistPage<TodoistClient.Project>.self, from: Data(projectsJSON.utf8))
        let s = try TodoistClient.decoder.decode(TodoistPage<TodoistClient.Section>.self, from: Data(sectionsJSON.utf8))
        return TodoistPlannerMap(config: TodoistPlannerConfig(clientSections: ["ExampleCo", "ExampleClient", "Example-B"], workClient: "Workspace"), projects: p.results, sections: s.results)
    }

    private func task(_ project: String, _ section: String? = nil) -> TodoistClient.TodoTask {
        .init(id: "1", content: "x", projectId: project, sectionId: section)
    }

    @Test func tasksGetTheirClientFromProjectAndSection() throws {
        let m = try map()
        #expect(m.client(of: task("work", "s-a")) == "ExampleCo")
        #expect(m.client(of: task("work", "s-r")) == "Workspace")
        #expect(m.client(of: task("work")) == "Workspace")
        #expect(m.client(of: task("home")) == "Personal")
        #expect(m.client(of: task("inbox")) == "")
        #expect(m.client(of: task("inx")) == "Work @ Example 🎯")
    }

    @Test func clientsArePlacedInTheirSectionWithTheirLabel() throws {
        let m = try map()
        #expect(m.placement(for: "ExampleCo") == ("work", "s-a"))
        #expect(m.placement(for: "Workspace") == ("work", nil))
        #expect(m.placement(for: "Personal") == ("home", nil))
        #expect(m.placement(for: "") == (nil, nil))
        #expect(try m.destination(for: "ExampleCo") == .section("s-a"))
        #expect(try m.destination(for: "Workspace") == .project("work"))
        let inbox = TodoistClient.Project(id: "in", name: "Inbox", inboxProject: true)
        let withInbox = TodoistPlannerMap(config: m.config, projects: [inbox], sections: [])
        #expect(try withInbox.destination(for: "").body == ["project_id": "in"])
        let empty = TodoistPlannerMap(config: m.config, projects: [], sections: [])
        #expect(throws: TodoistClient.Failure.self) { try empty.destination(for: "Anyone") }
        #expect(m.label(for: "Example-B") == "example-b")
        #expect(m.label(for: "Workspace") == nil)
        #expect(m.labels(["exampleco", "waiting"], for: "ExampleClient") == ["exampleclient", "waiting"])
        #expect(m.labels(["exampleco"], for: "Personal") == [])
    }

    @Test func tasksDecodeWithDueDayAndRepeat() throws {
        let json = """
        [{"id": "9", "content": "Review PR", "project_id": "work", "section_id": "s-a", "labels": ["exampleco"],
          "due": {"date": "2026-12-14T10:00:00", "is_recurring": true, "string": "every mon"}, "priority": 4}]
        """
        let t = try TodoistClient.decoder.decode([TodoistClient.TodoTask].self, from: Data(json.utf8))
        #expect(t.first?.due?.day == "2026-12-14")
        #expect(t.first?.due?.isRecurring == true)
    }
}
