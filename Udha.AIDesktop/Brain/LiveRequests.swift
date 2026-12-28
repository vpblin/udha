import Foundation

extension LiveConnection {
    /// Search terms stay on this Mac. Only fixed API routes and validated scope IDs leave it.
    func request(token: String, item: String = "") throws -> URLRequest {
        guard service.accepts(scope), !token.isEmpty, !token.contains("\n"), !token.contains("\r")
        else { throw MemoryFailure("Invalid credential or scope.") }
        if !item.isEmpty {
            guard let lookup = ProjectLive(rawValue: service.rawValue) else { throw MemoryFailure("Item lookup unsupported.") }
            var request = try lookup.request(scope: scope, item: item, token: token)
            if existing == .restrictedLinear {
                request.httpBody = try JSONSerialization.data(withJSONObject:[
                    "query":"query ReadIssue($id:String!){issue(id:$id){identifier state{type} updatedAt}}",
                    "variables":["id":"\(scope)-\(item)"]])
            }
            return request
        }
        var header = "Bearer " + token
        let route: String
        switch service {
        case .slack: route = "https://slack.com/api/conversations.history?channel=\(scope)&limit=100"
        case .github: route = "https://api.github.com/repos/\(scope)/issues?state=all&sort=updated&direction=desc&per_page=100"
        case .linear: route = "https://api.linear.app/graphql"; header = token
        case .notion: route = "https://api.notion.com/v1/blocks/\(scope)/children?page_size=100"
        case .todoist: route = "https://api.todoist.com/api/v1/tasks?project_id=\(scope)&limit=100"
        case .toggl:
            route = "https://api.track.toggl.com/api/v9/me/time_entries"
            header = "Basic " + Data("\(token):api_token".utf8).base64EncodedString()
        case .meetily: throw MemoryFailure("Meetily is local.")
        }
        guard let url = URL(string: route) else { throw MemoryFailure("Invalid API route.") }
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 12)
        req.setValue(header, forHTTPHeaderField: "Authorization")
        if service == .notion { req.setValue("2025-09-03", forHTTPHeaderField: "Notion-Version") }
        if service == .linear {
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONSerialization.data(withJSONObject: [
                "query":existing == .restrictedLinear ?
                    "query Recent($key:String!){issues(first:100,orderBy:updatedAt,filter:{team:{key:{eq:$key}}}){nodes{identifier state{type} updatedAt}}}" :
                    "query Recent($key:String!){issues(first:100,orderBy:updatedAt,filter:{team:{key:{eq:$key}}}){nodes{identifier title state{name} updatedAt url}}}",
                "variables":["key":scope]])
        }
        return req
    }

    func parse(_ raw: Any, item: String = "") throws -> LivePage {
        typealias Object = [String:Any]
        let failed = MemoryFailure("Source unavailable or response incomplete.")
        let obj = raw as? Object ?? [:]
        func text(_ row: Object, _ key: String) -> String { String((row[key] as? String ?? "").prefix(650)) }
        func number(_ row: Object, _ key: String) -> String { (row[key] as? NSNumber)?.stringValue ?? "" }
        var hits: [LiveHit] = []
        let coverage: String
        switch service {
        case .slack:
            guard obj["ok"] as? Bool == true, let rows = obj["messages"] as? [Object] else { throw failed }
            let cursor = (obj["response_metadata"] as? Object)?["next_cursor"] as? String ?? ""
            let partial = obj["has_more"] as? Bool == true || !cursor.isEmpty
            coverage = (item.isEmpty ? "Recent channel messages" : "Thread") + " · \(rows.count) messages" +
                (partial ? (item.isEmpty ? " · partial history" : " · partial history, newer replies may be missing") : "")
            for row in rows {
                let ts = text(row,"ts")
                guard ts.range(of: #"^[0-9]{10}\.[0-9]{6}$"#,options:.regularExpression) != nil,
                      item.isEmpty || ts == item || text(row,"thread_ts") == item else { throw failed }
                let parent = text(row,"thread_ts")
                guard parent.isEmpty || parent.range(of: #"^[0-9]{10}\.[0-9]{6}$"#,options:.regularExpression) != nil else { throw failed }
                let thread = parent.isEmpty ? ts : parent
                hits.append(LiveHit(id:ts,title:text(row,"text"),detail:"Thread \(thread) · \(number(row,"reply_count").isEmpty ? "0" : number(row,"reply_count")) replies",
                    link:"https://slack.com/archives/\(scope)/p\(ts.replacingOccurrences(of: ".", with: ""))",
                    updated:Double(ts).map { Date(timeIntervalSince1970:$0).ISO8601Format() }))
            }
            if !item.isEmpty { hits.sort { $0.id > $1.id } }
        case .github:
            guard let rows = item.isEmpty ? raw as? [Object] : [obj] else { throw failed }
            coverage = item.isEmpty ? "Up to 100 recently updated issues and pull requests" : "Issue or pull request"
            for row in rows {
                let n = number(row,"number")
                guard !n.isEmpty, item.isEmpty || n == item, !text(row,"title").isEmpty else { throw failed }
                let path = row["pull_request"] == nil ? "issues" : "pull"
                hits.append(LiveHit(id:n,title:"#\(n)  " + text(row,"title"),detail:text(row,"state"),
                                    link:"https://github.com/\(scope)/\(path)/\(n)",updated:text(row,"updated_at")))
            }
        case .linear:
            guard obj["errors"] == nil, let data = obj["data"] as? Object else { throw failed }
            let rows: [Object]
            if !item.isEmpty, let issue = data["issue"] as? Object { rows = [issue] }
            else if item.isEmpty, let nodes = (data["issues"] as? Object)?["nodes"] as? [Object] { rows = nodes }
            else { throw failed }
            coverage = item.isEmpty ? "Up to 100 recently updated issues" : "Issue"
            for row in rows {
                let key = text(row,"identifier"), url = text(row,"url")
                guard key.hasPrefix(scope+"-"), item.isEmpty || key == "\(scope)-\(item)" else { throw failed }
                if existing == .restrictedLinear {
                    let status = text(row["state"] as? Object ?? [:],"type")
                    guard key.range(of:"^" + scope + "-[0-9]+$",options:.regularExpression) != nil,
                          ["triage","backlog","unstarted","started","completed","canceled","duplicate"].contains(status)
                    else { throw failed }
                    hits.append(LiveHit(id:key,title:key,detail:status))
                    continue
                }
                hits.append(LiveHit(id:key,title:key+"  "+text(row,"title"),detail:text(row["state"] as? Object ?? [:],"name"),
                                    link:url.hasPrefix("https://linear.app/") ? url : nil,updated:text(row,"updatedAt")))
            }
        case .notion:
            guard let rows = obj["results"] as? [Object] else { throw failed }
            coverage = "First 100 top-level text blocks only"
            for row in rows {
                let type = text(row,"type"), id = text(row,"id")
                guard let body = row[type] as? Object, let parts = body["rich_text"] as? [Object] else { continue }
                let title = String(parts.map { text($0,"plain_text") }.joined().prefix(650))
                guard !title.isEmpty else { continue }
                hits.append(LiveHit(id:id,title:title,detail:type,link:"https://www.notion.so/\(scope)#\(id.replacingOccurrences(of:"-",with:""))",updated:text(row,"last_edited_time")))
            }
        case .todoist:
            guard let rows = obj["results"] as? [Object] else { throw failed }
            coverage = "First 100 active tasks in this project"
            for row in rows where text(row,"project_id") == scope {
                let id = text(row,"id")
                hits.append(LiveHit(id:id,title:text(row,"content"),detail:text(row["due"] as? Object ?? [:],"date"),
                                    link:"https://app.todoist.com/app/task/\(id)",updated:text(row,"updated_at")))
            }
        case .toggl:
            guard let rows = raw as? [Object] else { throw failed }
            coverage = "Recent personal time entries filtered by project"
            for row in rows where number(row,"project_id") == scope {
                let seconds = row["duration"] as? Int ?? 0
                hits.append(LiveHit(id:number(row,"id"),title:text(row,"description"),detail:seconds < 0 ? "Running" : "\(seconds / 60) min",
                                    link:"https://track.toggl.com/timer",updated:text(row,"start")))
            }
        case .meetily: throw failed
        }
        return LivePage(hits:hits,coverage:coverage)
    }
}
