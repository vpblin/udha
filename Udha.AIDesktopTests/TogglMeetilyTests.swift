import Foundation
import SQLite3
import Testing
@testable import Udha_AIDesktop

struct TogglRollupTests {
    private var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Europe/Paris")!
        return c
    }

    private func date(_ s: String) -> Date { ISO8601DateFormatter().date(from: s)! }

    @Test func entriesAddUpPerClientAndDayIncludingMidnightAndRunningTimer() throws {
        let json = """
        [{"id": 1, "start": "2026-12-07T08:00:00Z", "stop": "2026-12-07T10:30:00Z", "duration": 9000, "project_id": 10},
         {"id": 2, "start": "2026-12-07T22:00:00Z", "stop": "2026-12-08T00:00:00Z", "duration": 7200, "project_id": 20},
         {"id": 3, "start": "2026-12-08T09:00:00Z", "stop": "2026-12-08T10:00:00Z", "duration": 3600, "project_id": null},
         {"id": 4, "start": "2026-12-09T09:00:00Z", "stop": null, "duration": -1, "project_id": 10}]
        """
        let entries = try TogglClient.decoder.decode([TogglClient.Entry].self, from: Data(json.utf8))
        let data = TogglClient.Week(entries: entries,
                                    projects: [.init(id: 10, name: "Example Co", clientId: nil),
                                               .init(id: 20, name: "ExampleClient", clientId: nil)],
                                    clients: [])
        let configured = [TimeClient(name: "ExampleCo", org: "ExampleCo"),
                          TimeClient(name: "ExampleClient", org: "ExampleClient")]
        let start = calendar.date(from: DateComponents(year: 2026, month: 12, day: 7))!
        let w = TogglRollup.week(starting: start, data: data, configured: configured,
                                 now: date("2026-12-09T09:30:00Z"), calendar: calendar)
        let byName = Dictionary(uniqueKeysWithValues: w.clients.map { ($0.name, $0.minutes) })
        #expect(byName["ExampleCo"] == 150 + 30)   // "Example Co" matches ExampleCo; running timer to now
        #expect(byName["ExampleClient"] == 120)
        #expect(byName[TogglRollup.noProject] == 60)
        #expect(w.minutes == 360)
        // 22:00Z–00:00Z is 23:00–01:00 in Paris: one hour on each day.
        #expect(w.days[0].byClient["ExampleClient"] == 60)
        #expect(w.days[1].byClient["ExampleClient"] == 60)
    }
}

struct MeetilyDatabaseTests {
    @Test func readsMeetingsSummariesAndTranscriptFromACopy() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appending(path: "meeting_minutes.sqlite")
        var db: OpaquePointer?
        #expect(sqlite3_open(url.path, &db) == SQLITE_OK)
        let summary = ##"{"markdown": "# Sync\\n\\n- done", "english_cache": {"markdown": "**Sync** in English"}}"##
        let sql = """
        create table meetings (id text primary key, title text, created_at text, updated_at text, folder_path text);
        create table transcripts (id text primary key, meeting_id text, transcript text, timestamp text,
          summary text, action_items text, key_points text, audio_start_time real, audio_end_time real, duration real, speaker text);
        create table summary_processes (meeting_id text primary key, status text, created_at text, updated_at text,
          error text, result text);
        insert into meetings values ('m1', 'Weekly sync', '2026-12-10T17:30:01.298553+00:00', '', null);
        insert into meetings values ('m2', 'No summary yet', '2026-12-11T09:00:00+00:00', '', null);
        insert into transcripts values ('t2', 'm1', 'Second line', '10:00:05', null, null, null, 5.0, 9.0, 4.0, null);
        insert into transcripts values ('t1', 'm1', 'First line', '10:00:00', null, null, null, 0.5, 5.0, 4.5, 'Me');
        insert into summary_processes values ('m1', 'completed', '', '', null, '\(summary.replacingOccurrences(of: "'", with: "''"))');
        """
        #expect(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK)
        sqlite3_close(db)

        let meetings = try MeetilyDatabase.meetings(from: url)
        #expect(meetings.map(\.title) == ["No summary yet", "Weekly sync"])
        let sync = try #require(meetings.last)
        #expect(sync.summaryMarkdown == "**Sync** in English")
        let table = "# Title\n## Action Items\n| **Owner** | Task | Due |\n| --- | --- | --- |\n| **User** | Test upload | Not specified |\n| Sam | Make ticket | Friday |"
        #expect(MeetilyDatabase.readable(table) == "## Action Items\n- **User**: Test upload\n- **Sam**: Make ticket (due Friday)")
        #expect(sync.seconds == 8.5)
        #expect(meetings.first?.summaryMarkdown == nil)
        let lines = try MeetilyDatabase.transcript(meetingID: "m1", from: url)
        #expect(lines.map(\.text) == ["First line", "Second line"])
        #expect(lines.first?.speaker == "Me")
    }
}
