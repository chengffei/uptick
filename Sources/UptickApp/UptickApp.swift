import AppKit
import SwiftUI
import UptickCore

@main
enum Entry {
    static func main() {
        let arguments = CommandLine.arguments
        if arguments.contains("--update-self") {
            // Test hook: update this copy from GitHub without UI or relaunch.
            Task {
                if let update = await SelfUpdate.check() {
                    do {
                        let outcome = try await Installer.run(update, quitRunning: false)
                        print("\(update.app.version) → \(update.latest ?? ""): \(outcome)")
                    } catch {
                        print("failed: \(error.localizedDescription)")
                    }
                } else {
                    print("already current")
                }
                exit(0)
            }
            RunLoop.main.run()
        } else if arguments.contains(BackgroundCheck.argument) {
            // Started by the LaunchAgent: check, notify if there is news, exit. No window, no Dock icon.
            BackgroundRun.main()
        } else if let i = arguments.firstIndex(of: "--background-schedule"), i + 1 < arguments.count {
            BackgroundRun.setSchedule(arguments[i + 1])
        } else if let i = arguments.firstIndex(of: "--snapshot"), i + 1 < arguments.count {
            Snapshot.run(to: URL(fileURLWithPath: arguments[i + 1]))
        } else {
            OverlayScrollers.install()
            UptickApp.main()
        }
    }
}

/// Closing the window quits Uptick, as it does nothing without one. A download or
/// install in progress keeps it running until it ends.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = AppModel()
    private let dock = DockTile()

    /// Redraws the Dock tile whenever the progress or the update count changes.
    private func watchDock() {
        withObservationTracking {
            dock.show(progress: model.dockProgress, pending: model.pendingUpdateCount)
        } onChange: { [weak self] in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.watchDock() } }
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // UPTICK_SNAPSHOT_DARK=1 opens the real window in dark mode, for screenshots with glass.
        if ProcessInfo.processInfo.environment["UPTICK_SNAPSHOT_DARK"] != nil { NSApp.appearance = NSAppearance(named: .darkAqua) }
        _ = AppLanguage.atLaunch
        watchDock()
        shrinkOldWindow()
        Task.detached(priority: .utility) { PackageInspector.removeLeftovers() }
        BackgroundAgent.restoreIfNeeded()
        model.onChecked = { [model] in BackgroundAgent.markSeen(model.results, ignored: model.ignored) }
        model.onIdle = {
            if !NSApp.windows.contains(where: { $0.isVisible && $0.canBecomeMain }) { NSApp.terminate(nil) }
        }
    }

    /// Up to 0.9 the window was wide, and macOS restores that size. Sets the small one once.
    private func shrinkOldWindow() {
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: "compactWindow"), let window = NSApp.windows.first(where: { $0.canBecomeMain }) else { return }
        defaults.set(true, forKey: "compactWindow")
        let top = window.frame.maxY
        window.setContentSize(NSSize(width: 400, height: 520))
        window.setFrameOrigin(NSPoint(x: window.frame.minX, y: top - window.frame.height))
        window.saveFrame(usingName: "main")  // the id of the Window scene; it is not saved by itself here
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        !model.isBusy
    }

    /// Quitting halfway through an install waits for it; the model answers when it is done.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard model.isInstalling else { return .terminateNow }
        model.quitAfterInstall = true
        return .terminateLater
    }
}

struct UptickApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate
    private var model: AppModel { delegate.model }

    var body: some Scene {
        // Keep this id: with a new one no window opened on a Mac that had run an earlier version.
        Window("Uptick", id: "main") {
            ContentView()
                .environment(model)
                .frame(minWidth: 380, idealWidth: 400, maxWidth: 440, minHeight: 400, idealHeight: 520, maxHeight: .infinity)
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentSize)
        .defaultSize(width: 400, height: 520)
        .commands {
            CommandGroup(after: .appInfo) {
                // Uptick itself, in the usual place under About. The apps in the list have Check Again.
                Button("Check for Updates…") { Task { await model.checkForSelfUpdate() } }
                    .disabled(model.isCheckingSelf || model.isBusy)
                Button("Star Uptick on GitHub…") { NSWorkspace.shared.open(AppModel.repoURL) }
            }
            CommandGroup(before: .toolbar) {
                Button("Check Again") { Task { await model.refresh() } }
                    .keyboardShortcut("r")
                    .disabled(model.isChecking)
                Divider()
            }
            // There is no help book, so the standard item would only say so.
            CommandGroup(replacing: .help) {
                Button("Report a Problem…") { model.reportProblem() }
            }
        }
        Settings {
            SettingsView(isBusy: model.isBusy)
        }
    }
}

/// `Uptick --snapshot out.png` checks this Mac, renders the window offscreen and exits.
/// Needs no screen-recording permission, so layout can be checked from a terminal.
@MainActor
enum Snapshot {
    static func run(to file: URL) {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        // UPTICK_SNAPSHOT_DOCK=0.4 renders the Dock tile at that progress instead of the window.
        if let value = ProcessInfo.processInfo.environment["UPTICK_SNAPSHOT_DOCK"].flatMap(Double.init) {
            let view = ProgressTileView(frame: NSRect(x: 0, y: 0, width: 256, height: 256))
            view.fraction = value
            if let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                view.cacheDisplay(in: view.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: file)
            }
            exit(0)
        }
        let model = AppModel()
        Task {
            // UPTICK_SNAPSHOT_CHECKING=1 captures the window mid-check instead of after it.
            let midCheck = ProcessInfo.processInfo.environment["UPTICK_SNAPSHOT_CHECKING"] != nil
            if midCheck {
                await model.refresh()
                Task { await model.refresh() }
                try? await Task.sleep(nanoseconds: 300_000_000)
            } else {
                await model.refresh()
            }
            // UPTICK_SNAPSHOT_APPS="A,B,C" limits the list (for website screenshots).
            if let names = ProcessInfo.processInfo.environment["UPTICK_SNAPSHOT_APPS"] {
                model.keepOnly(Set(names.split(separator: ",").map(String.init)))
            }
            // UPTICK_SNAPSHOT_STAR=1 shows the one-time star bar.
            if ProcessInfo.processInfo.environment["UPTICK_SNAPSHOT_STAR"] != nil {
                model.previewStarPrompt()
            }
            // UPTICK_SNAPSHOT_STAGES=1 shows download and install progress on the first updates.
            if ProcessInfo.processInfo.environment["UPTICK_SNAPSHOT_STAGES"] != nil {
                model.previewStages()
            }
            // UPTICK_SNAPSHOT_FAILED=1 shows every update as refused.
            if ProcessInfo.processInfo.environment["UPTICK_SNAPSHOT_FAILED"] != nil {
                model.previewFailure()
            }
            let size = ProcessInfo.processInfo.environment["UPTICK_SNAPSHOT_SIZE"]?.split(separator: "x").compactMap { Double($0) }
            // UPTICK_SNAPSHOT_SHEET=AppName renders the Add Source sheet for that app instead.
            let sheetApp = ProcessInfo.processInfo.environment["UPTICK_SNAPSHOT_SHEET"]
            // UPTICK_SNAPSHOT_SETTINGS=daily renders the Settings window with that choice, changing nothing.
            let settings = ProcessInfo.processInfo.environment["UPTICK_SNAPSHOT_SETTINGS"]
                .map { AnyView(SettingsView(schedule: BackgroundCheck.Schedule(rawValue: $0) ?? .off)) }
            let root: AnyView = settings ?? sheetApp.flatMap { name in model.results.first { $0.app.name == name } }
                .map { AnyView(AddSourceSheet(result: $0).environment(model)) } ?? AnyView(ContentView().environment(model))
            let host = NSHostingView(rootView: root)
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: size?.first ?? 720, height: size?.last ?? 900),
                                  styleMask: [.titled], backing: .buffered, defer: false)
            // UPTICK_SNAPSHOT_DARK=1 renders dark mode.
            window.appearance = NSAppearance(named: ProcessInfo.processInfo.environment["UPTICK_SNAPSHOT_DARK"] == nil ? .aqua : .darkAqua)
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            try? await Task.sleep(nanoseconds: midCheck ? 100_000_000 : 1_000_000_000)
            host.layoutSubtreeIfNeeded()
            if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                host.cacheDisplay(in: host.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: file)
            }
            exit(0)
        }
        app.run()
    }
}
