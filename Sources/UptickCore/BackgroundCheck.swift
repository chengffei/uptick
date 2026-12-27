import Foundation

/// The versions the user has already been told about, by notification or by seeing them in
/// the window. A version is announced once: the same set of updates never notifies twice.
public struct NotifiedUpdates: Codable, Equatable, Sendable {
    /// bundle ID → the latest version last announced for it
    public private(set) var versions: [String: String] = [:]

    public init() {}

    public static var defaultFile: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Uptick/notified.json")
    }

    public static func load(from file: URL = defaultFile) -> NotifiedUpdates {
        guard let data = try? Data(contentsOf: file) else { return NotifiedUpdates() }
        return (try? JSONDecoder().decode(NotifiedUpdates.self, from: data)) ?? NotifiedUpdates()
    }

    public func save(to file: URL = defaultFile) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(self).write(to: file, options: .atomic)
    }

    public func includes(_ result: CheckResult) -> Bool {
        result.latest != nil && versions[result.app.bundleID] == result.latest
    }

    /// Marks these updates as announced. Earlier entries stay, so a source that drops out
    /// for a day does not make its update look new when it comes back.
    public mutating func record(_ updates: [CheckResult]) {
        for update in updates {
            if let latest = update.latest { versions[update.app.bundleID] = latest }
        }
    }
}

/// What a background check should tell the user.
public struct UpdateNotice: Equatable, Sendable {
    /// Names of every app with an update waiting, the ones not announced before first.
    public let names: [String]
    /// How many of them were not announced before. Never zero.
    public let newCount: Int
}

public enum BackgroundCheck {
    /// How often the scheduled check runs. The raw value is what the app stores.
    public enum Schedule: String, CaseIterable, Sendable {
        case off, daily, weekly
    }

    /// The argument the LaunchAgent starts Uptick with.
    public static let argument = "--background-check"

    /// Updates the window lists under "Updates": confirmed ones, minus ignored apps,
    /// skipped versions and Uptick itself.
    public static func pending(in results: [CheckResult], ignored: IgnoreList, ownBundleID: String? = nil) -> [CheckResult] {
        results.filter {
            $0.status == .updateAvailable && $0.confident && $0.app.bundleID != ownBundleID && !ignored.hides($0)
        }
    }

    /// The notification to post, or nil when every waiting update was announced already.
    public static func notice(for results: [CheckResult], ignored: IgnoreList, notified: NotifiedUpdates,
                              ownBundleID: String? = nil) -> UpdateNotice? {
        let waiting = pending(in: results, ignored: ignored, ownBundleID: ownBundleID)
        let fresh = waiting.filter { !notified.includes($0) }
        guard !fresh.isEmpty else { return nil }
        let known = waiting.filter { notified.includes($0) }
        return UpdateNotice(names: (fresh + known).map(\.app.displayName), newCount: fresh.count)
    }

    /// launchd wakes Uptick once a day whatever the schedule; a weekly schedule lets the
    /// run go ahead only on the seventh calendar day after the last one. Counting days, not
    /// hours, keeps a late run (the Mac was asleep) from pushing the next one a day further.
    public static func isDue(_ schedule: Schedule, last: Date?, now: Date = Date(), calendar: Calendar = .current) -> Bool {
        switch schedule {
        case .off: return false
        case .daily: return true
        case .weekly:
            guard let last else { return true }
            let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: last),
                                               to: calendar.startOfDay(for: now)).day ?? 7
            return days >= 7 || days < 0
        }
    }
}
