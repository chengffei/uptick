import Foundation

/// Lark and Feishu put their Chromium version (147.0.7727.149) in Info.plist, and it stays the same
/// across releases: 8.3 to 8.12 all carried it. The release number is in the framework's manifest.
enum LarkClient {
    /// Feishu, then Lark for the rest of the world.
    static let bundleIDs: Set<String> = ["com.electron.lark", "com.larksuite.larkApp"]

    static func version(inManifest data: Data) -> String? {
        let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        return (json?["appVersion"] as? String).flatMap { $0.first?.isNumber == true ? $0 : nil }
    }

    static func version(inContents contents: URL) -> String? {
        let frameworks = contents.appendingPathComponent("Frameworks")
        let items = (try? FileManager.default.contentsOfDirectory(at: frameworks, includingPropertiesForKeys: nil)) ?? []
        return items.filter { $0.pathExtension == "framework" }.lazy
            .compactMap { try? Data(contentsOf: $0.appendingPathComponent("Versions/Current/Resources/manifest.json")) }
            .compactMap(version(inManifest:)).first
    }
}

/// The version a person would call an app by. Used for installed apps and for the app inside a
/// download alike, so the two can be compared.
func releaseVersion(bundleID: String, info: [String: Any], contents: URL) -> String? {
    if LarkClient.bundleIDs.contains(bundleID), let version = LarkClient.version(inContents: contents) { return version }
    return (info["CFBundleShortVersionString"] as? String).flatMap { $0.isEmpty ? nil : $0 }
}
