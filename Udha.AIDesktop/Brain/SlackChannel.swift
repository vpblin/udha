import Foundation

struct SlackChannel {
    enum Lookup: Error { case missing }
    let id: String
    let name: String
    typealias Object = [String:Any]

    static func resolve(_ hint: String, token: String, team: String, session: URLSession) async throws -> Self {
        let failure = MemoryFailure("Cannot verify this public channel. Check the workspace, channel and Slack permissions.")
        func fetch(_ method: String, _ query: [String:String] = [:]) async throws -> Object {
            var url = URLComponents(string:"https://slack.com/api/" + method)!
            url.queryItems = query.map { URLQueryItem(name:$0.key,value:$0.value) }
            var request = URLRequest(url:url.url!,timeoutInterval:8)
            request.setValue("Bearer " + token,forHTTPHeaderField:"Authorization")
            let (data,response) = try await session.data(for:request)
            guard (response as? HTTPURLResponse)?.statusCode == 200,
                  let obj = try JSONSerialization.jsonObject(with:data) as? Object,
                  obj["ok"] as? Bool != nil else { throw failure }
            if obj["error"] as? String == "channel_not_found" { throw Lookup.missing }
            guard obj["ok"] as? Bool == true else { throw failure }
            return obj
        }
        guard try await fetch("auth.test")["team_id"] as? String == team else { throw failure }
        func channel(_ row: Object) -> Self? {
            guard let id = row["id"] as? String, LiveService.slack.accepts(id),
                  let name = row["name"] as? String, !name.isEmpty,
                  row["is_channel"] as? Bool == true, row["is_private"] as? Bool == false,
                  row["is_archived"] as? Bool == false, (row["is_ext_shared"] as? NSNumber) === kCFBooleanFalse
            else { return nil }
            return Self(id:id,name:name)
        }
        if LiveService.slack.accepts(hint) {
            guard let row = try await fetch("conversations.info",["channel":hint])["channel"] as? Object,
                  let result = channel(row), result.id == hint else { throw failure }
            return result
        }
        let name = (hint.hasPrefix("#") ? String(hint.dropFirst()) : hint).lowercased()
        guard !name.isEmpty, name.count <= 80 else { throw failure }
        var query = ["types":"public_channel","exclude_archived":"true","limit":"200"]
        var seen = Set<String>()
        repeat {
            try Task.checkCancellation()
            let obj = try await fetch("conversations.list",query)
            guard let rows = obj["channels"] as? [Object] else { throw failure }
            if let result = rows.compactMap(channel).first(where: { $0.name.lowercased() == name }) { return result }
            guard let next = (obj["response_metadata"] as? Object)?["next_cursor"] as? String,
                  !next.isEmpty else { throw Lookup.missing }
            guard seen.insert(next).inserted else { throw failure }
            query["cursor"] = next
        } while seen.count < 50
        throw failure
    }
}
