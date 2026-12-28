import AppKit
import Testing
@testable import Udha_AIDesktop

struct DirectSSHTests {
    @Test func onlySimpleAliasesAndSessionNamesAreAccepted() {
        for input in ["-options", "two words", "a;b", "a\nb", "x'", "$(id)", "a/b", "a\n", "a b", "a@b", String(repeating: "x",count: 129)] {
            #expect(DirectSSHCard.command(host: input, session: "ok") == nil)
            #expect(DirectSSHCard.command(host: "dev", session: input) == nil)
        }
        #expect(DirectSSHCard.command(host: "", session: "") == nil)
        #expect(DirectSSHCard.command(host: "dev", session: String(repeating: "x", count: 65)) == nil)
        let browse = DirectSSHCard.command(host: "dev", session: "")
        #expect(browse?.contains("StrictHostKeyChecking=yes") == true)
        #expect(browse?.contains("ClearAllForwardings=yes") == true)
        for option in [" -a ", " -x ", "PermitLocalCommand=no"] { #expect(browse?.contains(option) == true) }
        #expect(browse?.contains("new-session") == false)
        #expect(DirectSSHCard.command(host: "dev-1", session: "")?.contains("choose-tree") == true)
        #expect(DirectSSHCard.command(host: "dev-1", session: "build_2")?.contains("new-session -A -s build_2") == true)
    }

    /// The comment makes the controller treat this local command as remote.
    @MainActor @Test func aFailedConnectionIsNotRetried() async throws {
        _ = NSApplication.shared
        for (reconnect, retries) in [(false, false), (true, true)] {
            let client = EmbeddedTerminalController(sessionID: UUID(), attachCommand: "exit 1 # /usr/bin/ssh",
                                                    reconnectOnFailure: reconnect)
            var reasons: [String] = []
            client.onStatusChange = { if case .ended(let why) = $0 { reasons.append(why) } }
            client.startIfNeeded()
            for _ in 0..<60 where reasons.isEmpty { try await Task.sleep(nanoseconds: 50_000_000) }
            client.onStatusChange = nil
            client.detach()
            #expect(reasons.first?.contains("reconnecting") == retries)
        }
    }
}
