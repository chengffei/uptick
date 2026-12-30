import Foundation
import UptickCore

// uptick                 list every app with its installed and latest version
// uptick --updates       list only apps with an update, leaving out ignored ones
// uptick verify NAME...  download the update, read the app inside, and remember what it really is
// uptick install NAME... install the update (old version goes to the Trash)
// uptick feed NAME      print the raw update feed an app declares (for debugging sources)
// --folder PATH          scan PATH instead of /Applications and ~/Applications

var arguments = Array(CommandLine.arguments.dropFirst())
var folders = AppScanner.defaultFolders
if let i = arguments.firstIndex(of: "--folder"), i + 1 < arguments.count {
    folders = [URL(fileURLWithPath: arguments[i + 1])]
    arguments.removeSubrange(i...(i + 1))
}
let apps = AppScanner.scan(folders: folders)
let results = await Checker().check(apps)

if arguments.first == "verify" {
    var learned = LearnedVersions.load()
    for name in arguments.dropFirst() {
        guard let result = results.first(where: { $0.app.name.localizedCaseInsensitiveCompare(name) == .orderedSame }) else {
            print("\(name): not installed"); continue
        }
        guard let url = result.downloadURL, let advertised = result.latest else {
            print("\(name): no download known (\(result.source?.rawValue ?? "no source"))"); continue
        }
        print("\(name): downloading \(url.absoluteString)")
        do {
            let package = try await PackageInspector.inspect(url, rule: result.app.versionRule)
            let installedTeam = PackageInspector.teamID(of: result.app.url)
            guard package.bundleID == result.app.bundleID else {
                print("  package holds \(package.bundleID), not \(result.app.bundleID); wrong match, nothing recorded"); continue
            }
            guard installedTeam == nil || package.teamID == installedTeam else {
                print("  signed by \(package.teamID ?? "nobody"), installed app by \(installedTeam!); nothing recorded"); continue
            }
            learned.record(bundleID: package.bundleID, advertised: advertised,
                           contains: .init(version: package.version, build: package.build))
            let verdict = Version(result.app.version) < Version(package.version)
                || (Version(result.app.version) == Version(package.version)
                    && Version(result.app.build ?? "") < Version(package.build ?? ""))
            print("  \(result.source!.rawValue) says \(advertised); package is \(package.version) (\(package.build ?? "-")),"
                  + " installed \(result.app.version) (\(result.app.build ?? "-")) → \(verdict ? "real update" : "not newer")")
        } catch {
            print("  failed: \(error)")
        }
    }
    try learned.save()
    exit(0)
}

if arguments.first == "feed" {
    for name in arguments.dropFirst() {
        guard let app = apps.first(where: { $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }) else { continue }
        var feed: URL?
        if let sparkle = app.sparkleFeed { feed = sparkle }
        if case .generic(let base)? = app.electronFeed { feed = base.appendingPathComponent("latest-mac.yml") }
        guard let feed else { print("\(name): no feed"); continue }
        var request = URLRequest(url: feed)
        request.setValue("Uptick", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        print("\(name): \(feed.absoluteString) → \((response as? HTTPURLResponse)?.statusCode ?? 0)")
        print(String(decoding: data.prefix(1500), as: UTF8.self))
    }
    exit(0)
}

if arguments.first == "install" {
    var learned = LearnedVersions.load()
    // No one to ask in a terminal: an update whose developer cannot be verified needs the flag.
    let allowUnverified = arguments.contains("--allow-unverified")
    for name in arguments.dropFirst() where name != "--allow-unverified" {
        guard let result = results.first(where: { $0.app.name.localizedCaseInsensitiveCompare(name) == .orderedSame }) else {
            print("\(name): not installed"); continue
        }
        do {
            let lastShown = LockedValue("")
            switch try await Installer.run(result, confirmUnverified: allowUnverified ? { _ in true } : nil, progress: { stage in
                let line: String
                switch stage {
                case .downloading(let received, let total?): line = "downloading \(received * 100 / max(total, 1))%"
                case .downloading: line = "downloading"
                case .checking: line = "checking"
                case .installing: line = "installing"
                }
                if lastShown.swap(line) != line { FileHandle.standardError.write(Data("\(name): \(line)\n".utf8)) }
            }) {
            case .installed(let info):
                print("\(name): installed \(info.version) (\(info.build ?? "-"))")
                if let latest = result.latest { learned.record(bundleID: info.bundleID, advertised: latest, contains: .init(version: info.version, build: info.build)) }
            case .notNewer(let info):
                print("\(name): package is \(info.version), not newer; nothing changed")
                if let latest = result.latest { learned.record(bundleID: info.bundleID, advertised: latest, contains: .init(version: info.version, build: info.build)) }
            case .openedInstaller(let file):
                print("\(name): opened installer \(file.path)")
            }
        } catch InstallError.lostNotarization {
            print("\(name): the installed version is notarized by Apple and the download is not; pass --allow-unverified to install anyway")
        } catch InstallError.unverifiedDeveloper {
            print("\(name): the installed copy has no developer ID to compare with; pass --allow-unverified to install anyway")
        } catch {
            print("\(name): \(error.localizedDescription)")
        }
    }
    try learned.save()
    exit(0)
}

let onlyUpdates = arguments.contains("--updates")
// Apps and versions ignored in the app are left out of --updates too.
let ignored = IgnoreList.load()

func pad(_ s: String, _ width: Int) -> String {
    // CJK characters take two columns in a terminal.
    let w = s.reduce(0) { $0 + ($1.unicodeScalars.first!.value > 0x2E80 ? 2 : 1) }
    return s + String(repeating: " ", count: max(1, width - w))
}

let marks: [CheckResult.Status: String] = [.updateAvailable: "↑", .upToDate: "✓", .unknown: "?", .selfUpdating: "~", .system: "-"]
for r in results where !onlyUpdates || (r.status == .updateAvailable && !ignored.hides(r)) {
    print(pad(marks[r.status]! + (r.confident ? "" : "?"), 3) + pad(r.app.name, 34) + pad(r.app.version, 16)
          + pad(r.latest ?? "", 16) + (r.source?.rawValue ?? ""))
}

let thirdParty = results.filter { $0.status != .system }
let covered = thirdParty.filter { $0.status != .unknown && $0.status != .selfUpdating }
let updates = results.filter { $0.status == .updateAvailable }
let unsure = covered.filter { !$0.confident }
var bySource: [String: Int] = [:]
for r in covered { bySource[r.source!.rawValue, default: 0] += 1 }
print("\n\(apps.count) apps, \(thirdParty.count) third-party, \(covered.count) covered"
      + " (\(thirdParty.isEmpty ? 0 : covered.count * 100 / thirdParty.count)%), \(updates.count) updates, \(unsure.count) need a look")
print(bySource.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", "))

/// A string shared with progress callbacks, which may run on another thread.
final class LockedValue: @unchecked Sendable {
    private let lock = NSLock()
    private var value: String
    init(_ value: String) { self.value = value }
    func swap(_ new: String) -> String { lock.withLock { defer { value = new }; return value } }
}
