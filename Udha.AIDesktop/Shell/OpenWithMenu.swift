import SwiftUI

/// "Open with ▸ ChatGPT / Qwen / Claude" on a session: a new session in the
/// same folder, on the same machine, run by another assistant. It opens the
/// New Session sheet already filled in, so the permissions are still yours to
/// pick. Nothing carries over but the folder — a Claude transcript can't be
/// resumed by Codex or Qwen.
struct OpenWithMenu: View {
    let snap: SessionSnapshot
    let shell: UdhaShellModel

    var body: some View {
        Menu("Open with") {
            ForEach(SessionTool.allCases) { tool in
                Button(tool == snap.tool ? "Another \(tool.label) session…" : "\(tool.label)…") {
                    shell.openNewSession(like: snap, with: tool)
                }
            }
        }
    }
}
