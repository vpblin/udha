import Foundation

enum LiveClient: String, Codable, CaseIterable, Identifiable {
    case brain = "Brain", claude = "Claude", codex = "Codex"
    var id: String { rawValue }
}

enum LiveService: String, Codable, CaseIterable, Identifiable {
    case slack = "Slack", github = "GitHub", linear = "Linear", notion = "Notion"
    case todoist = "Todoist", toggl = "Toggl", meetily = "Meetily"
    var id: String { rawValue }
    var hint: String {
        switch self {
        case .slack: "Channel ID (C…)"
        case .github: "Owner/repository"
        case .linear: "Team key (ABC)"
        case .notion: "Page ID (32 hexadecimal digits)"
        case .todoist: "Project ID"
        case .toggl: "Numeric project ID"
        case .meetily: "Meeting ID"
        }
    }
    func accepts(_ scope: String) -> Bool {
        if let legacy = ProjectLive(rawValue: rawValue) { return legacy.accepts(scope) }
        let pattern = switch self {
        case .notion: #"^[a-fA-F0-9]{32}$"#
        case .toggl: #"^[1-9][0-9]{0,17}$"#
        default: #"^[a-zA-Z0-9_-]{1,100}$"#
        }
        return !scope.contains("\n") && scope.range(of: pattern, options: .regularExpression) != nil
    }
}

enum ExistingLogin: Codable, Equatable, Hashable {
    case github(String)
    case slack(String)
    case restrictedSlack(String)
    case restrictedLinear

    var team: String? {
        switch self {
        case .slack(let id), .restrictedSlack(let id): id
        default: nil
        }
    }
    var restricted: Bool {
        if case .restrictedSlack = self { return true }
        return false
    }
    case udha

    func supports(_ service: LiveService) -> Bool {
        switch self {
        case .github: service == .github
        case .slack, .restrictedSlack: service == .slack
        case .restrictedLinear: service == .linear
        case .udha: [.linear, .todoist, .toggl].contains(service)
        }
    }
}

struct LiveConnection: Codable, Identifiable, Equatable {
    var id = UUID()
    let service: LiveService
    let scope: String
    var access: [String:Set<LiveClient>] = [:]
    // Omitted in older registries and for credentials owned by this source.
    var existing: ExistingLogin?
    var workspace: String?
    var allChannels: Bool { service == .slack && scope == "*" && existing?.team != nil }
    var channelLabel: String { allChannels ? (workspace ?? "Slack") + " · All public channels" : scope }

    var account: String { "udha-live-" + id.uuidString }
    func allows(_ client: LiveClient, folder: String) -> Bool {
        (existing?.supports(service) ?? true) && (allChannels || service.accepts(scope)) && access[folder]?.contains(client) == true
    }
}

struct ConnectionLibrary: Codable, Equatable {
    var folders: [String] = []
    var sources: [LiveConnection] = []
    static var url: URL {
        URL.applicationSupportDirectory.appendingPathComponent("Udha.AI/Connections.json")
    }
    static func load(from path: URL = url) throws -> Self {
        guard FileManager.default.fileExists(atPath: path.path) else { return Self() }
        return try JSONDecoder().decode(Self.self, from: Data(contentsOf: path))
    }
    func persist(to path: URL = url) throws {
        try FileManager.default.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true,
                                               attributes: [.posixPermissions: 0o700])
        try JSONEncoder().encode(self).write(to: path, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path.path)
    }
    func available(_ client: LiveClient, folder: String) -> [LiveConnection] {
        sources.filter { $0.allows(client, folder: folder) }
    }
    mutating func grant(_ id: UUID, folder: String, client: LiveClient, enabled: Bool) throws {
        guard folders.contains(folder), let index = sources.firstIndex(where: { $0.id == id })
        else { throw MemoryFailure("Folder or connection no longer available.") }
        if enabled { sources[index].access[folder, default: []].insert(client) }
        else { sources[index].access[folder]?.remove(client) }
    }
}

struct LiveHit: Identifiable, Codable {
    let id: String
    let title: String
    var detail = ""
    var link: String?
    var updated: String?
}

struct LivePage: Codable {
    var hits: [LiveHit]
    var coverage: String
    func matching(_ query: String, limit: Int = 20) -> LivePage {
        let words = query.split(whereSeparator: \.isWhitespace).map(String.init)
        let phrase = words.joined(separator:" ")
        // Keep source order within each tier. In particular, a request for
        // recent updates still returns the latest messages first.
        var exact = [LiveHit](), phrases = [LiveHit](), others = [LiveHit]()
        for hit in hits {
            let haystack = "\(hit.id) \(hit.title) \(hit.detail)"
            guard words.allSatisfy({ haystack.localizedCaseInsensitiveContains($0) }) else { continue }
            if !phrase.isEmpty && hit.id.caseInsensitiveCompare(phrase) == .orderedSame { exact.append(hit) }
            else if words.count > 1 && hit.title.localizedCaseInsensitiveContains(phrase) { phrases.append(hit) }
            else { others.append(hit) }
        }
        let matches = exact + phrases + others
        return LivePage(hits: Array(matches.prefix(limit)), coverage: coverage + " · \(matches.count) matches" +
                        (matches.count > limit ? " · showing first \(limit)" : ""))
    }
}

struct LiveReport: Identifiable, Codable {
    let id: UUID
    let source: String
    let scope: String
    let retrieved: String
    let page: LivePage?
    let failure: String?
}
