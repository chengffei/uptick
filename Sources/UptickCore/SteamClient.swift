import Foundation

/// Steam.app in /Applications is only a launcher, at 6.1 for years. The client it starts lives in
/// Application Support and has a version of its own: the Unix time of its build.
enum SteamClient {
    static let bundleID = "com.valvesoftware.steam"
    /// What Steam itself asks for when it checks for an update.
    static let remote = URL(string: "https://client-update.steamstatic.com/steam_client_osx")!

    static var packageFolder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Steam/Steam.AppBundle/Steam/Contents/MacOS/package")
    }

    /// The first `"version" "1797911173"` in a manifest.
    static func version(inManifest text: String) -> String? {
        guard let match = text.range(of: #""version"\s+"\d+""#, options: .regularExpression) else { return nil }
        return String(text[match].dropFirst(#""version""#.count).filter(\.isNumber))
    }

    /// The client in use. Each channel the Mac was ever on leaves a manifest; the newest is the live
    /// one. A downloaded update that waits for a restart has no `.manifest` extension yet.
    static func installedVersion(in folder: URL = packageFolder) -> String? {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "manifest" }
            .compactMap { try? String(contentsOf: $0, encoding: .utf8) }
            .compactMap(version(inManifest:))
            .max { Version($0) < Version($1) }
    }
}
