import Foundation

extension Log { static let meeting = Channel() }
struct ConfigStore {
    struct Settings { var meetings = MeetingsConfig() }
    var config = Settings()
}
struct KeychainStore {
    enum Key { case elevenLabsAPIKey }
    func get(_ key: Key) -> String? { fatalError("Unexpected key read") }
    func has(_ key: Key) -> Bool { false }
}
enum AudioPlayer {
    static func wrapAsWAV(_ pcm: Data, sampleRate: Int, channels: Int) -> Data { pcm }
}

final class Fixture: URLProtocol, @unchecked Sendable {
    static var configuration: URLSessionConfiguration {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [Fixture.self]
        return config
    }
    static let session = URLSession(configuration: configuration)
    static var uploads = 0
    static var closed = false
    static var onClose: (@MainActor () -> Void)?
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let url = request.url!
        let first = request.value(forHTTPHeaderField: "Authorization") == "Bearer first"
        switch url.lastPathComponent {
        case "transcriptions":
            Self.uploads += 1
            reply(#"{"text":"sample"}"#)
        case "close":
            precondition(first)
            Self.closed = true
            Task { @MainActor in
                Self.onClose?()
                self.reply("{}")
            }
        case "tasks":
            reply(first && !Self.closed ? #"[{"id":"one","project_id":"work","content":"sample"}]"# : "[]")
        case "projects", "sections": reply("[]")
        default: fatalError("Unexpected request")
        }
    }
    func reply(_ body: String) {
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

@main struct Checks {
    @MainActor static func main() async throws {
        let folder = URL(fileURLWithPath: CommandLine.arguments[1])
        let fm = FileManager.default
        let planner = PlannerStore(fileURL: folder.appendingPathComponent("tasks.json"))
        for disconnect in [false,true] {
            Fixture.closed = false
            planner.connect(token: "first", config: .init())
            await planner.refresh()
            var row = planner.tasks[0]
            row.isDone = true
            if disconnect {
                Fixture.onClose = { planner.connect(token: nil, config: .init()) }
                do { try await planner.save(row); fatalError("Stale completion") }
                catch is CancellationError {}
                precondition(planner.source == .local && planner.tasks.isEmpty)
            } else {
                try await planner.save(row)
                precondition(planner.tasks.first?.isDone == true)
            }
            planner.connect(token: "second", config: .init())
            await planner.refresh()
            precondition(planner.tasks.isEmpty && planner.syncError == nil)
            do { try await planner.save(row); fatalError("Stale task") }
            catch is CancellationError {}
        }
        print("Todoist completion, account switch, stale save and in-flight disconnect passed")

        let script = """
        import json, os, sys
        if sys.argv[1] == 'todoist-apply':
            assert os.environ.get('SHCTX_TODOIST_TOKEN') == 'fixture'
            print('{"results":[]}')
        else:
            assert 'SHCTX_TODOIST_TOKEN' not in os.environ
            print(json.dumps(dict(question='q',answer='a',answered=True,used=[],sources=[],path='p',markdown='m')))
        """
        try script.write(to: folder.appendingPathComponent("shctx.py"), atomically: true, encoding: .utf8)
        let brain = BrainConfig(contextFolder: folder.path)
        _ = try await BrainClient.ask("q", config: brain, todoistToken: "fixture")
        _ = try await BrainClient.daily(config: brain, todoistToken: "fixture")
        _ = try await BrainClient.apply([], config: brain, todoistToken: "fixture")
        print("Only explicit Todoist Apply receives the token")

        let config = ConfigStore()
        let settings = config.config.meetings
        let stt = ElevenLabsSTTClient(keychain: KeychainStore(), config: config, configuration: Fixture.configuration)
        let destination = PendingChunk.destination(api: settings.sttAPI, url: settings.sttBaseURL)
        let chunk = AudioChunk(source: .mic, startOffset: 0, duration: 2, pcm: Data([1]), peakRMSPercent: 20, destinationID: destination)
        precondition(PendingChunk.canJoin(folder))
        try PendingChunk.stage(chunk, folder: folder)
        let file = PendingChunk.files(folder)[0]
        precondition(PendingChunk.load(file)?.destinationID == destination && !PendingChunk.canJoin(folder))
        do {
            try PendingChunk.move(from: folder, to: folder.appendingPathComponent("missing"), shift: 1)
            fatalError("Missing destination")
        } catch is CocoaError {}
        do {
            _ = try await stt.transcribe(wav: chunk.pcm, diarize: false, languageCode: nil,
                expectedDestination: PendingChunk.destination(api: "scribe", url: "https://example.com"))
            fatalError("Changed provider")
        } catch ElevenLabsError.invalidEndpoint {}
        precondition(Fixture.uploads == 0)
        let writer = TranscriptJSONLWriter(meetingFolder: folder)
        let output = folder.appendingPathComponent("transcript.jsonl")
        try fm.createDirectory(at: output, withIntermediateDirectories: false)
        let engine = TranscriptionEngine(stt: stt, config: config, recoveryFolder: folder)
        await engine.setOnSegments { rows in
            do { try await writer.appendConfirmed(rows); return true }
            catch { return false }
        }
        await engine.submit(chunk)
        await engine.drain(timeout: 5)
        precondition(Fixture.uploads == 1 && fm.fileExists(atPath: file.path))
        try fm.removeItem(at: output)
        await engine.submit(chunk)
        await engine.drain(timeout: 5)
        precondition(Fixture.uploads == 2 && PendingChunk.canJoin(folder))
        precondition(TranscriptJSONLWriter.load(meetingFolder: folder).first?.text == "sample")
        print("Changed provider refused, failed write retained audio, successful save cleared it")
    }
}
