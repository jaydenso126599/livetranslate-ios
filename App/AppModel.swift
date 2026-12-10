import Foundation
import SwiftUI

@MainActor
final class AppModel: ObservableObject {
    @Published var assemblyKey: String = ""
    @Published var deeplKey: String = ""
    @Published var geminiKey: String = ""
    @Published var aiPolishOn: Bool = UserDefaults.standard.object(forKey: "ai_polish_on") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(aiPolishOn, forKey: "ai_polish_on")
            streamer?.polishEnabled = aiPolishOn
        }
    }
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
    private var backupWork: DispatchWorkItem?
    private let audioServer = LocalAudioServer()
    private var streamer: AssemblyAIStreamer?
    private var lastSoundAt = Date()
    private var silenceWarned = false
    @Published var extensionConnected = false
    @Published var frameCount = 0
    @Published var peakRMS: Double = 0
    @Published var asrStatus = "-"
    @Published var extStats = "-"
    @Published var asrDebug = "-"

    init() {
        assemblyKey = KeychainStore.load("assemblyai_key") ?? ""
        deeplKey = KeychainStore.load("deepl_key") ?? ""
        geminiKey = KeychainStore.load("gemini_key") ?? ""
        // v2.4: login email lives in the Keychain too (survives
        // deletion via iCloud Keychain); UserDefaults is the
        // pre-v2.4 fallback.
        email = KeychainStore.load("login_email")
            ?? UserDefaults.standard.string(forKey: "login_email") ?? ""
        if !email.isEmpty, KeychainStore.load("login_email") == nil {
            KeychainStore.save(email, for: "login_email")
        }
        if let raw = KeychainStore.load("supabase_session"),
           let data = raw.data(using: .utf8),
           let saved = try? JSONDecoder().decode(SupabaseClient.Session.self, from: data) {
            session = saved
            accountEmail = saved.email
            syncStatus = "已登入：\(saved.email)"
        }
        startAudioPipeline()
    }

    private func startAudioPipeline() {
        audioServer.onPCM = { [weak self] pcm in
            Task { @MainActor in self?.handlePCM(pcm) }
        }
        audioServer.onStats = { [weak self] text in
            Task { @MainActor in self?.extStats = text }
        }
        audioServer.onClientConnected = { [weak self] in
            Task { @MainActor in
                self?.extensionConnected = true
                self?.isBroadcasting = true
                self?.lastSoundAt = Date()
                self?.silenceWarned = false
                self?.frameCount = 0
                self?.peakRMS = 0
                self?.asrStatus = "-"
                self?.broadcastStatus = "廣播開始，連接緊…"
                self?.ensureStreamer()
            }
        }
        audioServer.onClientDisconnected = { [weak self] in
            Task { @MainActor in
                self?.extensionConnected = false
                self?.isBroadcasting = false
                self?.broadcastStatus = "廣播已結束"
                self?.streamer?.stop()
                self?.streamer = nil
            }
        }
        audioServer.start()
    }

    private func ensureStreamer() {
        guard streamer == nil else { return }
        let a = assemblyKey.trimmingCharacters(in: .whitespaces)
        let d = deeplKey.trimmingCharacters(in: .whitespaces)
        guard !a.isEmpty, !d.isEmpty else {
            broadcastStatus = "未有 API key：登入同步或者填 key，再重新開始廣播"
            return
        }
        let st = AssemblyAIStreamer(assemblyKey: a, deeplKey: d, geminiKey: geminiKey)
        st.onSubtitle = { [weak self] zh, ja in
            Task { @MainActor in
                if let zh { self?.subtitleZh = zh }
                if let ja { self?.subtitleJa = ja }
            }
        }
        st.onDebug = { [weak self] text in
            Task { @MainActor in self?.asrDebug = text }
        }
        st.onStatus = { [weak self] status in
            Task { @MainActor in
                self?.asrStatus = status
                self?.broadcastStatus = status
            }
        }
        st.polishEnabled = aiPolishOn
        streamer = st
        st.start()
    }

    private func handlePCM(_ pcm: Data) {
        frameCount += 1
        checkSilence(pcm)
        streamer?.send(pcm16: pcm)
    }

    private func checkSilence(_ pcm: Data) {
        let count = pcm.count / 2
        guard count > 0 else { return }
        var sum: Double = 0
        pcm.withUnsafeBytes { raw in
            let samples = raw.bindMemory(to: Int16.self)
            for i in 0..<count {
                let v = Double(samples[i]) / 32768.0
                sum += v * v
            }
        }
        let rms = (sum / Double(count)).squareRoot()
        if rms > peakRMS { peakRMS = rms }
        if rms > 0.001 {
            lastSoundAt = Date()
            if silenceWarned {
                silenceWarned = false
                broadcastStatus = "翻譯緊…"
            }
        } else if !silenceWarned, Date().timeIntervalSince(lastSoundAt) > 10 {
            silenceWarned = true
            broadcastStatus = "收唔到聲：YouTube 可能擋住廣播捉聲，試下播其他片，或者用手機版"
        }
    }

    func keysChanged() {
        KeychainStore.save(assemblyKey.trimmingCharacters(in: .whitespaces), for: "assemblyai_key")
        KeychainStore.save(deeplKey.trimmingCharacters(in: .whitespaces), for: "deepl_key")
        KeychainStore.save(geminiKey.trimmingCharacters(in: .whitespaces), for: "gemini_key")
        scheduleAutoBackup()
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
                KeychainStore.save(email, for: "login_email")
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
