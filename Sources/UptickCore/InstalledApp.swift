import CoreServices
import Foundation

public struct InstalledApp: Sendable {
    public enum Kind: Sendable {
        case mac
        /// iPhone or iPad app installed from the App Store on Apple silicon (`X.app/Wrapper/*.app`).
        case iosWrapper
    }

    public let url: URL
    public let name: String
    public let bundleID: String
    public internal(set) var version: String
    public let build: String?
    public let kind: Kind
    public let isAppStore: Bool
    public let appStoreItemID: Int?
    public let sparkleFeed: URL?
    public let electronFeed: ElectronFeed?
    /// The bundle carries an updater of its own (Sparkle, Squirrel, electron-updater, an updater helper).
    public var hasOwnUpdater: Bool = false
    /// When the app was last opened, from Spotlight (kMDItemLastUsedDate). Nil when unknown.
    public var lastUsed: Date? = nil
    /// LSBackgroundOnly: no window or menu. BetterDisplay sets it and has a feed; helpers such as
    /// Claude Code's URL handler set it and have none.
    public var backgroundOnly: Bool = false

    /// Where the real version was read from, if a recipe says Info.plist does not hold it.
    public internal(set) var versionRule: VersionRule? = nil

    /// The same app with its version read by `rule`; unchanged when that finds nothing.
    func applying(_ rule: VersionRule?) -> InstalledApp {
        guard let rule, let real = rule.version(in: url) else { return self }
        var app = self
        app.version = real
        app.versionRule = rule
        return app
    }

    /// The name Finder shows ("Logitech G HUB" for lghub.app). For people only: matching against
    /// Homebrew and recipes goes by `name`, the file name.
    public var localizedName: String? = nil
    public var displayName: String { localizedName ?? name }

    public var fileName: String { url.lastPathComponent }
    /// A Setapp build, which Setapp itself keeps up to date.
    public var isSetapp: Bool {
        bundleID.lowercased().hasSuffix("-setapp") || url.path.hasPrefix("/Applications/Setapp/")
    }
}

/// Update feed declared by electron-updater in `Contents/Resources/app-update.yml`.
public enum ElectronFeed: Sendable, Equatable {
    case generic(URL)
    case github(owner: String, repo: String)

    static func parse(_ yaml: String) -> ElectronFeed? {
        let fields = SimpleYAML.fields(yaml)
        switch fields["provider"] {
        case "generic":
            guard let raw = fields["url"], !raw.isEmpty, let url = URL(string: raw) else { return nil }
            return .generic(url)
        case "github":
            guard let owner = fields["owner"], let repo = fields["repo"] else { return nil }
            return .github(owner: owner, repo: repo)
        default:
            return nil
        }
    }
}

/// Reads the flat `key: value` lines that app-update.yml and latest-mac.yml use. Not a YAML parser.
enum SimpleYAML {
    /// The `url` of each entry under `files:` in latest-mac.yml.
    static func fileURLs(_ text: String) -> [String] {
        var urls: [String] = []
        var inFiles = false
        for line in text.split(whereSeparator: \.isNewline) {
            if !line.hasPrefix(" ") && !line.hasPrefix("-") { inFiles = line.hasPrefix("files:") ; continue }
            guard inFiles else { continue }
            let trimmed = line.trimmingCharacters(in: .whitespaces).drop { $0 == "-" || $0 == " " }
            if trimmed.hasPrefix("url:") {
                urls.append(fields(String(trimmed))["url"] ?? "")
            }
        }
        return urls.filter { !$0.isEmpty }
    }

    /// Picks the download electron-updater would: a zip, matching this Mac's architecture when
    /// the feed offers both; `path` only as a last resort, since some feeds leave it stale.
    static func macDownload(_ text: String, arm64: Bool) -> String? {
        let zips = fileURLs(text).filter { $0.lowercased().split(separator: "?").first?.hasSuffix(".zip") == true }
        let matching = zips.filter { $0.contains("arm64") == arm64 }
        return matching.first ?? zips.first ?? fields(text)["path"]
    }

    static func fields(_ text: String) -> [String: String] {
        var result: [String: String] = [:]
        for line in text.split(whereSeparator: \.isNewline) where !line.hasPrefix(" ") && !line.hasPrefix("-") {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces)
            var value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if value.count >= 2, let first = value.first, first == "'" || first == "\"", value.last == first {
                value = String(value.dropFirst().dropLast())
            }
            if result[key] == nil { result[key] = value }
        }
        return result
    }
}

/// Finder may be set to show extensions, so ".app" is taken off here.
func finderName(_ url: URL) -> String? {
    let shown = FileManager.default.displayName(atPath: url.path)
    let name = shown.hasSuffix(".app") ? String(shown.dropLast(4)) : shown
    return name.isEmpty ? nil : name
}

func lastUsedDate(_ url: URL) -> Date? {
    guard let item = MDItemCreateWithURL(nil, url as CFURL) else { return nil }
    return MDItemCopyAttribute(item, kMDItemLastUsedDate) as? Date
}

/// Looks for an updater inside the bundle, a few levels deep.
func hasUpdater(_ contents: URL) -> Bool {
    let fm = FileManager.default
    for known in ["Frameworks/Sparkle.framework", "Frameworks/Squirrel.framework", "Resources/app-update.yml"]
        where fm.fileExists(atPath: contents.appendingPathComponent(known).path) { return true }
    guard let walker = fm.enumerator(at: contents, includingPropertiesForKeys: nil,
                                     options: [.skipsHiddenFiles]) else { return false }
    for case let item as URL in walker {
        if walker.level > 3 { walker.skipDescendants(); continue }
        let name = item.lastPathComponent.lowercased()
        if name.contains("updater") || name == "shipit" || name.contains("autoupdate") { return true }
        if item.pathExtension == "framework" || name == "resources" && walker.level > 1 { walker.skipDescendants() }
    }
    return false
}

public enum AppScanner {
    public static var defaultFolders: [URL] {
        [
            URL(fileURLWithPath: "/Applications"),
            FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications")
        ]
    }

    /// Finds apps at the top level of each folder and one level down (e.g. /Applications/Utilities).
    public static func scan(folders: [URL] = defaultFolders) -> [InstalledApp] {
        let fm = FileManager.default
        var apps: [InstalledApp] = []
        for folder in folders {
            guard let items = try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) else { continue }
            for item in items {
                if item.pathExtension == "app" {
                    if let app = read(item) { apps.append(app) }
                } else if (try? item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true,
                          let nested = try? fm.contentsOfDirectory(at: item, includingPropertiesForKeys: nil) {
                    for sub in nested where sub.pathExtension == "app" {
                        if let app = read(sub) { apps.append(app) }
                    }
                }
            }
        }
        return apps.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// Reads one app again, with the rule that gave its version before.
    public static func read(_ url: URL, rule: VersionRule?) -> InstalledApp? { read(url)?.applying(rule) }

    public static func read(_ url: URL) -> InstalledApp? {
        let fm = FileManager.default
        let name = url.deletingPathExtension().lastPathComponent

        let wrapperMeta = url.appendingPathComponent("Wrapper/iTunesMetadata.plist")
        if let meta = NSDictionary(contentsOf: wrapperMeta) as? [String: Any],
           let bundleID = meta["softwareVersionBundleId"] as? String {
            return InstalledApp(
                url: url, name: name, bundleID: bundleID,
                version: meta["bundleShortVersionString"] as? String ?? "",
                build: meta["bundleVersion"] as? String,
                kind: .iosWrapper, isAppStore: true,
                appStoreItemID: (meta["itemId"] as? NSNumber)?.intValue,
                sparkleFeed: nil, electronFeed: nil,
                lastUsed: lastUsedDate(url),
                localizedName: finderName(url)
            )
        }

        let contents = url.appendingPathComponent("Contents")
        guard let info = NSDictionary(contentsOf: contents.appendingPathComponent("Info.plist")) as? [String: Any],
              let bundleID = info["CFBundleIdentifier"] as? String else { return nil }

        let feed = (info["SUFeedURL"] as? String)
            .flatMap { URL(string: $0.trimmingCharacters(in: .whitespaces)) }
            .flatMap { $0.scheme?.hasPrefix("http") == true ? $0 : nil }
        let electron = (try? String(contentsOf: contents.appendingPathComponent("Resources/app-update.yml"), encoding: .utf8))
            .flatMap(ElectronFeed.parse)

        let build = info["CFBundleVersion"] as? String
        // Steam writes only CFBundleVersion; without a short version use it for display too.
        let short = (info["CFBundleShortVersionString"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        return InstalledApp(
            url: url, name: name, bundleID: bundleID,
            version: (bundleID == SteamClient.bundleID ? SteamClient.installedVersion() : nil) ?? short ?? build ?? "",
            build: build,
            kind: .mac,
            isAppStore: fm.fileExists(atPath: contents.appendingPathComponent("_MASReceipt/receipt").path),
            appStoreItemID: nil,
            sparkleFeed: feed, electronFeed: electron,
            hasOwnUpdater: hasUpdater(contents),
            lastUsed: lastUsedDate(url),
            backgroundOnly: info["LSBackgroundOnly"] as? Bool == true,
            localizedName: finderName(url)
        )
    }
}
