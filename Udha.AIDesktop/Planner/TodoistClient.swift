import Foundation

/// Todoist's REST API (v1). Every call is one request with the user's token.
nonisolated struct TodoistClient: Sendable {
    let token: String
    var base = URL(string: "https://api.todoist.com/api/v1")!

    nonisolated struct Project: Decodable, Hashable, Sendable {
        var id: String
        var name: String
        var inboxProject: Bool?
    }

    nonisolated struct Section: Decodable, Hashable, Sendable {
        var id: String
        var name: String
        var projectId: String
    }

    nonisolated struct Due: Decodable, Hashable, Sendable {
        var date: String
        var isRecurring: Bool?
        var string: String?
        /// The day part of `date`, which may also carry a time.
        var day: String { String(date.prefix(10)) }
    }

    nonisolated struct TodoTask: Decodable, Hashable, Sendable {
        var id: String
        var content: String
        var description: String?
        var projectId: String
        var sectionId: String?
        var labels: [String]?
        var due: Due?
        var priority: Int?
    }

    nonisolated struct Snapshot: Sendable {
        var projects: [Project]
        var sections: [Section]
        var tasks: [TodoTask]
    }

    nonisolated struct Failure: Error, LocalizedError {
        var message: String
        var errorDescription: String? { message }
    }

    // MARK: Reading

    func snapshot() async throws -> Snapshot {
        async let projects: [Project] = list("projects")
        async let sections: [Section] = list("sections")
        async let tasks: [TodoTask] = list("tasks")
        return try await Snapshot(projects: projects, sections: sections, tasks: tasks)
    }

    /// Follows `next_cursor` until every page is read.
    func list<T: Decodable>(_ path: String) async throws -> [T] {
        var items: [T] = [], cursor: String?
        for _ in 0..<50 {
            var query = [URLQueryItem(name: "limit", value: "200")]
            if let cursor { query.append(URLQueryItem(name: "cursor", value: cursor)) }
            let data = try await send("GET", path, query: query)
            if let page = try? Self.decoder.decode(TodoistPage<T>.self, from: data) {
                items += page.results
                cursor = page.nextCursor
                if cursor == nil { break }
            } else {
                return try Self.decoder.decode([T].self, from: data)
            }
        }
        return items
    }

    // MARK: Writing

    @discardableResult
    func add(content: String, projectId: String?, sectionId: String?, labels: [String], day: String?) async throws -> TodoTask {
        var body: [String: Any] = ["content": content]
        if let projectId { body["project_id"] = projectId }
        if let sectionId { body["section_id"] = sectionId }
        if !labels.isEmpty { body["labels"] = labels }
        if let day, !day.isEmpty { body["due_date"] = day }
        return try Self.decoder.decode(TodoTask.self, from: await send("POST", "tasks", body: body))
    }

    /// `day`: nil leaves the date alone, "" clears it.
    func update(id: String, content: String?, labels: [String]?, day: String?) async throws {
        var body: [String: Any] = [:]
        if let content { body["content"] = content }
        if let labels { body["labels"] = labels }
        if let day { if day.isEmpty { body["due_string"] = "no date" } else { body["due_date"] = day } }
        guard !body.isEmpty else { return }
        _ = try await send("POST", "tasks/\(id)", body: body)
    }

    enum Destination: Hashable, Sendable {
        case section(String), project(String)
        var body: [String: String] {
            switch self {
            case .section(let id): ["section_id": id]
            case .project(let id): ["project_id": id]
            }
        }
    }

    func move(id: String, to destination: Destination) async throws {
        _ = try await send("POST", "tasks/\(id)/move", body: destination.body)
    }

    func close(id: String) async throws { _ = try await send("POST", "tasks/\(id)/close") }
    func reopen(id: String) async throws { _ = try await send("POST", "tasks/\(id)/reopen") }
    func delete(id: String) async throws { _ = try await send("DELETE", "tasks/\(id)") }

    // MARK: Transport

    static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.keyDecodingStrategy = .convertFromSnakeCase
        return d
    }()

    private func send(_ method: String, _ path: String, query: [URLQueryItem] = [],
                      body: [String: Any]? = nil) async throws -> Data {
        var components = URLComponents(url: base.appending(path: path), resolvingAgainstBaseURL: false)!
        if !query.isEmpty { components.queryItems = query }
        var request = URLRequest(url: components.url!, timeoutInterval: 20)
        request.httpMethod = method
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let (data, response): (Data, URLResponse)
        do { (data, response) = try await URLSession.shared.data(for: request) } catch {
            throw Failure(message: "Todoist can't be reached: \(error.localizedDescription)")
        }
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else {
            let text = String(data: data.prefix(200), encoding: .utf8) ?? ""
            throw Failure(message: code == 401 || code == 403
                          ? "Todoist refused the token (HTTP \(code)). Check it in Settings → Keys."
                          : "Todoist \(method) \(path): HTTP \(code) \(text)")
        }
        return data
    }
}

nonisolated struct TodoistPage<T: Decodable>: Decodable {
    var results: [T]
    var nextCursor: String?
}

/// Pure mapping between Todoist's projects/sections and Planner clients. No network.
nonisolated struct TodoistPlannerMap: Sendable {
    let config: TodoistPlannerConfig
    let projects: [TodoistClient.Project]
    let sections: [TodoistClient.Section]

    private var work: TodoistClient.Project? { projects.first { $0.name == config.workProject } }
    private var personal: TodoistClient.Project? { projects.first { $0.name == config.personalProject } }

    /// Client names in the order the editor offers them.
    var clients: [String] { config.clientSections + [config.workClient, config.personalClient] }

    func label(for client: String) -> String? {
        config.clientSections.contains(client) ? client.lowercased() : nil
    }

    var clientLabels: Set<String> { Set(config.clientSections.map { $0.lowercased() }) }

    func client(of task: TodoistClient.TodoTask) -> String {
        if task.projectId == work?.id {
            if let s = sections.first(where: { $0.id == task.sectionId }), config.clientSections.contains(s.name) {
                return s.name
            }
            return config.workClient
        }
        if task.projectId == personal?.id { return config.personalClient }
        guard let project = projects.first(where: { $0.id == task.projectId }), project.inboxProject != true else { return "" }
        return project.name
    }

    /// Where a task for `client` goes: (project, section). Nil project means the Inbox.
    func placement(for client: String) -> (projectId: String?, sectionId: String?) {
        if config.clientSections.contains(client), let work {
            let section = sections.first { $0.projectId == work.id && $0.name == client }
            return (work.id, section?.id)
        }
        if client == config.workClient, let work { return (work.id, nil) }
        if client == config.personalClient, let personal { return (personal.id, nil) }
        if let other = projects.first(where: { $0.name == client }) { return (other.id, nil) }
        return (nil, nil)
    }

    /// The same place for a task that already exists. Moving needs a real id,
    /// so "no project" becomes the Inbox project's own id.
    func destination(for client: String) throws -> TodoistClient.Destination {
        let place = placement(for: client)
        if let section = place.sectionId { return .section(section) }
        if let project = place.projectId ?? projects.first(where: { $0.inboxProject == true })?.id { return .project(project) }
        throw TodoistClient.Failure(message: "Your Todoist Inbox wasn't found, so nothing was changed.")
    }

    /// The task's labels with its client label swapped for `client`'s.
    func labels(_ existing: [String], for client: String) -> [String] {
        var kept = existing.filter { !clientLabels.contains($0) }
        if let l = label(for: client) { kept.insert(l, at: 0) }
        return kept
    }
}
