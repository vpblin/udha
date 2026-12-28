import Foundation
import Testing
@testable import Udha_AIDesktop

@MainActor
struct MeetImportTests {
    @Test func importsOnlyCompletedLocalExportsOnce() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at:root) }
        let name = "meet-" + String(repeating:"a",count:32)
        let dir = root.appendingPathComponent(name)
        try fm.createDirectory(at:dir,withIntermediateDirectories:true)
        let file = dir.appendingPathComponent("meeting.json")
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let store = MeetingStore()
        var call = Meeting(title:"Sample", createdAt:Date(), endedAt:nil, hasAudio:false, folderName:name)
        try encoder.encode(call).write(to:file)
        store.importMeet(name, from:root)
        #expect(store.meetings.isEmpty)
        call.endedAt = Date()
        try encoder.encode(call).write(to:file)
        store.importMeet("../" + name, from:root)
        #expect(store.meetings.isEmpty)
        store.importMeet(name, from:root)
        store.importMeet(name, from:root)
        #expect(store.meetings.map(\.id) == [call.id])
    }
}
