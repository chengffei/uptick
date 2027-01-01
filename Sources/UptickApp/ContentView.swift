import SwiftUI
import UptickCore

/// The lists behind the two lines at the end of the Updates page.
enum LibraryFilter: String, CaseIterable {
    case all, unchecked, ignored

    var title: LocalizedStringKey {
        switch self {
        case .all: "All Apps"
        case .unchecked: "Can’t Check"
        case .ignored: "Ignored"
        }
    }
}

/// One small window. It opens on the updates; the full list of apps is one step behind it.
struct ContentView: View {
    @Environment(AppModel.self) private var model
    // UPTICK_SNAPSHOT_PAGE=all, unchecked or ignored opens that list for screenshots.
    @State private var library = ProcessInfo.processInfo.environment["UPTICK_SNAPSHOT_PAGE"].flatMap(LibraryFilter.init)

    var body: some View {
        ZStack {
            if let library, model.lastChecked != nil {
                LibraryView(filter: Binding { library } set: { self.library = $0 }) { self.library = nil }
            } else {
                UpdatesView(library: $library)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            WindowGlass().ignoresSafeArea()
        }
        .task {
            if model.results.isEmpty { await model.refresh() }
        }
        .modifier(AppDialogs())
    }
}

/// "Last checked 9:33", or how far the running check is.
struct CheckingText: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if model.isChecking || model.lastChecked == nil {
            if model.progress.total > 0 {
                Text("Checking apps…") + Text(verbatim: " \(model.progress.done)/\(model.progress.total)")
            } else {
                Text("Fetching update sources…")
            }
        } else if let date = model.lastChecked {
            Text("Last checked \(date.formatted(date: .omitted, time: .shortened))")
        }
    }
}

/// The text above, with a bar while a check runs. Updates show their progress in their own rows.
private struct StatusLine: View {
    @Environment(AppModel.self) private var model
    private var isChecking: Bool { model.isChecking || model.lastChecked == nil }

    private var fraction: Double? {
        isChecking && model.progress.total > 0 ? Double(model.progress.done) / Double(model.progress.total) : nil
    }

    var body: some View {
        HStack(spacing: 10) {
            SwiftUI.Group {
                if !isChecking, model.batch.count > 1 {
                    Text("\(model.batchDone.count) of \(model.batch.count) done")
                } else {
                    CheckingText()
                }
            }
            .monospacedDigit().foregroundStyle(.secondary).lineLimit(1)
            indicator
        }
        .frame(minHeight: 20)
    }

    /// A spinner while the sources load, then a bar once there is something to count.
    @ViewBuilder
    private var indicator: some View {
        if let fraction {
            ProgressView(value: fraction).tint(.uptickGreenText).frame(width: 90)
        } else if isChecking {
            ProgressView().controlSize(.small)
        }
    }
}

/// The whole job of Uptick on one page: check, see what is out, update.
/// The apps' own icons are the interface: a wall of them when nothing needs doing, one large
/// icon when one app does, a list when several do. Solid green only where there is something to do.
struct UpdatesView: View {
    @Environment(AppModel.self) private var model
    @Binding var library: LibraryFilter?

    private var pending: [CheckResult] { model.items(in: .updates) }
    private var review: [CheckResult] { model.items(in: .review) }
    private var currentCount: Int { model.items(in: .current).count }
    private var uncheckedCount: Int { model.items(in: .selfUpdating).count + model.items(in: .unknown).count }

    /// Already updated on disk, but the running copy is still the old one.
    private var waitingForRelaunch: [CheckResult] {
        (model.items(in: .current) + model.items(in: .selfUpdating) + model.items(in: .unknown))
            .filter { model.awaitingRelaunch.contains($0.app.url) }
    }

    private var isClear: Bool { pending.isEmpty && review.isEmpty && waitingForRelaunch.isEmpty }

    /// The one app to talk about, when there is just one. Not the last of several still updating.
    private var only: CheckResult? {
        pending.count == 1 && model.batch.count <= 1 && review.isEmpty && waitingForRelaunch.isEmpty ? pending[0] : nil
    }

    var body: some View {
        VStack(spacing: 0) {
            if isClear {
                wall
            } else if let only {
                Spacer(minLength: 0)
                AppRow(result: only, group: .updates, isAlone: true).padding(.horizontal, 32)
                Spacer(minLength: 0)
                rest.padding(.bottom, 12)
            } else {
                list
            }
            notice
            actions
        }
        .overlay(alignment: .topTrailing) {
            if let only { MoreButton(result: only, group: .updates).padding(.horizontal, 20).padding(.top, 4) }
        }
    }

    /// Nothing to update: all the apps, and one sentence. While checking, they light up one by one.
    private var wall: some View {
        VStack(spacing: 0) {
            Button { library = .all } label: {
                IconWall(apps: model.installed,
                         lit: model.isChecking ? model.progress.done : nil,
                         dimmed: Set((model.items(in: .selfUpdating) + model.items(in: .unknown)).map(\.app.url)))
            }
            .buttonStyle(.plain)
            .disabled(model.lastChecked == nil)
            .accessibilityLabel(Text("All Apps"))
            .padding(.horizontal, 28)
            .padding(.top, 14)
            .padding(.bottom, 22)
            SwiftUI.Group {
                if model.isChecking || model.lastChecked == nil {
                    Text("Checking apps…")
                } else {
                    currentCount > 0 ? Text("Your apps are up to date") : Text("No apps could be checked")
                }
            }
            .font(.title.bold())
            .multilineTextAlignment(.center)
            HStack(spacing: 0) {
                if model.isChecking || model.lastChecked == nil {
                    Text(verbatim: model.progress.total > 0 ? "\(model.progress.done)/\(model.progress.total)" : " ")
                } else {
                    CheckingText()
                    if uncheckedCount > 0 {
                        Text(verbatim: " · ")
                        Button { library = .unchecked } label: { cannotCheck.underline(color: .secondary.opacity(0.4)) }.buttonStyle(.plain)
                    }
                }
            }
            .font(.callout.monospacedDigit())
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .padding(.top, 5)
            .padding(.bottom, 14)
            .padding(.horizontal, 16)
        }
    }

    private var list: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                headline.font(.title.bold()).lineLimit(1).minimumScaleFactor(0.7)
                StatusLine()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 20)
            .padding(.top, 2)
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    if !pending.isEmpty { rows(pending, group: .updates) }
                    if !review.isEmpty {
                        section("Needs a Look",
                                note: "These versions may not compare correctly. Verify downloads the update and reads its real version; nothing is installed.") {
                            rows(review, group: .review)
                        }
                    }
                    if !waitingForRelaunch.isEmpty {
                        section("Relaunch to Finish", note: nil) { rows(waitingForRelaunch, group: .current) }
                    }
                    rest.frame(maxWidth: .infinity)
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
            }
            .softEdges()
        }
    }

    /// The buttons that drive the window, always at its foot.
    private var actions: some View {
        HStack(spacing: 10) {
            checkAgain
            if isClear {
                Button { library = .all } label: { Text("All Apps").padding(.horizontal, 6) }
                    .plainGlassButton()
                    .disabled(model.lastChecked == nil)
            }
            // Stays in place while updates run, so Check Again does not jump.
            if pending.count > 1 || model.batch.count > 1, model.hasInstallableUpdates || !model.batch.isEmpty {
                Spacer(minLength: 0)
                Button { Task { await model.updateAll() } } label: {
                    Text("Update All").fontWeight(.medium).foregroundStyle(canUpdateAll ? AnyShapeStyle(Color.uptickOnGreen) : AnyShapeStyle(.tertiary)).lineLimit(1).padding(.horizontal, 14)
                }
                .prominentButton()
                .disabled(!canUpdateAll)
            }
        }
        .controlSize(.large)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 20)
        .padding(.top, 8)
        .padding(.bottom, 20)
    }

    private var canUpdateAll: Bool { !model.isChecking && model.hasInstallableUpdates }

    private var checkAgain: some View {
        Button { Task { await model.refresh() } } label: { Text("Check Again").lineLimit(1).padding(.horizontal, 6) }
            .plainGlassButton()
            .disabled(model.isChecking || !model.batch.isEmpty)
    }

    /// Uptick's own news, above the buttons.
    @ViewBuilder
    private var notice: some View {
        if let update = model.selfUpdate {
            SelfUpdateBar(version: update.latest ?? "", job: model.selfUpdateJob) {
                Task { await model.updateSelf() }
            }
        } else if model.showStarPrompt {
            StarPromptBar(star: model.starOnGitHub, dismiss: model.dismissStarPrompt)
        }
    }

    private func rows(_ results: [CheckResult], group: Group) -> some View {
        LazyVStack(spacing: 16) {
            ForEach(results, id: \.app.url) { AppRow(result: $0, group: group) }
        }
    }

    private func section(_ title: LocalizedStringKey, note: LocalizedStringKey?,
                         @ViewBuilder rows: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.headline).padding(.horizontal, 0)
            rows()
            if let note {
                Text(note).font(.callout).foregroundStyle(.secondary).padding(.horizontal, 0)
            }
        }
    }

    /// Everything that needs nothing, kept small.
    @ViewBuilder
    private var rest: some View {
        if currentCount > 0 {
            Button { library = .all } label: {
                HStack(spacing: 8) {
                    HStack(spacing: -5) {
                        ForEach(model.items(in: .current).prefix(5), id: \.app.url) { AppIcon(app: $0.app, size: 20) }
                    }
                    upToDate
                    Image(systemName: "chevron.right").font(.caption2.weight(.semibold))
                }
                .font(.callout)
                .foregroundStyle(.secondary)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }

    private var headline: Text {
        if model.batch.count > 1 { return Text("Updating \(model.batch.count) apps") }
        return switch pending.count {
        case 0: upToDate
        case 1: Text("1 update available")
        case let count: Text("\(count) updates available")
        }
    }

    private var upToDate: Text {
        currentCount == 1 ? Text("1 app is up to date") : Text("\(currentCount) apps are up to date")
    }

    private var cannotCheck: Text {
        uncheckedCount == 1 ? Text("1 app can’t be checked") : Text("\(uncheckedCount) apps can’t be checked")
    }
}

/// Asked once, after the user's third successful update.
struct StarPromptBar: View {
    let star: () -> Void
    let dismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Uptick has updated \(AppModel.starPromptThreshold) apps for you").font(.callout.weight(.medium))
                Text("If it saves you time, a star on GitHub helps other Mac users find it.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                Button("Star on GitHub", action: star)
                Button("No Thanks", action: dismiss).buttonStyle(.borderless).foregroundStyle(.secondary)
            }
            .controlSize(.small)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .floatingGlass()
        .padding(.horizontal, 20)
        .padding(.bottom, 6)
    }
}

/// Offers a newer version of Uptick itself.
struct SelfUpdateBar: View {
    let version: String
    let job: Job?
    let update: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Uptick \(version) is available").font(.callout.weight(.medium))
                if case .failed(let message) = job {
                    Text(message).font(.caption).foregroundStyle(.red)
                }
            }
            Spacer()
            if job == .working {
                ProgressView().controlSize(.small)
            } else {
                Button("Update and Relaunch", action: update).controlSize(.small)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .floatingGlass()
        .padding(.horizontal, 20)
        .padding(.bottom, 6)
    }
}

struct AppIcon: View {
    let app: InstalledApp
    let size: CGFloat
    @MainActor private static var cache: [URL: NSImage] = [:]

    var body: some View {
        Image(nsImage: icon)
            .resizable()
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }

    /// Kept, because the wall draws every icon again at each step of a check.
    @MainActor private var icon: NSImage {
        if let icon = Self.cache[app.url] { return icon }
        let icon = NSWorkspace.shared.icon(forFile: app.url.path)
        Self.cache[app.url] = icon
        return icon
    }
}

/// Every app on this Mac, as large as the space allows.
struct IconWall: View {
    let apps: [InstalledApp]
    /// How many have been checked so far; nil when no check is running.
    let lit: Int?
    /// Apps Uptick can't check stay faint, so the wall does not claim more than it knows.
    let dimmed: Set<URL>

    var body: some View {
        GeometryReader { space in
            let grid = Self.grid(count: apps.count, in: space.size)
            VStack(spacing: 0) {
                ForEach(0..<grid.rows, id: \.self) { row in
                    HStack(spacing: 0) {
                        ForEach(row * grid.columns..<min((row + 1) * grid.columns, apps.count), id: \.self) { i in
                            let isLit = lit.map { i < $0 } ?? true
                            AppIcon(app: apps[i], size: grid.cell * 0.82)
                                .saturation(isLit ? 1 : 0)
                                .opacity(isLit ? (lit == nil && dimmed.contains(apps[i].url) ? 0.3 : 1) : 0.15)
                                .frame(width: grid.cell, height: grid.cell)
                                .help(apps[i].displayName)
                        }
                    }
                }
            }
            .frame(width: space.size.width, height: space.size.height)
            .animation(.easeOut(duration: 0.3), value: lit)
            .contentShape(Rectangle())
        }
    }

    /// The fewest columns, and so the largest icons, that still fit the height.
    private static func grid(count: Int, in size: CGSize) -> (columns: Int, rows: Int, cell: CGFloat) {
        guard count > 0, size.width > 0 else { return (1, 0, 0) }
        for columns in 4...40 {
            let cell = size.width / CGFloat(columns)
            let rows = (count + columns - 1) / columns
            if CGFloat(rows) * cell <= size.height { return (columns, rows, min(cell, 72)) }
        }
        return (40, (count + 39) / 40, size.width / 40)
    }
}

/// Everything else that can be done with an app: the same list on right-click and behind "…".
struct AppMenu: View {
    @Environment(AppModel.self) private var model
    let result: CheckResult
    let group: Group

    var body: some View {
        let job = model.jobs[result.app.url]
        if group == .ignored {
            Button("Stop Ignoring") { model.stopIgnoring(result) }
        } else if job == nil || job == .alreadyCurrent {
            if group == .updates || group == .review, let latest = result.latest {
                Button("Skip Version \(latest)") { model.skipVersion(result) }
            }
            Button("Ignore \(result.app.displayName)") { model.ignore(result) }
            Divider()
        }
        if group == .unknown || group == .selfUpdating {
            Button("Add Source…") { model.addingSource = result }
            Button("Request Support") { model.requestSupport(for: result.app) }
        }
        if model.localRecipeIDs.contains(result.app.bundleID) {
            Button("Share Source on GitHub…") { model.shareSource(for: result) }
            Button("Remove My Source") { Task { await model.removeSource(for: result) } }
        }
        if job != .working {
            Divider()
            Button("Move to Trash…") { model.confirmingTrash = result }
            if let uninstaller = model.uninstaller {
                Button("Uninstall with \(uninstaller.name)…") { model.openInUninstaller(result) }
            }
        }
    }
}

struct MoreButton: View {
    let result: CheckResult
    let group: Group

    var body: some View {
        Menu {
            AppMenu(result: result, group: group)
        } label: {
            Image(systemName: "ellipsis")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .foregroundStyle(.secondary)
        .fixedSize()
        .help("More")
        .accessibilityLabel(Text("More"))
    }
}

/// The sheet and questions `AppMenu` and the rows ask for. They hang on the window, because a
/// table row can scroll away while its question is open.
private struct AppDialogs: ViewModifier {
    @Environment(AppModel.self) private var model

    func body(content: Content) -> some View {
        content
            .confirmationDialog("Move \(model.confirmingTrash?.app.displayName ?? "") to the Trash?",
                                isPresented: shown(\.confirmingTrash), presenting: model.confirmingTrash) { result in
                Button("Move to Trash", role: .destructive) { Task { await model.moveToTrash(result) } }
            } message: { _ in
                Text("Uptick quits it first. Its settings and caches stay behind; an uninstaller can remove them.")
            }
            .background {
                // A second dialog on the same view would replace the first.
                Color.clear.confirmationDialog("Force \(model.confirmingForceQuit?.app.displayName ?? "") to quit?",
                                               isPresented: shown(\.confirmingForceQuit), presenting: model.confirmingForceQuit) { result in
                    Button("Force Quit and Update", role: .destructive) { model.forceQuitAndUpdate(result) }
                } message: { _ in
                    Text("You will lose any unsaved changes.")
                }
            }
            .sheet(isPresented: shown(\.addingSource)) {
                if let result = model.addingSource { AddSourceSheet(result: result) }
            }
    }

    private func shown(_ path: ReferenceWritableKeyPath<AppModel, CheckResult?>) -> Binding<Bool> {
        Binding { model[keyPath: path] != nil } set: { if !$0 { model[keyPath: path] = nil } }
    }
}

/// A row on the Updates page: the app, what changes, and the button to do it.
struct AppRow: View {
    @Environment(AppModel.self) private var model
    let result: CheckResult
    let group: Group
    /// The only update there is gets the window to itself.
    var isAlone = false

    var body: some View {
        if isAlone { alone } else { row }
    }

    private var alone: some View {
        VStack(spacing: 0) {
            AppIcon(app: result.app, size: 128)
            Text(result.app.displayName).font(.largeTitle.bold()).lineLimit(1).minimumScaleFactor(0.6).padding(.top, 10)
            (progress ?? versions).font(.body.monospacedDigit()).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.8)
                .help(details).padding(.top, 4)
            if let date = result.releaseDate {
                Text("Released \(Self.ago(date))").font(.callout).foregroundStyle(.secondary).padding(.top, 2)
            }
            if let warning {
                warning.text.font(.callout).foregroundStyle(warning.color).multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true).padding(.top, 8)
            }
            action.frame(minHeight: 40).padding(.top, 18)
            reportButton.padding(.top, 8)
        }
        .buttonBorderShape(.capsule)
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
        .contextMenu { AppMenu(result: result, group: group) }
    }

    private var row: some View {
        HStack(spacing: 12) {
            AppIcon(app: result.app, size: 44)
            VStack(alignment: .leading, spacing: 3) {
                Text(result.app.displayName).font(.body.weight(.semibold)).lineLimit(1)
                ViewThatFits(in: .horizontal) {
                    if let progress {
                        progress
                    } else {
                        facts
                        versions
                        Text(verbatim: "→ ") + Text(verbatim: result.latest ?? "").foregroundStyle(.primary)
                    }
                }
                .font(.callout.monospacedDigit()).foregroundStyle(.secondary).lineLimit(1)
                .help(details)
                if let warning {
                    warning.text.font(.callout).foregroundStyle(warning.color)
                        .fixedSize(horizontal: false, vertical: true)
                }
                reportButton
                // Two long buttons do not fit beside the name.
                if isWaitingToQuit { action.padding(.top, 4) }
            }
            Spacer(minLength: 0)
            if !isWaitingToQuit { action }
            // Out of the way while the update runs, but keeping its place so nothing shifts.
            MoreButton(result: result, group: group).opacity(isWorking ? 0 : 1).disabled(isWorking)
        }
        .buttonBorderShape(.capsule)
        .contentShape(Rectangle())
        .contextMenu { AppMenu(result: result, group: group) }
    }

    private var isWorking: Bool { model.jobs[result.app.url] == .working }

    /// How far the update is, in place of the versions: "115.3 MB / 132.2 MB", "Installing…".
    private var progress: Text? {
        switch model.jobs[result.app.url] {
        case .installed(let version): return Text("Updated to \(version)")
        case .working: break
        default: return nil
        }
        func size(_ bytes: Int64) -> String { ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file) }
        switch model.stages[result.app.url] {
        case .downloading(let received, let total?): return Text(verbatim: "\(size(received)) / \(size(total))")
        case .downloading(let received, nil) where received > 0: return Text(verbatim: size(received))
        case .checking: return Text("Checking package…")
        case .installing: return Text("Installing…")
        default: return nil
        }
    }

    /// Only when the update's source led to the wrong file; trying again will not help then.
    @ViewBuilder
    private var reportButton: some View {
        if case .failed = model.jobs[result.app.url], let report = model.reports[result.app.url] {
            Button("Report a Problem…") { model.reportProblem(report) }
                .buttonStyle(.link).font(.callout)
        }
    }

    private var isWaitingToQuit: Bool { model.jobs[result.app.url] == .waitingToQuit }

    /// "1.5.2 → 1.5.3 · Released 2d ago · Opened 3mo ago"
    private var facts: Text {
        var parts = [versions]
        if showsLatest, let date = result.releaseDate { parts.append(Text("Released \(Self.ago(date))")) }
        // Only for apps unused for a month or more: a hint that the update may not be worth it.
        if let date = result.app.lastUsed, Date().timeIntervalSince(date) >= 30 * 86_400 {
            parts.append(Text("Opened \(Self.ago(date))"))
        }
        return parts.dropFirst().reduce(parts[0]) { $0 + Text(verbatim: " · ") + $1 }
    }

    private var versions: Text {
        let installed = result.app.version.isEmpty ? "–" : result.app.version
        guard showsLatest, let latest = result.latest else { return Text(verbatim: installed) }
        return Text(verbatim: "\(model.installedVersion(result.app)) → ") + Text(verbatim: latest).foregroundStyle(.primary)
    }

    /// Everything the line has no room for, on hover.
    private var details: String {
        let released = result.releaseDate.map {
            String(format: NSLocalizedString("Released %@", comment: ""), $0.formatted(date: .long, time: .shortened))
        }
        let change = showsLatest ? "\(model.installedVersion(result.app)) → \(result.latest ?? "")" : nil
        let opened = result.app.lastUsed.map { String(format: NSLocalizedString("Opened %@", comment: ""), Self.ago($0)) }
        return [change, model.sourceName(result), released, opened].compactMap { $0 }.joined(separator: "\n")
    }

    private var warning: (text: Text, color: Color)? {
        let job = model.jobs[result.app.url]
        if case .failed(let message) = job { return (Text(message), .red) }
        if job == .waitingToQuit {
            return (Text("\(result.app.displayName) is still open. The update finishes as soon as you quit it."), .orange)
        }
        if result.storeRegion != nil, showsLatest {
            return (Text("Only the US App Store lists this version. The app may have been removed from your region's store."), .orange)
        }
        if model.awaitingRelaunch.contains(result.app.url) {
            return (Text("Updated on disk. The running copy is older until you relaunch it."), .orange)
        }
        return nil
    }

    private var showsLatest: Bool { (group == .updates || group == .review) && result.latest != nil }

    /// "13h ago", "2mo ago": short, as a line holds up to three facts.
    /// French abbreviates to "-13 h", which reads as a negative number; it keeps "il y a 13 h".
    static func ago(_ date: Date) -> String {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = Locale.current.language.languageCode == .french ? .short : .abbreviated
        return formatter.localizedString(for: min(date, Date()), relativeTo: Date())
    }

    @ViewBuilder
    private var action: some View {
        switch model.jobs[result.app.url] {
        case .working:
            ProgressRing(stage: model.stages[result.app.url], size: isAlone ? 36 : 26) { model.cancel(result) }
        case .installed:
            Image(systemName: "checkmark").font((isAlone ? Font.title : .body).weight(.semibold))
                .foregroundStyle(Color.uptickGreenText)
                .frame(width: isAlone ? 36 : 26, height: isAlone ? 36 : 26)
                .accessibilityHidden(true)
        case .alreadyCurrent:
            Text("Already current").font(.callout).foregroundStyle(.secondary)
        case .openedInstaller:
            Text("Installer opened").font(.callout).foregroundStyle(.secondary)
        case .openedApp:
            Text("Update it in the app").font(.callout).foregroundStyle(.secondary)
        case .waitingToQuit:
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 6) { quitButtons }
                VStack(alignment: .leading, spacing: 6) { quitButtons }
            }
        case .failed:
            button("Retry").fixedSize()
        case nil where model.awaitingRelaunch.contains(result.app.url) && group != .updates:
            Button("Relaunch") { Task { await model.relaunch(result) } }
        case nil:
            switch group {
            case .updates:
                if result.updatesInApp {
                    button("Open App")
                        .help(result.installerApp == nil ? "Update it in the app"
                              : "The vendor’s installer won’t run over an installed copy. The app updates itself.")
                } else {
                    button(result.source == .appStore ? "Open App Store" : "Update")
                }
            case .review: button("Verify")
            case .current, .selfUpdating, .unknown, .ignored: EmptyView()
            }
        }
    }

    @ViewBuilder
    private var quitButtons: some View {
        Button("Cancel") { model.cancel(result) }.fixedSize()
        if model.refusesToQuit.contains(result.app.url) {
            Button("Force Quit and Update") { model.confirmingForceQuit = result }.fixedSize()
        } else {
            button("Quit and Update").fixedSize()
        }
    }

    @ViewBuilder
    private func button(_ title: LocalizedStringKey) -> some View {
        if group == .updates {
            Button(title) { model.start(result) }
                .buttonStyle(UpdateButtonStyle(isAlone: isAlone))
                .disabled(model.isChecking)
        } else {
            Button(title) { model.start(result) }.disabled(model.isChecking)
        }
    }
}

/// Takes the button's place while its update runs, as in the App Store: a ring that fills with the
/// download and turns while there is nothing to count. The square inside cancels.
private struct ProgressRing: View {
    let stage: InstallStage?
    let size: CGFloat
    let cancel: () -> Void
    @State private var isHovering = false

    private var fraction: Double? {
        guard case .downloading(let received, let total?) = stage, total > 0 else { return nil }
        return min(1, Double(received) / Double(total))
    }

    var body: some View {
        // Files are being swapped: too late to cancel.
        if stage == .installing {
            ring.accessibilityLabel(Text("Installing…"))
        } else {
            Button(action: cancel) {
                ring.overlay {
                    RoundedRectangle(cornerRadius: size * 0.07)
                        .fill(Color.uptickGreenText.opacity(isHovering ? 1 : 0.75))
                        .frame(width: size * 0.28, height: size * 0.28)
                }
                .contentShape(.circle)
            }
            .buttonStyle(.plain)
            .onHover { isHovering = $0 }
            .help("Cancel")
            .accessibilityLabel(Text("Cancel"))
            .accessibilityValue(fraction.map { Text($0, format: .percent.precision(.fractionLength(0))) } ?? Text(verbatim: ""))
        }
    }

    private var ring: some View {
        ZStack {
            Circle().stroke(.quaternary, lineWidth: 2.5)
            if let fraction {
                arc(fraction).rotationEffect(.degrees(-90)).animation(.linear(duration: 0.25), value: fraction)
            } else {
                TimelineView(.animation) { context in
                    arc(0.25).rotationEffect(.degrees(context.date.timeIntervalSinceReferenceDate
                        .truncatingRemainder(dividingBy: 1) * 360))
                }
            }
        }
        .padding(1.25)
        .frame(width: size, height: size)
    }

    private func arc(_ part: Double) -> some View {
        Circle().trim(from: 0, to: part).stroke(Color.uptickGreenText, style: .init(lineWidth: 2.5, lineCap: .round))
    }
}

/// Asks for an appcast URL or GitHub repository, checks it once, and saves it on this Mac.
struct AddSourceSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let result: CheckResult
    @State private var input = ""
    @State private var error: String?
    @State private var checking = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Add an Update Source for \(result.app.displayName)").font(.headline)
            TextField("Download page, appcast or GitHub repository", text: $input)
                .textFieldStyle(.roundedBorder)
                .onSubmit(save)
            // A plain String, so the example URL is not turned into a link.
            Text(NSLocalizedString("For example https://example.com/download or owner/repo. The source is used only on this Mac.", comment: ""))
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let error {
                Text(error).font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Button("Request Support") { model.requestSupport(for: result.app) }
                    .buttonStyle(.link)
                Spacer()
                if checking { ProgressView().controlSize(.small) }
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Check and Save", action: save)
                    .keyboardShortcut(.defaultAction)
                    .disabled(checking || input.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .frame(width: 340, alignment: .leading)
        .padding(20)
    }

    private func save() {
        guard !checking else { return }
        checking = true
        error = nil
        Task {
            let message = await model.addSource(input, for: result)
            checking = false
            if let message { error = message } else { dismiss() }
        }
    }
}
