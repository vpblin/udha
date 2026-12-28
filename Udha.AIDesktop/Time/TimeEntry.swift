import Foundation

/// Time you added by hand in the Time section: a span that belongs to one
/// client, whatever Udha counted for those minutes. Kept in
/// `~/Library/Application Support/Udha.AI/Time/manual.json`. Nonisolated:
/// the week is counted off the main actor.
nonisolated struct TimeEntry: Codable, Sendable, Hashable, Identifiable {
    var id = UUID()
    var start: Date
    var end: Date
    var client: String
    var note: String = ""

    /// A new entry, trimmed and checked against the ones already saved.
    static func validated(start: Date, end: Date, client: String, note: String,
                          existing: [TimeEntry]) throws -> TimeEntry {
        guard end > start else { throw TimeEntryError.endNotAfterStart }
        let client = client.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !client.isEmpty else { throw TimeEntryError.noClient }
        guard client.count <= 100 else { throw TimeEntryError.clientTooLong }
        if let clash = existing.first(where: { $0.start < end && start < $0.end }) {
            throw TimeEntryError.overlaps(clash)
        }
        return TimeEntry(start: start, end: end, client: client,
                         note: note.trimmingCharacters(in: .whitespacesAndNewlines))
    }
}

nonisolated enum TimeEntryError: LocalizedError, Equatable {
    case endNotAfterStart
    case noClient
    case clientTooLong
    case overlaps(TimeEntry)
    case unreadable

    var errorDescription: String? {
        switch self {
        case .endNotAfterStart: return "The end time must be after the start time."
        case .noClient: return "Choose or type a client."
        case .clientTooLong: return "Use 100 characters or fewer for the client."
        case .overlaps(let clash):
            let from = clash.start.formatted(date: .abbreviated, time: .shortened)
            let to = clash.end.formatted(date: .omitted, time: .shortened)
            return "This overlaps \(from)–\(to) for \(clash.client). Delete that entry first, or pick other times."
        case .unreadable: return "Hand-added time can't be changed until manual.json can be read."
        }
    }
}

/// Reads and writes `manual.json`.
enum TimeEntryFile {
    /// No file yet means no entries. A file that is there but can't be read
    /// throws, so the caller never overwrites it with an empty list.
    static func load(from url: URL) throws -> [TimeEntry] {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return []
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode([TimeEntry].self, from: data)
    }

    static func save(_ entries: [TimeEntry], to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(entries)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }
}
