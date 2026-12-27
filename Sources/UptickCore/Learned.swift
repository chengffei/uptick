import Foundation

/// What a downloaded package really contained, keyed by the version string the source advertised.
/// Lets a source with its own numbering (Homebrew "8.3.14" for Lark's 147.x) be compared exactly.
public struct LearnedVersions: Codable, Sendable {
    public struct Entry: Codable, Equatable, Sendable {
        public let version: String
        public let build: String?

        public init(version: String, build: String?) {
            self.version = version
            self.build = build
        }
    }

    /// bundle ID → advertised version → package contents
    public private(set) var entries: [String: [String: Entry]] = [:]

    public init() {}

    public static var defaultFile: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Uptick/learned.json")
    }

    public static func load(from file: URL = defaultFile) -> LearnedVersions {
        guard let data = try? Data(contentsOf: file) else { return LearnedVersions() }
        var learned = (try? JSONDecoder().decode(LearnedVersions.self, from: data)) ?? LearnedVersions()
        // Recorded when Lark's Chromium version was still taken for its release number.
        for id in LarkClient.bundleIDs {
            learned.entries[id] = learned.entries[id]?.filter { Version($0.key) == Version($0.value.version) }
        }
        return learned
    }

    public func save(to file: URL = defaultFile) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(self).write(to: file, options: .atomic)
    }

    public mutating func record(bundleID: String, advertised: String, contains entry: Entry) {
        entries[bundleID, default: [:]][advertised] = entry
    }

    /// The source's name for the installed build. WeChat calls every build 4.2.1, while Homebrew
    /// tells 4.2.1.98 from 4.2.1.99; without this each update looks like the last one failed.
    public func advertisedVersion(of app: InstalledApp) -> String? {
        guard let build = app.build else { return nil }
        return entries[app.bundleID]?.first { advertised, entry in
            entry.build == build && entry.version == app.version && advertised.hasPrefix(app.version + ".")
        }?.key
    }

    /// True when every package inspected so far carried exactly the version its source advertised.
    private func advertisesRealVersions(_ bundleID: String) -> Bool {
        guard let seen = entries[bundleID], !seen.isEmpty else { return false }
        return seen.allSatisfy { advertised, entry in Version(advertised) == Version(entry.version) }
    }

    /// Re-decides a result with the real package version when this advertised version was inspected before.
    public func apply(to result: CheckResult) -> CheckResult {
        guard let latest = result.latest else { return result }
        var updated = result
        guard let entry = entries[result.app.bundleID]?[latest] else {
            // Muse goes 17.2, 18.2, 20.1: a new major each time is its normal numbering, so do not
            // ask again. Only for something newer; an old feed (CleanShot's v3) must not pass as current.
            if !result.confident, result.source != .appStore, result.status == .updateAvailable,
               Version(result.app.version) < Version(latest), advertisesRealVersions(result.app.bundleID) {
                updated.confident = true
            }
            return updated
        }
        updated.confident = true
        // The source serves something older than what is installed (CleanShot's old v3 feed vs 4.8):
        // it says nothing about the real latest version.
        if Version(entry.version) < Version(result.app.version) {
            updated.status = .unknown
            return updated
        }
        let newer: Bool
        if let remote = entry.build, let local = result.app.build, Version(entry.version) == Version(result.app.version) {
            newer = Version(local) < Version(remote)
        } else {
            newer = Version(result.app.version) < Version(entry.version)
        }
        updated.status = newer ? .updateAvailable : .upToDate
        return updated
    }
}
