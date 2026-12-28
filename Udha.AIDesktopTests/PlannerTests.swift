import Foundation
import Testing
@testable import Udha_AIDesktop

struct PlannerTests {
    @Test func dayAndWeekShareLocalDateKeysAcrossDaylightSaving() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "America/Los_Angeles"))
        calendar.firstWeekday = 1
        let anchor = try #require(ISO8601DateFormatter().date(from: "2026-03-09T03:00:00Z"))

        #expect(PlannerScope.day.days(containing: anchor, calendar: calendar) == ["2026-03-08"])
        #expect(PlannerScope.week.days(containing: anchor, calendar: calendar) == [
            "2026-03-02", "2026-03-03", "2026-03-04", "2026-03-05",
            "2026-03-06", "2026-03-07", "2026-03-08"
        ])
        let leapDay = try #require(PlannerDay.date(for: "2028-02-29", calendar: calendar))
        #expect(PlannerDay.key(for: leapDay, calendar: calendar) == "2028-02-29")
        #expect(PlannerDay.date(for: "2026-02-29", calendar: calendar) == nil)
        #expect(PlannerDay.date(for: "2026-3-09", calendar: calendar) == nil)
    }

    @Test func validSuggestionsCanBePlainOrFenced() throws {
        let json = #"[{"title":" Review draft ","client":" Project A ","day":"2026-03-08"}]"#
        let plain = try PlannerDraft.suggestions(from: json, allowedDays: ["2026-03-08"])
        let fenced = try PlannerDraft.suggestions(from: "```json\r\n\(json)\r\n```", allowedDays: ["2026-03-08"])

        #expect(plain.map(\.title) == ["Review draft"])
        #expect(plain.map(\.client) == ["Project A"])
        #expect(fenced.map(\.day) == ["2026-03-08"])
        #expect(fenced.map(\.isDone) == [false])
    }

    @Test func invalidSuggestionsCannotBeImported() {
        let task = #"{"title":"Review draft","client":"","day":"2026-03-09"}"#
        #expect(throws: (any Error).self) {
            try PlannerDraft.suggestions(from: "[\(task)]", allowedDays: ["2026-03-08"])
        }
        #expect(throws: (any Error).self) {
            try PlannerDraft.suggestions(from: #"{"tasks":[]}"#, allowedDays: ["2026-03-08"])
        }
        #expect(throws: (any Error).self) {
            let excessive = Array(repeating: task, count: 51).joined(separator: ",")
            return try PlannerDraft.suggestions(from: "[\(excessive)]", allowedDays: ["2026-03-09"])
        }
    }

    @MainActor
    @Test func storagePersistsCompletionAndDeduplicatesSuggestions() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appending(path: "tasks.json")
        let store = PlannerStore(fileURL: url)
        #expect(store.loadError == nil)
        #expect(!FileManager.default.fileExists(atPath: directory.path))

        var task = PlannerTask(title: "Review the draft", client: "Project A", day: "2026-03-08")
        try await store.save(task)
        task.isDone = true
        try await store.save(task)

        let duplicate = PlannerTask(title: " review THE   draft ", client: "project a", day: "2026-03-08")
        let anotherDay = PlannerTask(title: task.title, client: task.client, day: "2026-03-09")
        let count = try await store.addSuggestions([duplicate, anotherDay, anotherDay])
        #expect(count == 1)

        let reopened = PlannerStore(fileURL: url)
        #expect(reopened.tasks.count == 2)
        #expect(reopened.tasks.first == task)
        try await reopened.remove(id: task.id)
        #expect(PlannerStore(fileURL: url).tasks.map(\.day) == ["2026-03-09"])
    }

    @MainActor
    @Test func unreadableChecklistIsPreserved() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appending(path: "tasks.json")
        let brokenData = Data("invalid".utf8)
        try brokenData.write(to: url)

        let store = PlannerStore(fileURL: url)
        #expect(store.loadError != nil)
        await #expect(throws: (any Error).self) {
            try await store.save(PlannerTask(title: "Review", client: "", day: "2026-03-08"))
        }
        #expect(try Data(contentsOf: url) == brokenData)
    }
}
