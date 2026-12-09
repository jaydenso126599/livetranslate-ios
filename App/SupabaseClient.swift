import Foundation

/// Supabase email login + encrypted-backup sync over plain REST (no SDK),
/// mirroring the Android app. The publishable key is safe to ship in a
/// client; Row Level Security protects the data. Never use service_role.
struct SupabaseClient {
    static let projectURL = "https://mewfzkxlycmophaecwlm.supabase.co"
    static let publishableKey = "sb_publishable_Ivq_kAvC2AzC0tqQhQmcBQ_ki8cU0Ow"

    struct Session: Codable {
        var accessToken: String
        var refreshToken: String
        var userId: String
        var email: String
        var expiresAt: Date
    }

    enum SyncError: LocalizedError {
        case message(String)
        var errorDescription: String? {
            if case .message(let m) = self { return m }
            return nil
        }
    }

    func signUp(email: String, password: String) async throws -> Session {
        let json = try await request(
            path: "/auth/v1/signup", method: "POST",
            body: ["email": email, "password": password])
        guard let session = parseSession(json, fallbackEmail: email) else {
            if jsonString(json).contains("\"identities\":[]") {
                throw SyncError.message("呢個電郵已經註冊咗，直接撳「登入」就得")
            }
            throw SyncError.message("去郵箱撳確認連結，確認完返嚟登入")
        }
        return session
    }

    func signIn(email: String, password: String) async throws -> Session {
        let json = try await request(
            path: "/auth/v1/token?grant_type=password", method: "POST",
            body: ["email": email, "password": password])
        guard let session = parseSession(json, fallbackEmail: email) else {
            throw SyncError.message("登入失敗，伺服器冇俾 session")
        }
        return session
    }

    func refresh(_ session: Session) async throws -> Session {
        let json = try await request(
            path: "/auth/v1/token?grant_type=refresh_token", method: "POST",
            body: ["refresh_token": session.refreshToken])
        guard var renewed = parseSession(json, fallbackEmail: session.email) else {
            throw SyncError.message("登入已過期，請重新登入")
        }
        if renewed.refreshToken.isEmpty { renewed.refreshToken = session.refreshToken }
        return renewed
    }

    func signOut(_ session: Session) async {
        _ = try? await request(path: "/auth/v1/logout", method: "POST",
                               body: [:], accessToken: session.accessToken)
    }

    /// Returns the ciphertext envelope, or nil if no backup row yet.
    func fetchBackup(_ session: Session) async throws -> String? {
        let json = try await request(
            path: "/rest/v1/backups?select=payload&user_id=eq.\(session.userId)",
            method: "GET", body: nil, accessToken: session.accessToken)
        guard let rows = json as? [[String: Any]],
              let payload = rows.first?["payload"] as? String else { return nil }
        return payload
    }

    func upsertBackup(_ session: Session, envelope: String) async throws {
        let formatter = ISO8601DateFormatter()
        let row: [String: Any] = [
            "user_id": session.userId,
            "payload": envelope,
            "updated_at": formatter.string(from: Date()),
        ]
        _ = try await request(
            path: "/rest/v1/backups?on_conflict=user_id", method: "POST",
            bodyArray: [row], accessToken: session.accessToken,
            prefer: "resolution=merge-duplicates,return=minimal")
    }

    // MARK: - Plumbing

    private func parseSession(_ json: Any, fallbackEmail: String) -> Session? {
        guard let dict = json as? [String: Any],
              let access = dict["access_token"] as? String, !access.isEmpty else {
            return nil
        }
        let user = dict["user"] as? [String: Any]
        let expiresIn = (dict["expires_in"] as? NSNumber)?.doubleValue ?? 3600
        return Session(
            accessToken: access,
            refreshToken: dict["refresh_token"] as? String ?? "",
            userId: user?["id"] as? String ?? "",
            email: user?["email"] as? String ?? fallbackEmail,
            expiresAt: Date().addingTimeInterval(expiresIn))
    }

    private func jsonString(_ json: Any) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: json) else { return "" }
        return String(decoding: data, as: UTF8.self)
    }

    private func request(path: String, method: String, body: [String: Any]?,
                         accessToken: String? = nil, prefer: String? = nil) async throws -> Any {
        try await perform(path: path, method: method,
                          bodyData: body.flatMap { try? JSONSerialization.data(withJSONObject: $0) },
                          accessToken: accessToken, prefer: prefer)
    }

    private func request(path: String, method: String, bodyArray: [[String: Any]],
                         accessToken: String? = nil, prefer: String? = nil) async throws -> Any {
        try await perform(path: path, method: method,
                          bodyData: try? JSONSerialization.data(withJSONObject: bodyArray),
                          accessToken: accessToken, prefer: prefer)
    }

    private func perform(path: String, method: String, bodyData: Data?,
                         accessToken: String?, prefer: String?) async throws -> Any {
        guard let url = URL(string: Self.projectURL + path) else {
            throw SyncError.message("伺服器地址唔啱")
        }
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.timeoutInterval = 30
        req.setValue(Self.publishableKey, forHTTPHeaderField: "apikey")
        req.setValue("Bearer \(accessToken ?? Self.publishableKey)",
                     forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        if let prefer { req.setValue(prefer, forHTTPHeaderField: "Prefer") }
        if let bodyData {
            req.httpBody = bodyData
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (data, response) = try await URLSession.shared.data(for: req)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        let json = (try? JSONSerialization.jsonObject(with: data)) ?? [:]
        guard (200..<300).contains(code) else {
            throw SyncError.message(friendlyError(code: code, json: json))
        }
        return json
    }

    private func friendlyError(code: Int, json: Any) -> String {
        let dict = json as? [String: Any] ?? [:]
        let msg = (dict["msg"] as? String) ?? (dict["message"] as? String)
            ?? (dict["error_description"] as? String) ?? (dict["error"] as? String) ?? ""
        let lower = msg.lowercased()
        if lower.contains("invalid login credentials") { return "電郵或密碼唔啱" }
        if lower.contains("email not confirmed") {
            return "電郵未確認：去郵箱撳確認連結，確認完再登入"
        }
        if lower.contains("already registered") {
            return "呢個電郵已經註冊咗，直接撳「登入」就得"
        }
        if lower.contains("password should be at least") { return "密碼太短，最少 6 個字" }
        if lower.contains("rate limit") || code == 429 {
            return "試得太密，休息一陣再試（免費版寄信每小時最多兩封）"
        }
        if code == 401 || code == 403 { return "登入已過期，請重新登入" }
        if code >= 500 {
            return "Supabase 伺服器暫時用唔到（免費專案一個星期冇用會暫停，入 supabase.com 撳恢復就得）"
        }
        return msg.isEmpty ? "HTTP \(code)" : String(msg.prefix(160))
    }
}
