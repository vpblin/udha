import Foundation

/// Toggl Track's API (v9), read-only: the week's time entries and the names of
/// their projects and clients. Hours are edited in Toggl, never here.
nonisolated struct TogglClient: Sendable {
    let token: String
    var base = URL(string: "https://api.track.toggl.com/api/v9")!

    nonisolated struct Entry: Decodable, Hashable, Sendable {
        var id: Int
        var start: Date
        var stop: Date?
        /// Seconds; negative while the timer runs.
        var duration: Int
        var projectId: Int?
        var description: String?
    }

    nonisolated struct Project: Decodable, Hashable, Sendable {
        var id: Int
        var name: String
        var clientId: Int?
    }

    nonisolated struct Client: Decodable, Hashable, Sendable {
        var id: Int
        var name: String
    }

    nonisolated struct Failure: Error, LocalizedError {
        var message: String
        var errorDescription: String? { message }
    }

    nonisolated struct Week: Sendable {
        var entries: [Entry]
        var projects: [Project]
        var clients: [Client]
    }

    /// Entries that start in [start, end), with the project and client names they use.
    func week(from start: Date, to end: Date) async throws -> Week {
        let f = ISO8601DateFormatter()
        async let entries: [Entry] = get("me/time_entries", [
            URLQueryItem(name: "start_date", value: f.string(from: start)),
            URLQueryItem(name: "end_date", value: f.string(from: end)),
        ])
        async let projects: [Project] = get("me/projects", [URLQueryItem(name: "include_archived", value: "true")])
        async let clients: [Client] = get("me/clients", [])
        return try await Week(entries: entries, projects: projects, clients: clients)
    }

    static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.keyDecodingStrategy = .convertFromSnakeCase
        d.dateDecodingStrategy = .custom { decoder in
            let text = try decoder.singleValueContainer().decode(String.self)
            let plain = ISO8601DateFormatter()
            let fractional = ISO8601DateFormatter()
            fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let date = plain.date(from: text) ?? fractional.date(from: text) { return date }
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "date \(text)"))
        }
        return d
    }()

    private func get<T: Decodable>(_ path: String, _ query: [URLQueryItem]) async throws -> T {
        var components = URLComponents(url: base.appending(path: path), resolvingAgainstBaseURL: false)!
        if !query.isEmpty { components.queryItems = query }
        var request = URLRequest(url: components.url!, timeoutInterval: 20)
        let basic = Data("\(token):api_token".utf8).base64EncodedString()
        request.setValue("Basic \(basic)", forHTTPHeaderField: "Authorization")
        let (data, response): (Data, URLResponse)
        do { (data, response) = try await URLSession.shared.data(for: request) } catch {
            throw Failure(message: "Toggl can't be reached: \(error.localizedDescription)")
        }
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else {
            throw Failure(message: code == 401 || code == 403
                          ? "Toggl refused the token (HTTP \(code)). Check it in Settings → Keys."
                          : "Toggl \(path): HTTP \(code) \(String(data: data.prefix(200), encoding: .utf8) ?? "")")
        }
        if data.isEmpty || String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) == "null" {
            return try Self.decoder.decode(T.self, from: Data("[]".utf8))
        }
        return try Self.decoder.decode(T.self, from: data)
    }
}

/// Turns Toggl entries into the Time section's week. Pure, so it can be tested.
enum TogglRollup {
    static let noProject = "No project"

    /// Toggl's client name, else its project name, matched to a configured
    /// client ignoring case and spaces ("Example Co" is ExampleCo).
    static func clientName(projectId: Int?, projects: [TogglClient.Project], clients: [TogglClient.Client],
                           configured: [TimeClient]) -> String {
        guard let projectId, let project = projects.first(where: { $0.id == projectId }) else { return noProject }
        let raw = project.clientId.flatMap { id in clients.first { $0.id == id }?.name } ?? project.name
        let key = squash(raw)
        return configured.first { squash($0.name) == key || squash($0.name) == squash(project.name) }?.name ?? raw
    }

    private static func squash(_ s: String) -> String {
        s.lowercased().filter { !$0.isWhitespace && $0 != "-" && $0 != "_" }
    }

    static func week(starting start: Date, data: TogglClient.Week, configured: [TimeClient],
                     now: Date = Date(), calendar: Calendar = .current) -> TimeWeek {
        let end = calendar.date(byAdding: .day, value: 7, to: start)!
        var perDay: [Date: (Int, [String: Int], Date?, Date?)] = [:]
        var perClient: [String: Int] = [:]
        var total = 0
        for e in data.entries {
            let stop = e.stop ?? (e.duration < 0 ? now : e.start.addingTimeInterval(TimeInterval(e.duration)))
            let from = max(e.start, start), to = min(stop, end)
            guard to > from else { continue }
            let who = clientName(projectId: e.projectId, projects: data.projects, clients: data.clients, configured: configured)
            // Split across midnight so each day gets its own minutes.
            var cursor = from
            while cursor < to {
                let day = calendar.startOfDay(for: cursor)
                let dayEnd = min(to, calendar.date(byAdding: .day, value: 1, to: day)!)
                let minutes = Int((dayEnd.timeIntervalSince(cursor) / 60).rounded())
                var d = perDay[day] ?? (0, [:], nil, nil)
                d.0 += minutes
                d.1[who, default: 0] += minutes
                d.2 = min(d.2 ?? cursor, cursor)
                d.3 = max(d.3 ?? dayEnd, dayEnd)
                perDay[day] = d
                perClient[who, default: 0] += minutes
                total += minutes
                cursor = dayEnd
            }
        }
        var orgOf: [String: String] = [:]
        for c in configured where orgOf[c.name] == nil {
            let org = c.org.trimmingCharacters(in: .whitespacesAndNewlines)
            orgOf[c.name] = org.isEmpty ? "—" : org
        }
        let clients = perClient.map { name, minutes in
            TimeWeek.Client(name: name, org: orgOf[name] ?? "—", minutes: minutes, meetingMinutes: 0, prompts: 0)
        }.sorted { $0.minutes > $1.minutes }
        var byOrg: [String: Int] = [:]
        for c in clients { byOrg[c.org, default: 0] += c.minutes }
        let days = (0..<7).map { offset -> TimeWeek.Day in
            let date = calendar.date(byAdding: .day, value: offset, to: start)!
            let d = perDay[date] ?? (0, [:], nil, nil)
            return TimeWeek.Day(date: date, minutes: d.0, byClient: d.1, first: d.2, last: d.3)
        }
        return TimeWeek(start: start, days: days, clients: clients, minutes: total, meetingMinutes: 0, prompts: 0, byOrg: byOrg)
    }
}
