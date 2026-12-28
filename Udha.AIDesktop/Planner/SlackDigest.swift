import Foundation

/// What was said in Slack since a moment, across every conversation the
/// user's tokens can read: channels they're in, DMs, group DMs and, where
/// the token allows it, public channels they haven't joined. Plain text for
/// the local model. Read-only: nothing is marked read and nothing is posted.
///
/// Threads are followed when their first message falls inside the window;
/// new replies to an older thread are not seen.
enum SlackDigest {
    struct Workspace: Sendable {
        var name: String
        var token: String
        var selfID: String
    }

    struct Result: Sendable {
        var sections: [String] = []
        var conversations = 0
        var messages = 0
        var skipped = 0
        var notes: [String] = []
    }

    // MARK: - Text

    /// Slack's markup made readable: mentions become names, channel links
    /// `#name`, `<url|label>` its label and `<url>` the URL.
    static func readable(_ text: String, names: [String: String]) -> String {
        var out = ""
        var rest = Substring(text)
        while let open = rest.firstIndex(of: "<") {
            out += rest[..<open]
            guard let close = rest[open...].firstIndex(of: ">") else {
                out += rest[open...]
                return unescape(out)
            }
            out += render(rest[rest.index(after: open)..<close], names: names)
            rest = rest[rest.index(after: close)...]
        }
        out += rest
        return unescape(out)
    }

    private static func render(_ inner: Substring, names: [String: String]) -> String {
        let parts = inner.split(separator: "|", maxSplits: 1, omittingEmptySubsequences: false)
        let target = String(parts[0])
        let label = parts.count > 1 ? String(parts[1]) : nil
        if target.hasPrefix("@") {
            let id = String(target.dropFirst())
            return "@" + (label ?? names[id] ?? id)
        }
        if target.hasPrefix("#") { return "#" + (label ?? String(target.dropFirst())) }
        if target.hasPrefix("!") { return "@" + (label ?? String(target.dropFirst())) }
        return label ?? target
    }

    private static func unescape(_ text: String) -> String {
        text.replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&amp;", with: "&")
    }

    // MARK: - Reading

    private static let keptSubtypes: Set<String> = ["thread_broadcast", "file_share"]
    private static let maxPages = 20
    private static let maxHistoryPages = 5
    private static let maxThreadsPerConversation = 20

    static func fetch(_ workspaces: [Workspace], since: Date, progress: (String) -> Void) async -> Result {
        var result = Result()
        let oldest = String(format: "%.6f", since.timeIntervalSince1970)
        for workspace in workspaces {
            if Task.isCancelled { break }
            let client = SlackAPIClient(token: workspace.token)
            progress("Reading \(workspace.name): members")
            let names = await memberNames(client)
            let conversations: [SlackConversation]
            do {
                conversations = try await allConversations(client)
            } catch {
                result.notes.append("\(workspace.name): couldn't list conversations (\(error.localizedDescription))")
                continue
            }
            for (index, conversation) in conversations.enumerated() {
                if Task.isCancelled { break }
                progress("Reading \(workspace.name): conversation \(index + 1) of \(conversations.count)")
                do {
                    let lines = try await messages(in: conversation, client: client, oldest: oldest,
                                                   names: names, selfID: workspace.selfID)
                    guard !lines.isEmpty else { continue }
                    result.conversations += 1
                    result.messages += lines.count
                    result.sections.append("## \(workspace.name) · \(label(conversation, names: names))\n"
                                           + lines.joined(separator: "\n"))
                } catch {
                    result.skipped += 1
                }
            }
        }
        return result
    }

    /// Conversations the user is in, then public ones they haven't joined
    /// (best effort: a token without that reach just adds none).
    private static func allConversations(_ client: SlackAPIClient) async throws -> [SlackConversation] {
        var byID: [String: SlackConversation] = [:]
        var order: [String] = []
        func add(_ list: [SlackConversation]) {
            for conversation in list where byID[conversation.id] == nil && !(conversation.isArchived ?? false) {
                byID[conversation.id] = conversation
                order.append(conversation.id)
            }
        }
        var cursor: String?
        var pages = 0
        repeat {
            let page = try await withRateLimitRetry {
                try await client.usersConversations(types: ["im", "mpim", "public_channel", "private_channel"], cursor: cursor)
            }
            guard page.ok else { throw SlackAPIError.slack(page.error ?? "unknown") }
            add(page.channels ?? [])
            cursor = page.responseMetadata?.nextCursor
            pages += 1
        } while !(cursor ?? "").isEmpty && pages < maxPages
        cursor = nil
        pages = 0
        repeat {
            guard let page = try? await withRateLimitRetry({
                try await client.conversationsList(types: ["public_channel"], cursor: cursor)
            }), page.ok else { break }
            add(page.channels ?? [])
            cursor = page.responseMetadata?.nextCursor
            pages += 1
        } while !(cursor ?? "").isEmpty && pages < maxPages
        return order.compactMap { byID[$0] }
    }

    private static func messages(in conversation: SlackConversation, client: SlackAPIClient, oldest: String,
                                 names: [String: String], selfID: String) async throws -> [String] {
        var raw: [SlackRawMessage] = []
        var cursor: String?
        var pages = 0
        repeat {
            let page = try await withRateLimitRetry {
                try await client.conversationsHistory(channel: conversation.id, oldest: oldest, limit: 200, cursor: cursor)
            }
            guard page.ok else { throw SlackAPIError.slack(page.error ?? "unknown") }
            raw += page.messages ?? []
            cursor = (page.hasMore ?? false) ? page.responseMetadata?.nextCursor : nil
            pages += 1
        } while !(cursor ?? "").isEmpty && pages < maxHistoryPages

        let since = Double(oldest) ?? 0
        var lines: [String] = []
        var threads = 0
        for message in raw.filter(isKept).sorted(by: { (Double($0.ts) ?? 0) < (Double($1.ts) ?? 0) }) {
            lines.append(line(message, names: names, selfID: selfID))
            guard (message.replyCount ?? 0) > 0, threads < maxThreadsPerConversation,
                  let latest = message.latestReply, (Double(latest) ?? 0) > since else { continue }
            threads += 1
            let replies = (try? await withRateLimitRetry {
                try await client.conversationsReplies(channel: conversation.id, ts: message.ts, oldest: oldest)
            })?.messages ?? []
            for reply in replies where reply.ts != message.ts && isKept(reply) {
                lines.append("    ↳ " + line(reply, names: names, selfID: selfID))
            }
        }
        return lines
    }

    private static func isKept(_ message: SlackRawMessage) -> Bool {
        if let subtype = message.subtype, !keptSubtypes.contains(subtype) { return false }
        return !(message.user == nil && message.botId != nil)
    }

    private static func line(_ message: SlackRawMessage, names: [String: String], selfID: String) -> String {
        let who = message.user == selfID ? "me" : (message.user.flatMap { names[$0] } ?? message.user ?? "someone")
        let text = readable(message.text ?? "", names: names).replacingOccurrences(of: "\n", with: " ")
        let when = stamp.string(from: Date(timeIntervalSince1970: Double(message.ts) ?? 0))
        return "[\(when)] \(who): \(text.prefix(600))"
    }

    private static let stamp: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "EEE HH:mm"
        return formatter
    }()

    private static func label(_ conversation: SlackConversation, names: [String: String]) -> String {
        if conversation.isIm == true {
            return "DM with " + (conversation.user.flatMap { names[$0] } ?? conversation.user ?? "someone")
        }
        if conversation.isMpim == true { return "group DM " + (conversation.name ?? conversation.id) }
        return "#" + (conversation.name ?? conversation.id) + ((conversation.isPrivate ?? false) ? " (private)" : "")
    }

    private static func memberNames(_ client: SlackAPIClient) async -> [String: String] {
        var names: [String: String] = [:]
        var cursor: String?
        var pages = 0
        repeat {
            guard let page = try? await withRateLimitRetry({ try await client.usersList(cursor: cursor) }),
                  page.ok else { break }
            for member in page.members ?? [] { names[member.id] = displayName(member) }
            cursor = page.responseMetadata?.nextCursor
            pages += 1
        } while !(cursor ?? "").isEmpty && pages < maxPages
        return names
    }

    private static func displayName(_ user: SlackUserProfile) -> String {
        if let name = user.profile?.displayName, !name.isEmpty { return name }
        if let name = user.profile?.realName, !name.isEmpty { return name }
        if let name = user.realName, !name.isEmpty { return name }
        return user.name ?? user.id
    }

    /// Slack's client already waits out one 429; reading every channel can
    /// hit the limit again, so wait twice more before giving up on a call.
    private static func withRateLimitRetry<T>(_ call: () async throws -> T) async throws -> T {
        for attempt in 0..<3 {
            do {
                return try await call()
            } catch SlackAPIError.http(429, _) where attempt < 2 {
                try await Task.sleep(nanoseconds: 20_000_000_000)
            }
        }
        return try await call()
    }
}
