import Foundation

/// AI polish layer (OpenRouter free tier, Llama 3.3 70B): re-translates a final
/// Japanese line into natural Traditional Chinese using recent context,
/// fixing likely ASR errors. Runs after the fast DeepL subtitle is shown,
/// then replaces it. Gemini AI Studio is not available in Hong Kong, so
/// OpenRouter's free API is used instead.
struct GeminiClient {
    let apiKey: String

    func polish(ja: String, deeplZh: String,
                context: [(ja: String, zh: String)]) async throws -> String {
        guard let url = URL(string: "https://openrouter.ai/api/v1/chat/completions") else {
            throw NSError(domain: "OpenRouter", code: 0,
                          userInfo: [NSLocalizedDescriptionKey: "OpenRouter 地址唔啱"])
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
        req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: [
            "model": "meta-llama/llama-3.3-70b-instruct:free",
            "messages": [["role": "user", "content": prompt]],
            "temperature": 0.3, "max_tokens": 200,
        ])
        let (data, response) = try await URLSession.shared.data(for: req)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else {
            throw NSError(domain: "OpenRouter", code: code,
                          userInfo: [NSLocalizedDescriptionKey: "OpenRouter 錯誤 HTTP \(code)"])
        }
        let json = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let choices = json?["choices"] as? [[String: Any]]
        let message = choices?.first?["message"] as? [String: Any]
        guard let text = message?["content"] as? String else {
            throw NSError(domain: "OpenRouter", code: 0,
                          userInfo: [NSLocalizedDescriptionKey: "OpenRouter 回應睇唔明"])
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
