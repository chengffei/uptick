import SwiftUI
import UptickCore

/// What the sidebar offers.
enum Page: String, Hashable {
    case updates, all, unchecked, ignored
}

struct ContentView: View {
    @Environment(AppModel.self) private var model
    // UPTICK_SNAPSHOT_PAGE=all, unchecked or ignored opens that page for screenshots.
    @State private var page = ProcessInfo.processInfo.environment["UPTICK_SNAPSHOT_PAGE"].flatMap(Page.init) ?? .updates

    var body: some View {
        NavigationSplitView {
            Sidebar(page: $page)
                .frame(minWidth: 200)
                .navigationSplitViewColumnWidth(min: 200, ideal: 210, max: 280)
        } detail: {
            detail
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .safeAreaInset(edge: .bottom, spacing: 0) { notice }
        }
        .task {
            if model.results.isEmpty { await model.refresh() }
        }
        .modifier(AppDialogs())
    }

    @ViewBuilder
    private var detail: some View {
        if model.lastChecked == nil {
            StatusLine(centered: true)
            .navigationTitle(Text(verbatim: ""))
        } else {
            switch page {
            case .updates: UpdatesView(page: $page)
            case .all: AllAppsView(filter: .all).navigationTitle("All Apps")
            case .unchecked: AllAppsView(filter: .unchecked).navigationTitle("Can’t Check")
            case .ignored: AllAppsView(filter: .ignored).navigationTitle("Ignored")
            }
        }
    }

    /// Uptick's own news, floating at the foot of the page.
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
}

private struct Sidebar: View {
    @Environment(AppModel.self) private var model
    @Binding var page: Page

    var body: some View {
        let entries = model.entries
        List(selection: Binding<Page?> { page } set: { page = $0 ?? page }) {
            Label("Updates", systemImage: "arrow.down.circle")
                .badge(model.items(in: .updates).count)
                .tag(Page.updates)
            Section("Library") {
                Label("All Apps", systemImage: "square.grid.2x2").badge(entries.count).tag(Page.all)
                Label("Can’t Check", systemImage: "questionmark.circle")
                    .badge(entries.filter(\.isUnchecked).count).tag(Page.unchecked)
                Label("Ignored", systemImage: "bell.slash").badge(model.items(in: .ignored).count).tag(Page.ignored)
            }
        }
        .listStyle(.sidebar)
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
        } else if model.batch.count > 1 {
            Text("Updating apps…") + Text(verbatim: " \(model.batchDone.count)/\(model.batch.count)")
        } else if let date = model.lastChecked {
            Text("Last checked \(date.formatted(date: .omitted, time: .shortened))")
        }
    }
}

/// The text above, with a bar while a check or a batch of updates is running.
private struct StatusLine: View {
    @Environment(AppModel.self) private var model
    var centered = false

    private var isChecking: Bool { model.isChecking || model.lastChecked == nil }

    private var fraction: Double? {
        if isChecking {
            return model.progress.total > 0 ? Double(model.progress.done) / Double(model.progress.total) : nil
        }
        return model.batch.count > 1 ? Double(model.batchDone.count) / Double(model.batch.count) : nil
    }

    var body: some View {
        let layout = centered ? AnyLayout(VStackLayout(spacing: 12)) : AnyLayout(HStackLayout(spacing: 10))
        layout {
            if centered { indicator }
            CheckingText().monospacedDigit().foregroundStyle(.secondary).lineLimit(1)
            if !centered { indicator }
        }
        .frame(minHeight: 20)
    }

    /// A spinner while the sources load, then a bar once there is something to count.
    @ViewBuilder
    private var indicator: some View {
        if let fraction {
            ProgressView(value: fraction).tint(.uptickGreen).frame(width: centered ? 220 : 120)
        } else if isChecking {
            ProgressView().controlSize(.small)
        }
    }
}

/// The whole job of Uptick on one page: check, see what is out, update.
/// One button is always the obvious next step: Check Again when there is nothing to do,
/// Update All when there are several updates, the row's own button when there is one.
struct UpdatesView: View {
    @Environment(AppModel.self) private var model
    @Binding var page: Page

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

    var body: some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background {
                Ambient()
                    .background(Color(nsColor: .textBackgroundColor))
                    .ignoresSafeArea()
            }
            // The headline says where you are; a title above it would only repeat it.
            .navigationTitle(Text(verbatim: ""))
    }

    /// Stays in place while the list scrolls.
    private var header: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                headline.font(.largeTitle.bold()).lineLimit(1).minimumScaleFactor(0.7)
                StatusLine()
            }
            Spacer(minLength: 12)
            checkAgain.plainGlassButton()
            if model.hasInstallableUpdates, pending.count > 1 {
                Button { Task { await model.updateAll() } } label: { Text("Update All").padding(.horizontal, 6) }
                    .prominentButton()
                    .disabled(model.isChecking)
            }
        }
        .controlSize(.large)
        .padding(.horizontal, 28)
        .padding(.top, 4)
        .padding(.bottom, 14)
    }

    private var checkAgain: some View {
        Button { Task { await model.refresh() } } label: {
            Label("Check Again", systemImage: "arrow.clockwise").padding(.horizontal, 4)
        }
        .disabled(model.isChecking)
    }

    @ViewBuilder
    private var content: some View {
        if isClear {
            allClear.clearToolbar()
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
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
                    summary
                }
                .padding(.horizontal, 24)
                .padding(.top, 6)
                .padding(.bottom, 24)
            }
            .pinnedHeader { header }
        }
    }

    private func rows(_ results: [CheckResult], group: Group) -> some View {
        LazyVStack(spacing: 0) {
            ForEach(results, id: \.app.url) { result in
                AppRow(result: result, group: group)
                if result.app.url != results.last?.app.url { Divider().padding(.leading, 68) }
            }
        }
        .card()
    }

    private func section(_ title: LocalizedStringKey, note: LocalizedStringKey?,
                         @ViewBuilder rows: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.headline).padding(.horizontal, 4)
            rows()
            if let note {
                Text(note).font(.callout).foregroundStyle(.secondary).padding(.horizontal, 4)
            }
        }
    }

    /// The rest of the library in two lines, each leading to its page.
    private var summary: some View {
        VStack(spacing: 0) {
            if currentCount > 0 {
                link(upToDate, symbol: "checkmark.circle.fill", color: .uptickGreen, to: .all)
            }
            if currentCount > 0, uncheckedCount > 0 { Divider().padding(.leading, 44) }
            if uncheckedCount > 0 {
                link(cannotCheck, symbol: "questionmark.circle.fill", color: .secondary, to: .unchecked)
            }
        }
        .card()
    }

    private func link(_ text: Text, symbol: String, color: Color, to target: Page) -> some View {
        Button { page = target } label: {
            HStack(spacing: 10) {
                Image(systemName: symbol).foregroundStyle(color).frame(width: 20)
                text
                Spacer()
                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// Nothing to do: say so, instead of leaving an empty list to interpret.
    private var allClear: some View {
        VStack(spacing: 0) {
            Image(systemName: currentCount > 0 ? "checkmark.circle.fill" : "questionmark.circle.fill")
                .font(.system(size: 64))
                .symbolRenderingMode(.palette)
                .foregroundStyle(.white, currentCount > 0 ? Color.uptickGreen : Color.secondary)
                .accessibilityHidden(true)
                .padding(.bottom, 18)
            headline.font(.largeTitle.bold()).multilineTextAlignment(.center)
            StatusLine().padding(.top, 6)
            checkAgain.prominentButton().controlSize(.extraLarge).padding(.top, 22)
            if uncheckedCount > 0 {
                Button { page = .unchecked } label: { cannotCheck }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .padding(.top, 18)
            }
        }
        .padding(24)
    }

    private var headline: Text {
        switch pending.count {
        case 0: currentCount > 0 ? upToDate : Text("No apps could be checked")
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
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Uptick has updated \(AppModel.starPromptThreshold) apps for you").font(.callout.weight(.medium))
                Text("If it saves you time, a star on GitHub helps other Mac users find it.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button("No Thanks", action: dismiss).controlSize(.small)
            Button("Star on GitHub", action: star).controlSize(.small).buttonStyle(.borderedProminent)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .floatingGlass()
        .padding(16)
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
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .floatingGlass()
        .padding(16)
    }
}

struct AppIcon: View {
    let app: InstalledApp
    let size: CGFloat

    var body: some View {
        Image(nsImage: NSWorkspace.shared.icon(forFile: app.url.path))
            .resizable()
            .frame(width: size, height: size)
            .accessibilityHidden(true)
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

    var body: some View {
        HStack(spacing: 12) {
            AppIcon(app: result.app, size: 40)
            VStack(alignment: .leading, spacing: 3) {
                Text(result.app.displayName).font(.body.weight(.semibold)).lineLimit(1)
                facts.font(.callout.monospacedDigit()).foregroundStyle(.secondary).lineLimit(1)
                    .help(details)
                if let warning {
                    warning.text.font(.callout).foregroundStyle(warning.color)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 12)
            action
            MoreButton(result: result, group: group)
        }
        .buttonBorderShape(.capsule)
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .contentShape(Rectangle())
        .contextMenu { AppMenu(result: result, group: group) }
    }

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

    /// Where the version came from and the full release date, on hover.
    private var details: String {
        let released = result.releaseDate.map {
            String(format: NSLocalizedString("Released %@", comment: ""), $0.formatted(date: .long, time: .shortened))
        }
        return [model.sourceName(result), released].compactMap { $0 }.joined(separator: "\n")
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
            HStack(spacing: 8) {
                StageView(stage: model.stages[result.app.url])
                if model.stages[result.app.url] != .installing {
                    Button { model.cancel(result) } label: {
                        Image(systemName: "xmark.circle.fill")
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
                    .help("Cancel")
                }
            }
        case .installed(let version):
            Text("Updated to \(version)").font(.callout).foregroundStyle(.secondary)
        case .alreadyCurrent:
            Text("Already current").font(.callout).foregroundStyle(.secondary)
        case .openedInstaller:
            Text("Installer opened").font(.callout).foregroundStyle(.secondary)
        case .openedApp:
            Text("Update it in the app").font(.callout).foregroundStyle(.secondary)
        case .waitingToQuit:
            HStack(spacing: 6) {
                Button("Cancel") { model.cancel(result) }
                if model.refusesToQuit.contains(result.app.url) {
                    Button("Force Quit and Update") { model.confirmingForceQuit = result }
                } else {
                    button("Quit and Update")
                }
            }
            .fixedSize()
        case .failed:
            button("Retry")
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
    private func button(_ title: LocalizedStringKey) -> some View {
        if group == .updates {
            Button(title) { model.start(result) }
                .buttonStyle(UpdateButtonStyle(filled: model.items(in: .updates).count == 1))
                .disabled(model.isChecking)
        } else {
            Button(title) { model.start(result) }.disabled(model.isChecking)
        }
    }
}

/// What a row shows while its update runs: a bar with sizes while downloading,
/// then a spinner with the current step.
private struct StageView: View {
    let stage: InstallStage?

    var body: some View {
        switch stage {
        case .downloading(let received, let total?):
            VStack(alignment: .trailing, spacing: 3) {
                ProgressView(value: Double(min(received, total)), total: Double(total))
                    .progressViewStyle(.linear)
                    .frame(width: 120)
                Text(verbatim: "\(size(received)) / \(size(total))")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .fixedSize()
            }
        case .downloading(let received, nil):
            step(received > 0 ? Text(verbatim: size(received)) : nil)
        case .checking:
            step(Text("Checking package…"))
        case .installing:
            step(Text("Installing…"))
        case nil:
            step(nil)
        }
    }

    private func step(_ label: Text?) -> some View {
        HStack(spacing: 6) {
            ProgressView().controlSize(.small)
            if let label {
                label.font(.callout.monospacedDigit()).foregroundStyle(.secondary).lineLimit(1)
            }
        }
    }

    private func size(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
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
            TextField("Appcast URL or GitHub repository", text: $input)
                .textFieldStyle(.roundedBorder)
                .onSubmit(save)
            // A plain String, so the example URL is not turned into a link.
            Text(NSLocalizedString("For example https://example.com/appcast.xml or owner/repo. The source is used only on this Mac.", comment: ""))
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
        .frame(width: 440, alignment: .leading)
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
