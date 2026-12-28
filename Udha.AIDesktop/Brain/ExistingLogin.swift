import Foundation
import Security

extension LiveService {
    var storedKey: KeychainKey? {
        switch self {
        case .linear: .linearAPIKey
        case .todoist: .todoistAPIToken
        case .toggl: .togglAPIToken
        default: nil
        }
    }
}

extension ExistingLogin {
    // Discover login names without fetching password data or prompting on launch.
    static func accounts(service: String, protected: Bool = false) -> [String] {
        var query: [String:Any] = [
            kSecClass as String:kSecClassGenericPassword, kSecAttrService as String:service,
            kSecReturnAttributes as String:true, kSecMatchLimit as String:kSecMatchLimitAll
        ]
        if protected { query[kSecUseDataProtectionKeychain as String] = true }
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary,&result) == errSecSuccess,
              let rows = result as? [[String:Any]] else { return [] }
        return rows.compactMap { $0[kSecAttrAccount as String] as? String }.sorted()
    }

    func credential(for service: LiveService) async throws -> String {
        let unavailable = MemoryFailure("Saved login unavailable.")
        guard supports(service) else { throw unavailable }
        let store = KeychainStore(service: Bundle.main.bundleIdentifier ?? "udha")
        switch self {
        case .github(let user):
            // Pin the account even when the user switches their default gh login.
            return try await Task.detached {
                guard user.range(of: #"^[a-zA-Z0-9][a-zA-Z0-9-]{0,38}$"#, options:.regularExpression) != nil,
                      let executable = ["/opt/homebrew/bin/gh","/usr/local/bin/gh"].first(where: FileManager.default.isExecutableFile)
                else { throw unavailable }
                let process = Process(), pipe = Pipe()
                process.executableURL = URL(fileURLWithPath:executable)
                process.environment = ["HOME":NSHomeDirectory(),"GH_PROMPT_DISABLED":"1"]
                process.currentDirectoryURL = URL(fileURLWithPath:NSHomeDirectory())
                process.arguments = ["auth","token","--hostname","github.com","--user",user]
                process.standardOutput = pipe
                process.standardError = FileHandle.nullDevice
                process.standardInput = FileHandle.nullDevice
                try process.run()
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                guard process.terminationStatus == 0, let value = String(data:data,encoding:.utf8),
                      !value.isEmpty else { throw unavailable }
                return value.trimmingCharacters(in:.whitespacesAndNewlines)
            }.value
        case .slack(let team), .restrictedSlack(let team):
            struct Settings: Decodable {
                struct Slack: Decodable { let workspaces: [Workspace] }
                struct Workspace: Decodable { let teamID: String; let enabled: Bool; let teamDomain: String }
                let slack: Slack
            }
            let url = ConnectionLibrary.url.deletingLastPathComponent().appendingPathComponent("config.json")
            let settings = try JSONDecoder().decode(Settings.self,from:Data(contentsOf:url))
            guard settings.slack.workspaces.contains(where: {
                restricted && $0.enabled && $0.teamID == team
            }), let key = store.get(account:"slack_token_" + team) else { throw unavailable }
            return key
        case .udha, .restrictedLinear:
            guard let key = service.storedKey, let value = store.get(key) else { throw unavailable }
            return value
        }
    }
}
