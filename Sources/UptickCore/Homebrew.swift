import Foundation

struct MacPlatform {
    let majorVersion: Int
    let arm64: Bool

    static let current: MacPlatform = {
        #if arch(arm64)
        let arm64 = true
        #else
        // An Intel build of Uptick can itself be running under Rosetta.
        var translated: Int32 = 0
        var size = MemoryLayout.size(ofValue: translated)
        let arm64 = sysctlbyname("sysctl.proc_translated", &translated, &size, nil, 0) == 0 && translated == 1
        #endif
        return MacPlatform(majorVersion: ProcessInfo.processInfo.operatingSystemVersion.majorVersion, arm64: arm64)
    }()

    /// Homebrew uses the bare macOS name for Intel and an arm64_ prefix for Apple silicon.
    var caskTag: String? {
        let releases = [14: "sonoma", 15: "sequoia", 26: "tahoe", 27: "golden_gate"]
        return releases[majorVersion].map { arm64 ? "arm64_" + $0 : $0 }
    }
}

public struct Cask: Equatable, Sendable {
    public let token: String
    public let version: String
    public let downloadURL: URL?
    public let appNames: [String]
    /// The download holds this vendor installer ("lghub_installer.app") instead of the app.
    var installerApp: String? = nil
    /// Homebrew no longer maintains the cask, so its version is frozen: it can show that an
    /// installed app is older, never that it is current.
    var disabled = false
    /// SHA-256 of the file at `downloadURL`, when Homebrew records one that can be relied on.
    var sha256: String? = nil
    /// Whether the cask's uninstall or zap stanzas mention the app's bundle ID, i.e. a confirmed match.
    let rawText: String

    func mentions(_ bundleID: String) -> Bool { rawText.contains(bundleID) }

    /// The bundle ID appears as a whole ID, not as the start of a longer one: WPS Office's
    /// com.kingsoft.wpsoffice.mac is not com.kingsoft.wpsoffice.mac.global.
    func mentionsExactly(_ bundleID: String) -> Bool {
        var rest = rawText[...]
        while let range = rest.range(of: bundleID) {
            let after = rest[range.upperBound...]
            guard let next = after.first else { return true }
            if !(next.isLetter || next.isNumber || "._-".contains(next)) { return true }
            if next == ".", ["plist", "savedState"].contains(where: { after.dropFirst().hasPrefix($0) }) {
                let tail = after.dropFirst().drop { $0.isLetter }
                if tail.first.map({ !($0.isLetter || $0.isNumber || "._-".contains($0)) }) ?? true { return true }
            }
            rest = after
        }
        return false
    }
}

/// Index of Homebrew's public cask list (formulae.brew.sh/api/cask.json), keyed by .app file name.
public struct CaskIndex: Sendable {
    let byAppName: [String: [Cask]]
    /// Casks that install a .pkg list no app, so they are found two other ways: by the bundle IDs
    /// their uninstall stanza names (package receipts, apps to quit), and by the .app paths it deletes.
    let byPackageID: [String: [Cask]]
    let pkgByAppName: [String: [Cask]]
    /// Last resort: bundle IDs read from the preference and saved-state files the cask's zap removes.
    let pkgByZapID: [String: [Cask]]

    public static let remote = URL(string: "https://formulae.brew.sh/api/cask.json")!

    public init(json: Data) throws {
        try self.init(json: json, platform: .current)
    }

    init(json: Data, platform: MacPlatform) throws {
        guard let list = try JSONSerialization.jsonObject(with: json) as? [[String: Any]] else {
            throw CocoaError(.coderReadCorrupt)
        }
        var index: [String: [Cask]] = [:]
        var packages: [String: [Cask]] = [:]
        var pkgApps: [String: [Cask]] = [:]
        var zapIDs: [String: [Cask]] = [:]
        let tag = platform.caskTag
        for var entry in list {
            // Variations are partial overrides. Apply the exact tag before indexing any
            // fields, since a different download can also have a different version or app.
            if let tag {
                if let supported = entry["supported_platforms"] as? [String], !supported.contains(tag) { continue }
                if let variations = entry["variations"] as? [String: Any],
                   let override = variations[tag] as? [String: Any] {
                    entry.merge(override) { _, value in value }
                }
            }
            if let dependencies = entry["depends_on"] as? [String: Any],
               let arch = dependencies["arch"] as? [[String: Any]], !arch.isEmpty,
               !arch.contains(where: { $0["type"] as? String == (platform.arm64 ? "arm" : "intel") }) { continue }
            guard let token = entry["token"] as? String, let version = entry["version"] as? String else { continue }
            let artifacts = entry["artifacts"] as? [[String: Any]] ?? []
            var names: [String] = []
            for artifact in artifacts {
                for item in artifact["app"] as? [Any] ?? [] {
                    if let name = item as? String {
                        names.append(name)
                    } else if let target = (item as? [String: Any])?["target"] as? String {
                        names.append((target as NSString).lastPathComponent)
                    }
                }
            }
            let raw = (try? JSONSerialization.data(withJSONObject: artifacts)).flatMap { String(data: $0, encoding: .utf8) } ?? ""
            var cask = Cask(token: token, version: version,
                            downloadURL: (entry["url"] as? String).flatMap(URL.init(string:)),
                            appNames: names, rawText: raw)
            cask.disabled = entry["disabled"] as? Bool == true
            cask.sha256 = Self.checksum(entry["sha256"] as? String, url: entry["url"] as? String, version: version)
            if names.isEmpty {
                cask.installerApp = Self.installerApp(in: artifacts)
                guard cask.installerApp != nil || artifacts.contains(where: { $0["pkg"] != nil }) else { continue }
                for id in Self.bundleIDs(in: artifacts) { packages[id, default: []].append(cask) }
                for name in Self.appNames(in: artifacts, token: token) { pkgApps[name, default: []].append(cask) }
                for id in Self.zapIDs(in: artifacts) { zapIDs[id, default: []].append(cask) }
                continue
            }
            for name in names { index[name, default: []].append(cask) }
        }
        byAppName = index
        byPackageID = packages
        pkgByAppName = pkgApps
        pkgByZapID = zapIDs
    }

    /// Picks the cask for an installed app. A bundle-ID mention wins; then prefer a maintained
    /// cask over a disabled one, and the plain token over variants like `foo@beta`.
    public func cask(for app: InstalledApp) -> Cask? {
        if let candidates = byAppName[app.fileName], !candidates.isEmpty {
            // Among casks naming the bundle ID, still prefer the plain one: qbittorrent over a fork,
            // 1password over 1password@beta.
            if let confirmed = Self.plainest(candidates.filter { $0.mentionsExactly(app.bundleID) }) { return confirmed }
            if let confirmed = Self.plainest(candidates.filter { $0.mentions(app.bundleID) }) { return confirmed }
            return Self.plainest(candidates)
        }
        return byPackageID[app.bundleID].flatMap(Self.plainest)
            ?? pkgByAppName[app.fileName].flatMap(Self.plainest)
            ?? pkgByZapID[app.bundleID].flatMap(Self.plainest)
    }

    /// Homebrew's checksum, unless it is "no_check" or the address does not name the version: such a
    /// file can be replaced by the next release while the day-old cask list still has the old sum.
    static func checksum(_ sha256: String?, url: String?, version: String) -> String? {
        guard let sha256 = sha256?.lowercased(), sha256.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil,
              let digits = url?.filter(\.isNumber) else { return nil }
        // Digits only, as addresses write 1.2.3 as 1_2_3 or 123.
        let parts = version.split(separator: ",").map { $0.filter(\.isNumber) }
        return parts.contains { !$0.isEmpty && digits.contains($0) } ? sha256 : nil
    }

    static func plainest(_ casks: [Cask]) -> Cask? {
        func rank(_ c: Cask) -> (Int, Int, Int) { (c.disabled ? 1 : 0, c.token.contains("@") ? 1 : 0, c.token.count) }
        return casks.min { rank($0) < rank($1) }
    }

    /// Helpers many casks quit or install alongside their app; matching on them would tie
    /// Microsoft AutoUpdate to Word, or Audio MIDI Setup to BlackHole.
    static func isSharedHelper(_ id: String) -> Bool {
        id.hasPrefix("com.apple.") || id.hasPrefix("com.microsoft.autoupdate") || id.hasPrefix("com.google.Keystone")
    }

    static func uninstallValues(_ key: String, in artifacts: [[String: Any]]) -> [String] {
        artifacts.flatMap { artifact -> [String] in
            (artifact["uninstall"] as? [[String: Any]] ?? []).flatMap { stanza -> [String] in
                if let one = stanza[key] as? String { return [one] }
                return stanza[key] as? [String] ?? []
            }
        }
    }

    /// "LogiTuneInstaller.app", or the app an installer script runs from:
    /// "lghub_installer.app/Contents/MacOS/lghub_installer".
    static func installerApp(in artifacts: [[String: Any]]) -> String? {
        for item in artifacts.flatMap({ $0["installer"] as? [[String: Any]] ?? [] }) {
            let path = item["manual"] as? String ?? (item["script"] as? [String: Any])?["executable"] as? String
            if let app = path?.split(separator: "/").first(where: { $0.hasSuffix(".app") }) { return String(app) }
        }
        return nil
    }

    /// Exact package receipt IDs and the IDs of apps the cask quits before uninstalling.
    static func bundleIDs(in artifacts: [[String: Any]]) -> [String] {
        (uninstallValues("pkgutil", in: artifacts) + uninstallValues("quit", in: artifacts))
            .filter { !$0.contains("*") && !isSharedHelper($0) }
    }

    /// "~/Library/Preferences/org.virtualbox.app.VirtualBox*" → org.virtualbox.app.VirtualBox.
    /// Those two folders are keyed by the app's own bundle ID.
    static func zapIDs(in artifacts: [[String: Any]]) -> [String] {
        let paths = artifacts.flatMap { artifact -> [String] in
            (artifact["zap"] as? [[String: Any]] ?? []).flatMap { stanza -> [String] in
                if let one = stanza["trash"] as? String { return [one] }
                return stanza["trash"] as? [String] ?? []
            }
        }
        return paths.compactMap { path -> String? in
            for folder in ["~/Library/Preferences/", "~/Library/Saved Application State/"] where path.hasPrefix(folder) {
                var id = String(path.dropFirst(folder.count))
                for suffix in ["*", ".plist", ".savedState"] where id.hasSuffix(suffix) { id = String(id.dropLast(suffix.count)) }
                return id.contains(".") && !id.contains("/") && !id.contains("*") && !isSharedHelper(id) ? id : nil
            }
            return nil
        }
    }

    /// .app names from the paths the cask deletes and from receipts such as
    /// "com.microsoft.package.Microsoft_Word.app", kept only when they resemble the cask's token,
    /// since suites delete apps that are not theirs (microsoft-office removes Defender Shim).
    static func appNames(in artifacts: [[String: Any]], token: String) -> [String] {
        let deleted = uninstallValues("delete", in: artifacts).filter { $0.hasSuffix(".app") }
            .map { ($0 as NSString).lastPathComponent }
        let receipts = uninstallValues("pkgutil", in: artifacts).filter { $0.hasSuffix(".app") }
            .compactMap { $0.dropLast(4).split(separator: ".").last.map { $0.replacingOccurrences(of: "_", with: " ") + ".app" } }
        func squash(_ s: String) -> String { s.lowercased().filter { $0.isLetter || $0.isNumber } }
        let key = squash(token.split(separator: "@").first.map(String.init) ?? token)
        return Array(Set(deleted + receipts)).filter { name in
            let n = squash(String(name.dropLast(4)))
            return !n.isEmpty && (n.contains(key) || key.contains(n))
        }
    }

    /// Homebrew versions often append a build after a comma: "6.2.1,62100".
    /// Returns nil for unversioned casks ("latest", or nothing at all).
    public static func comparableVersions(_ caskVersion: String) -> [String]? {
        guard caskVersion != "latest" else { return nil }
        let parts = caskVersion.split(separator: ",").map(String.init)
        return parts.isEmpty ? nil : parts
    }
}
