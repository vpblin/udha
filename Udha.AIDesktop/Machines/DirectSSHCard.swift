import SwiftUI

/// Use an alias in the user's SSH config. No discovery, polling or credentials to store.
struct DirectSSHCard: View {
    @State private var host = ""
    @State private var session = ""
    @State private var terminal: EmbeddedTerminalController?
    @State private var status = ""

    nonisolated static func command(host: String, session: String) -> String? {
        guard host.wholeMatch(of: #/[a-zA-Z0-9][a-zA-Z0-9._-]{0,127}/#) != nil,
              session.isEmpty || session.wholeMatch(of: #/[a-zA-Z0-9][a-zA-Z0-9_-]{0,63}/#) != nil
        else { return nil }
        let action = session.isEmpty ? "attach-session \\; choose-tree -s" : "new-session -A -s \(session)"
        return "exec /usr/bin/ssh -t -a -x -o ClearAllForwardings=yes -o PermitLocalCommand=no -o StrictHostKeyChecking=yes -o ConnectTimeout=10 -o ServerAliveInterval=15 -o ServerAliveCountMax=3 \(host) 'exec tmux -u \(action)'"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Direct SSH").font(.headline)
            HStack {
                UdhaField(placeholder: "SSH alias", text: $host).disabled(terminal != nil)
                UdhaField(placeholder: "Optional tmux session", text: $session).disabled(terminal != nil)
                if terminal != nil {
                    Button("Detach", action: disconnect).udhaButton(.ghost)
                } else {
                    Button(session.isEmpty ? "Browse sessions" : "Start or attach") {
                        guard let command = Self.command(host: host, session: session) else { return }
                        let client = EmbeddedTerminalController(sessionID: UUID(), attachCommand: command, reconnectOnFailure: false)
                        client.onStatusChange = { state in
                            switch state {
                            case .attached: status = ""
                            case .ended: status = "Disconnected. Detach to choose another session."
                            }
                        }
                        terminal = client
                    }
                    .udhaButton(.primary)
                    .disabled(Self.command(host: host, session: session) == nil)
                }
            }
            Text("Use a trusted SSH alias with tmux on the remote machine. Leave the session blank to browse existing sessions.").font(.caption)
            if let terminal {
                if !status.isEmpty { Text(status).foregroundStyle(.secondary) }
                EmbeddedTerminalSurface(controller: terminal).id(terminal.sessionID).frame(height: 420)
            }
        }.padding(14).udhaWell(radius: 10).onDisappear(perform: disconnect)
    }

    private func disconnect() {
        terminal?.onStatusChange = nil
        terminal?.detach()
        terminal = nil
        status = ""
    }
}
