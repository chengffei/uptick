import AppKit
import Security

public enum InstallOutcome: Sendable {
    /// The new version is in place. `wasRunning` apps have been relaunched.
    case installed(InspectedApp)
    /// The package was not newer than the installed app; nothing changed.
    case notNewer(InspectedApp)
    /// A pkg installer was saved to Downloads and opened in Installer.
    case openedInstaller(URL)
}

/// Where an update is, reported while `Installer.run` works.
public enum InstallStage: Sendable, Equatable {
    /// `total` is nil when the server did not say how big the file is.
    case downloading(received: Int64, total: Int64?)
    /// Unpacking and checking the bundle ID, developer and signature.
    case checking
    /// Quitting the running copy and swapping in the new one.
    case installing
}

/// A downloaded and checked update. Holds the unpacked app (or mounted disk image)
/// until `discard()`.
public final class ReadyUpdate: @unchecked Sendable {
    public let result: CheckResult
    public let package: PreparedPackage
    private let lock = NSLock()
    private var discarded = false

    init(result: CheckResult, package: PreparedPackage) {
        self.result = result
        self.package = package
    }

    public func discard() {
        let first = lock.withLock { () -> Bool in
            defer { discarded = true }
            return !discarded
        }
        if first { package.close() }
    }
}

public enum PrepareOutcome: Sendable {
    case ready(ReadyUpdate)
    case notNewer(InspectedApp)
    case openedInstaller(URL)
}

/// An update whose developer cannot be compared with the installed copy's, because that copy
/// carries no team ID (ad-hoc signed or unsigned). The user decides whether it goes in.
public struct UnverifiedUpdate: Sendable {
    public let app: InstalledApp
    /// Who signed the download, if anyone with a team ID did.
    public let downloadTeamID: String?
    /// The other reason to ask: same developer, but Apple notarized the installed copy and not the download.
    public var lostNotarization = false
}

/// Asked before an `UnverifiedUpdate` is installed. Returns whether to go on.
public typealias UnverifiedConfirmation = @Sendable (UnverifiedUpdate) async -> Bool

public enum InstallError: Error, LocalizedError {
    case noDownload
    /// The installed copy has no team ID and nobody was there to ask.
    case unverifiedDeveloper
    /// The installed copy is notarized, the download is not, and nobody was there to ask.
    case lostNotarization
    case wrongApp(String)
    case differentDeveloper(String?)
    case invalidSignature
    case incompatibleArchitecture
    case stillRunning
    /// macOS blocked the change. The fix is System Settings › Privacy & Security › App Management.
    case notPermitted
    case copyFailed(String)
    /// The swap failed and so did putting the old version back; it is still in the Trash.
    case oldVersionInTrash(String)
    /// The file is not the one Homebrew, or Uptick's own release, published the checksum of.
    case wrongChecksum

    /// Looked up in the main bundle, so the app's Localizable.strings translates them.
    public var errorDescription: String? {
        func text(_ key: String, _ args: CVarArg...) -> String {
            String(format: NSLocalizedString(key, comment: ""), arguments: args)
        }
        switch self {
        case .noDownload: return text("No download is known for this app.")
        case .lostNotarization: return text("Apple notarized the installed version but not the download, so nothing was installed.")
        case .unverifiedDeveloper: return text("The developer of the download could not be verified, so nothing was installed.")
        case .wrongApp(let id): return text("The download contains a different app (%@).", id)
        case .differentDeveloper(let team): return text("The download is signed by another developer (%@).", team ?? "unsigned")
        case .invalidSignature: return text("The download's code signature is not valid.")
        case .incompatibleArchitecture: return text("The downloaded app cannot run on an Intel Mac.")
        case .stillRunning: return text("The app did not quit. Quit it and try again.")
        case .notPermitted: return text("macOS did not allow Uptick to change this app. Turn on Uptick under Privacy & Security › App Management.")
        case .copyFailed(let message): return text("Copying the new version failed: %@", message)
        case .oldVersionInTrash(let message):
            return text("The new version could not be put in place, and the old one is in the Trash. Move it back from there. (%@)", message)
        case .wrongChecksum: return text("The download does not match its published checksum, so nothing was installed.")
        }
    }
}

/// Replaces an installed app with the version from its update package.
/// The old copy goes to the Trash, so a bad update can be undone by hand.
public enum Installer {
    /// Downloads and checks the update, then installs it unless `inspectOnly` is set.
    /// `quitRunning: false` replaces the files under a running app (used for Uptick itself,
    /// which relaunches on its own afterwards).
    public static func run(_ result: CheckResult, inspectOnly: Bool = false, quitRunning: Bool = true,
                           confirmUnverified: UnverifiedConfirmation? = nil,
                           progress: (@Sendable (InstallStage) -> Void)? = nil) async throws -> InstallOutcome {
        switch try await prepare(result, inspectOnly: inspectOnly, confirmUnverified: confirmUnverified, progress: progress) {
        case .notNewer(let info): return .notNewer(info)
        case .openedInstaller(let file): return .openedInstaller(file)
        case .ready(let update):
            defer { update.discard() }
            progress?(.installing)
            return .installed(try await install(update, quitRunning: quitRunning))
        }
    }

    /// Downloads the update and checks it is the same app, from the same developer, validly
    /// signed and newer. A `.ready` result holds the unpacked app until it is discarded.
    /// When the installed copy has no team ID there is no developer to compare with: then
    /// `confirmUnverified` is asked first, and without one the update is refused.
    public static func prepare(_ result: CheckResult, inspectOnly: Bool = false,
                               confirmUnverified: UnverifiedConfirmation? = nil,
                               progress: (@Sendable (InstallStage) -> Void)? = nil) async throws -> PrepareOutcome {
        guard let url = result.downloadURL else { throw InstallError.noDownload }
        progress?(.downloading(received: 0, total: nil))
        var onBytes: (@Sendable (Int64, Int64?) -> Void)?
        if let progress {
            onBytes = { received, total in progress(.downloading(received: received, total: total)) }
        }
        let file: URL
        // The checksum belongs to one address, so it changes with it.
        var checksum = result.downloadSHA256
        do {
            file = try await PackageInspector.download(url, progress: onBytes)
        } catch let error as InspectError {
            guard case .httpStatus = error, let fallback = result.fallbackDownloadURL, fallback != url else { throw error }
            checksum = result.fallbackSHA256
            file = try await PackageInspector.download(fallback, progress: onBytes)
        }
        progress?(.checking)
        do {
            if let list = result.checksumFile {
                checksum = try await publishedChecksum(for: url.lastPathComponent, in: list)
            }
            if let checksum, try PackageInspector.sha256(of: file) != checksum { throw InstallError.wrongChecksum }
        } catch {
            try? FileManager.default.removeItem(at: file.deletingLastPathComponent())
            throw error
        }

        let package: PreparedPackage
        do {
            package = try PackageInspector.prepare(file)
            package.apply(result.app.versionRule)
        } catch InspectError.unsupportedFormat("pkg") {
            try await checkInstallerPackage(file, for: result.app, confirmUnverified: confirmUnverified)
            return .openedInstaller(try await openInstaller(file, name: url.lastPathComponent))
        } catch InspectError.innerPackage(let pkg) {
            try await checkInstallerPackage(pkg, for: result.app, confirmUnverified: confirmUnverified)
            return .openedInstaller(try await openInstaller(pkg, name: pkg.lastPathComponent))
        }
        guard supportsMac(Bundle(url: package.app)?.executableArchitectures) else {
            package.close()
            throw InstallError.incompatibleArchitecture
        }
        if isVendorInstaller(package.app.lastPathComponent, bundleID: package.info.bundleID, for: result.app.bundleID,
                             declared: result.installerApp, guess: !inspectOnly) {
            // A vendor installer (Logitech's lghub_installer.app): check who signed it, then open it.
            defer { package.close() }
            guard let team = PackageInspector.teamID(of: result.app.url), package.info.teamID == team else {
                throw InstallError.differentDeveloper(package.info.teamID)
            }
            guard isValidlySigned(package.app, team: team) else { throw InstallError.invalidSignature }
            return .openedInstaller(try await openInstallerApp(package.app))
        }
        do {
            let app = result.app
            guard package.info.bundleID == app.bundleID else { throw InstallError.wrongApp(package.info.bundleID) }
            let installedTeam = PackageInspector.teamID(of: app.url)
            if let installedTeam, package.info.teamID != installedTeam {
                throw InstallError.differentDeveloper(package.info.teamID)
            }
            guard isValidlySigned(package.app, team: installedTeam) else { throw InstallError.invalidSignature }
        } catch {
            package.close()
            throw error
        }

        if Task.isCancelled {
            package.close()
            throw CancellationError()
        }
        let app = result.app
        let newer = Version(app.version) < Version(package.info.version)
            || (Version(app.version) == Version(package.info.version)
                && Version(app.build ?? "") < Version(package.info.build ?? ""))
        guard newer, !inspectOnly else {
            package.close()
            return .notNewer(package.info)
        }
        let question = doubt(about: app, downloadTeamID: package.info.teamID, installedTeam: PackageInspector.teamID(of: app.url),
                             installedNotarized: PackageInspector.isNotarized(app.url),
                             downloadNotarized: PackageInspector.isNotarized(package.app))
        if let question {
            do {
                try await confirm(question, with: confirmUnverified)
            } catch {
                package.close()
                throw error
            }
        }
        return .ready(ReadyUpdate(result: result, package: package))
    }

    /// Whether the download holds an installer for the app rather than the app. The source may name it
    /// (`declared`). Vendors also swap a full download for an online installer without notice (Quark), so
    /// with `guess` one that calls itself an installer counts too. Callers still check who signed it.
    static func isVendorInstaller(_ fileName: String, bundleID: String, for installedID: String,
                                  declared: String?, guess: Bool) -> Bool {
        guard bundleID != installedID else { return false }
        if let declared, fileName == declared { return true }
        return guess && [fileName, bundleID].contains {
            $0.lowercased().replacingOccurrences(of: "uninstaller", with: "").contains("installer")
        }
    }

    /// Reads the checksum a release publishes for one of its files.
    static func publishedChecksum(for name: String, in list: URL) async throws -> String {
        let file = try await PackageInspector.download(list)
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        guard let sum = PackageInspector.sha256(for: name, in: try String(contentsOf: file, encoding: .utf8)) else {
            throw InstallError.wrongChecksum
        }
        return sum
    }

    /// Puts a checked update in place. Throws `stillRunning` if the app would not quit;
    /// the update stays ready, so trying again needs no new download.
    /// `force` kills an app that ignores the request to quit; only for when the user asked for that.
    public static func install(_ update: ReadyUpdate, quitRunning: Bool = true, force: Bool = false) async throws -> InspectedApp {
        let app = update.result.app
        // Before quitting: no use closing an app that cannot be replaced.
        guard canWrite(in: app.url.deletingLastPathComponent()) else { throw InstallError.notPermitted }
        let wasRunning = quitRunning ? try await quit(app.url, force: force) : false
        do {
            // The app's own Sparkle updater may hold the same update and install it on quit (WeChat).
            // Let it finish, or both would swap the bundle at once.
            if quitRunning { try await waitForOwnUpdater(app.bundleID) }
            if !isInstalled(update.package.info, at: app.url, rule: app.versionRule) {
                try replace(app.url, with: update.package.app)
            }
        } catch {
            // The update failed, but the user was working in this app: give it back.
            if wasRunning, FileManager.default.fileExists(atPath: app.url.path) {
                _ = try? await NSWorkspace.shared.openApplication(at: app.url, configuration: .init())
            }
            throw error
        }
        if wasRunning {
            _ = try? await NSWorkspace.shared.openApplication(at: app.url, configuration: .init())
        }
        return update.package.info
    }

    /// Tries it with an empty folder. App Management, which guards the app itself, cannot be
    /// asked this way; macOS answers for that only when the app is moved.
    static func canWrite(in folder: URL) -> Bool {
        let probe = folder.appendingPathComponent(".uptick-\(UUID().uuidString)")
        guard (try? FileManager.default.createDirectory(at: probe, withIntermediateDirectories: false)) != nil else { return false }
        try? FileManager.default.removeItem(at: probe)
        return true
    }

    /// Waits up to a minute for Sparkle's `Autoupdate <bundle ID>` helper to end.
    static func waitForOwnUpdater(_ bundleID: String) async throws {
        let pattern = "/Autoupdate \(NSRegularExpression.escapedPattern(for: bundleID))( |$)"
        for _ in 0..<120 {
            // pgrep fails when nothing matches.
            guard (try? PackageInspector.run("/usr/bin/pgrep", ["-f", pattern])) != nil else { return }
            try await Task.sleep(nanoseconds: 500_000_000)
        }
    }

    /// The app on disk is already this version or newer.
    static func isInstalled(_ info: InspectedApp, at url: URL, rule: VersionRule? = nil) -> Bool {
        guard let app = AppScanner.read(url, rule: rule), app.bundleID == info.bundleID else { return false }
        if Version(app.version) == Version(info.version) {
            return !(Version(app.build ?? "") < Version(info.build ?? ""))
        }
        return Version(info.version) < Version(app.version)
    }

    /// Whether this exact copy is running (another copy elsewhere does not count).
    @MainActor
    public static func isRunning(_ app: URL) -> Bool {
        !runningCopies(of: app).isEmpty
    }

    @MainActor
    static func runningCopies(of app: URL) -> [NSRunningApplication] {
        let path = app.resolvingSymlinksInPath().standardizedFileURL.path
        return NSWorkspace.shared.runningApplications.filter {
            $0.bundleURL?.resolvingSymlinksInPath().standardizedFileURL.path == path
        }
    }

    /// Reject a known-incompatible binary before launching an installer or replacing an app.
    /// Script launchers can have no Mach-O slices, and Apple silicon can run Intel apps via Rosetta.
    static func supportsMac(_ architectures: [NSNumber]?, on platform: MacPlatform = .current) -> Bool {
        guard !platform.arm64, let architectures, !architectures.isEmpty else { return true }
        return architectures.contains { $0.int32Value == CPU_TYPE_X86_64 }
    }

    /// Checks the signature of the app and of the code nested in it (frameworks, helpers).
    /// With a `team`, the certificate must also be issued by Apple, to that team: reading the team
    /// ID out of the signature alone would trust a self-made certificate that claims it. Callers
    /// still compare the team IDs themselves.
    static func isValidlySigned(_ app: URL, team: String? = nil) -> Bool {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code else { return false }
        var requirement: SecRequirement?
        if let team {
            guard let text = teamRequirement(team),
                  SecRequirementCreateWithString(text as CFString, [], &requirement) == errSecSuccess else { return false }
        }
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSCheckNestedCode)
        return SecStaticCodeCheckValidity(code, flags, requirement) == errSecSuccess
    }

    /// Nil for anything that is not a plain team ID, so nothing else reaches the requirement text.
    static func teamRequirement(_ team: String) -> String? {
        guard team.range(of: "^[A-Z0-9]{10}$", options: .regularExpression) != nil else { return nil }
        // A Developer ID or development certificate names the team. A Mac App Store copy is signed
        // by Apple's own certificate instead, and Apple vouches for the team recorded in it.
        return "anchor apple generic and (certificate leaf[subject.OU] = \"\(team)\""
            + " or certificate leaf[field.1.2.840.113635.100.6.1.9])"
    }

    /// Why this installer package must not be opened, or nil when it may.
    static func packageProblem(_ signature: PackageInspector.PackageSignature, installedTeam: String?) -> InstallError? {
        guard signature.isSigned else { return .invalidSignature }
        if let installedTeam, signature.teamID != installedTeam { return .differentDeveloper(signature.teamID) }
        return nil
    }

    /// A pkg never gets the bundle ID and signature checks an app gets, and its scripts run as
    /// root: refuse one that is unsigned or signed by someone other than the installed app's developer.
    static func checkInstallerPackage(_ pkg: URL, for installed: InstalledApp,
                                      confirmUnverified: UnverifiedConfirmation?) async throws {
        let signature = PackageInspector.packageSignature(of: pkg)
        let installedTeam = PackageInspector.teamID(of: installed.url)
        do {
            if let problem = packageProblem(signature, installedTeam: installedTeam) { throw problem }
            if installedTeam == nil {
                try await confirm(UnverifiedUpdate(app: installed, downloadTeamID: signature.teamID), with: confirmUnverified)
            }
        } catch {
            try? FileManager.default.removeItem(at: pkg.deletingLastPathComponent())
            throw error
        }
    }

    /// What to ask about an app that passed every check, or nil when there is nothing. Apps that never were
    /// notarized (most small open-source ones) are not worth a question each time; losing it is unusual.
    static func doubt(about app: InstalledApp, downloadTeamID: String?, installedTeam: String?,
                      installedNotarized: @autoclosure () -> Bool?, downloadNotarized: @autoclosure () -> Bool?) -> UnverifiedUpdate? {
        if installedTeam == nil { return UnverifiedUpdate(app: app, downloadTeamID: downloadTeamID) }
        guard installedNotarized() == true, downloadNotarized() == false else { return nil }
        return UnverifiedUpdate(app: app, downloadTeamID: downloadTeamID, lostNotarization: true)
    }

    /// Throws unless the user agrees: `unverifiedDeveloper` or `lostNotarization` when there is nobody to ask,
    /// `CancellationError` when they say no.
    static func confirm(_ update: UnverifiedUpdate, with ask: UnverifiedConfirmation?) async throws {
        guard let ask else { throw update.lostNotarization ? InstallError.lostNotarization : InstallError.unverifiedDeveloper }
        guard await ask(update) else { throw CancellationError() }
    }

    /// Asks the app at this exact path to quit and waits up to ten seconds. Returns whether it was running.
    /// Matching by path, not bundle ID, so another copy of the same app elsewhere keeps running.
    @MainActor
    public static func quit(_ app: URL, force: Bool = false) async throws -> Bool {
        let running = runningCopies(of: app)
        guard !running.isEmpty else { return false }
        running.forEach { _ = force ? $0.forceTerminate() : $0.terminate() }
        for _ in 0..<50 where running.contains(where: { !$0.isTerminated }) {
            try await Task.sleep(nanoseconds: 200_000_000)
        }
        if running.contains(where: { !$0.isTerminated }) { throw InstallError.stillRunning }
        return true
    }

    /// Copies the new version next to the installed one, then swaps them by renaming, so an
    /// interrupted copy never leaves half an app in its place. `trash` moves an item to the Trash
    /// and says where it went.
    static func replace(_ installed: URL, with new: URL, trash: (URL) throws -> URL? = moveToTrash) throws {
        let fm = FileManager.default
        // Hidden and without the .app extension, so nothing takes the copy for an app.
        let staged = installed.deletingLastPathComponent().appendingPathComponent(".\(installed.lastPathComponent).uptick-new")
        try? fm.removeItem(at: staged)  // from an interrupted run
        do {
            try PackageInspector.run("/usr/bin/ditto", [new.path, staged.path])
        } catch {
            try? fm.removeItem(at: staged)
            throw InstallError.copyFailed("\(error)")
        }
        let trashed: URL?
        do {
            trashed = try trash(installed)
        } catch {
            try? fm.removeItem(at: staged)
            let cocoa = error as NSError
            if cocoa.domain == NSCocoaErrorDomain,
               [NSFileWriteNoPermissionError, NSFileReadNoPermissionError].contains(cocoa.code) { throw InstallError.notPermitted }
            throw error
        }
        do {
            try fm.moveItem(at: staged, to: installed)
        } catch {
            try? fm.removeItem(at: staged)
            // Put the old version back so the user is never left without the app.
            guard let trashed, (try? fm.moveItem(at: trashed, to: installed)) != nil else {
                throw InstallError.oldVersionInTrash(error.localizedDescription)
            }
            throw InstallError.copyFailed(error.localizedDescription)
        }
    }

    static func moveToTrash(_ item: URL) throws -> URL? {
        var trashed: NSURL?
        try FileManager.default.trashItem(at: item, resultingItemURL: &trashed)
        return trashed as URL?
    }

    /// Copies an installer app to Downloads and opens it.
    @MainActor
    static func openInstallerApp(_ app: URL) throws -> URL {
        let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
        var target = downloads.appendingPathComponent(app.lastPathComponent)
        if FileManager.default.fileExists(atPath: target.path) {
            target = downloads.appendingPathComponent("\(UUID().uuidString.prefix(6))-\(app.lastPathComponent)")
        }
        try PackageInspector.run("/usr/bin/ditto", [app.path, target.path])
        NSWorkspace.shared.open(target)
        return target
    }

    @MainActor
    static func openInstaller(_ file: URL, name: String) throws -> URL {
        let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
        var target = downloads.appendingPathComponent(name.hasSuffix(".pkg") ? name : "\(name).pkg")
        if FileManager.default.fileExists(atPath: target.path) {
            target = downloads.appendingPathComponent("\(UUID().uuidString.prefix(6))-\(target.lastPathComponent)")
        }
        try FileManager.default.moveItem(at: file, to: target)
        try? FileManager.default.removeItem(at: file.deletingLastPathComponent())
        NSWorkspace.shared.open(target)
        return target
    }
}
