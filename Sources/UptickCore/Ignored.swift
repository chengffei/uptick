import Foundation

/// Apps the user does not want updates for, and single versions they chose to skip.
/// A skipped version hides only that version: the next one is offered again.
public struct IgnoreList: Codable, Equatable, Sendable {
    /// Bundle IDs ignored outright.
    public private(set) var apps: Set<String> = []
    /// bundle ID → the advertised version to skip
    public private(set) var skipped: [String: String] = [:]

    public init() {}

    public static var defaultFile: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Uptick/ignored.json")
    }

    public static func load(from file: URL = defaultFile) -> IgnoreList {
        guard let data = try? Data(contentsOf: file) else { return IgnoreList() }
        return (try? JSONDecoder().decode(IgnoreList.self, from: data)) ?? IgnoreList()
    }

    public func save(to file: URL = defaultFile) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(self).write(to: file, options: .atomic)
    }

    public mutating func ignore(_ bundleID: String) {
        apps.insert(bundleID)
        skipped[bundleID] = nil
    }

    public mutating func skip(_ version: String, of bundleID: String) {
        skipped[bundleID] = version
    }

    /// Clears both the app and any skipped version.
    public mutating func stopIgnoring(_ bundleID: String) {
        apps.remove(bundleID)
        skipped[bundleID] = nil
    }

    /// The version this result offers was skipped. Rows with no newer version are never hidden this way.
    public func skips(_ result: CheckResult) -> Bool {
        guard result.status == .updateAvailable || !result.confident, let latest = result.latest else { return false }
        return skipped[result.app.bundleID] == latest
    }

    /// The row belongs in the Ignored group instead of its usual one.
    public func hides(_ result: CheckResult) -> Bool {
        apps.contains(result.app.bundleID) || skips(result)
    }
}
