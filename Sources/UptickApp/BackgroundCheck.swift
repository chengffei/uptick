import AppKit
import os
import ServiceManagement
import SwiftUI
import UptickCore
import UserNotifications

/// Scheduled checks without anything left running: a LaunchAgent inside the app bundle
/// (Contents/Library/LaunchAgents), registered with SMAppService only while the setting is on.
/// launchd starts `Uptick --background-check` once a day; that run checks, posts at most one
/// notification and exits. Turning the setting off unregisters the agent.
enum BackgroundAgent {
    typealias Schedule = BackgroundCheck.Schedule

    static let plistName = "com.chengffei.uptick.background-check.plist"
    static let scheduleKey = "backgroundCheck"
    static let lastRunKey = "lastBackgroundCheck"
    static let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "com.chengffei.uptick", category: "background")

    static var service: SMAppService { .agent(plistName: plistName) }

    static var schedule: Schedule {
        UserDefaults.standard.string(forKey: scheduleKey).flatMap(Schedule.init) ?? .off
    }

    /// The agent is registered and the user has not switched it off in System Settings.
    static var isEnabled: Bool { service.status == .enabled }

    /// Registers or removes the agent and remembers the choice. Throws what SMAppService reports.
    static func apply(_ schedule: Schedule) async throws {
        let service = service
        if schedule == .off {
            UserDefaults.standard.removeObject(forKey: scheduleKey)
            UserDefaults.standard.removeObject(forKey: lastRunKey)
            if service.status != .notRegistered && service.status != .notFound { try await service.unregister() }
            try? FileManager.default.removeItem(at: notifiedFile)
            if canNotify { UNUserNotificationCenter.current().removeAllDeliveredNotifications() }
        } else {
            if service.status != .enabled { try service.register() }
            UserDefaults.standard.set(schedule.rawValue, forKey: scheduleKey)
        }
    }

    /// A replaced app bundle (an update) can lose its registration; put it back at launch.
    static func restoreIfNeeded() {
        guard schedule != .off, service.status == .notRegistered else { return }
        try? service.register()
    }

    /// UNUserNotificationCenter raises an exception in a process that is not inside an app bundle.
    static var canNotify: Bool { Bundle.main.bundleIdentifier != nil && Bundle.main.bundleURL.pathExtension == "app" }

    /// UPTICK_NOTIFIED_FILE keeps test runs away from the real record.
    static var notifiedFile: URL {
        ProcessInfo.processInfo.environment["UPTICK_NOTIFIED_FILE"].map { URL(fileURLWithPath: $0) } ?? NotifiedUpdates.defaultFile
    }

    /// Asks once, the first time the feature is turned on. Returns whether notifications can be shown.
    static func requestNotifications() async -> Bool {
        guard canNotify else { return false }
        let center = UNUserNotificationCenter.current()
        switch await center.notificationSettings().authorizationStatus {
        case .authorized, .provisional: return true
        case .notDetermined:
            do {
                return try await center.requestAuthorization(options: [.alert])
            } catch {
                log.error("notification permission: \(error.localizedDescription, privacy: .public)")
                return false
            }
        default: return false
        }
    }

    /// The window showed these updates, so a later background run need not announce them.
    static func markSeen(_ results: [CheckResult], ignored: IgnoreList) {
        guard schedule != .off else { return }
        var notified = NotifiedUpdates.load(from: notifiedFile)
        let before = notified
        notified.record(BackgroundCheck.pending(in: results, ignored: ignored, ownBundleID: Bundle.main.bundleIdentifier))
        if notified != before { try? notified.save(to: notifiedFile) }
        if canNotify { UNUserNotificationCenter.current().removeAllDeliveredNotifications() }
    }
}

/// `Uptick --background-check`: what the LaunchAgent runs. No NSApplication is created, so
/// there is no Dock icon, no window and no Dock tile to draw on.
enum BackgroundRun {
    /// A full check takes well under a minute; a stalled network must not leave the process around.
    static let timeout: TimeInterval = 180

    static func main() -> Never {
        let log = BackgroundAgent.log
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
            log.error("background check timed out after \(Int(timeout)) s")
            exit(2)
        }
        Task.detached(priority: .utility) {
            let message = await run()
            log.notice("background check: \(message, privacy: .public)")
            print(message)
            exit(0)
        }
        dispatchMain()
    }

    /// Returns one line saying what happened, for the log.
    static func run() async -> String {
        let defaults = UserDefaults.standard
        let schedule = BackgroundAgent.schedule
        if schedule == .off {
            // Started by an agent the setting no longer wants (preferences were deleted): remove it.
            try? await BackgroundAgent.apply(.off)
            return "turned off, agent removed"
        }
        let last = defaults.object(forKey: BackgroundAgent.lastRunKey) as? Date
        guard BackgroundCheck.isDue(schedule, last: last) else { return "weekly, not due yet" }
        // The window shows the same list and marks it seen; no need to announce it as well.
        let own = Bundle.main.bundleIdentifier
        if let own, NSRunningApplication.runningApplications(withBundleIdentifier: own)
            .contains(where: { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier && $0.activationPolicy == .regular }) {
            return "Uptick is open, skipped"
        }

        let apps = AppScanner.scan()
        let results = await Checker(learned: LearnedVersions.load()).check(apps)
        defaults.set(Date(), forKey: BackgroundAgent.lastRunKey)
        let ignored = IgnoreList.load()
        let file = BackgroundAgent.notifiedFile
        var notified = NotifiedUpdates.load(from: file)
        let pending = BackgroundCheck.pending(in: results, ignored: ignored, ownBundleID: own)
        guard let notice = BackgroundCheck.notice(for: results, ignored: ignored, notified: notified, ownBundleID: own) else {
            return "\(apps.count) apps, \(pending.count) updates, nothing new"
        }
        guard BackgroundAgent.canNotify else { return "\(notice.names.count) updates, \(notice.newCount) new, not in an app bundle" }
        let center = UNUserNotificationCenter.current()
        let status = await center.notificationSettings().authorizationStatus
        guard status == .authorized || status == .provisional else {
            // Not recorded, so the updates are announced once notifications are allowed.
            return "\(notice.names.count) updates, \(notice.newCount) new, notifications not allowed (status \(status.rawValue))"
        }
        let content = UNMutableNotificationContent()
        content.title = title(count: notice.names.count)
        content.body = ListFormatter.localizedString(byJoining: notice.names)
        do {
            // One identifier: a new notice replaces the old one in Notification Center.
            try await center.add(UNNotificationRequest(identifier: "updates", content: content, trigger: nil))
        } catch {
            return "notification failed: \(error.localizedDescription)"
        }
        notified.record(pending)
        try? notified.save(to: file)
        return "notified: \(notice.names.count) updates, \(notice.newCount) new"
    }

    static func title(count: Int) -> String {
        count == 1 ? NSLocalizedString("1 update available", comment: "")
            : String(format: NSLocalizedString("%lld updates available", comment: ""), count)
    }

    /// `Uptick --background-schedule off|daily|weekly` does what the Settings picker does,
    /// from a terminal: for testing, and for removing the agent without opening the window.
    static func setSchedule(_ value: String) -> Never {
        guard let schedule = BackgroundCheck.Schedule(rawValue: value) else {
            print("usage: Uptick --background-schedule off|daily|weekly")
            exit(64)
        }
        Task {
            do {
                try await BackgroundAgent.apply(schedule)
                let allowed = schedule == .off ? false : await BackgroundAgent.requestNotifications()
                print("schedule \(schedule.rawValue), agent status \(BackgroundAgent.service.status.rawValue)"
                      + (schedule == .off ? "" : ", notifications \(allowed ? "allowed" : "not allowed")"))
                exit(0)
            } catch {
                print("failed: \(error.localizedDescription) (\((error as NSError).domain) \((error as NSError).code))")
                exit(1)
            }
        }
        dispatchMain()
    }
}

struct SettingsView: View {
    /// Uptick must not relaunch in the middle of an update.
    var isBusy = false
    @State var schedule = BackgroundAgent.schedule
    @State private var problem: String?
    @State private var needsApproval = false
    @State private var notificationsOff = false
    @State private var language = AppLanguage.chosen

    var body: some View {
        Form {
            Section {
                Picker("Language", selection: $language) {
                    Text("System Default").tag("")
                    Divider()
                    ForEach(AppLanguage.all, id: \.code) { Text(verbatim: $0.name).tag($0.code) }
                }
                if language != AppLanguage.atLaunch {
                    LabeledContent {
                        Button("Relaunch") { AppLanguage.relaunch() }.disabled(isBusy)
                    } label: {
                        Text("Relaunch Uptick to use this language.").font(.callout)
                    }
                }
            }
            Section {
                Picker("Check in the background", selection: $schedule) {
                    Text("Off").tag(BackgroundCheck.Schedule.off)
                    Text("Every Day").tag(BackgroundCheck.Schedule.daily)
                    Text("Every Week").tag(BackgroundCheck.Schedule.weekly)
                }
                if let problem {
                    Text(problem).font(.callout).foregroundStyle(.red)
                }
                if needsApproval {
                    LabeledContent {
                        Button("Open Login Items…") { SMAppService.openSystemSettingsLoginItems() }
                    } label: {
                        Text("Background checks are turned off for Uptick in System Settings.").font(.callout)
                    }
                }
                if notificationsOff {
                    Text("Notifications are turned off for Uptick. Allow them in System Settings › Notifications.")
                        .font(.callout)
                }
            } footer: {
                Text("macOS opens Uptick once a day at 10:00, or when the Mac next wakes. It checks, notifies you about new updates and quits. Nothing keeps running.")
                    .font(.callout).foregroundStyle(.secondary)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .formStyle(.grouped)
        .frame(width: 480)
        .fixedSize(horizontal: false, vertical: true)
        .onChange(of: language) { _, new in AppLanguage.chosen = new }
        .onChange(of: schedule) { _, new in
            Task { await apply(new) }
        }
        .task { await readState() }
    }

    private func apply(_ new: BackgroundCheck.Schedule) async {
        guard new != BackgroundAgent.schedule else { return }
        problem = nil
        do {
            try await BackgroundAgent.apply(new)
        } catch {
            problem = String(format: NSLocalizedString("Background checks could not be turned on: %@", comment: ""),
                             error.localizedDescription)
            schedule = BackgroundAgent.schedule
            return
        }
        if new != .off { notificationsOff = !(await BackgroundAgent.requestNotifications()) }
        await readState()
    }

    private func readState() async {
        let on = BackgroundAgent.schedule != .off
        needsApproval = on && BackgroundAgent.service.status == .requiresApproval
        if !on {
            notificationsOff = false
        } else if BackgroundAgent.canNotify {
            let status = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
            notificationsOff = status == .denied
        }
    }
}
