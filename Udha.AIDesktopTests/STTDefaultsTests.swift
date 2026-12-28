import Foundation
import Testing
@testable import Udha_AIDesktop

@MainActor
struct STTDefaultsTests {
    // MARK: - Defaults and upgrades

    @Test func freshInstallTranscribesWithLocalGemma() {
        let m = MeetingsConfig()
        #expect(m.sttAPI == "openai")
        #expect(m.sttBaseURL == "http://localhost:11434")
        #expect(m.sttModelID == "hf.co/google/gemma-4-12B-it-qat-q4_0-gguf:latest")
    }

    /// The meetings block of a config.json written by the released app, which
    /// had no `sttAPI`: it must keep transcribing with ElevenLabs.
    @Test func configFromBeforeSttAPIKeepsElevenLabs() {
        var onDisk: [String: Any] = ["meetings": [
            "sttBaseURL": "https://api.elevenlabs.io",
            "sttModelID": "scribe_v1",
            "sttChunkSeconds": 45,
        ]]
        ConfigStore.keepLegacySTT(&onDisk)
        let m = onDisk["meetings"] as? [String: Any]
        #expect(m?["sttAPI"] as? String == "scribe")
        #expect(m?["sttBaseURL"] as? String == "https://api.elevenlabs.io")
        #expect(m?["sttModelID"] as? String == "scribe_v1")
        #expect(m?["sttChunkSeconds"] as? Int == 45)
    }

    /// A self-hosted Scribe-shaped server set up before `sttAPI` existed keeps
    /// its own URL and model, and the Scribe request shape it was built for.
    @Test func legacyCustomServerKeepsItsURLAndScribeShape() {
        var onDisk: [String: Any] = ["meetings": [
            "sttBaseURL": "http://gpu-box:8770",
            "sttModelID": "large-v3",
        ]]
        ConfigStore.keepLegacySTT(&onDisk)
        let m = onDisk["meetings"] as? [String: Any]
        #expect(m?["sttAPI"] as? String == "scribe")
        #expect(m?["sttBaseURL"] as? String == "http://gpu-box:8770")
        #expect(m?["sttModelID"] as? String == "large-v3")
    }

    @Test func legacyConfigWithoutMeetingsBlockKeepsElevenLabs() {
        var onDisk: [String: Any] = ["version": 4]
        ConfigStore.keepLegacySTT(&onDisk)
        let m = onDisk["meetings"] as? [String: Any]
        #expect(m?["sttAPI"] as? String == "scribe")
        #expect(m?["sttBaseURL"] as? String == "https://api.elevenlabs.io")
        #expect(m?["sttModelID"] as? String == "scribe_v1")
    }

    @Test func configThatChoseAnSTTShapeIsLeftAlone() {
        var onDisk: [String: Any] = ["meetings": [
            "sttAPI": "openai",
            "sttBaseURL": "http://localhost:11434",
            "sttModelID": "gemma4-meetily:latest",
        ]]
        ConfigStore.keepLegacySTT(&onDisk)
        let m = onDisk["meetings"] as? [String: Any]
        #expect(m?["sttAPI"] as? String == "openai")
        #expect(m?["sttBaseURL"] as? String == "http://localhost:11434")
        #expect(m?["sttModelID"] as? String == "gemma4-meetily:latest")
    }

    // MARK: - Where audio goes

    @Test func captionsUseElevenLabsWhenMeetingsUseOllama() throws {
        let fresh = MeetingsConfig()
        let captions = try ElevenLabsSTTClient.route(fresh, needsWordTimings: true, hasElevenLabsKey: true)
        #expect(captions == ("scribe_v1", "https://api.elevenlabs.io", "scribe"))
        #expect(throws: ElevenLabsError.self) { try ElevenLabsSTTClient.route(fresh, needsWordTimings: true, hasElevenLabsKey: false) }
        let meeting = try ElevenLabsSTTClient.route(fresh, needsWordTimings: false, hasElevenLabsKey: true)
        #expect(meeting.baseURL == "http://localhost:11434" && meeting.api == "openai")
    }

    @Test func theKeyOnlyGoesToElevenLabs() throws {
        for url in ["https://api.elevenlabs.io", "https://api.eu.residency.elevenlabs.io/"] {
            #expect(ElevenLabsSTTClient.isElevenLabs(try #require(URLComponents(string: url))))
        }
        for url in ["http://api.elevenlabs.io", "https://api.elevenlabs.io.example.com", "https://notelevenlabs.io",
                    "https://api.elevenlabs.io:8443", "http://localhost:11434"] {
            #expect(!ElevenLabsSTTClient.isElevenLabs(try #require(URLComponents(string: url))))
        }
    }

    @Test func aFailedChunkStaysOnDiskUntilItIsTranscribed() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let chunk = AudioChunk(source: .system, startOffset: 12.5, duration: 3, pcm: Data([1, 2, 3, 4]), peakRMSPercent: 9)
        try PendingChunk.stage(chunk, folder: folder)
        let file = try #require(PendingChunk.files(folder).first)
        let saved = try #require(PendingChunk.load(file))
        #expect(saved.source == .system && saved.startOffset == 12.5 && saved.duration == 3 && saved.pcm == chunk.pcm)
        PendingChunk.remove(chunk, folder: folder)
        #expect(PendingChunk.files(folder).isEmpty)
    }

    @Test func waitingAudioFollowsASplitAndAJoin() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let first = root.appendingPathComponent("a"), second = root.appendingPathComponent("b")
        for folder in [first, second] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        defer { try? FileManager.default.removeItem(at: root) }
        for start in [10.0, 60, 90] {
            try PendingChunk.stage(AudioChunk(source: .mic, startOffset: start, duration: 5, pcm: Data([UInt8(start)]), peakRMSPercent: 9), folder: first)
        }
        func starts(_ folder: URL) -> [Double] { PendingChunk.files(folder).compactMap { PendingChunk.load($0)?.startOffset }.sorted() }

        try PendingChunk.move(from: first, to: second, startingAt: 60, shift: -60)
        #expect(starts(first) == [10] && starts(second) == [0, 30])
        try PendingChunk.move(from: second, to: first, shift: 60)
        #expect(starts(first) == [10, 60, 90] && starts(second).isEmpty)
        // A missing target must not cost the audio.
        #expect(throws: (any Error).self) { try PendingChunk.move(from: first, to: root.appendingPathComponent("gone"), shift: 0) }
        #expect(starts(first) == [10, 60, 90])
    }

    @MainActor @Test func audioIsSavedWhileTheServerIsDownOnlyIfRecordingsAreKept() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        for keep in [true, false] {
            let folder = root.appendingPathComponent("meeting-\(keep)")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let config = ConfigStore(directoryURL: root.appendingPathComponent("config-\(keep)"))
            config.mutate {
                $0.meetings.sttAPI = "openai"
                $0.meetings.sttBaseURL = "http://127.0.0.1:9"   // nothing listens here
                $0.meetings.keepAudioRecordings = keep
            }
            let engine = TranscriptionEngine(stt: ElevenLabsSTTClient(keychain: KeychainStore(service: "udha-tests-\(UUID().uuidString)"), config: config),
                                             config: config, recoveryFolder: folder)
            await engine.submit(AudioChunk(source: .mic, startOffset: 0, duration: 1, pcm: Data([1, 2]), peakRMSPercent: 100))
            try await Task.sleep(for: .milliseconds(300))
            #expect(PendingChunk.files(folder).count == (keep ? 1 : 0))
            await engine.reset()
        }
    }

    // MARK: - Cleaning Gemma output (invented examples)

    @Test func dropsAnAppendedTranslation() {
        let raw = "The garden tour starts at nine by the old gate.\n"
            + "French: La visite du jardin commence à neuf heures."
        #expect(ElevenLabsSTTClient.cleanLocalTranscript(raw)
                == "The garden tour starts at nine by the old gate.")
    }

    @Test func dropsEnglishAndSpanishTranslationsToo() {
        #expect(ElevenLabsSTTClient.cleanLocalTranscript("Das Wetter ist schön.\nEnglish: The weather is nice.")
                == "Das Wetter ist schön.")
        #expect(ElevenLabsSTTClient.cleanLocalTranscript("Where is the blue kettle?\nSpanish: ¿Dónde está la tetera azul?")
                == "Where is the blue kettle?")
    }

    @Test func dropsTheWholeTextEchoedBack() {
        let said = "Water the plants. Feed the fish. Close the window."
        #expect(ElevenLabsSTTClient.cleanLocalTranscript(said + "\n" + said) == said)
    }

    @Test func collapsesALineRepeatedHundredsOfTimes() {
        let raw = Array(repeating: "Okay.", count: 340).joined(separator: "\n")
        #expect(ElevenLabsSTTClient.cleanLocalTranscript(raw) == "Okay.")
    }

    @Test func keepsRealMultiLineSpeech() {
        let raw = "The soup needs salt.\nTry it now.\nNote: the oven is hot."
        #expect(ElevenLabsSTTClient.cleanLocalTranscript(raw) == raw)
    }

    @Test func keepsALineThatStartsLikeALanguageButIsTheFirst() {
        let raw = "English: the train leaves from platform two.\nAnd Spanish later."
        #expect(ElevenLabsSTTClient.cleanLocalTranscript(raw) == raw)
    }
}
