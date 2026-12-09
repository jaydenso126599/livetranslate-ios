import Foundation

/// Shared state between the main app and the broadcast extension.
/// Uses an App Group UserDefaults suite; subtitles are also announced via
/// a Darwin notification so the app can refresh immediately (it also polls
/// as a fallback in case notifications are dropped).
enum SharedStore {
    /// Derived from the running bundle ID so it still matches after
    /// SideStore/AltStore resigning appends a team suffix to bundle IDs
    /// (and rewrites the app-group entitlement the same way).
    static var appGroup: String {
        let id = Bundle.main.bundleIdentifier ?? "com.jaydenso.livetranslate"
        let base = id.split(separator: ".").filter { $0 != "broadcast" }.joined(separator: ".")
        return "group." + base
    }
    static let darwinName = "com.jaydenso.livetranslate.subtitle" as CFString

    static var defaults: UserDefaults {
        UserDefaults(suiteName: appGroup) ?? .standard
    }

    private enum Key {
        static let zh = "subtitle_zh"
        static let ja = "subtitle_ja"
        static let status = "subtitle_status"
        static let updated = "subtitle_updated"
        static let assemblyKey = "assemblyai_key"
        static let deeplKey = "deepl_key"
        static let broadcasting = "broadcasting"
    }

    static func setSubtitle(zh: String?, ja: String?, status: String?) {
        let d = defaults
        if let zh { d.set(zh, forKey: Key.zh) }
        if let ja { d.set(ja, forKey: Key.ja) }
        if let status { d.set(status, forKey: Key.status) }
        d.set(Date().timeIntervalSince1970, forKey: Key.updated)
        postDarwin()
    }

    static func setStatus(_ status: String) {
        setSubtitle(zh: nil, ja: nil, status: status)
    }

    static var subtitleZh: String { defaults.string(forKey: Key.zh) ?? "" }
    static var subtitleJa: String { defaults.string(forKey: Key.ja) ?? "" }
    static var status: String { defaults.string(forKey: Key.status) ?? "" }

    /// API keys are written by the main app so the extension can read them.
    /// They live only in the shared container on this device.
    static func saveKeys(assembly: String, deepl: String) {
        defaults.set(assembly, forKey: Key.assemblyKey)
        defaults.set(deepl, forKey: Key.deeplKey)
    }

    static var assemblyKey: String { defaults.string(forKey: Key.assemblyKey) ?? "" }
    static var deeplKey: String { defaults.string(forKey: Key.deeplKey) ?? "" }

    static func setBroadcasting(_ on: Bool) {
        defaults.set(on, forKey: Key.broadcasting)
        postDarwin()
    }

    static var isBroadcasting: Bool { defaults.bool(forKey: Key.broadcasting) }

    private static func postDarwin() {
        CFNotificationCenterPostNotification(
            CFNotificationCenterGetDarwinNotifyCenter(),
            CFNotificationName(darwinName), nil, nil, true)
    }
}
