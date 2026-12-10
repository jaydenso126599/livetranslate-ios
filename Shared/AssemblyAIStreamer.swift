import Foundation

/// AssemblyAI Streaming v3 over URLSessionWebSocketTask.
/// Same parameters as the Android/PC versions. Audio is 16kHz mono PCM16,
/// sent in ~100ms chunks. Partials -> small Japanese line; finals ->
/// DeepL -> big Traditional Chinese line, reported via callbacks.
final class AssemblyAIStreamer {
    private let assemblyKey: String
    private let deepl: DeepLClient
    private let gemini: GeminiClient?
    private var contextPairs: [(ja: String, zh: String)] = []
    private var latestFinalJa = ""
    private var task: URLSessionWebSocketTask?
    private var running = false
    private var pending = Data()
    private let lock = NSLock()
    private var failures = 0

    private static let keyterms = [
        "AZKi", "あずきち", "音乃瀬奏", "ホロライブ", "hololive", "開拓者",
        "配信", "雑談", "歌枠", "ゲーム実況", "コメント", "スパチャ", "メンバーシップ",
    ]

    var onSubtitle: ((_ zh: String?, _ ja: String?) -> Void)?
    var polishEnabled = true
    var onStatus: ((String) -> Void)?
    var onDebug: ((String) -> Void)?
    private var turnCount = 0
    private var partialCount = 0
    private var lastFinalAt = Date()
    private var lastPartialText = ""
    private var endpointTimer: Timer?

    init(assemblyKey: String, deeplKey: String, geminiKey: String = "") {
        self.assemblyKey = assemblyKey
        self.deepl = DeepLClient(apiKey: deeplKey)
        let g = geminiKey.trimmingCharacters(in: .whitespaces)
        self.gemini = g.isEmpty ? nil : GeminiClient(apiKey: g)
    }

    func start() {
        running = true
        lastFinalAt = Date()
        connect()
        // Continuous narration may never pause long enough for the
        // service to end a turn, so no final (and no Chinese) ever
        // arrives. Force an endpoint when a long partial is pending:
        // sooner if the partial already ends a sentence, otherwise
        // after ~4s so subtitles stay near the ~3s target instead
        // of drifting to 5s+.
        endpointTimer?.invalidate()
        endpointTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            guard let self, self.running, let task = self.task else { return }
            let waited = Date().timeIntervalSince(self.lastFinalAt)
            let partial = self.lastPartialText
            let endsSentence = partial.hasSuffix("。") || partial.hasSuffix("！")
                || partial.hasSuffix("？") || partial.hasSuffix("…")
            let shouldForce = (waited > 2.5 && endsSentence && partial.count >= 8)
                || (waited > 4 && partial.count >= 18)
            if shouldForce {
                task.send(.string("{\"type\":\"ForceEndpoint\"}")) { _ in }
                self.lastFinalAt = Date()
                self.lastPartialText = ""
            }
        }
    }

    func stop() {
        running = false
        endpointTimer?.invalidate()
        endpointTimer = nil
        if let task {
            task.send(.string("{\"type\":\"Terminate\"}")) { _ in }
            task.cancel(with: .normalClosure, reason: nil)
        }
        task = nil
    }

    /// Feed 16kHz mono PCM16 bytes; flushed to the socket every ~100ms.
    func send(pcm16: Data) {
        lock.lock()
        pending.append(pcm16)
        // Drop backlog under pressure to respect the extension memory limit.
        if pending.count > 160_000 { pending.removeFirst(pending.count - 160_000) }
        guard pending.count >= 1_600, let task else {
            lock.unlock()
            return
        }
        let chunk = pending
        pending.removeAll(keepingCapacity: true)
        lock.unlock()
        task.send(.data(chunk)) { _ in }
    }

    private func connect() {
        guard running else { return }
        let terms = (try? JSONSerialization.data(withJSONObject: Self.keyterms))
            .flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
        var components = URLComponents()
        components.scheme = "wss"
        components.host = "streaming.assemblyai.com"
        components.path = "/v3/ws"
        components.queryItems = [
            URLQueryItem(name: "sample_rate", value: "16000"),
            URLQueryItem(name: "encoding", value: "pcm_s16le"),
            URLQueryItem(name: "speech_model", value: "assemblyai-stt-3-7-realtime"),
            URLQueryItem(name: "mode", value: "balanced"),
            URLQueryItem(name: "include_partial_turns", value: "true"),
            // Cut end-of-turn wait so finals (and Chinese subtitles)
            // land sooner; defaults wait up to ~2.4s of silence.
            URLQueryItem(name: "max_turn_silence", value: "1200"),
            URLQueryItem(name: "min_end_of_turn_silence_when_confident", value: "160"),
            URLQueryItem(name: "end_of_turn_confidence_threshold", value: "0.4"),
            URLQueryItem(name: "keyterms_prompt", value: terms),
        ]
        guard let url = components.url else { return }
        var request = URLRequest(url: url)
        request.setValue(assemblyKey, forHTTPHeaderField: "Authorization")
        let ws = URLSession.shared.webSocketTask(with: request)
        task = ws
        ws.resume()
        onStatus?("連接緊辨識服務…")
        receiveLoop(ws)
    }

    private func receiveLoop(_ ws: URLSessionWebSocketTask) {
        ws.receive { [weak self] result in
            guard let self, self.running else { return }
            switch result {
            case .success(let message):
                self.failures = 0
                if case .string(let text) = message {
                    self.handleTurn(text)
                }
                self.receiveLoop(ws)
            case .failure:
                // Normal ~3h session end or a network drop: reconnect.
                self.failures += 1
                if self.failures > 5 {
                    onStatus?("辨識連接失敗多次，檢查 AssemblyAI key 同網絡")
                    return
                }
                onStatus?("辨識 session 結束，自動重連緊…")
                DispatchQueue.global().asyncAfter(deadline: .now() + 2) { [weak self] in
                    self?.connect()
                }
            }
        }
    }

    private func handleTurn(_ text: String) {
        guard let data = text.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = json["type"] as? String else { return }
        if type == "Turn" {
            turnCount += 1
            guard let transcript = (json["transcript"] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines),
                  !transcript.isEmpty else {
                onDebug?("asr turns=\(turnCount) partials=\(partialCount) empty")
                return
            }
            let endOfTurn = json["end_of_turn"] as? Bool ?? false
            if !endOfTurn {
                partialCount += 1
                lastPartialText = transcript
                onDebug?("asr turns=\(turnCount) partials=\(partialCount)")
                onSubtitle?(nil, transcript)
            } else {
                lastFinalAt = Date()
                lastPartialText = ""
                latestFinalJa = transcript
                let contextSnapshot = contextPairs
                Task {
                    do {
                        let zh = try await deepl.translate(transcript)
                        onSubtitle?(zh, transcript)
                        onStatus?("翻譯緊…")
                        self.contextPairs.append((ja: transcript, zh: zh))
                        if self.contextPairs.count > 5 { self.contextPairs.removeFirst() }
                        if self.polishEnabled, let gemini = self.gemini {
                            if let polished = try? await gemini.polish(
                                ja: transcript, deeplZh: zh, context: contextSnapshot),
                               !polished.isEmpty, self.latestFinalJa == transcript {
                                self.onSubtitle?(polished, transcript)
                                if let i = self.contextPairs.lastIndex(where: { $0.ja == transcript }) {
                                    self.contextPairs[i].zh = polished
                                }
                            }
                        }
                    } catch {
                        onSubtitle?(transcript, transcript)
                        onStatus?("翻譯出錯：\(error.localizedDescription)")
                    }
                }
            }
        } else if type == "Begin" {
            onDebug?("asr begin turns=0")
            onStatus?("翻譯緊…開 YouTube 直播就得")
        } else if type.lowercased() == "error" {
            let err = json["error"] as? String ?? text
            onStatus?("辨識服務錯誤：\(err)")
        }
    }
}
