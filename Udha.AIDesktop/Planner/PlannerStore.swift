import Foundation
import Observation

enum PlannerScope: String, CaseIterable {
    case day = "Today"
    case week = "This Week"

    func days(containing anchor: Date, calendar: Calendar = .current) -> [String] {
        let calendar = PlannerDay.gregorian(in: calendar.timeZone)
        let day = calendar.startOfDay(for: anchor)
        guard self == .week, let weekStart = calendar.dateInterval(of: .weekOfYear, for: day)?.start else {
            return [PlannerDay.key(for: day, calendar: calendar)]
        }
        return (0..<7).compactMap { offset in
            calendar.date(byAdding: .day, value: offset, to: weekStart).map {
                PlannerDay.key(for: $0, calendar: calendar)
            }
        }
    }
}

enum PlannerDay {
    fileprivate static func gregorian(in timeZone: TimeZone) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        calendar.firstWeekday = 2
        calendar.minimumDaysInFirstWeek = 4
        return calendar
    }

    static func key(for date: Date, calendar: Calendar = .current) -> String {
        let calendar = gregorian(in: calendar.timeZone)
        let components = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", components.year ?? 0, components.month ?? 0, components.day ?? 0)
    }

    static func date(for key: String, calendar: Calendar = .current) -> Date? {
        let parts = key.split(separator: "-", omittingEmptySubsequences: false)
        guard key.utf8.count == 10, parts.count == 3, let year = Int(parts[0]),
              let month = Int(parts[1]), let day = Int(parts[2]) else { return nil }
        let calendar = gregorian(in: calendar.timeZone)
        guard let date = calendar.date(from: DateComponents(year: year, month: month, day: day)),
              Self.key(for: date, calendar: calendar) == key else { return nil }
        return calendar.startOfDay(for: date)
    }
}

struct PlannerTask: Codable, Identifiable, Equatable {
    var id: UUID = UUID()
    var title: String
    var client: String
    /// "" means no date (Todoist tasks can have none).
    var day: String
    var isDone: Bool = false
    /// Set when the task lives in Todoist.
    var todoistID: String? = nil
    var labels: [String]? = nil
    var isRecurring: Bool? = nil

    var todoistURL: URL? { todoistID.flatMap { URL(string: "https://app.todoist.com/app/task/\($0)") } }

    fileprivate func validated(allowNoDay: Bool = false) throws -> Self {
        var task = self
        task.title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        task.client = client.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !task.title.isEmpty, task.title.count <= 500 else { throw PlannerDataError.taskTitle }
        guard task.client.count <= 100 else { throw PlannerDataError.clientLabel }
        guard (allowNoDay && day.isEmpty) || PlannerDay.date(for: day) != nil else { throw PlannerDataError.invalidDay }
        return task
    }
}

private enum PlannerDataError: LocalizedError {
    case loadFailed
    case taskTitle
    case clientLabel
    case invalidDay
    case invalidDraft

    var errorDescription: String? {
        switch self {
        case .loadFailed: return "The saved checklist could not be opened."
        case .taskTitle: return "Enter a task title with 1–500 characters."
        case .clientLabel: return "Use 100 characters or fewer for the client or project."
        case .invalidDay: return "Choose a valid planning date."
        case .invalidDraft: return "The assistant did not return a valid task list for these dates."
        }
    }
}

/// Where Planner tasks live: Udha's own file, or Todoist once a token is set in Settings → Keys.
enum PlannerSource: Equatable { case local, todoist }

@MainActor
@Observable
final class PlannerStore {
    private(set) var tasks: [PlannerTask] = []
    private(set) var loadError: String?
    private(set) var source: PlannerSource = .local
    private(set) var syncedAt: Date?
    private(set) var syncError: String?
    private(set) var isSyncing = false
    private let fileURL: URL

    private var localTasks: [PlannerTask] = []
    private var client: TodoistClient?
    private var accountGeneration = UUID()
    private var map: TodoistPlannerMap?
    private var todoistConfig = TodoistPlannerConfig()
    /// Todoist ids keep the same row id across reloads, so SwiftUI rows don't jump.
    private var rowIDs: [String: UUID] = [:]
    /// Tasks completed in this run: Todoist stops listing them, the Planner keeps them ticked until the day ends.
    private var doneToday: [String: PlannerTask] = [:]

    nonisolated private static var defaultFileURL: URL {
        URL.applicationSupportDirectory
            .appending(path: "Udha.AI/Planner/tasks.json")
    }

    init(fileURL: URL = PlannerStore.defaultFileURL) {
        self.fileURL = fileURL
        do {
            let data = try Data(contentsOf: fileURL)
            let loaded = try JSONDecoder().decode([PlannerTask].self, from: data)
            guard Set(loaded.map(\.id)).count == loaded.count else { throw PlannerDataError.loadFailed }
            localTasks = try loaded.map { try $0.validated() }
            tasks = localTasks
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return
        } catch {
            loadError = PlannerDataError.loadFailed.localizedDescription
        }
    }

    /// Client names the editor offers in Todoist mode.
    var todoistClients: [String] { map?.clients ?? todoistConfig.clientSections }

    /// Switch to Todoist when there is a token, back to the local file when there isn't.
    func connect(token: String?, config: TodoistPlannerConfig) {
        todoistConfig = config
        let token = token?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard (client?.token ?? "") != token else { return }
        accountGeneration = UUID()
        doneToday.removeAll()
        rowIDs.removeAll()
        isSyncing = false
        map = nil
        if token.isEmpty {
            source = .local
            client = nil
            tasks = localTasks
            syncError = nil
            syncedAt = nil
            return
        }
        client = TodoistClient(token: token)
        source = .todoist
        tasks = []
        syncedAt = nil
        syncError = nil
    }

    func refresh() async {
        guard let client, !isSyncing else { return }
        let generation = accountGeneration
        isSyncing = true
        defer { if generation == accountGeneration { isSyncing = false } }
        do {
            let snap = try await client.snapshot()
            guard generation == accountGeneration else { return }
            apply(snap)
            syncError = nil
            syncedAt = Date()
        } catch {
            guard generation == accountGeneration else { return }
            syncError = error.localizedDescription
        }
    }

    private func apply(_ snap: TodoistClient.Snapshot) {
        let map = TodoistPlannerMap(config: todoistConfig, projects: snap.projects, sections: snap.sections)
        self.map = map
        let today = PlannerDay.key(for: Date())
        doneToday = doneToday.filter { $0.value.day >= today || $0.value.day.isEmpty }
        var rows = snap.tasks.map { t -> PlannerTask in
            let rowID = rowIDs[t.id] ?? UUID()
            rowIDs[t.id] = rowID
            doneToday[t.id] = nil  // listed again: reopened, or a repeating task's next date
            return PlannerTask(id: rowID, title: t.content, client: map.client(of: t), day: t.due?.day ?? "",
                               isDone: false, todoistID: t.id, labels: t.labels ?? [], isRecurring: t.due?.isRecurring)
        }
        rows += doneToday.values
        tasks = rows.sorted { ($0.day.isEmpty ? "9999" : $0.day, $0.client, $0.title) < ($1.day.isEmpty ? "9999" : $1.day, $1.client, $1.title) }
    }

    func save(_ task: PlannerTask) async throws {
        guard source == .todoist, let client else {
            guard task.todoistID == nil else { throw CancellationError() }
            return try saveLocal(task)
        }
        let generation = accountGeneration
        let task = try task.validated(allowNoDay: true)
        guard let map else { throw TodoistClient.Failure(message: "Todoist hasn't loaded yet. Try again in a moment.") }
        guard let tid = task.todoistID else {
            let place = map.placement(for: task.client)
            try await client.add(content: task.title, projectId: place.projectId, sectionId: place.sectionId,
                                 labels: map.label(for: task.client).map { [$0] } ?? [], day: task.day.isEmpty ? nil : task.day)
            guard generation == accountGeneration else { throw CancellationError() }
            return await refresh()
        }
        let old = tasks.first { $0.id == task.id }
        guard old?.todoistID == tid else { throw CancellationError() }
        if let old, old.isDone != task.isDone {
            if task.isDone {
                try await client.close(id: tid)
                guard generation == accountGeneration else { throw CancellationError() }
                doneToday[tid] = task
            } else {
                try await client.reopen(id: tid)
                guard generation == accountGeneration else { throw CancellationError() }
                doneToday[tid] = nil
            }
            tasks = tasks.map { $0.id == task.id ? task : $0 }
            if old.title == task.title && old.day == task.day && old.client == task.client { return await refresh() }
        }
        let clientChanged = old?.client != task.client
        // Resolved first, so a task that can't be moved isn't half saved.
        let destination = clientChanged ? try map.destination(for: task.client) : nil
        try await client.update(id: tid,
                                content: old?.title != task.title ? task.title : nil,
                                labels: clientChanged ? map.labels(task.labels ?? [], for: task.client) : nil,
                                day: old?.day != task.day ? task.day : nil)
        guard generation == accountGeneration else { throw CancellationError() }
        if let destination {
            try await client.move(id: tid, to: destination)
            guard generation == accountGeneration else { throw CancellationError() }
        }
        await refresh()
    }

    func remove(id: UUID) async throws {
        guard source == .todoist, let client else { return try removeLocal(id: id) }
        guard let tid = tasks.first(where: { $0.id == id })?.todoistID else { return }
        let generation = accountGeneration
        try await client.delete(id: tid)
        guard generation == accountGeneration else { throw CancellationError() }
        doneToday[tid] = nil
        tasks.removeAll { $0.id == id }
        await refresh()
    }

    @discardableResult
    func addSuggestions(_ proposed: [PlannerTask]) async throws -> Int {
        guard source == .todoist else { return try addSuggestionsLocal(proposed) }
        let generation = accountGeneration
        var seen = Set(tasks.map(SuggestionKey.init))
        var added = 0
        for p in proposed {
            let task = try p.validated(allowNoDay: true)
            guard seen.insert(SuggestionKey(task)).inserted else { continue }
            guard generation == accountGeneration else { throw CancellationError() }
            try await save(PlannerTask(title: task.title, client: task.client, day: task.day))
            added += 1
        }
        return added
    }

    // MARK: Local file

    private func saveLocal(_ task: PlannerTask) throws {
        try checkLoaded()
        let task = try task.validated()
        var updated = localTasks
        if let index = updated.firstIndex(where: { $0.id == task.id }) {
            updated[index] = task
        } else {
            updated.append(task)
        }
        try persist(updated)
    }

    private func removeLocal(id: UUID) throws {
        try checkLoaded()
        let updated = localTasks.filter { $0.id != id }
        guard updated.count != localTasks.count else { return }
        try persist(updated)
    }

    private func addSuggestionsLocal(_ tasks: [PlannerTask]) throws -> Int {
        try checkLoaded()
        var seen = Set(localTasks.map(SuggestionKey.init))
        var additions: [PlannerTask] = []
        for proposed in tasks {
            let task = try proposed.validated()
            if seen.insert(SuggestionKey(task)).inserted {
                additions.append(PlannerTask(title: task.title, client: task.client, day: task.day))
            }
        }
        guard !additions.isEmpty else { return 0 }
        try persist(localTasks + additions)
        return additions.count
    }

    private func checkLoaded() throws {
        guard loadError == nil else { throw PlannerDataError.loadFailed }
    }

    private func persist(_ updated: [PlannerTask]) throws {
        let data = try JSONEncoder().encode(updated)
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try data.write(to: fileURL, options: .atomic)
        localTasks = updated
        if source == .local { tasks = updated }
    }

    /// What makes two tasks the same: the day, and the title and client
    /// ignoring case and spacing. Import skips a task that matches one.
    struct SuggestionKey: Hashable {
        let title: String
        let client: String
        let day: String

        init(_ task: PlannerTask) {
            title = Self.normalized(task.title)
            client = Self.normalized(task.client)
            day = task.day
        }

        private static func normalized(_ text: String) -> String {
            text.split(whereSeparator: \.isWhitespace).joined(separator: " ").lowercased()
        }
    }
}

enum PlannerDraft {
    private struct Entry: Decodable {
        let title: String
        let client: String
        let day: String
    }

    static func suggestions(from response: String, allowedDays: [String]) throws -> [PlannerTask] {
        guard response.utf8.count <= 65_536 else { throw PlannerDataError.invalidDraft }
        let text = response.trimmingCharacters(in: .whitespacesAndNewlines)
        let json: String
        if text.hasPrefix("```") {
            let lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
            guard lines.count >= 3,
                  let first = lines.first?.trimmingCharacters(in: .whitespaces).lowercased(),
                  first == "```json" || first == "```",
                  lines.last?.trimmingCharacters(in: .whitespaces) == "```" else {
                throw PlannerDataError.invalidDraft
            }
            json = lines.dropFirst().dropLast().joined(separator: "\n")
        } else {
            json = text
        }
        guard let entries = try? JSONDecoder().decode([Entry].self, from: Data(json.utf8)),
              entries.count <= 50 else { throw PlannerDataError.invalidDraft }
        let allowed = Set(allowedDays)
        return try entries.map { entry in
            guard allowed.contains(entry.day), let task = try? PlannerTask(
                title: entry.title, client: entry.client, day: entry.day
            ).validated() else { throw PlannerDataError.invalidDraft }
            return task
        }
    }
}
