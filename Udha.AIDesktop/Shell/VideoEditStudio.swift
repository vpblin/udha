import SwiftUI
import AVKit

/// "Edit with AI", inside the Videos section: the agent's live preview on the
/// left, its Claude session on the right, so the person never leaves the
/// video to talk to the editor. The session is an ordinary Udha session (it
/// also shows on the Sessions board); this is just a second view of it.
///
/// The preview is `ai-edit/out/preview.mp4`, which `udha-video render`
/// rewrites in place. Its modification date is polled once a second and the
/// player is rebuilt when it moves — the URL never changes, so AVPlayer would
/// otherwise keep showing the first render.
struct VideoEditStudio: View {
    let core: AppCore
    @Bindable var shell: UdhaShellModel
    let recording: Recording
    let master: URL?
    let onClose: () -> Void

    @State private var previewStamp: Date?
    @State private var finalStamp: Date?
    @State private var showing: Shown = .preview
    @State private var terminalStatus: EmbeddedTerminalController.Status = .attached
    @State private var starting = false
    @State private var autoRetries = 0
    @State private var pickingClipTarget = false

    enum Shown: Hashable { case preview, original, final }

    private var project: URL {
        VideoEditAgent.projectURL(folder: core.recordings.store.folderURL(for: recording))
    }
    private var previewURL: URL { project.appendingPathComponent("out/preview.mp4") }
    private var finalURL: URL { project.appendingPathComponent("out/final.mp4") }

    private var capture: VideoEditCapture { VideoEditCapture.forProject(project) }

    private var session: SessionSnapshot? {
        VideoEditAgent.session(for: project, in: core.stateStore)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            topBar
            // Side by side only when both halves get real room; otherwise the
            // preview goes on top at the window's full width (a 16:9 render in
            // a 350pt column was a sliver in a sea of black) and the chat
            // takes the rest below it.
            GeometryReader { geo in
                if geo.size.width >= 1180 {
                    HStack(alignment: .top, spacing: UdhaTheme.cardGap) {
                        previewColumn
                            .frame(width: geo.size.width * 0.58)
                        chatColumn
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                } else {
                    VStack(spacing: UdhaTheme.cardGap) {
                        previewColumn
                            .frame(height: min(geo.size.width * 9 / 16 + 40, geo.size.height * 0.45))
                        chatColumn
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
            }
        }
        .padding(.horizontal, UdhaTheme.contentInset)
        .padding(.top, 16)
        .padding(.bottom, 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .task(id: project) { await watchRenders() }
        .sheet(isPresented: $pickingClipTarget) {
            RecordTargetSheet(core: core, shell: shell,
                              close: { pickingClipTarget = false },
                              startClip: { target in await capture.startClip(core: core, target: target) })
        }
    }

    // MARK: - Top bar

    private var topBar: some View {
        HStack(spacing: 10) {
            Button(action: onClose) {
                UdhaLabel(title: "Back", icon: "chevron.left")
            }
            .udhaButton(.ghost, height: 28, hPadding: 10)

            VStack(alignment: .leading, spacing: 2) {
                Text(recording.title)
                    .font(UdhaTheme.text(15, .semibold))
                    .foregroundStyle(UdhaTheme.label)
                    .lineLimit(1)
                Text("Editing with AI · tell it what you want, the preview updates here")
                    .font(UdhaTheme.text(11.5, .regular))
                    .foregroundStyle(UdhaTheme.secondary)
            }
            Spacer(minLength: 8)
            if let snap = session {
                let style = UdhaSessionStyle(snapshot: snap, staleAfter: core.config.config.staleAfterSeconds)
                UdhaStateChip(text: style.label, dot: style.mark, ink: style.stateText, tint: style.tint, live: style.live)
                    .frame(maxWidth: 160)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Button {
                pickingClipTarget = true
            } label: {
                UdhaLabel(title: "Record", icon: "record.circle")
            }
            .udhaButton(.ghost, height: 28, hPadding: 12)
            .disabled(capture.isBusy || core.recordings.live != nil)
            .help("Record a new clip — the editor decides where it goes")

            Button {
                Task { await capture.beginPhotos(core: core) }
            } label: {
                UdhaLabel(title: "Take shot", icon: "camera")
            }
            .udhaButton(.ghost, height: 28, hPadding: 12)
            .disabled(capture.isBusy || core.recordings.live != nil)
            .help("Take a photo for the thumbnail")

            Button {
                send("Render the final version.")
            } label: {
                UdhaLabel(title: "Render final", icon: "sparkles")
            }
            .udhaButton(.ghost, height: 28, hPadding: 12)
            .disabled(session == nil)
            .help("Asks the editor for the full-quality render")

            Button {
                saveFinal()
            } label: {
                UdhaLabel(title: "Download", icon: "arrow.down.circle")
            }
            .udhaButton(.primary, height: 28, hPadding: 12)
            .disabled(finalStamp == nil && previewStamp == nil)
            .help(finalStamp != nil ? "Save the final render to Downloads" : "Save the preview to Downloads (no final yet)")
        }
    }

    // MARK: - Preview

    private var previewColumn: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                UdhaSegmented(
                    options: shownOptions,
                    selection: $showing
                )
                .frame(maxWidth: 300)
                Spacer(minLength: 4)
                if let stamp = (showing == .final ? finalStamp : previewStamp), showing != .original {
                    TimelineView(.periodic(from: .now, by: 5)) { _ in
                        Text("rendered \(UdhaFormat.duration(since: stamp)) ago")
                            .font(UdhaTheme.text(11, .regular))
                            .foregroundStyle(UdhaTheme.tertiary)
                    }
                }
                Button {
                    NSWorkspace.shared.activateFileViewerSelecting([shownURL ?? project])
                } label: {
                    Image(systemName: "folder")
                }
                .udhaButton(.bare, height: 24, hPadding: 6)
                .help("Show in Finder")
            }
            Group {
                if capture.isBusy {
                    captureView
                } else if let url = shownURL {
                    MasterPlayerView(url: url)
                        .id("\(url.path)#\(stampKey)")
                } else {
                    VStack(spacing: 8) {
                        Image(systemName: "film")
                            .font(.system(size: 26, weight: .light))
                            .foregroundStyle(UdhaTheme.tertiary)
                        Text(session == nil ? "Starting the editor…" : "No preview yet. Ask for an edit and it shows up here.")
                            .font(UdhaTheme.text(12.5, .regular))
                            .foregroundStyle(UdhaTheme.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(hex: 0x111113))
            .udhaRounded(UdhaTheme.cardRadius)
            .udhaCard(fill: Color(hex: 0x111113))
        }
    }

    // MARK: - Record / Take shot

    @ViewBuilder
    private var captureView: some View {
        let c = capture
        ZStack(alignment: .bottom) {
            Group {
                switch c.mode {
                case .recording:
                    if let s = c.engine?.cameraPreviewSession {
                        CameraPreviewView(session: s)
                    } else {
                        captureNote("Recording the screen…")
                    }
                case .countdown(let n):
                    Text("\(n)")
                        .font(.system(size: 96, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                case .adding:
                    captureNote("Adding the clip — transcribing it on the box…")
                default:
                    if let s = c.camera.session {
                        CameraPreviewView(session: s)
                    } else {
                        captureNote(c.error ?? "Starting the camera…")
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            VStack(spacing: 8) {
                if let err = c.error, c.mode != .idle {
                    Text(err)
                        .font(UdhaTheme.text(12, .medium))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .background(Color.red.opacity(0.8), in: Capsule())
                }
                if c.mode == .photo, !c.shots.isEmpty {
                    HStack(spacing: 6) {
                        ForEach(c.shots.suffix(6), id: \.self) { url in
                            if let img = NSImage(contentsOf: url) {
                                Image(nsImage: img).resizable().scaledToFill()
                                    .frame(width: 64, height: 40).clipped()
                                    .clipShape(RoundedRectangle(cornerRadius: 5))
                            }
                        }
                    }
                }
                captureControls(c)
            }
            .padding(12)
        }
    }

    @ViewBuilder
    private func captureControls(_ c: VideoEditCapture) -> some View {
        HStack(spacing: 10) {
            switch c.mode {
            case .recording:
                if let engine = c.engine {
                    TimelineView(.periodic(from: .now, by: 1)) { _ in
                        Text(UdhaFormat.clock(engine.activeDuration))
                            .font(UdhaTheme.mono(15, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 10).padding(.vertical, 4)
                            .background(Color.red.opacity(0.85), in: Capsule())
                    }
                }
                Button {
                    Task {
                        if let note = await c.stopClip() { send(note) }
                    }
                } label: {
                    UdhaLabel(title: "Stop", icon: "stop.fill")
                }
                .udhaButton(.danger, height: 30, hPadding: 14)
            case .photo:
                Button("Done") {
                    Task {
                        if let note = await c.finishPhotos() { send(note) }
                    }
                }
                .udhaButton(.ghost, height: 30, hPadding: 12)
                Button {
                    Task { await c.takeShot() }
                } label: {
                    UdhaLabel(title: c.shots.isEmpty ? "Take shot" : "Take another (\(c.shots.count))", icon: "camera.fill")
                }
                .udhaButton(.primary, height: 30, hPadding: 14)
                .disabled(c.camera.session == nil)
            default:
                EmptyView()
            }
        }
        .padding(8)
        .background(.ultraThinMaterial, in: Capsule())
    }

    private func captureNote(_ text: String) -> some View {
        VStack(spacing: 10) {
            ProgressView().controlSize(.small)
            Text(text)
                .font(UdhaTheme.text(12.5, .regular))
                .foregroundStyle(.white.opacity(0.8))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var shownOptions: [(value: Shown, label: String)] {
        var o: [(value: Shown, label: String)] = [(.preview, "Preview")]
        if finalStamp != nil { o.append((.final, "Final")) }
        o.append((.original, "Original"))
        return o
    }

    private var shownURL: URL? {
        switch showing {
        case .preview: return previewStamp == nil ? nil : previewURL
        case .final: return finalStamp == nil ? nil : finalURL
        case .original: return master
        }
    }

    private var stampKey: String {
        let s = showing == .final ? finalStamp : previewStamp
        return "\(showing)-\(s?.timeIntervalSince1970 ?? 0)"
    }

    // MARK: - Chat (the session's own terminal)

    @ViewBuilder
    private var chatColumn: some View {
        if let snap = session {
            let controller = core.embeddedTerminals.controller(for: snap)
            VStack(spacing: 0) {
                if case .ended(let why) = terminalStatus, autoRetries >= 8 {
                    HStack(spacing: 10) {
                        Text(why)
                            .font(UdhaTheme.text(12, .medium))
                            .foregroundStyle(UdhaTheme.label)
                        Spacer(minLength: 8)
                        Button("Reattach") { controller.reattach() }
                            .udhaButton(.primary, height: 24, hPadding: 11)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(UdhaTheme.warnTint)
                    HRule(color: UdhaTheme.hairline)
                }
                EmbeddedTerminalSurface(controller: controller)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(6)
            }
            .udhaCard()
            .udhaRounded(UdhaTheme.cardRadius)
            .id(snap.id)
            .onAppear {
                terminalStatus = controller.status
                autoRetries = 0
                controller.onStatusChange = { status in
                    terminalStatus = status
                    // A brand-new editor's row shows up a beat before its tmux
                    // session exists, so the first attach says "can't find
                    // session". Retry quietly instead of showing that.
                    if case .ended = status, autoRetries < 8 {
                        autoRetries += 1
                        Task {
                            try? await Task.sleep(for: .seconds(1))
                            controller.reattach()
                        }
                    }
                }
                if case .ended = controller.status { controller.reattach() }
            }
        } else {
            VStack(spacing: 10) {
                Text("The editing session isn't running.")
                    .font(UdhaTheme.text(13, .medium))
                    .foregroundStyle(UdhaTheme.label)
                Button {
                    restart()
                } label: {
                    UdhaLabel(title: starting ? "Starting…" : "Start the editor", icon: "wand.and.stars")
                }
                .udhaButton(.primary, height: 28, hPadding: 12)
                .disabled(starting || master == nil)
                Text("Your edits so far are kept — it picks up where it left off.")
                    .font(UdhaTheme.text(11.5, .regular))
                    .foregroundStyle(UdhaTheme.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .udhaCard()
        }
    }

    // MARK: - Actions

    private func send(_ text: String) {
        guard let snap = session else { return }
        _ = core.sessionManager.sendInput(id: snap.id, text: text)
        shell.say("Asked the editor: \(text)")
    }

    private func restart() {
        guard let master else { return }
        starting = true
        Task {
            defer { starting = false }
            do {
                _ = try await VideoEditAgent.open(video: master, title: recording.title,
                                                  folder: core.recordings.store.folderURL(for: recording),
                                                  sessions: core.sessionManager, store: core.stateStore)
            } catch {
                shell.say(error.localizedDescription)
            }
        }
    }

    private func saveFinal() {
        let source = finalStamp != nil ? finalURL : previewURL
        let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
        let base = "\(recording.title) (AI edit\(finalStamp == nil ? " preview" : ""))"
        var dest = downloads.appendingPathComponent("\(base).mp4")
        var n = 2
        while FileManager.default.fileExists(atPath: dest.path) {
            dest = downloads.appendingPathComponent("\(base) \(n).mp4")
            n += 1
        }
        do {
            try FileManager.default.copyItem(at: source, to: dest)
            NSWorkspace.shared.activateFileViewerSelecting([dest])
            shell.say("Saved \(dest.lastPathComponent) to Downloads")
        } catch {
            shell.say("Couldn't save: \(error.localizedDescription)")
        }
    }

    /// Poll the two render files; a new render jumps the player to it.
    private func watchRenders() async {
        func stamp(_ url: URL) -> Date? {
            (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
        }
        while !Task.isCancelled {
            let p = stamp(previewURL), f = stamp(finalURL)
            // ffmpeg writes in place; wait for a size that holds still across
            // a tick before swapping, or the player opens a half-written file.
            if p != previewStamp, let p, Date().timeIntervalSince(p) > 1.2 {
                previewStamp = p
                if showing == .original || (showing == .final && f == finalStamp) { showing = .preview }
            }
            if f != finalStamp, let f, Date().timeIntervalSince(f) > 1.2 {
                let fresh = finalStamp != nil || f > (previewStamp ?? .distantPast)
                finalStamp = f
                if fresh { showing = .final }
            }
            try? await Task.sleep(for: .seconds(1))
        }
    }
}
