import Foundation

// The production transport is compiled against fake local adapters and an
// intercepted URLSession. No credentials, remote servers or real DB are used.
let fixtureDir = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("build/network-\(UUID())")
extension ExistingLogin {
    func credential(for service: LiveService) async throws -> String {
        if let team, team != "fixture" { return team }
        precondition(self == .slack("fixture") && service == .slack)
        return "synthetic"
    }
}
enum InboxKey {
    static func get(_ key: String) throws -> String { fatalError("Unexpected credential fallback") }
}

enum MeetilyDatabase {
    static func withCopy<T>(_ body: (Int) throws -> T) throws -> T { try body(1) }
    static func rows(_ db: Int,_ sql:String,bind:[String]) throws -> [[String?]] {
        precondition(bind == ["testmeeting"] && sql.contains("where m.id=?"))
        return [["Synthetic meeting","2026-01-01","completed","summary"]]
    }
    static func summary(status:String?,result:String?) -> String? { result }
}
final class FixtureProtocol: URLProtocol, @unchecked Sendable {
    static var requests = 0
    static var history = 0
    static var sharing = #","is_ext_shared":false"#
    static var order = [String]()
    static var status = 200
    static var revoke = false
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        Self.requests += 1
        precondition(request.url?.host == "slack.com")
        let team = String(request.value(forHTTPHeaderField:"Authorization")!.dropFirst(7))
        precondition(["synthetic","first","second"].contains(team))
        if Self.revoke {
            var settings = try! ConnectionLibrary.load()
            settings.sources = []
            try! settings.persist()
        }
        let response = HTTPURLResponse(url:request.url!,statusCode:Self.status,httpVersion:nil,headerFields:nil)!
        client?.urlProtocol(self,didReceive:response,cacheStoragePolicy:.notAllowed)
        let body: String
        let channel = #"{"id":"C12345678","name":"general","is_private":false,"is_archived":false,"is_channel":true\#(Self.sharing)}"#
        switch request.url!.lastPathComponent {
        case "auth.test":
            Self.order.append(team)
            body = #"{"ok":true,"team_id":"\#(team)"}"#
        case "conversations.list":
            body = #"{"ok":true,"channels":[\#(channel)]}"#
        case "conversations.info":
            if request.url!.absoluteString.contains("C99999999") {
                body = #"{"ok":true,"channel":{"id":"C99999999","name":"private","is_private":true,"is_archived":false,"is_channel":true}}"#
            } else { body = #"{"ok":true,"channel":\#(channel)}"# }
        default:
            Self.history += 1
            body = #"{"ok":true,"messages":[{"ts":"1711111111.000001","text":"synthetic answer"}]}"#
        }
        client?.urlProtocol(self,didLoad:Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}
@main struct TransportCheck {
    @MainActor static func main() async throws {
        let fm = FileManager.default
        try fm.createDirectory(at:fixtureDir,withIntermediateDirectories:true)
        defer { try? fm.removeItem(at:fixtureDir) }
        let path = fixtureDir.path
        let source = LiveConnection(service:.slack,scope:"C12345678",access:[path:[.brain]],existing:.slack("fixture"))
        var invalid = source
        invalid.existing = .github("fixture")
        precondition(!invalid.allows(.brain,folder:path))
        let legacy = LiveConnection(service:.linear,scope:"ABC",access:[path:[.brain]],existing:.udha)
        try ConnectionLibrary(folders:[path],sources:[legacy]).persist()
        let refused = await legacy.lookup(folder:path,client:.brain,query:"title")
        precondition(refused.page == nil && refused.failure != nil && FixtureProtocol.requests == 0)
        var restrictedKey = legacy
        restrictedKey.existing = .restrictedLinear
        precondition(restrictedKey.allows(.brain,folder:path))
        let local = LiveConnection(service:.meetily,scope:"testmeeting",access:[path:[.brain]])
        try ConnectionLibrary(folders:[path],sources:[source,local]).persist()
        let denied = await source.lookup(folder:path,client:.codex,query:"test")
        precondition(denied.failure != nil && FixtureProtocol.requests == 0)
        let meeting = await local.lookup(folder:path,client:.brain,query:"summary")
        precondition(meeting.page?.hits.first?.title == "Synthetic meeting" && FixtureProtocol.requests == 0)
        let live = await source.lookup(folder:path,client:.brain,query:"answer")
        precondition(live.page?.hits.first?.title == "synthetic answer")
        FixtureProtocol.status = 429
        let limited = await source.lookup(folder:path,client:.brain,query:"answer")
        precondition(limited.page == nil && limited.failure?.contains("Rate limit") == true)
        FixtureProtocol.status = 200
        FixtureProtocol.revoke = true
        let revoked = await source.lookup(folder:path,client:.brain,query:"answer")
        precondition(revoked.page == nil && revoked.failure != nil && FixtureProtocol.requests == 3)
        FixtureProtocol.revoke = false
        let a = LiveConnection(service:.slack,scope:"*",access:[path:[.brain]],existing:.restrictedSlack("first"),workspace:"ExampleCo")
        let b = LiveConnection(service:.slack,scope:"*",access:[path:[.brain]],existing:.slack("second"),workspace:"Workspace")
        try ConnectionLibrary(folders:[path],sources:[b,a]).persist()
        func search(_ hint:String) async throws -> LiveReport {
            try await LiveConnection.slackLookup(hint,in:[b,a],folder:path,client:.brain,query:"answer",item:"")
        }
        let before = FixtureProtocol.history
        for hint in ["#general","Workspace:C99999999","does-not-exist","","*"] {
            do { _ = try await search(hint); fatalError("Unexpected channel match") }
            catch is MemoryFailure {}
        }
        precondition(FixtureProtocol.history == before && Array(FixtureProtocol.order.prefix(2)) == ["first","second"])
        for sharing in ["", #","is_ext_shared":true"#, #","is_ext_shared":"false""#, #","is_ext_shared":0"#] {
            FixtureProtocol.sharing = sharing
            for hint in ["Workspace:#general", "Workspace:C12345678"] {
                do { _ = try await search(hint); fatalError("Unverified channel") }
                catch is MemoryFailure {}
            }
            precondition(FixtureProtocol.history == before)
        }
        FixtureProtocol.sharing = #","is_ext_shared":false"#
        print("Unverified sharing and unsupported saved Linear login denied without downstream requests")
        let restricted = try await search("ExampleCo:#GENERAL")
        let serialized = String(decoding:try JSONEncoder().encode(restricted),as:UTF8.self)
        precondition(restricted.page?.hits.count == 1 && !serialized.contains("synthetic answer"))
        precondition(restricted.page?.hits.first?.title == "Slack message")
        var agentSource = a
        agentSource.access = [path:[.codex]]
        try ConnectionLibrary(folders:[path],sources:[agentSource]).persist()
        try ProjectFile(path,root:fixtureDir).update { $0.enabled = true }
        let probe = try await LiveConnection.slackLookup("ExampleCo:#general",in:[agentSource],folder:path,client:.codex,query:"answer",item:"")
        precondition(probe.failure == nil && probe.page?.hits.isEmpty == true && probe.page?.coverage.contains("0 matches") == true)
        try ConnectionLibrary(folders:[path],sources:[b,a]).persist()
        let normal = try await search("Workspace:C12345678")
        precondition(normal.page?.hits.first?.title == "synthetic answer")
        print("Workspace priority, ambiguity, private channel exclusion, ID routing and restricted output passed")
        print("Isolated transport passed: successful read, no cached fallback, local meeting, in-flight revocation")
    }
}
