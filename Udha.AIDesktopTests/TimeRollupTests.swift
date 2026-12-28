import Foundation
import Testing
@testable import Udha_AIDesktop

@MainActor
struct TimeRollupTests {
    private static let utc: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        calendar.firstWeekday = 2
        return calendar
    }()

    /// Monday 2026-11-30, 00:00 UTC.
    private let monday = TimeRollupTests.at("2026-11-30T00:00:00Z")

    private static func at(_ iso: String) -> Date {
        ISO8601DateFormatter().date(from: iso)!
    }

    private func at(_ iso: String) -> Date { Self.at(iso) }

    private func week(prompts: [PromptEvent] = [], meetings: [TimeMeeting] = [], entries: [TimeEntry] = [],
                      config: TimeTrackingConfig? = nil) -> TimeWeek {
        TimeRollup.week(starting: monday, prompts: prompts, meetings: meetings, entries: entries,
                        activity: [], config: config ?? TimeTrackingConfig(), calendar: Self.utc)
    }

    private func minutes(_ week: TimeWeek, _ client: String) -> Int? {
        week.clients.first { $0.name == client }?.minutes
    }

    // MARK: - Rollup

    @Test func entryReplacesWhatWasCountedForItsMinutes() {
        // Prompts at 10:00 and 10:10 make one stretch: 10:00 through the
        // 5-minute tail after 10:10, 16 minutes, with no client rule.
        let prompts = [
            PromptEvent(at: at("2026-12-01T10:00:00Z"), project: "-Users-me-work", configDir: ".claude", key: 0),
            PromptEvent(at: at("2026-12-01T10:10:00Z"), project: "-Users-me-work", configDir: ".claude", key: 0),
        ]
        let counted = week(prompts: prompts)
        #expect(counted.minutes == 16)
        #expect(minutes(counted, TimeWeek.unassigned) == 16)

        let entry = TimeEntry(start: at("2026-12-01T10:00:00Z"), end: at("2026-12-01T11:00:00Z"), client: "Acme")
        let corrected = week(prompts: prompts, entries: [entry])
        #expect(corrected.minutes == 60)
        #expect(corrected.clients.map(\.name) == ["Acme"])
        #expect(minutes(corrected, "Acme") == 60)
    }

    @Test func entryCountsWhenNothingElseWasRecorded() {
        let entry = TimeEntry(start: at("2026-12-01T14:00:00Z"), end: at("2026-12-01T15:30:00Z"), client: "Acme")
        let w = week(entries: [entry])

        #expect(w.minutes == 90)
        #expect(minutes(w, "Acme") == 90)
        let tuesday = w.days[1]
        #expect(tuesday.minutes == 90)
        #expect(tuesday.byClient == ["Acme": 90])
        #expect(tuesday.first == at("2026-12-01T14:00:00Z"))
        #expect(tuesday.last == at("2026-12-01T15:30:00Z"))
    }

    @Test func entryWinsOverAMeetingAtTheSameTime() {
        let meeting = TimeMeeting(start: at("2026-12-01T09:00:00Z"), end: at("2026-12-01T10:00:00Z"),
                                  title: "Standup", summary: "", calendarAccount: "")
        let entry = TimeEntry(start: at("2026-12-01T09:30:00Z"), end: at("2026-12-01T10:00:00Z"), client: "Acme")
        let w = week(meetings: [meeting], entries: [entry])

        #expect(w.minutes == 60)
        #expect(w.meetingMinutes == 30)
        let acme = w.clients.first { $0.name == "Acme" }
        #expect(acme?.minutes == 30)
        #expect(acme?.meetingMinutes == 0)
        let unassigned = w.clients.first { $0.name == TimeWeek.unassigned }
        #expect(unassigned?.minutes == 30)
        #expect(unassigned?.meetingMinutes == 30)
    }

    @Test func entryCountsOnlyItsMinutesInsideTheWeek() {
        let entry = TimeEntry(start: at("2026-11-29T23:30:00Z"), end: at("2026-11-30T00:30:00Z"), client: "Acme")
        let w = week(entries: [entry])

        #expect(w.minutes == 30)
        #expect(w.days[0].minutes == 30)
    }

    @Test func clientWithoutAnOrgRollsUpUnderNoOrg() {
        var config = TimeTrackingConfig()
        config.clients = [TimeClient(name: "Acme", org: "", folderKeywords: ["acme"])]
        let prompt = PromptEvent(at: at("2026-12-01T10:00:00Z"), project: "-Users-me-acme", configDir: ".claude", key: 0)
        let w = week(prompts: [prompt], config: config)

        #expect(w.clients.map(\.name) == ["Acme"])
        #expect(w.clients.first?.org == "—")
        #expect(w.byOrg.keys.sorted() == ["—"])
    }

    // MARK: - Checks on a new entry

    @Test func entryMustEndAfterItStarts() {
        let ten = at("2026-12-01T10:00:00Z")
        #expect(throws: TimeEntryError.endNotAfterStart) {
            try TimeEntry.validated(start: ten, end: ten, client: "Acme", note: "", existing: [])
        }
        #expect(throws: TimeEntryError.endNotAfterStart) {
            try TimeEntry.validated(start: ten, end: at("2026-12-01T09:00:00Z"), client: "Acme", note: "", existing: [])
        }
    }

    @Test func entryNeedsAClientOfAtMost100Characters() throws {
        let start = at("2026-12-01T10:00:00Z"), end = at("2026-12-01T11:00:00Z")
        #expect(throws: TimeEntryError.noClient) {
            try TimeEntry.validated(start: start, end: end, client: "  \n", note: "", existing: [])
        }
        #expect(throws: TimeEntryError.clientTooLong) {
            try TimeEntry.validated(start: start, end: end, client: String(repeating: "a", count: 101), note: "", existing: [])
        }
        let longest = try TimeEntry.validated(start: start, end: end, client: String(repeating: "a", count: 100),
                                              note: "", existing: [])
        #expect(longest.client.count == 100)

        let trimmed = try TimeEntry.validated(start: start, end: end, client: "  Acme ", note: " call ", existing: [])
        #expect(trimmed.client == "Acme")
        #expect(trimmed.note == "call")
    }

    @Test func entryCannotOverlapASavedOne() throws {
        let saved = TimeEntry(start: at("2026-12-01T10:00:00Z"), end: at("2026-12-01T11:00:00Z"), client: "Acme")
        #expect(throws: TimeEntryError.overlaps(saved)) {
            try TimeEntry.validated(start: at("2026-12-01T10:30:00Z"), end: at("2026-12-01T11:30:00Z"),
                                    client: "Beta", note: "", existing: [saved])
        }
        #expect(throws: TimeEntryError.overlaps(saved)) {
            try TimeEntry.validated(start: at("2026-12-01T09:00:00Z"), end: at("2026-12-01T12:00:00Z"),
                                    client: "Beta", note: "", existing: [saved])
        }
        // Back to back is fine.
        let next = try TimeEntry.validated(start: at("2026-12-01T11:00:00Z"), end: at("2026-12-01T12:00:00Z"),
                                           client: "Beta", note: "", existing: [saved])
        #expect(next.start == at("2026-12-01T11:00:00Z"))
    }

    // MARK: - Clients sheet

    @Test func editingAClientKeepsTheRulesTheSheetDoesNotShow() throws {
        let saved = TimeClient(name: "Acme", org: "Work", folderKeywords: ["acme"], meetingKeywords: ["standup"],
                               calendarAccounts: ["acme.example"], appKeywords: ["Figma"])
        var draft = TimeClientDraft(saved)
        draft.name = "Acme Co"
        draft.folders = "acme, acme-web"

        let clients = try TimeClientDraft.clients(from: [draft])
        #expect(clients == [TimeClient(name: "Acme Co", org: "Work", folderKeywords: ["acme", "acme-web"],
                                       meetingKeywords: ["standup"], calendarAccounts: ["acme.example"],
                                       appKeywords: ["Figma"])])
    }

    @Test func blankRowsAreDroppedAndFieldsTrimmed() throws {
        let clients = try TimeClientDraft.clients(from: [
            TimeClientDraft(),
            TimeClientDraft(name: " Beta ", org: "  ", folders: " beta ,, b2 "),
            TimeClientDraft(name: "Gamma", org: " Work "),
        ])
        #expect(clients == [
            TimeClient(name: "Beta", org: "", folderKeywords: ["beta", "b2"]),
            TimeClient(name: "Gamma", org: "Work"),
        ])
    }

    @Test func everyClientNeedsAUniqueName() {
        #expect(throws: TimeClientDraftError.noName) {
            try TimeClientDraft.clients(from: [TimeClientDraft(name: " ", folders: "acme")])
        }
        #expect(throws: TimeClientDraftError.duplicate("acme")) {
            try TimeClientDraft.clients(from: [TimeClientDraft(name: "Acme"), TimeClientDraft(name: "acme ")])
        }
        #expect(throws: TimeClientDraftError.nameTooLong) {
            try TimeClientDraft.clients(from: [TimeClientDraft(name: String(repeating: "a", count: 101))])
        }
    }

    // MARK: - manual.json

    private func temporaryFile() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("udha-time-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent("manual.json")
    }

    @Test func entriesSurviveSaveAndLoad() throws {
        let url = temporaryFile()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let entries = [
            TimeEntry(start: at("2026-12-01T10:00:00Z"), end: at("2026-12-01T11:00:00Z"), client: "Acme", note: "Call"),
            TimeEntry(start: at("2026-12-02T08:15:00Z"), end: at("2026-12-02T09:45:00Z"), client: "Beta"),
        ]
        try TimeEntryFile.save(entries, to: url)
        #expect(try TimeEntryFile.load(from: url) == entries)
    }

    @Test func missingFileMeansNoEntries() throws {
        #expect(try TimeEntryFile.load(from: temporaryFile()) == [])
    }

    @Test func unreadableFileIsAnErrorNotAnEmptyList() throws {
        let url = temporaryFile()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: url)
        #expect(throws: (any Error).self) { try TimeEntryFile.load(from: url) }
    }
}
