import Foundation

/// Gemini polish layer: re-translates a final Japanese line into natural
/// Traditional Chinese using recent context, fixing likely ASR errors.
/// Runs after the fast DeepL subtitle is shown, then replaces it.
struct GeminiClient {
    let apiKey: String

    func polish(ja: String, deeplZh: String,
                context: [(ja: String, zh: String)]) async throws -> String {
        let model = "gemini-2.5-flash-lite"
        guard let url = URL(string:
            "https://generativelanguage.googleapis.com/v1beta/models/\(model):generateContent") else {
            throw NSError(domain: "Gemini", code: 0,
                          userInfo: [NSLocalizedDescriptionKey: "Gemini 地址唔啱"])
        }
        var contextText = ""
        for pair in context.suffix(3) {
            contextText += "日：\(pair.ja)\n中：\(pair.zh)\n"
        }
        let prompt = """
        你係 VTuber 直播字幕翻譯。將下面最新一句日文譯做自然嘅繁體中文（香港用語），只輸出譯文，唔好加解釋。
        要求：按上文補返省略嘅主語同指代；修正語音辨識可能聽錯嘅同音字；保留人名同專有名詞（AZKi、音乃瀨奏、hololive）；語氣貼近講者，口語自然；唔好譯到太長，字幕要易讀。
        \(contextText.isEmpty ? "" : "上文：\n\(contextText)")
        最新一句日文：\(ja)
        初譯（可參考，唔好照抄錯處）：\(deeplZh)
        譯文：
        """
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 8
        req.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: [
            "contents": [["parts": [["text": prompt]]]],
            "generationConfig": ["temperature": 0.3, "maxOutputTokens": 200],
        ])
        let (data, response) = try await URLSession.shared.data(for: req)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else {
            throw NSError(domain: "Gemini", code: code,
                          userInfo: [NSLocalizedDescriptionKey: "Gemini 錯誤 HTTP \(code)"])
        }
        let json = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let candidates = json?["candidates"] as? [[String: Any]]
        let parts = (candidates?.first?["content"] as? [String: Any])?["parts"] as? [[String: Any]]
        guard let text = parts?.first?["text"] as? String else {
            throw NSError(domain: "Gemini", code: 0,
                          userInfo: [NSLocalizedDescriptionKey: "Gemini 回應睇唔明"])
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
