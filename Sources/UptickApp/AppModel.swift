import AppKit
import Observation
import SwiftUI
import UptickCore

enum Group: CaseIterable {
    case updates, review, current, selfUpdating, unknown, ignored
}

/// What happened to one app after the user pressed its button.
enum Job: Equatable {
    case working
    /// Downloaded and checked, but the app is still open. Finishes when it quits.
    case waitingToQuit
    case installed(String)
    case alreadyCurrent
    case openedInstaller
    /// The app was opened so its own updater can run.
    case openedApp
    case failed(String)
}

@MainActor
@Observable
final class AppModel {
    private(set) var results: [CheckResult] = []
    private(set) var isChecking = false
    private(set) var lastChecked: Date?
    /// Apps checked so far in the current run, and how many there are.
    private(set) var progress = (done: 0, total: 0)
    /// Every app on this Mac, known before the check of their versions ends.
    private(set) var installed: [InstalledApp] = []
    private(set) var jobs: [URL: Job] = [:] {
        didSet { trackBatch(oldValue) }
    }
    /// Rows in the current run of updates, for the Dock progress bar. Update All adds its
    /// whole queue up front, so the bar does not jump back as each app starts.
    private(set) var batch: Set<URL> = []
    private(set) var batchDone: Set<URL> = []
    private var updatingAll = false
    /// Download and install progress for rows that are `.working`.
    private(set) var stages: [URL: InstallStage] = [:]
    /// Checked updates for rows that are `.waitingToQuit`, kept so finishing needs no new download.
    private var ready: [URL: ReadyUpdate] = [:]
    /// Waiting rows whose app also ignored "Quit and Update", so force quitting is offered.
    private(set) var refusesToQuit: Set<URL> = []
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    /// The running update of each row, so it can be cancelled.
    @ObservationIgnored private var tasks: [URL: Task<Void, Never>] = [:]
    /// Called when the last download or install ends, so a closed window can quit the app.
    @ObservationIgnored var onIdle: (() -> Void)?
    /// Called after each full check, so updates shown in the window are not announced again.
    @ObservationIgnored var onChecked: (() -> Void)?

    /// A download or install is running. Waiting for an app to quit does not count.
    /// Update All counts as busy between apps, so closing the window does not quit after the first.
    var isBusy: Bool { jobs.values.contains(.working) || selfUpdateJob == .working || updatingAll }

    /// An app is being quit or replaced; quitting Uptick now would leave that half done.
    var isInstalling: Bool { stages.values.contains(.installing) }
    /// The user quit Uptick during an install. It ends once that is over, and starts nothing new.
    @ObservationIgnored var quitAfterInstall = false

    private func trackBatch(_ old: [URL: Job]) {
        for (url, job) in jobs where job == .working { batch.insert(url) }
        for url in batch where old[url] == .working && jobs[url] != .working { batchDone.insert(url) }
        if !jobs.values.contains(.working) && !updatingAll {
            batch = []
            batchDone = []
        }
    }

    /// 0…1 across the current run of updates, or nil when nothing is updating.
    var dockProgress: Double? {
        guard !batch.isEmpty else { return nil }
        let total = batch.reduce(0.0) { sum, url in
            if batchDone.contains(url) { return sum + 1 }
            guard jobs[url] == .working else { return sum }
            switch stages[url] {
            case .downloading(let received, let size?) where size > 0:
                return sum + 0.9 * min(Double(received) / Double(size), 1)
            case .checking: return sum + 0.9
            case .installing: return sum + 0.95
            default: return sum
            }
        }
        return total / Double(batch.count)
    }

    /// Updates still to act on, for the Dock badge.
    var pendingUpdateCount: Int {
        items(in: .updates).filter { jobs[$0.app.url] == nil || jobs[$0.app.url] == .working || jobs[$0.app.url] == .waitingToQuit }.count
    }

    private func endWork() {
        if !isBusy { onIdle?() }
    }

    init() {
        let workspace = NSWorkspace.shared.notificationCenter
        observers.append(workspace.addObserver(forName: NSWorkspace.didTerminateApplicationNotification,
                                               object: nil, queue: .main) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            guard let path = app?.bundleURL?.resolvingSymlinksInPath().standardizedFileURL.path else { return }
            MainActor.assumeIsolated { self?.appDidQuit(path) }
        })
        observers.append(NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification,
                                                                object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.discardReady() }
        })
    }
    /// Apps whose files on disk were replaced after the running copy started (Chrome's own
    /// updater does this), so what the user sees in the app is older than what is installed.
    private(set) var awaitingRelaunch: Set<URL> = []
    private var learned = LearnedVersions.load()
    /// A newer Uptick on GitHub, if any, and what happened when the user installed it.
    private(set) var selfUpdate: CheckResult?
    private(set) var selfUpdateJob: Job?
    /// One-time ask for a GitHub star, after `starPromptThreshold` successful updates.
    private(set) var showStarPrompt = false
    static let starPromptThreshold = 3
    static let repoURL = URL(string: "https://github.com/chengffei/uptick")!

    /// The app whose Add Source sheet, or whose Move to Trash or Force Quit question, is open.
    var addingSource: CheckResult?
    var confirmingTrash: CheckResult?
    var confirmingForceQuit: CheckResult?

    /// Updates refused because their source led to the wrong file, which is worth telling the project.
    private(set) var reports: [URL: UpdateReport] = [:]

    /// Opens a GitHub issue that already names the Uptick and macOS versions, and what went wrong
    /// with an update. Nothing is sent until the user submits it there.
    func reportProblem(_ report: UpdateReport? = nil) {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        let os = ProcessInfo.processInfo.operatingSystemVersion
        var parts = URLComponents(url: Self.repoURL.appendingPathComponent("issues/new"), resolvingAgainstBaseURL: false)!
        parts.queryItems = [.init(name: "body", value: "\(report?.body ?? "")\n\nUptick \(version), macOS \(os.majorVersion).\(os.minorVersion).\(os.patchVersion)")]
        if let report { parts.queryItems!.append(.init(name: "title", value: report.title)) }
        if let url = parts.url { NSWorkspace.shared.open(url) }
    }

    /// Opens a pre-filled "Add an app" issue, so a recipe can be written for it.
    func requestSupport(for app: InstalledApp, recipe: Recipe? = nil) {
        var parts = URLComponents(url: Self.repoURL.appendingPathComponent("issues/new"), resolvingAgainstBaseURL: false)!
        parts.queryItems = [
            .init(name: "template", value: "add_app.yml"),
            .init(name: "title", value: "Add app: \(app.name)"),
            .init(name: "name", value: app.name),
            .init(name: "bundle_id", value: app.bundleID),
            .init(name: "version", value: app.version)
        ]
        if let recipe {
            parts.queryItems! += [
                .init(name: "source", value: recipe.github.map { "https://github.com/\($0)" } ?? (recipe.sparkle ?? recipe.page ?? recipe.link)?.absoluteString),
                .init(name: "recipe", value: recipe.yaml)
            ]
        }
        if let url = parts.url { NSWorkspace.shared.open(url) }
    }

    /// Moves an app to the Trash after quitting it. Settings and caches stay behind;
    /// `openInUninstaller` hands the app to a tool that removes those too.
    func moveToTrash(_ result: CheckResult) async {
        let url = result.app.url
        guard jobs[url] != .working else { return }
        do {
            _ = try await Installer.quit(url)
            // NSWorkspace asks for an administrator password when the app needs one, as Finder does.
            try await NSWorkspace.shared.recycle([url])
        } catch {
            jobs[url] = .failed(error.localizedDescription)
            return
        }
        ready[url]?.discard()
        ready[url] = nil
        jobs[url] = nil
        results.removeAll { $0.app.url == url }
    }

    /// Uninstallers that accept an app bundle and remove its leftovers, in order of preference.
    static let uninstallerIDs = ["com.alienator88.Pearcleaner", "net.freemacsoft.AppCleaner"]

    /// The first of them installed on this Mac.
    let uninstaller: (name: String, url: URL)? = AppModel.uninstallerIDs.lazy.compactMap { id in
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: id).map {
            (FileManager.default.displayName(atPath: $0.path).replacingOccurrences(of: ".app", with: ""), $0)
        }
    }.first

    /// Opens the app in the uninstaller, which lists its leftovers and removes them when confirmed.
    func openInUninstaller(_ result: CheckResult) {
        guard let uninstaller else { return }
        NSWorkspace.shared.open([result.app.url], withApplicationAt: uninstaller.url, configuration: NSWorkspace.OpenConfiguration())
    }

    /// Bundle IDs with a source the user added on this Mac.
    private(set) var localRecipeIDs: Set<String> = Set(LocalRecipes.load().map(\.id))

    /// Checks the source once and saves it only if a version could be read.
    /// Returns an error message to show, or nil when the source was saved.
    func addSource(_ input: String, for result: CheckResult) async -> String? {
        let typed: Recipe
        do {
            typed = try Recipe.from(input: input, for: result.app)
        } catch {
            return error.localizedDescription
        }
        guard let recipe = await Checker(learned: learned).workingRecipe(typed, for: result.app) else {
            return NSLocalizedString("Uptick could not read a version from this source.", comment: "")
        }
        do {
            try LocalRecipes.save(recipe)
        } catch {
            return error.localizedDescription
        }
        localRecipeIDs.insert(recipe.id)
        jobs[result.app.url] = nil
        await recheck(result)
        return nil
    }

    func removeSource(for result: CheckResult) async {
        LocalRecipes.remove(id: result.app.bundleID)
        localRecipeIDs.remove(result.app.bundleID)
        await recheck(result)
    }

    func shareSource(for result: CheckResult) {
        guard let recipe = LocalRecipes.load().first(where: { $0.id == result.app.bundleID }) else { return }
        requestSupport(for: result.app, recipe: recipe)
    }

    /// Snapshot helper: keep only these app names, so website screenshots show familiar apps.
    func keepOnly(_ names: Set<String>) {
        results = results.filter { names.contains($0.app.name) }
        awaitingRelaunch = []
        selfUpdate = nil
        showStarPrompt = false
    }

    /// Apps and versions the user chose not to be offered.
    private(set) var ignored = IgnoreList.load()

    func ignore(_ result: CheckResult) { changeIgnored { $0.ignore(result.app.bundleID) } }

    func skipVersion(_ result: CheckResult) {
        guard let latest = result.latest else { return }
        changeIgnored { $0.skip(latest, of: result.app.bundleID) }
    }

    func stopIgnoring(_ result: CheckResult) { changeIgnored { $0.stopIgnoring(result.app.bundleID) } }

    /// "Skipped 2.0" for a row hidden by a skipped version, nil for a whole ignored app.
    func skippedVersion(_ result: CheckResult) -> String? {
        ignored.apps.contains(result.app.bundleID) ? nil : ignored.skipped[result.app.bundleID]
    }

    private func changeIgnored(_ change: (inout IgnoreList) -> Void) {
        change(&ignored)
        try? ignored.save()
    }

    func items(in group: Group) -> [CheckResult] {
        results.filter { result in
            guard result.status != .system, result.app.bundleID != Bundle.main.bundleIdentifier else { return false }
            if ignored.hides(result) { return group == .ignored }
            switch group {
            case .ignored: return false
            case .updates: return result.status == .updateAvailable && result.confident
            case .review: return result.status != .unknown && result.status != .selfUpdating && !result.confident
            case .current: return result.status == .upToDate && result.confident
            case .selfUpdating: return result.status == .selfUpdating
            case .unknown: return result.status == .unknown
            }
        }
    }

    var hasInstallableUpdates: Bool {
        items(in: .updates).contains { $0.source != .appStore && !$0.updatesInApp && jobs[$0.app.url] == nil }
    }

    func refresh() async {
        guard !isChecking else { return }
        isChecking = true
        progress = (0, 0)
        defer { isChecking = false }
        async let ownUpdate = SelfUpdate.check()
        let apps = await Task.detached { AppScanner.scan() }.value
        installed = apps.sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
        progress = (0, apps.count)
        results = await Checker(learned: learned).check(apps) { done, total in
            Task { @MainActor in self.progress = (max(self.progress.done, done), total) }
        }
        results.sort { $0.app.displayName.localizedStandardCompare($1.app.displayName) == .orderedAscending }
        // Rows still downloading, installing or waiting for their app to quit carry on;
        // only finished jobs are cleared.
        jobs = jobs.filter { $0.value == .working || $0.value == .waitingToQuit }
        for (url, update) in ready where jobs[url] != .waitingToQuit {
            update.discard()
            ready[url] = nil
        }
        awaitingRelaunch = Set(apps.map(\.url).filter(Self.isAwaitingRelaunch))
        selfUpdate = await ownUpdate
        lastChecked = Date()
        onChecked?()
    }

    /// Runs `act(on:)` as a task of its own, so this row can be cancelled without the others.
    @discardableResult
    func start(_ result: CheckResult) -> Task<Void, Never> {
        let url = result.app.url
        let task = Task { [weak self] in
            await self?.act(on: result)
            self?.tasks[url] = nil
        }
        tasks[url] = task
        return task
    }

    /// Kills an app that ignores the request to quit, then installs its waiting update.
    func forceQuitAndUpdate(_ result: CheckResult) {
        let url = result.app.url
        guard jobs[url] == .waitingToQuit, let update = ready[url] else { return }
        Task { await finish(update, force: true) }
    }

    /// The installed version as the update source names it, when that says more than the app does.
    func installedVersion(_ app: InstalledApp) -> String { learned.advertisedVersion(of: app) ?? app.version }

    /// Stops a download or check, or drops an update that is waiting for its app to quit.
    /// Not offered while installing: by then the app may already be quit or replaced.
    func cancel(_ result: CheckResult) {
        let url = result.app.url
        if jobs[url] == .waitingToQuit {
            ready[url]?.discard()
            ready[url] = nil
            refusesToQuit.remove(url)
            jobs[url] = nil
            return
        }
        guard jobs[url] == .working, stages[url] != .installing else { return }
        tasks[url]?.cancel()
    }

    /// The installed copy has no developer ID, so the download cannot be matched to its developer; or Apple
    /// notarized the installed copy and not the download. Says so, and installs only if the user chooses to.
    static let confirmUnverified: UnverifiedConfirmation = { update in
        await MainActor.run {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = String(format: update.lostNotarization
                                       ? NSLocalizedString("This %@ update is not notarized by Apple.", comment: "")
                                       : NSLocalizedString("Uptick cannot verify the developer of this %@ update.", comment: ""),
                                       update.app.displayName)
            alert.informativeText = update.lostNotarization
                ? NSLocalizedString("The installed version is. The download is signed by the same developer, but Apple has not checked it for malware.", comment: "")
                : update.downloadTeamID.map {
                String(format: NSLocalizedString("The installed copy carries no developer ID to compare with. The download is signed by team %@.", comment: ""), $0)
            } ?? NSLocalizedString("The installed copy carries no developer ID to compare with, and the download carries none either.", comment: "")
            // Cancel is the default button: Return must not install it.
            alert.addButton(withTitle: NSLocalizedString("Cancel", comment: ""))
            alert.addButton(withTitle: NSLocalizedString("Install Anyway", comment: ""))
            return alert.runModal() == .alertSecondButtonReturn
        }
    }

    static func isCancellation(_ error: Error) -> Bool {
        error is CancellationError || (error as? URLError)?.code == .cancelled
    }

    /// The button on a row: App Store apps open their page, confirmed updates install,
    /// uncertain ones are verified first (download and read, nothing installed).
    func act(on result: CheckResult) async {
        if result.source == .appStore {
            openStorePage(result)
            return
        }
        if result.updatesInApp {
            _ = try? await NSWorkspace.shared.openApplication(at: result.app.url, configuration: .init())
            jobs[result.app.url] = .openedApp
            return
        }
        let verifyOnly = !result.confident
        let url = result.app.url
        defer { endWork() }
        if jobs[url] == .waitingToQuit, let update = ready[url] {
            await finish(update)
            return
        }
        jobs[url] = .working
        reports[url] = nil
        defer { stages[url] = nil }
        do {
            // DispatchQueue.main keeps the order; separate Tasks could land a late
            // download tick after "installing".
            let report: @Sendable (InstallStage) -> Void = { [weak self] stage in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard let self, self.jobs[url] == .working, self.stages[url] != .installing else { return }
                        self.stages[url] = stage
                    }
                }
            }
            switch try await Installer.prepare(result, inspectOnly: verifyOnly, confirmUnverified: Self.confirmUnverified,
                                               progress: report) {
            case .ready(let update):
                await finish(update)
            case .notNewer(let info):
                remember(result, info)
                jobs[result.app.url] = nil
                if !verifyOnly { jobs[result.app.url] = .alreadyCurrent }
                await recheck(result)
            case .openedInstaller:
                jobs[result.app.url] = .openedInstaller
            }
        } catch where Self.isCancellation(error) {
            jobs[url] = nil
        } catch {
            jobs[result.app.url] = .failed(error.localizedDescription)
            // A source the user added is theirs to fix, and may be private.
            if !localRecipeIDs.contains(result.app.bundleID) { reports[url] = UpdateReport(result, error: error) }
        }
    }

    /// Installs a checked update. If the app will not quit (WeChat asks first, some apps
    /// ignore the request), the row waits and finishes by itself once the user quits it.
    private func finish(_ update: ReadyUpdate, force: Bool = false) async {
        let result = update.result
        let url = result.app.url
        let triedBefore = jobs[url] == .waitingToQuit
        // Only `update` holds it from here, so neither a refresh nor quitting Uptick can take the
        // files away during the install.
        ready[url] = nil
        guard !quitAfterInstall else {
            update.discard()
            jobs[url] = nil
            return
        }
        jobs[url] = .working
        stages[url] = .installing
        defer {
            stages[url] = nil
            if quitAfterInstall, !isInstalling { NSApp.reply(toApplicationShouldTerminate: true) }
            endWork()
        }
        do {
            let info = try await Installer.install(update, force: force)
            refusesToQuit.remove(url)
            update.discard()
            remember(result, info)
            jobs[url] = .installed(info.version)
            Task { await settle(result) }
            noteInstalledUpdate()
        } catch InstallError.stillRunning {
            ready[url] = update
            if triedBefore { refusesToQuit.insert(url) }
            jobs[url] = .waitingToQuit
        } catch where Self.isCancellation(error) {
            update.discard()
            jobs[url] = nil
        } catch {
            update.discard()
            jobs[url] = .failed(error.localizedDescription)
        }
    }

    /// Leaves "Updated to 2.0" up long enough to read, then moves the row from Updates to Up to Date.
    private func settle(_ result: CheckResult) async {
        let url = result.app.url
        try? await Task.sleep(for: .seconds(2))
        // A refresh in the meantime has already sorted the row, and may have cleared the job.
        guard case .installed = jobs[url], let app = await Task.detached(operation: { AppScanner.read(url, rule: result.app.versionRule) }).value,
              case .installed = jobs[url], let index = results.firstIndex(where: { $0.app.url == url }) else { return }
        withAnimation(.easeInOut(duration: 0.3)) {
            results[index] = results[index].afterInstalling(app)
            jobs[url] = nil
        }
    }

    private func appDidQuit(_ path: String) {
        guard let (url, update) = ready.first(where: {
            $0.key.resolvingSymlinksInPath().standardizedFileURL.path == path
        }), jobs[url] == .waitingToQuit else { return }
        Task { await finish(update) }
    }

    private func discardReady() {
        ready.values.forEach { $0.discard() }
        ready = [:]
    }

    private(set) var isCheckingSelf = false

    /// The menu command. The check that runs with every refresh only shows a bar when there is
    /// news; this one always answers, including when GitHub cannot be reached.
    func checkForSelfUpdate() async {
        guard !isCheckingSelf, !isBusy else { return }
        isCheckingSelf = true
        defer { isCheckingSelf = false }
        let outcome = await SelfUpdate.outcome()
        let alert = NSAlert()
        switch outcome {
        case .available(let update):
            selfUpdate = update
            alert.messageText = String(format: NSLocalizedString("Uptick %@ is available", comment: ""), update.latest ?? "")
            alert.informativeText = String(format: NSLocalizedString("You have version %@.", comment: ""), update.app.version)
            alert.addButton(withTitle: NSLocalizedString("Update and Relaunch", comment: ""))
            alert.addButton(withTitle: NSLocalizedString("Later", comment: ""))
            // An update of another app may have started while GitHub was answering; relaunching
            // would cut it off, so then the bar in the window is left to offer this one.
            if alert.runModal() == .alertFirstButtonReturn, !isBusy { await updateSelf() }
        case .current:
            let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
            alert.messageText = NSLocalizedString("Uptick is up to date", comment: "")
            alert.informativeText = String(format: NSLocalizedString("Version %@ is the latest version.", comment: ""), version)
            alert.runModal()
        case .failed:
            alert.messageText = NSLocalizedString("Uptick could not check for updates", comment: "")
            alert.informativeText = NSLocalizedString("GitHub could not be reached. Check your internet connection and try again.", comment: "")
            alert.runModal()
        }
    }

    /// Replaces Uptick's own files, then starts the new copy and quits this one.
    func updateSelf() async {
        guard let update = selfUpdate else { return }
        selfUpdateJob = .working
        do {
            guard case .installed = try await Installer.run(update, quitRunning: false) else {
                selfUpdateJob = nil
                selfUpdate = nil
                return
            }
            let relaunch = Process()
            relaunch.executableURL = URL(fileURLWithPath: "/bin/sh")
            relaunch.arguments = ["-c", "sleep 1; /usr/bin/open \"$0\"", update.app.url.path]
            try relaunch.run()
            NSApp.terminate(nil)
        } catch {
            selfUpdateJob = .failed(error.localizedDescription)
        }
    }

    func relaunch(_ result: CheckResult) async {
        let url = result.app.url
        let path = url.standardizedFileURL.path
        let running = NSWorkspace.shared.runningApplications.filter { $0.bundleURL?.standardizedFileURL.path == path }
        running.forEach { $0.terminate() }
        for _ in 0..<50 where running.contains(where: { !$0.isTerminated }) {
            try? await Task.sleep(nanoseconds: 200_000_000)
        }
        _ = try? await NSWorkspace.shared.openApplication(at: url, configuration: .init())
        awaitingRelaunch.remove(url)
    }

    static func isAwaitingRelaunch(_ app: URL) -> Bool {
        let path = app.standardizedFileURL.path
        guard let modified = (try? app.appendingPathComponent("Contents/Info.plist")
            .resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate else { return false }
        return NSWorkspace.shared.runningApplications.contains {
            $0.bundleURL?.standardizedFileURL.path == path && ($0.launchDate ?? .distantFuture) < modified
        }
    }

    /// Counts successful updates; the third one brings up the star bar, once ever.
    private func noteInstalledUpdate() {
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: "starPromptShown") else { return }
        let count = defaults.integer(forKey: "installedUpdateCount") + 1
        defaults.set(count, forKey: "installedUpdateCount")
        if count >= Self.starPromptThreshold {
            defaults.set(true, forKey: "starPromptShown")
            showStarPrompt = true
        }
    }

    func starOnGitHub() {
        NSWorkspace.shared.open(Self.repoURL)
        showStarPrompt = false
    }

    /// Snapshot helper: show the star bar without counting updates.
    func previewStarPrompt() { showStarPrompt = true }

    /// For snapshots: show each install stage on the first rows of the update list.
    func previewStages() {
        let rows = results.filter { $0.status == .updateAvailable }.prefix(5).map(\.app.url)
        if rows.count == 5 { jobs[rows[4]] = .waitingToQuit }
        let samples: [InstallStage] = [.downloading(received: 73_400_320, total: 183_254_552),
                                       .downloading(received: 12_582_912, total: nil), .checking, .installing]
        for (url, stage) in zip(rows, samples) {
            jobs[url] = .working
            stages[url] = stage
        }
    }

    func previewFailure() {
        for result in results where result.status == .updateAvailable {
            let error = InstallError.wrongApp("com.example.installer")
            jobs[result.app.url] = .failed(error.localizedDescription)
            reports[result.app.url] = UpdateReport(result, error: error)
        }
    }

    func dismissStarPrompt() {
        showStarPrompt = false
    }

    func updateAll() async {
        let queue = items(in: .updates).filter { $0.source != .appStore && !$0.updatesInApp && jobs[$0.app.url] == nil }
        guard !queue.isEmpty else { return }
        updatingAll = true
        batch.formUnion(queue.map(\.app.url))
        for result in queue where jobs[result.app.url] == nil {
            await start(result).value
        }
        updatingAll = false
        trackBatch(jobs)
        endWork()
    }

    private func remember(_ result: CheckResult, _ info: InspectedApp) {
        guard let advertised = result.latest else { return }
        learned.record(bundleID: info.bundleID, advertised: advertised, contains: .init(version: info.version, build: info.build))
        try? learned.save()
    }

    /// Re-decides one row with what was just learned, without checking every app again.
    private func recheck(_ result: CheckResult) async {
        guard let app = AppScanner.read(result.app.url),
              let fresh = await Checker(learned: learned).check([app]).first,
              let index = results.firstIndex(where: { $0.app.url == result.app.url }) else { return }
        results[index] = fresh
    }

    private func openStorePage(_ result: CheckResult) {
        guard let page = result.storePage else { return }
        // macappstore:// opens the App Store app directly instead of the browser.
        var components = URLComponents(url: page, resolvingAgainstBaseURL: false)
        components?.scheme = "macappstore"
        NSWorkspace.shared.open(components?.url ?? page)
    }
}
