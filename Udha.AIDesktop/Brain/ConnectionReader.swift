import Foundation

extension LiveConnection {
    private func check(folder: String, client: LiveClient) throws {
            let file = try ProjectFile(folder)
            if client != .brain, try !file.read().enabled { throw MemoryFailure("Project memory disabled.") }
            guard file.path == folder,
                  try ConnectionLibrary.load().available(client,folder:folder).contains(self)
            else { throw MemoryFailure("Connection disabled for this folder or agent.") }
        }
    @MainActor
    static func slackLookup(_ hint: String, in allowed: [LiveConnection], folder: String, client: LiveClient,
                            query: String, item: String) async throws -> LiveReport {
        let parts = hint.trimmingCharacters(in:.whitespacesAndNewlines).split(separator:":",omittingEmptySubsequences:false)
        guard (1...2).contains(parts.count), let last = parts.last, !last.isEmpty, last != "*", last != "#" else {
            throw MemoryFailure("Specify a Slack channel ID or #name.")
        }
        let candidates = allowed.filter {
            $0.allChannels && (parts.count == 1 || $0.workspace?.lowercased() == parts[0].lowercased())
        }.sorted { $0.existing?.restricted == true && $1.existing?.restricted != true }
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpShouldSetCookies = false
        let session = URLSession(configuration:config,delegate:InboxNoRedirect(),delegateQueue:nil)
        defer { session.invalidateAndCancel() }
        var match: (LiveConnection,String,String)?
        for source in candidates {
            try Task.checkCancellation()
            try source.check(folder:folder,client:client)
            guard let login = source.existing, let team = login.team else { continue }
            do {
                let token = try await login.credential(for:.slack)
                let channel = try await SlackChannel.resolve(String(last),token:token,team:team,session:session)
                guard match == nil else { throw MemoryFailure("Multiple matches. Use Workspace:#name.") }
                match = (source,channel.id,token)
            } catch SlackChannel.Lookup.missing { continue }
        }
        guard let (source,id,token) = match else {
            throw MemoryFailure("No accessible public channel matched. Check the channel ID, workspace and access.")
        }
        try Task.checkCancellation()
        return await source.read(folder:folder,client:client,query:query,item:item,verified:(id,token))
    }

    @MainActor
    func lookup(folder: String, client: LiveClient, query: String, item: String = "") async -> LiveReport {
        await read(folder:folder,client:client,query:query,item:item,verified:nil)
    }

    @MainActor
    private func read(folder: String, client: LiveClient, query: String, item: String, verified: (String,String)?) async -> LiveReport {
        let target = verified.map { LiveConnection(service:.slack,scope:$0.0) } ?? self
        func report(_ page: LivePage?, _ failure: String?) -> LiveReport {
            LiveReport(id:id,source:service.rawValue,scope:verified.map { (workspace ?? "Slack") + ":" + $0.0 } ?? scope,retrieved:Date().ISO8601Format(),page:page,failure:failure)
        }
        do {
            try check(folder:folder,client:client)
            guard query.utf8.count <= 512 else { throw MemoryFailure("Shorten the search.") }
            let page: LivePage
            if service == .meetily {
                let meeting = scope
                page = try await Task.detached(priority:.userInitiated) {
                    try MeetilyDatabase.withCopy { db in
                        let rows = try MeetilyDatabase.rows(db, """
                            select m.title,m.created_at,sp.status,sp.result from meetings m
                            left join summary_processes sp on sp.meeting_id=m.id where m.id=? limit 1
                            """, bind:[meeting])
                        guard let row = rows.first else { throw MemoryFailure("Meeting not found.") }
                        let summary = MeetilyDatabase.summary(status:row[2], result:row[3])
                        return LivePage(hits:[LiveHit(id:meeting,title:row[0] ?? "Meeting",
                            detail:String((summary ?? "Summary unavailable").prefix(1800)),updated:row[1])],
                            coverage:"Local meeting title and summary excerpt")
                    }
                }.value
            } else {
                let token: String
                do {
                    if let verified { token = verified.1 }
                    else if allChannels { throw MemoryFailure("Specify a channel.") }
                    else if let existing { token = try await existing.credential(for: service) }
                    else { token = try InboxKey.get(account) }
                    try check(folder:folder,client:client)
                }
                catch { throw MemoryFailure("Credential unavailable. Check the saved login or reconnect.") }
                let req = try target.request(token:token,item:item)
                let config = URLSessionConfiguration.ephemeral
                config.urlCache = nil
                config.httpShouldSetCookies = false
                config.timeoutIntervalForResource = 16
                let session = URLSession(configuration:config,delegate:InboxNoRedirect(),delegateQueue:nil)
                defer { session.invalidateAndCancel() }
                let (data,response) = try await session.data(for:req)
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                guard status == 200 else {
                    throw MemoryFailure(status == 429 ? "Rate limit reached. Try again later." : "Live request failed (HTTP \(status)). Check scope and access.")
                }
                page = try target.parse(JSONSerialization.jsonObject(with:data),item:item)
            }
            try check(folder:folder,client:client)
            // Agents page through the authorized, filtered source window. Brain keeps its current UI limit.
            let limit = client == .brain ? 20 : 100
            guard existing?.restricted == true else { return report(page.matching(query, limit: limit),nil) }
            func metadata(_ page: LivePage) -> LivePage {
                LivePage(hits:page.hits.map { LiveHit(id:$0.id,title:"Slack message",detail:$0.detail,link:$0.link,updated:$0.updated) },
                         coverage:page.coverage)
            }
            // An agent matches metadata only: a hit on a guessed word would
            // reveal the hidden text. In Brain it is the user searching.
            var safe = client == .brain ? metadata(page.matching(query, limit: limit)) : metadata(page).matching(query, limit: limit)
            safe.coverage += " · links and metadata only"
            return report(safe,nil)
        } catch {
            return report(nil,(error as? MemoryFailure)?.message ?? "Live read failed. No archived results substituted.")
        }
    }
}
