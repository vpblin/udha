import Foundation
@preconcurrency import AVFoundation
import Observation

/// New material for a video being edited with AI: **Record** adds a clip
/// (camera, or screen + camera) and **Take shot** adds stills for the
/// thumbnail. Both land in the project folder; a clip is registered with
/// `udha-video add-clip` (which transcribes it), and the editor session is
/// told, so it decides where the clip goes.
///
/// One per project and kept outside the view, so leaving the Videos section
/// mid-take does not drop the recording on the floor.
@MainActor
@Observable
final class VideoEditCapture {
    enum Mode: Equatable {
        case idle
        case countdown(Int)
        case recording
        /// Stopped; registering + transcribing the clip.
        case adding
        case photo
    }

    private(set) var mode: Mode = .idle
    private(set) var engine: RecordingEngine?
    /// Stills taken in this photo session, newest last.
    private(set) var shots: [URL] = []
    private(set) var error: String?
    let camera = StillCamera()

    let project: URL
    private var clipDir: URL?
    private var cropX = 0.5
    private var cropY = 0.5

    private static var all: [String: VideoEditCapture] = [:]

    static func forProject(_ project: URL) -> VideoEditCapture {
        if let c = all[project.path] { return c }
        let c = VideoEditCapture(project: project)
        all[project.path] = c
        return c
    }

    private init(project: URL) { self.project = project }

    var isBusy: Bool { mode != .idle }

    // MARK: - Clips

    func cancel() async {
        await camera.stopAndWait()
        shots = []
        mode = .idle
    }

    /// `target` comes from the same picker a new video uses (screen, window or
    /// just the camera, with the red guides); nil records the camera alone.
    func startClip(core: AppCore, target: ScreenCaptureTarget?) async {
        guard core.recordings.live == nil else {
            error = "A recording is already running."
            return
        }
        error = nil
        await camera.stopAndWait()
        let guides = target == nil ? [] : core.recordings.screenCropGuides
        // Where the guides were dragged: the clip keeps the whole screen, so this
        // becomes its starting crop rather than being baked in.
        let crop = CaptureBorderController.shared.cropCentre
        cropX = crop.x
        cropY = 1 - crop.y

        let preRoll = core.config.config.recordings.countdownSeconds
        if preRoll > 0 {
            mode = .countdown(preRoll)
            await CaptureBorderController.shared.runCountdown(
                from: preRoll, on: target, guides: guides,
                tick: { [weak self] remaining in self?.mode = .countdown(remaining) }
            )
        }

        let stamp = Self.stamp()
        let dir = project.appendingPathComponent("recordings/\(stamp)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        clipDir = dir
        let engine = RecordingEngine(
            screenURL: dir.appendingPathComponent("screen.mov"),
            cameraURL: dir.appendingPathComponent("camera.mov"),
            config: core.config,
            screenAccess: core.recordings.screenAccess,
            cameraAccess: core.recordings.cameraAccess
        )
        self.engine = engine
        if let target {
            CaptureBorderController.shared.showRecording(target, guides: guides)
        }
        await engine.start(target: target)
        if case .failed(let reason) = engine.state {
            CaptureBorderController.shared.hideRecording()
            self.engine = nil
            try? FileManager.default.removeItem(at: dir)
            error = reason
            mode = .idle
            return
        }
        mode = .recording
    }

    /// Stops the clip and registers it. Returns what to tell the editor, or nil.
    func stopClip() async -> String? {
        guard let engine, let dir = clipDir else { return nil }
        CaptureBorderController.shared.hideRecording()
        let result = await engine.stop()
        self.engine = nil
        mode = .adding

        var args = ["add-clip"]
        let cam = dir.appendingPathComponent("camera.mov")
        let scr = dir.appendingPathComponent("screen.mov")
        if result.hasCamera || result.hasMic, Self.nonEmpty(cam) { args += ["--camera", cam.path] }
        if result.hasScreenVideo, Self.nonEmpty(scr) { args += ["--screen", scr.path] }
        guard args.count > 1 else {
            error = "Nothing was captured."
            mode = .idle
            return nil
        }
        args += ["--about", "recorded \(Self.clock(result.duration)) in Udha"]
        do {
            let out = try await VideoEditAgent.runTool(args, project: project)
            mode = .idle
            let added = out.split(separator: "\n").first { $0.hasPrefix("added ") }.map(String.init) ?? "added a clip"
            let id = added.split(separator: " ").dropFirst().first.map { $0.trimmingCharacters(in: .punctuationCharacters) } ?? "the clip"
            // Start the clip framed the way the guides were set; the editor can change it.
            if args.contains("--screen"), id.hasPrefix("c") {
                let xy = ["--x", String(format: "%.3f", cropX), "--y", String(format: "%.3f", cropY)]
                let layout = args.contains("--camera") && result.hasCamera
                    ? ["layout", "pip", "screen", "camera", "--clip", id] + xy
                    : ["layout", "full", "screen", "--clip", id] + xy
                _ = try? await VideoEditAgent.runTool(layout, project: project)
            }
            return """
            I just recorded new material — \(added.dropFirst(6)). Run `udha-video clips` and `udha-video transcript --clip \(id)`, \
            look at it (`frames --clip \(id) …`), then decide where it belongs and `place` it (`udha-video place --help`). \
            Re-render and tell me where you put it.
            """
        } catch {
            self.error = error.localizedDescription
            mode = .idle
            return nil
        }
    }

    // MARK: - Photos

    func beginPhotos(core: AppCore) async {
        error = nil
        shots = []
        mode = .photo
        await camera.start(uid: core.config.config.recordings.cameraDeviceUID, access: core.cameraAccess)
        if let f = camera.failure { error = f }
    }

    func takeShot() async {
        do {
            let data = try await camera.capture()
            let dir = project.appendingPathComponent("photos", isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let url = dir.appendingPathComponent("shot-\(Self.stamp()).jpg")
            try data.write(to: url)
            shots.append(url)
        } catch {
            self.error = error.localizedDescription
        }
    }

    /// Ends the photo session. Returns what to tell the editor, or nil if nothing was taken.
    func finishPhotos() async -> String? {
        await camera.stopAndWait()
        let taken = shots
        shots = []
        mode = .idle
        guard !taken.isEmpty else { return nil }
        let list = taken.map { "photos/\($0.lastPathComponent)" }.joined(separator: ", ")
        return """
        I took \(taken.count) photo\(taken.count == 1 ? "" : "s") for the thumbnail: \(list). Look at \(taken.count == 1 ? "it" : "them"), \
        pick the best and make the thumbnail with `udha-video thumbnail --photo …` and a short punchy title. Show me the result.
        """
    }

    // MARK: -

    private static func stamp() -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd-HHmmss"
        return f.string(from: Date())
    }

    private static func clock(_ t: TimeInterval) -> String {
        String(format: "%d:%02d", Int(t) / 60, Int(t) % 60)
    }

    private static func nonEmpty(_ url: URL) -> Bool {
        ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int ?? 0) > 1024
    }
}

/// A camera session with a photo output: the live view to frame with, and a
/// full-resolution still on demand. Video only — no mic, so taking a picture
/// never lights the microphone indicator.
@MainActor
@Observable
final class StillCamera {
    private(set) var session: AVCaptureSession?
    private(set) var failure: String?
    private var output: AVCapturePhotoOutput?
    private var pending: PhotoGrab?
    private let queue = DispatchQueue(label: "udha.video-edit.still")

    func start(uid: String, access: CameraAccess) async {
        guard session == nil else { return }
        failure = nil
        guard await access.requestAccess() else {
            failure = "Camera access is off. Enable Udha under Privacy & Security → Camera."
            return
        }
        let device = (!uid.isEmpty ? AVCaptureDevice(uniqueID: uid) : nil)
            ?? CameraCaptureSource.availableCameras().first.flatMap { AVCaptureDevice(uniqueID: $0.uid) }
            ?? AVCaptureDevice.default(for: .video)
        guard let device else {
            failure = "No camera found."
            return
        }
        let s = AVCaptureSession()
        s.beginConfiguration()
        s.sessionPreset = s.canSetSessionPreset(.photo) ? .photo : .high
        let out = AVCapturePhotoOutput()
        do {
            let input = try AVCaptureDeviceInput(device: device)
            guard s.canAddInput(input), s.canAddOutput(out) else {
                s.commitConfiguration()
                failure = "\(device.localizedName) is not available right now."
                return
            }
            s.addInput(input)
            s.addOutput(out)
        } catch {
            s.commitConfiguration()
            failure = error.localizedDescription
            return
        }
        s.commitConfiguration()
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            queue.async { s.startRunning(); c.resume() }
        }
        session = s
        output = out
    }

    func stopAndWait() async {
        guard let s = session else { return }
        session = nil
        output = nil
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            queue.async { s.stopRunning(); c.resume() }
        }
    }

    func capture() async throws -> Data {
        guard let output else { throw NSError(domain: "Udha", code: 1, userInfo: [NSLocalizedDescriptionKey: "The camera isn't on"]) }
        let settings = AVCapturePhotoSettings(format: [AVVideoCodecKey: AVVideoCodecType.jpeg])
        return try await withCheckedThrowingContinuation { cont in
            let grab = PhotoGrab(cont)
            pending = grab
            output.capturePhoto(with: settings, delegate: grab)
        }
    }
}

private final class PhotoGrab: NSObject, AVCapturePhotoCaptureDelegate, @unchecked Sendable {
    private var cont: CheckedContinuation<Data, Error>?
    init(_ cont: CheckedContinuation<Data, Error>) { self.cont = cont }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        if let error {
            cont?.resume(throwing: error)
        } else if let data = photo.fileDataRepresentation() {
            cont?.resume(returning: data)
        } else {
            cont?.resume(throwing: NSError(domain: "Udha", code: 2, userInfo: [NSLocalizedDescriptionKey: "The camera returned no picture"]))
        }
        cont = nil
    }
}
