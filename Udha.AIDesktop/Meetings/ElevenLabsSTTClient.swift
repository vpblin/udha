import Foundation

/// Moved here when the voice feature was removed: this used to live beside the
/// TTS client, and STT is now the only thing that speaks to ElevenLabs.
enum ElevenLabsError: Error, LocalizedError {
    case unsupportedTimings
    case invalidEndpoint
    case noAPIKey
    case httpError(Int, String)

    var errorDescription: String? {
        switch self {
        case .unsupportedTimings: return "Captions need word timings, which this transcription server doesn't return. Add an ElevenLabs key in Settings → Keys."
        case .invalidEndpoint: return "Invalid transcription service address."
        case .noAPIKey: return "ElevenLabs API key not set"
        case .httpError(let code, let body): return "Speech-to-text HTTP \(code): \(body)"
        }
    }
}

struct STTWord: Codable, Sendable {
    var text: String
    var start: Double?
    var end: Double?
    /// "word" | "spacing" | "audio_event"
    var type: String?
    /// "speaker_0", "speaker_1", … when diarize=true.
    var speaker_id: String?
}

struct STTResult: Codable, Sendable {
    var language_code: String?
    var text: String
    var words: [STTWord]?
}

/// Batch speech-to-text against ElevenLabs Scribe. Deliberately dumb: one
/// request in, one result out, no retries — TranscriptionEngine owns queueing
/// and retry because it is the one holding the chunks.
actor ElevenLabsSTTClient {
    private let keychain: KeychainStore
    private let config: ConfigStore
    private let session: URLSession

    init(keychain: KeychainStore, config: ConfigStore, configuration: URLSessionConfiguration = .ephemeral) {
        self.keychain = keychain
        self.config = config
        let cfg = configuration
        cfg.timeoutIntervalForRequest = 600   // allow for a cold local model load
        cfg.timeoutIntervalForResource = 900
        self.session = URLSession(configuration: cfg, delegate: InboxNoRedirect(), delegateQueue: nil)
    }

    /// `wav` must be a complete WAV container (see AudioPlayer.wrapAsWAV).
    /// `needsWordTimings`: the caller can't use text without per-word times
    /// (video captions). Only Scribe returns them, so when meetings
    /// use the other protocol these requests go to ElevenLabs, if a key is saved.
    func transcribe(wav: Data, diarize: Bool, languageCode: String?,
                    needsWordTimings: Bool = false, expectedDestination: Data? = nil) async throws -> STTResult {
        let meetings = await MainActor.run { config.config.meetings }
        let (modelID, baseURL, api) = try Self.route(meetings, needsWordTimings: needsWordTimings,
                                                     hasElevenLabsKey: keychain.has(.elevenLabsAPIKey))
        if let expectedDestination, expectedDestination != PendingChunk.destination(api: api, url: baseURL) {
            throw ElevenLabsError.invalidEndpoint
        }
        let openAIShape = api == "openai"
        guard let base = URLComponents(string: baseURL), let host = base.host,
              ["http","https"].contains(base.scheme?.lowercased() ?? ""), base.user == nil,
              base.password == nil, base.query == nil, base.fragment == nil,
              let endpoint = base.url else { throw ElevenLabsError.invalidEndpoint }
        let usesElevenLabs = Self.isElevenLabs(base)
        let key = usesElevenLabs && !openAIShape ? keychain.get(.elevenLabsAPIKey) : nil
        if usesElevenLabs && !openAIShape && key == nil { throw ElevenLabsError.noAPIKey }

        var fields: [(String, String)]
        if openAIShape {
            // Text only: no word timings or speakers, so each chunk becomes one
            // segment (TranscriptionEngine.buildSegments).
            fields = [("model", modelID)]
            if let languageCode, !languageCode.isEmpty {
                fields.append(("language", languageCode))
            }
        } else {
            fields = [
                ("model_id", modelID),
                ("diarize", diarize ? "true" : "false"),
                ("timestamps_granularity", "word"),
                ("tag_audio_events", "false"),
            ]
            if let languageCode, !languageCode.isEmpty {
                fields.append(("language_code", languageCode))
            }
        }

        let boundary = "udha-\(UUID().uuidString)"
        var body = Data()
        for (name, value) in fields {
            body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".utf8))
        }
        body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"chunk.wav\"\r\nContent-Type: audio/wav\r\n\r\n".utf8))
        body.append(wav)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))

        let path = openAIShape ? "/v1/audio/transcriptions" : "/v1/speech-to-text"
        var req = URLRequest(url: endpoint.appendingPathComponent(String(path.dropFirst())))
        req.httpMethod = "POST"
        // Never hand the ElevenLabs key to an Ollama endpoint.
        if let key, !openAIShape { req.setValue(key, forHTTPHeaderField: "xi-api-key") }
        req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        req.httpBody = body

        let (data, response) = try await session.data(for: req)
        let status = (response as? HTTPURLResponse)?.statusCode ?? -1
        guard (200..<300).contains(status) else {
            let bodyStr = String(data: data, encoding: .utf8) ?? ""
            throw ElevenLabsError.httpError(status, bodyStr)
        }
        var result = try JSONDecoder().decode(STTResult.self, from: data)
        if openAIShape { result.text = Self.cleanLocalTranscript(result.text) }
        return result
    }

    /// Which server a request goes to.
    static func route(_ meetings: MeetingsConfig, needsWordTimings: Bool,
                      hasElevenLabsKey: @autoclosure () -> Bool) throws -> (modelID: String, baseURL: String, api: String) {
        guard needsWordTimings, meetings.sttAPI == "openai" else {
            return (meetings.sttModelID, meetings.sttBaseURL, meetings.sttAPI)
        }
        guard hasElevenLabsKey() else { throw ElevenLabsError.unsupportedTimings }
        return (MeetingsConfig.elevenLabsSTTModelID, MeetingsConfig.elevenLabsSTTBaseURL, "scribe")
    }

    /// The key goes only to ElevenLabs itself, regional hosts included, over https.
    static func isElevenLabs(_ url: URLComponents) -> Bool {
        let host = url.host?.lowercased() ?? ""
        return (host == "elevenlabs.io" || host.hasSuffix(".elevenlabs.io"))
            && url.scheme?.lowercased() == "https" && (url.port ?? 443) == 443
    }

    /// English names of every ISO language ("English", "French", …), for
    /// spotting a translation Gemma appended on its own line.
    private static let languageNames: Set<String> = {
        let en = Locale(identifier: "en")
        return Set(Locale.LanguageCode.isoLanguageCodes.compactMap {
            en.localizedString(forLanguageCode: $0.identifier)
        })
    }()

    /// Gemma via Ollama pads a transcript with things nobody said: the whole
    /// text a second time, a translation on its own line ("French: …"), or
    /// one line repeated hundreds of times. Keep only what was said;
    /// translation is a separate step. Single-line text is returned as is.
    static func cleanLocalTranscript(_ text: String) -> String {
        guard text.contains("\n") else { return text }
        let lines = text.split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        var kept: [String] = []
        for (i, line) in lines.enumerated() {
            if i > 0, let colon = line.firstIndex(of: ":"),
               languageNames.contains(String(line[..<colon])) {
                break                                   // translation: drop it and what follows
            }
            if line == kept.last { continue }           // same line again
            if i > 0, line == lines[0] { continue }     // the whole text echoed
            kept.append(line)
        }
        return kept.joined(separator: "\n")
    }
}
