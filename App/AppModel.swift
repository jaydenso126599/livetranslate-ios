import Foundation
import SwiftUI

@MainActor
final class AppModel: ObservableObject {
    @Published var assemblyKey: String = ""
    @Published var deeplKey: String = ""
    @Published var email: String = ""
    @Published var password: String = ""
    @Published var passphrase: String = ""
    @Published var accountEmail: String?
    @Published var syncStatus: String = "未登入"
    @Published var subtitleZh: String = ""
    @Published var subtitleJa: String = ""
    @Published var broadcastStatus: String = "未開始廣播"
    @Published var isBroadcasting: Bool = false
    @Published var busy: Bool = false

    private let supabase = SupabaseClient()
    private var session: SupabaseClient.Session?
    private var pollTimer: Timer?
    private var backupWork: DispatchWorkItem?

    init() {
        assemblyKey = KeychainStore.load("assemblyai_key") ?? ""
        deeplKey = KeychainStore.load("deepl_key") ?? ""
        email = UserDefaults.standard.string(forKey: "login_email") ?? ""
        if let raw = KeychainStore.load("supabase_session"),
           let data = raw.data(using: .utf8),
           let saved = try? JSONDecoder().decode(SupabaseClient.Session.self, from: data) {
            session = saved
            accountEmail = saved.email
            syncStatus = "已登入：\(saved.email)"
        }
        pushKeysToShared()
        refreshSubtitles()
        pollTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refreshSubtitles() }
        }
    }

    func refreshSubtitles() {
        let zh = SharedStore.subtitleZh
        let ja = SharedStore.subtitleJa
        let status = SharedStore.status
        if zh != subtitleZh { subtitleZh = zh }
        if ja != subtitleJa { subtitleJa = ja }
        if !status.isEmpty, status != broadcastStatus { broadcastStatus = status }
        isBroadcasting = SharedStore.isBroadcasting
    }

    func keysChanged() {
        KeychainStore.save(assemblyKey.trimmingCharacters(in: .whitespaces), for: "assemblyai_key")
        KeychainStore.save(deeplKey.trimmingCharacters(in: .whitespaces), for: "deepl_key")
        pushKeysToShared()
        scheduleAutoBackup()
    }

    private func pushKeysToShared() {
        SharedStore.saveKeys(
            assembly: assemblyKey.trimmingCharacters(in: .whitespaces),
            deepl: deeplKey.trimmingCharacters(in: .whitespaces))
    }

    // MARK: - Auth + sync

    func register() { authenticate(register: true) }
    func login() { authenticate(register: false) }

    private func authenticate(register: Bool) {
        guard !email.isEmpty, password.count >= 6 else {
            syncStatus = "填電郵同最少 6 個字密碼"
            return
        }
        busy = true
        syncStatus = register ? "註冊緊…" : "登入緊…"
        Task {
            do {
                let s = register
                    ? try await supabase.signUp(email: email, password: password)
                    : try await supabase.signIn(email: email, password: password)
                session = s
                accountEmail = s.email
                UserDefaults.standard.set(email, forKey: "login_email")
                persistSession()
                syncStatus = "已登入：\(s.email)，自動同步緊…"
                await autoSync()
            } catch {
                syncStatus = error.localizedDescription
            }
            busy = false
        }
    }

    func logout() {
        if let session { Task { await supabase.signOut(session) } }
        session = nil
        accountEmail = nil
        KeychainStore.delete("supabase_session")
        syncStatus = "已登出"
    }

    /// After login: local keys empty + cloud backup -> restore;
    /// local keys filled -> backup. Never overwrites filled local keys.
    func autoSync() async {
        guard let session else { return }
        guard passphrase.count >= 6 else {
            syncStatus = "入備份密碼（最少 6 個字）就會自動同步"
            return
        }
        do {
            let valid = try await validSession(session)
            if assemblyKey.isEmpty && deeplKey.isEmpty,
               let envelope = try await supabase.fetchBackup(valid) {
                let payload = try BackupCrypto.decrypt(
                    envelopeJson: envelope, passphrase: passphrase)
                assemblyKey = payload.assemblyai_key
                deeplKey = payload.deepl_key
                keysChanged()
                syncStatus = "已自動還原兩條 key"
            } else if !assemblyKey.isEmpty || !deeplKey.isEmpty {
                try await backupNow(valid)
                syncStatus = "已自動備份"
            } else {
                syncStatus = "已登入，雲端未有備份，填 key 後會自動備份"
            }
        } catch {
            syncStatus = error.localizedDescription
        }
    }

    func passphraseEntered() {
        guard session != nil, passphrase.count >= 6 else { return }
        Task { await autoSync() }
    }

    private func scheduleAutoBackup() {
        guard session != nil, passphrase.count >= 6 else { return }
        backupWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, let session = self.session else { return }
            Task { @MainActor in
                do {
                    let valid = try await self.validSession(session)
                    try await self.backupNow(valid)
                    self.syncStatus = "已自動備份"
                } catch {
                    self.syncStatus = error.localizedDescription
                }
            }
        }
        backupWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: work)
    }

    private func backupNow(_ session: SupabaseClient.Session) async throws {
        let payload = BackupCrypto.Payload(
            assemblyai_key: assemblyKey.trimmingCharacters(in: .whitespaces),
            deepl_key: deeplKey.trimmingCharacters(in: .whitespaces),
            capture_mode: "internal")
        let envelope = try BackupCrypto.encrypt(payload: payload, passphrase: passphrase)
        try await supabase.upsertBackup(session, envelope: envelope)
    }

    private func validSession(_ session: SupabaseClient.Session) async throws
        -> SupabaseClient.Session {
        guard session.expiresAt < Date().addingTimeInterval(60) else { return session }
        let renewed = try await supabase.refresh(session)
        self.session = renewed
        persistSession()
        return renewed
    }

    private func persistSession() {
        guard let session,
              let data = try? JSONEncoder().encode(session) else { return }
        KeychainStore.save(String(decoding: data, as: UTF8.self), for: "supabase_session")
    }
}
