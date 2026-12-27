import SwiftUI
import UptickCore

struct ContentView: View {
    @Environment(AppModel.self) private var model
    @AppStorage("showUpToDate") private var showCurrent = true
    // UPTICK_SNAPSHOT_EXPANDED=1 opens the two groups that start collapsed for snapshots.
    @State private var showUnknown = ProcessInfo.processInfo.environment["UPTICK_SNAPSHOT_EXPANDED"] != nil
    @State private var showSelfUpdating = ProcessInfo.processInfo.environment["UPTICK_SNAPSHOT_EXPANDED"] != nil
    @State private var showIgnored = ProcessInfo.processInfo.environment["UPTICK_SNAPSHOT_EXPANDED"] != nil

    @State private var page: Page = ProcessInfo.processInfo.environment["UPTICK_SNAPSHOT_EXPANDED"] != nil ? .all : .updates
    /// Set by "8 apps can’t be checked", so All Apps opens at those groups.
    @State private var scrollTarget: Group?

    /// Updates holds only what needs doing; All Apps is the inventory.
    enum Page { case updates, all }

    var body: some View {
        content
            .opacity(model.isChecking && !model.results.isEmpty ? 0.45 : 1)
            .animation(.easeInOut(duration: 0.2), value: model.isChecking)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(nsColor: .textBackgroundColor))
            .safeAreaInset(edge: .top, spacing: 0) {
                if model.isChecking {
                    CheckingBar(progress: model.progress)
                } else if let update = model.selfUpdate {
                    SelfUpdateBar(version: update.latest ?? "", job: model.selfUpdateJob) {
                        Task { await model.updateSelf() }
                    }
                } else if model.showStarPrompt {
                    StarPromptBar(star: model.starOnGitHub, dismiss: model.dismissStarPrompt)
                }
            }
            .toolbar {
                ToolbarItem(placement: .principal) {
                    Picker("View", selection: $page) {
                        Text("Updates").tag(Page.updates)
                        Text("All Apps").tag(Page.all)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                }
                ToolbarItem(placement: .primaryAction) {
                    if model.isChecking {
                        ProgressView().controlSize(.small).padding(.horizontal, 6)
                    } else {
                        Button {
                            Task { await model.refresh() }
                        } label: {
                            Label("Check Again", systemImage: "arrow.clockwise")
                        }
                        .help("Check Again")
                    }
                }
            }
            .task {
                if model.results.isEmpty { await model.refresh() }
            }
    }

    @ViewBuilder
    private var content: some View {
        if page == .all {
            allApps
        } else if model.lastChecked == nil {
            Color.clear
        } else if updateCount == 0, model.items(in: .review).isEmpty, waitingForRelaunch.isEmpty {
            allClear
        } else {
            updates
        }
    }

    // MARK: Updates

    private var updateCount: Int { model.items(in: .updates).count }
    private var currentCount: Int { model.items(in: .current).count }
    private var uncheckedCount: Int { model.items(in: .selfUpdating).count + model.items(in: .unknown).count }

    /// Already updated on disk, but the running copy is still the old one.
    private var waitingForRelaunch: [CheckResult] {
        (model.items(in: .current) + model.items(in: .selfUpdating) + model.items(in: .unknown))
            .filter { model.awaitingRelaunch.contains($0.app.url) }
    }

    private var updates: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    headline.font(.title.bold())
                    lastChecked.foregroundStyle(.secondary)
                }
                Spacer()
                if model.hasInstallableUpdates {
                    Button("Update All") { Task { await model.updateAll() } }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                        .tint(.uptickGreen)
                        .disabled(model.isChecking)
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 16)
            List {
                Section {
                    ForEach(model.items(in: .updates), id: \.app.url) { AppRow(result: $0, group: .updates) }
                }
                section(.review, title: "Needs a Look",
                        footer: "These versions may not compare correctly. Verify downloads the update and reads its real version; nothing is installed.")
                if !waitingForRelaunch.isEmpty {
                    Section {
                        ForEach(waitingForRelaunch, id: \.app.url) { AppRow(result: $0, group: .current) }
                    } header: {
                        header("Relaunch to Finish", count: waitingForRelaunch.count)
                    }
                }
                HStack(spacing: 16) {
                    if updateCount > 0, currentCount > 0 { upToDate.foregroundStyle(.secondary) }
                    uncheckedLink
                }
                .padding(.vertical, 8)
                .listRowSeparator(.hidden)
            }
            .listStyle(.inset(alternatesRowBackgrounds: false))
        }
    }

    /// Nothing to do: say so, instead of leaving an empty list to interpret.
    private var allClear: some View {
        VStack(spacing: 0) {
            Image(systemName: currentCount > 0 ? "checkmark.circle.fill" : "questionmark.circle.fill")
                .font(.system(size: 64))
                .symbolRenderingMode(.palette)
                .foregroundStyle(.white, currentCount > 0 ? Color.uptickGreen : Color.secondary)
                .accessibilityHidden(true)
                .padding(.bottom, 16)
            headline.font(.title.bold()).multilineTextAlignment(.center)
            lastChecked.foregroundStyle(.secondary).padding(.top, 4)
            uncheckedLink.padding(.top, 16)
        }
        .padding(20)
    }

    private var headline: Text {
        switch updateCount {
        case 0: currentCount > 0 ? upToDate : Text("No apps could be checked")
        case 1: Text("1 update available")
        case let count: Text("\(count) updates available")
        }
    }

    private var upToDate: Text {
        currentCount == 1 ? Text("1 app is up to date") : Text("\(currentCount) apps are up to date")
    }

    private var lastChecked: Text {
        guard let date = model.lastChecked else { return Text(verbatim: "") }
        return Text("Last checked \(date.formatted(date: .omitted, time: .shortened))")
    }

    @ViewBuilder
    private var uncheckedLink: some View {
        if uncheckedCount > 0 {
            Button {
                showSelfUpdating = true
                showUnknown = true
                scrollTarget = model.items(in: .selfUpdating).isEmpty ? .unknown : .selfUpdating
                page = .all
            } label: {
                uncheckedCount == 1 ? Text("1 app can’t be checked") : Text("\(uncheckedCount) apps can’t be checked")
            }
            .buttonStyle(.plain)
            .foregroundStyle(Color.uptickGreen)
        }
    }

    // MARK: All Apps

    private var allApps: some View {
        ScrollViewReader { proxy in
            List {
                collapsible(.current, title: "Up to Date", expanded: $showCurrent, note: nil)
                collapsible(.selfUpdating, title: "Updates Itself", expanded: $showSelfUpdating,
                            note: "These apps have their own updater, but publish no versions Uptick can read. Update them from inside the app.")
                collapsible(.unknown, title: "Not Found", expanded: $showUnknown,
                            note: "No public update source knows these apps. Add a source you know, or right-click to ask for one with Request Support.")
                collapsible(.ignored, title: "Ignored", expanded: $showIgnored,
                            note: "Uptick offers no updates for these. Right-click an app to stop ignoring it.")
            }
            .listStyle(.inset(alternatesRowBackgrounds: false))
            .task(id: scrollTarget) {
                guard let target = scrollTarget else { return }
                // The first scroll works from estimated row heights and stops short; by the second
                // the rows around the target are laid out.
                for _ in 0..<2 {
                    try? await Task.sleep(for: .milliseconds(60))
                    proxy.scrollTo(target, anchor: .top)
                }
                scrollTarget = nil
            }
        }
    }

    @ViewBuilder
    private func section(_ group: Group, title: LocalizedStringKey, footer: LocalizedStringKey?) -> some View {
        let items = model.items(in: group)
        if !items.isEmpty {
            Section {
                ForEach(items, id: \.app.url) { AppRow(result: $0, group: group) }
                // A row, not a section footer: the list cuts a footer off after one line.
                if let footer {
                    Text(footer).font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .listRowSeparator(.hidden)
                }
            } header: {
                header(title, count: items.count)
            }
        }
    }

    /// A one-line row that opens its group. The chevron sits in the icon column and the title in
    /// the name column; the note explaining the group only shows once it is open.
    @ViewBuilder
    private func collapsible(_ group: Group, title: LocalizedStringKey, expanded: Binding<Bool>,
                             note: LocalizedStringKey?) -> some View {
        let items = model.items(in: group)
        if !items.isEmpty {
            Button {
                withAnimation(.easeInOut(duration: 0.2)) { expanded.wrappedValue.toggle() }
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 12) {
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .rotationEffect(.degrees(expanded.wrappedValue ? 90 : 0))
                            .frame(width: 32)
                        Text(title).fontWeight(expanded.wrappedValue ? .semibold : .regular)
                        Spacer()
                        Text(verbatim: "\(items.count)").monospacedDigit().foregroundStyle(.secondary)
                    }
                    if let note, expanded.wrappedValue {
                        Text(note).font(.caption).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.leading, 44)
                    }
                }
                .padding(.vertical, 4)
                .padding(.top, expanded.wrappedValue ? 12 : 0)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(expanded.wrappedValue ? Text("Expanded") : Text("Collapsed"))
            .listRowSeparator(.hidden)
            .id(group)
            if expanded.wrappedValue {
                ForEach(items, id: \.app.url) { AppRow(result: $0, group: group) }
            }
        }
    }

    private func header(_ title: LocalizedStringKey, count: Int) -> some View {
        HStack(spacing: 6) {
            Text(title)
            Text(verbatim: "\(count)").foregroundStyle(.secondary)
        }
        .font(.headline)
    }
}

extension Color {
    /// The arrow in the icon, dark enough for white text on top.
    static let uptickGreen = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(srgbRed: 0.19, green: 0.62, blue: 0.31, alpha: 1)
            : NSColor(srgbRed: 0.14, green: 0.54, blue: 0.24, alpha: 1)
    })
}

/// Shown above the list while checking: what is happening and how far along it is.
struct CheckingBar: View {
    let progress: (done: Int, total: Int)

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(progress.done == 0 ? "Fetching update sources…" : "Checking apps…")
                    .font(.callout.weight(.medium))
                Spacer()
                if progress.total > 0 {
                    Text(verbatim: "\(progress.done) / \(progress.total)")
                        .font(.callout.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            if progress.done == 0 {
                ProgressView().progressViewStyle(.linear)
            } else {
                ProgressView(value: Double(progress.done), total: Double(max(progress.total, 1)))
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .background(.bar)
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
        .background(.bar)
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
        .background(.bar)
    }
}

struct AppRow: View {
    @Environment(AppModel.self) private var model
    let result: CheckResult
    let group: Group
    @State private var addingSource = false
    @State private var confirmingTrash = false
    @State private var confirmingForceQuit = false

    /// "Opened 8mo ago", only for apps unused for a month or more.
    private var lastOpened: Text? {
        guard let date = result.app.lastUsed, Date().timeIntervalSince(date) >= 30 * 86_400 else { return nil }
        return Text("Opened \(Self.ago(date))")
    }

    private var hasOwnSource: Bool { model.localRecipeIDs.contains(result.app.bundleID) }

    var body: some View {
        HStack(spacing: 12) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: result.app.url.path))
                .resizable()
                .frame(width: 32, height: 32)
            VStack(alignment: .leading, spacing: 2) {
                Text(result.app.name)
                    .font(.body.weight(.medium))
                    .lineLimit(1)
                if group == .ignored {
                    (model.skippedVersion(result).map { Text("Skipping version \($0)") } ?? Text("Ignored"))
                        .font(.caption).foregroundStyle(.secondary)
                } else if case .failed(let message) = model.jobs[result.app.url] {
                    Text(message).font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                } else if model.jobs[result.app.url] == .waitingToQuit {
                    Text("\(result.app.name) is still open. The update finishes as soon as you quit it.")
                        .font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                } else if result.storeRegion != nil, group == .updates || group == .review {
                    Text("Only the US App Store lists this version. The app may have been removed from your region's store.")
                        .font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                } else if model.awaitingRelaunch.contains(result.app.url) {
                    Text("Updated on disk. The running copy is older until you relaunch it.")
                        .font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                } else if let source = result.source {
                    let via = hasOwnSource ? Text("via \(source.rawValue) (your source)") : Text("via \(source.rawValue)")
                    [released, lastOpened].compactMap { $0 }.reduce(via) { $0 + Text(verbatim: " · ") + $1 }
                        .font(.caption).foregroundStyle(.secondary)
                        .help(result.releaseDate.map { Text("Released \($0.formatted(date: .long, time: .shortened))") } ?? Text(verbatim: ""))
                } else if let lastOpened {
                    lastOpened.font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 12)
            versions
            action.frame(minWidth: 96, alignment: .trailing)
        }
        .padding(.vertical, 4)
        .contextMenu {
            if group == .ignored {
                Button("Stop Ignoring") { model.stopIgnoring(result) }
            } else if model.jobs[result.app.url] == nil || model.jobs[result.app.url] == .alreadyCurrent {
                if showsLatest, let latest = result.latest {
                    Button("Skip Version \(latest)") { model.skipVersion(result) }
                }
                Button("Ignore \(result.app.name)") { model.ignore(result) }
                Divider()
            }
            if group == .unknown || group == .selfUpdating {
                Button("Add Source…") { addingSource = true }
                Button("Request Support") { model.requestSupport(for: result.app) }
            }
            if hasOwnSource {
                Button("Share Source on GitHub…") { model.shareSource(for: result) }
                Button("Remove My Source") { Task { await model.removeSource(for: result) } }
            }
            if model.jobs[result.app.url] != .working {
                Divider()
                Button("Move to Trash…") { confirmingTrash = true }
                if let uninstaller = model.uninstaller {
                    Button("Uninstall with \(uninstaller.name)…") { model.openInUninstaller(result) }
                }
            }
        }
        .confirmationDialog("Move \(result.app.name) to the Trash?", isPresented: $confirmingTrash) {
            Button("Move to Trash", role: .destructive) { Task { await model.moveToTrash(result) } }
        } message: {
            Text("Uptick quits it first. Its settings and caches stay behind; an uninstaller can remove them.")
        }
        .confirmationDialog("Force \(result.app.name) to quit?", isPresented: $confirmingForceQuit) {
            Button("Force Quit and Update", role: .destructive) { model.forceQuitAndUpdate(result) }
        } message: {
            Text("You will lose any unsaved changes.")
        }
        .sheet(isPresented: $addingSource) {
            AddSourceSheet(result: result)
        }
    }

    private var versions: some View {
        let installed = result.app.version.isEmpty ? "–" : result.app.version
        return Text(verbatim: showsLatest ? "\(model.installedVersion(result.app))  →  \(result.latest!)" : installed)
            .font(.callout.monospacedDigit())
            .foregroundStyle(.secondary)
            .lineLimit(1)
    }

    private var showsLatest: Bool { (group == .updates || group == .review) && result.latest != nil }

    /// "Released 3 days ago", on the source line, for rows offering a newer version whose source dates it.
    private var released: Text? {
        guard showsLatest, let date = result.releaseDate else { return nil }
        return Text("Released \(Self.ago(date))")
    }

    /// "13h ago", "2mo ago": the source line holds up to three facts, so keep each short.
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
                Button("Cancel") { model.cancel(result) }.controlSize(.small)
                if model.refusesToQuit.contains(result.app.url) {
                    Button("Force Quit and Update") { confirmingForceQuit = true }.controlSize(.small)
                } else {
                    button("Quit and Update")
                }
            }
        case .failed:
            button("Retry")
        case nil where model.awaitingRelaunch.contains(result.app.url) && group != .updates:
            Button("Relaunch") { Task { await model.relaunch(result) } }.controlSize(.small)
        case nil:
            switch group {
            case .updates:
                if result.updatesInApp {
                    button("Open App")
                        .help("The vendor’s installer won’t run over an installed copy. The app updates itself.")
                } else {
                    button(result.source == .appStore ? "Open App Store" : "Update")
                }
            case .review: button("Verify")
            case .current, .ignored: EmptyView()
            case .selfUpdating, .unknown:
                Button("Add Source…") { addingSource = true }
                    .buttonStyle(.borderless)
                    .controlSize(.small)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func button(_ title: LocalizedStringKey) -> some View {
        Button(title) { model.start(result) }
            .controlSize(.regular)
            .disabled(model.isChecking)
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
            Text("Add an Update Source for \(result.app.name)").font(.headline)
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
