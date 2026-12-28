import Foundation

/// One client as the Clients sheet edits it: plain text fields, plus the
/// client as config.json had it, so the rules the sheet doesn't show
/// (meeting words, calendar accounts, app words) survive an edit.
struct TimeClientDraft: Identifiable {
    var id = UUID()
    var name = ""
    var org = ""
    /// Comma-separated folder words.
    var folders = ""
    var original: TimeClient?

    init(name: String = "", org: String = "", folders: String = "", original: TimeClient? = nil) {
        self.name = name
        self.org = org
        self.folders = folders
        self.original = original
    }

    init(_ client: TimeClient) {
        self.init(name: client.name, org: client.org,
                  folders: (client.folderKeywords ?? []).joined(separator: ", "), original: client)
    }

    /// The clients to save, in the sheet's order. Blank rows are dropped.
    static func clients(from drafts: [TimeClientDraft]) throws -> [TimeClient] {
        var seen = Set<String>()
        var clients: [TimeClient] = []
        for draft in drafts {
            let name = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
            let org = draft.org.trimmingCharacters(in: .whitespacesAndNewlines)
            let folders = draft.folders.split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            if name.isEmpty && org.isEmpty && folders.isEmpty { continue }
            guard !name.isEmpty else { throw TimeClientDraftError.noName }
            guard name.count <= 100 else { throw TimeClientDraftError.nameTooLong }
            guard seen.insert(name.lowercased()).inserted else { throw TimeClientDraftError.duplicate(name) }
            var client = draft.original ?? TimeClient(name: name, org: org)
            client.name = name
            client.org = org
            client.folderKeywords = folders.isEmpty ? nil : folders
            clients.append(client)
        }
        return clients
    }
}

nonisolated enum TimeClientDraftError: LocalizedError, Equatable {
    case noName
    case nameTooLong
    case duplicate(String)

    var errorDescription: String? {
        switch self {
        case .noName: return "Give every client a name, or clear the row."
        case .nameTooLong: return "Use 100 characters or fewer for a client name."
        case .duplicate(let name): return "“\(name)” is listed twice."
        }
    }
}
