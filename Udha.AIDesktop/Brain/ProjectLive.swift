import Foundation

enum ProjectLive: String, CaseIterable, Identifiable {
    case slack = "Slack", github = "GitHub", linear = "Linear"
    var id: String { rawValue }
    var hint: String {
        switch self {
        case .slack: "Channel ID (C…)"
        case .github: "owner/repository"
        case .linear: "Team key (ABC)"
        }
    }
    func accepts(_ scope: String) -> Bool {
        let pattern = switch self {
        case .slack: #"^C[A-Z0-9]{6,24}$"#
        case .github: #"^[a-zA-Z0-9-]+/[a-zA-Z0-9_-][a-zA-Z0-9._-]*$"#
        case .linear: #"^[A-Z][A-Z0-9]{0,19}$"#
        }
        return scope.range(of: pattern, options: .regularExpression) != nil && !scope.contains("\n")
    }
    func account(_ file: ProjectFile, _ scope: String) -> String { "memory-\(file.key)-\(rawValue)-\(scope)" }

    func request(scope: String, item: String, token: String) throws -> URLRequest {
        guard accepts(scope), !token.isEmpty else { throw MemoryFailure("Invalid connection scope or credential.") }
        var request: URLRequest
        switch self {
        case .slack:
            guard item.isEmpty || item.range(of: #"^[0-9]{10}\.[0-9]{6}$"#, options: .regularExpression) != nil
            else { throw MemoryFailure("Use a Slack thread timestamp or leave blank for recent messages.") }
            let method = item.isEmpty ? "history" : "replies"
            request = URLRequest(url: URL(string: "https://slack.com/api/conversations.\(method)?channel=\(scope)&limit=15" + (item.isEmpty ? "" : "&ts=\(item)"))!)
        case .github, .linear:
            guard item.range(of: #"^[1-9][0-9]{0,9}$"#, options: .regularExpression) != nil else { throw MemoryFailure("Enter an issue number.") }
            if self == .github {
                request = URLRequest(url: URL(string: "https://api.github.com/repos/\(scope)/issues/\(item)")!)
            } else {
                request = URLRequest(url: URL(string: "https://api.linear.app/graphql")!)
                request.httpMethod = "POST"
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                request.httpBody = try JSONSerialization.data(withJSONObject: [
                    "query": "query ReadIssue($id:String!){issue(id:$id){identifier title state{name} updatedAt url}}",
                    "variables": ["id":"\(scope)-\(item)"]])
            }
        }
        request.setValue(self == .linear ? token : "Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.timeoutInterval = 12
        return request
    }

    func extract(_ json: [String:Any], scope: String, item: String) throws -> [String:Any] {
        let unavailable = MemoryFailure("Live lookup failed or access was denied. No saved notes were used.")
        switch self {
        case .slack:
            guard json["ok"] as? Bool == true, let messages = json["messages"] as? [[String:Any]] else { throw unavailable }
            return ["messages": messages.prefix(15).map { row in
                let ts = row["ts"] as? String ?? ""
                return ["timestamp":ts, "text":String((row["text"] as? String ?? "").prefix(600)),
                        "url":"https://slack.com/archives/\(scope)/p\(ts.replacingOccurrences(of: ".", with: ""))"]
            }, "more":json["has_more"] as? Bool ?? false]
        case .github:
            guard json["number"] as? Int == Int(item), json["html_url"] != nil else { throw unavailable }
            return json.filter { ["title","state","html_url","updated_at","number","comments"].contains($0.key) }
        case .linear:
            guard json["errors"] == nil, let data = json["data"] as? [String:Any],
                  let issue = data["issue"] as? [String:Any], issue["identifier"] as? String == "\(scope)-\(item)" else { throw unavailable }
            return issue
        }
    }

}
