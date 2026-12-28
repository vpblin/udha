import Foundation

/// One open Linear issue assigned to the user, as the planner shows it.
struct LinearIssue: Equatable, Sendable {
    var identifier: String
    var title: String
    var state: String
    var priority: String
    var due: String?
    var project: String?
    var url: String
    /// The not-yet-done issues that block this one.
    var blockedBy: [String] = []

    var line: String {
        let blocked = blockedBy.isEmpty ? nil : "blocked by " + blockedBy.joined(separator: ", ")
        return ([identifier, title, state, priority] + [due.map { "due \($0)" }, project, blocked].compactMap { $0 })
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
    }
}

nonisolated enum LinearError: LocalizedError, Equatable {
    case api(String)
    case http(Int)
    case unreadable

    var errorDescription: String? {
        switch self {
        case .api(let message): return "Linear: \(message)"
        case .http(let status): return "Linear answered HTTP \(status)"
        case .unreadable: return "Linear's reply couldn't be read"
        }
    }
}

/// Read-only access to Linear's GraphQL API with a personal API key, sent
/// as `Authorization: <key>` (no "Bearer"; that is for OAuth tokens).
enum LinearClient {
    static let endpoint = URL(string: "https://api.linear.app/graphql")!

    /// A "blocks" link in `inverseRelations` names the issue that blocks
    /// this one. Linear keeps the link after the blocker is done, so it
    /// only counts while the blocker's state is one of these.
    private static let notDoneStateTypes: Set<String> = ["triage", "backlog", "unstarted", "started"]

    /// About 7,100 of Linear's 10,000 complexity points per query; most of
    /// it is the relations, 100 issues × 20.
    static let assignedOpenIssuesQuery = """
    query AssignedOpenIssues {
      viewer {
        assignedIssues(first: 100, orderBy: updatedAt,
                       filter: { state: { type: { nin: ["completed", "canceled"] } } }) {
          nodes {
            identifier title url priorityLabel dueDate
            state { name type }
            team { key }
            project { name }
            inverseRelations(first: 20) { nodes { type issue { identifier state { type } } } }
          }
        }
      }
    }
    """

    static func fetchAssignedOpenIssues(apiKey: String) async throws -> [LinearIssue] {
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(apiKey, forHTTPHeaderField: "Authorization")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["query": assignedOpenIssuesQuery])
        let (data, response) = try await URLSession.shared.data(for: request)
        do {
            return try issues(from: data)
        } catch LinearError.unreadable {
            throw LinearError.http((response as? HTTPURLResponse)?.statusCode ?? -1)
        }
    }

    private struct Envelope: Decodable {
        struct Problem: Decodable { var message: String }
        struct Payload: Decodable { var viewer: Viewer }
        struct Viewer: Decodable { var assignedIssues: Connection }
        struct Connection: Decodable { var nodes: [Node] }
        struct Node: Decodable {
            var identifier: String
            var title: String
            var url: String
            var priorityLabel: String?
            var dueDate: String?
            var state: Named?
            var project: Named?
            var inverseRelations: Relations?
        }
        struct Named: Decodable { var name: String }
        struct Relations: Decodable { var nodes: [Relation] }
        struct Relation: Decodable {
            struct Source: Decodable {
                struct State: Decodable { var type: String }
                var identifier: String
                var state: State?
            }
            var type: String
            var issue: Source?
        }

        var data: Payload?
        var errors: [Problem]?
    }

    static func issues(from data: Data) throws -> [LinearIssue] {
        guard let envelope = try? JSONDecoder().decode(Envelope.self, from: data) else { throw LinearError.unreadable }
        if let message = envelope.errors?.first?.message { throw LinearError.api(message) }
        guard let nodes = envelope.data?.viewer.assignedIssues.nodes else { throw LinearError.unreadable }
        return nodes.map { node in
            let blockers = (node.inverseRelations?.nodes ?? []).compactMap { relation -> String? in
                guard relation.type == "blocks", let source = relation.issue,
                      notDoneStateTypes.contains(source.state?.type ?? "") else { return nil }
                return source.identifier
            }
            return LinearIssue(identifier: node.identifier, title: node.title, state: node.state?.name ?? "",
                               priority: node.priorityLabel ?? "", due: node.dueDate, project: node.project?.name,
                               url: node.url, blockedBy: blockers)
        }
    }
}
