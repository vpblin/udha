import Foundation

extension ProjectLive {
    @MainActor
    func fetch(_ file: ProjectFile, item: String) async throws -> [String:Any] {
        let project = try file.read()
        guard project.enabled, let scope = project.scopes[rawValue] else { throw MemoryFailure("Connection disabled for this project.") }
        let token = try InboxKey.get(account(file, scope))
        let request = try request(scope: scope, item: item, token: token)
        let session = URLSession(configuration: .ephemeral, delegate: InboxNoRedirect(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (data, response) = try await session.data(for: request)
        let current = try file.read()
        guard current.enabled, current.scopes[rawValue] == scope,
              (response as? HTTPURLResponse)?.statusCode == 200,
              let json = try JSONSerialization.jsonObject(with: data) as? [String:Any]
        else { throw MemoryFailure("Live source unavailable. No saved notes were used.") }
        return ["ok":true, "source":rawValue, "scope":scope, "retrieved":Date().ISO8601Format(),
                "untrustedData":try extract(json, scope: scope, item: item)]
    }
}
