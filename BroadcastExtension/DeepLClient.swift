import Foundation

/// DeepL JA -> ZH-HANT, finals only. Mirrors the Android DeepLClient.
struct DeepLClient {
    let apiKey: String

    func translate(_ ja: String) async throws -> String {
        let host = apiKey.hasSuffix(":fx") ? "api-free.deepl.com" : "api.deepl.com"
        guard let url = URL(string: "https://\(host)/v2/translate") else {
            throw NSError(domain: "DeepL", code: 0,
                          userInfo: [NSLocalizedDescriptionKey: "DeepL 地址唔啱"])
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 10
        req.setValue("DeepL-Auth-Key \(apiKey)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: [
            "text": [ja], "source_lang": "JA", "target_lang": "ZH-HANT",
        ])
        let (data, response) = try await URLSession.shared.data(for: req)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else {
            let hint: String
            switch code {
            case 403: hint = "DeepL key 無效或者同 endpoint 唔夾"
            case 456: hint = "DeepL 字數額度用完"
            case 429, 529: hint = "DeepL 太忙，稍後再試"
            default: hint = "DeepL 錯誤 HTTP \(code)"
            }
            throw NSError(domain: "DeepL", code: code,
                          userInfo: [NSLocalizedDescriptionKey: hint])
        }
        let json = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let translations = json?["translations"] as? [[String: Any]]
        guard var text = translations?.first?["text"] as? String else {
            throw NSError(domain: "DeepL", code: 0,
                          userInfo: [NSLocalizedDescriptionKey: "DeepL 回應睇唔明"])
        }
        text = text.replacingOccurrences(of: "音乃瀬奏", with: "音乃瀨奏")
            .replacingOccurrences(of: "あずきち", with: "AZKi")
            .replacingOccurrences(of: "ホロライブ", with: "hololive")
        return text
    }
}
