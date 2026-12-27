import AppKit

/// The language Uptick runs in. The choice is kept where System Settings › Language & Region ›
/// Applications keeps it, so the two always agree. macOS reads it at launch.
enum AppLanguage {
    /// Each language by its own name, so it can be found from a language one cannot read.
    static let all: [(code: String, name: String)] = [
        ("en", "English"), ("zh-Hans", "简体中文"), ("zh-Hant", "繁體中文"), ("ja", "日本語"),
        ("ko", "한국어"), ("de", "Deutsch"), ("fr", "Français"), ("es", "Español"),
    ]

    private static let key = "AppleLanguages"

    /// The chosen language, or "" to follow the system.
    static var chosen: String {
        get {
            // Asked of Uptick's own domain: the plain lookup falls through to the system's list.
            guard let id = Bundle.main.bundleIdentifier,
                  let saved = UserDefaults.standard.persistentDomain(forName: id)?[key] as? [String], !saved.isEmpty else { return "" }
            return Bundle.preferredLocalizations(from: all.map(\.code), forPreferences: saved).first ?? ""
        }
        set {
            if newValue.isEmpty {
                UserDefaults.standard.removeObject(forKey: key)
            } else {
                UserDefaults.standard.set([newValue], forKey: key)
            }
        }
    }

    /// What this run started with; another choice waits for a relaunch. Read once, as the app starts.
    static let atLaunch = chosen

    @MainActor
    static func relaunch() {
        let open = Process()
        open.executableURL = URL(fileURLWithPath: "/bin/sh")
        open.arguments = ["-c", "sleep 1; /usr/bin/open \"$0\"", Bundle.main.bundleURL.path]
        do { try open.run() } catch { return }
        NSApp.terminate(nil)
    }
}
