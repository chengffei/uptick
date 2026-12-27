import SwiftUI
import UptickCore

/// The inventory: every app in one sortable, searchable table, whatever its state.
struct AllAppsView: View {
    enum Filter { case all, unchecked, ignored }

    @Environment(AppModel.self) private var model
    @Binding var filter: Filter
    @State private var search = ""
    @State private var selection: URL?
    @State private var order = [KeyPathComparator(\AppEntry.name, comparator: .localizedStandard)]
    @FocusState private var searching: Bool

    var body: some View {
        let entries = model.entries
        let unchecked = entries.filter(\.isUnchecked).count
        let ignored = entries.filter { $0.group == .ignored }.count
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                Picker("View", selection: $filter) {
                    Text("All \(entries.count)").tag(Filter.all)
                    Text("Can’t Check \(unchecked)").tag(Filter.unchecked)
                    Text("Ignored \(ignored)").tag(Filter.ignored)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                Spacer(minLength: 0)
                TextField("Search", text: $search)
                    .textFieldStyle(.roundedBorder)
                    .frame(minWidth: 90, maxWidth: 200)
                    .focused($searching)
                    .onExitCommand { search = "" }
                    .background {
                        Button("Search") { searching = true }.keyboardShortcut("f").opacity(0).accessibilityHidden(true)
                    }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            if let note {
                Text(note)
                    .font(.callout).foregroundStyle(.secondary)
                    // Not fixedSize: that would make the window as tall as this text at its narrowest.
                    .layoutPriority(1)
                    .padding(.horizontal, 20)
                    .padding(.bottom, 10)
            }
            table(shown(entries))
        }
    }

    private var note: LocalizedStringKey? {
        switch filter {
        case .all: nil
        case .unchecked: "Uptick can’t read the latest version of these apps. Some update themselves. If you know a source, choose Add Source… from an app’s menu."
        case .ignored: "Uptick offers no updates for these. Right-click an app to stop ignoring it."
        }
    }

    private func shown(_ entries: [AppEntry]) -> [AppEntry] {
        entries.filter { entry in
            switch filter {
            case .all: true
            case .unchecked: entry.isUnchecked
            case .ignored: entry.group == .ignored
            }
        }
        .filter { search.isEmpty || $0.matches(search) }
        .sorted(using: order)
    }

    private func table(_ rows: [AppEntry]) -> some View {
        Table(rows, selection: $selection, sortOrder: $order) {
            TableColumn("Name", value: \.name, comparator: .localizedStandard) { entry in
                HStack(spacing: 8) {
                    AppIcon(app: entry.result.app, size: 24)
                    Text(entry.name).lineLimit(1)
                }
                .padding(.vertical, 2)
            }
            .width(min: 130, ideal: 170)
            TableColumn("Version") { entry in
                Text(verbatim: entry.version).monospacedDigit().lineLimit(1).help(entry.version)
            }
            .width(min: 56, ideal: 84, max: 140)
            TableColumn("Status", value: \.status) { entry in
                Text(entry.status)
                    .lineLimit(1)
                    .foregroundStyle(entry.group == .current ? .secondary : .primary)
                    .help(entry.statusHelp ?? entry.status)
            }
            .width(min: 70, ideal: 110, max: 220)
            TableColumn("Source", value: \.source) { entry in
                Text(entry.source).foregroundStyle(.secondary).lineLimit(1).help(entry.source)
            }
            .width(min: 56, ideal: 76, max: 140)
            TableColumn("Last Opened", value: \.lastUsed) { entry in
                Text(entry.lastUsed == .distantPast ? "–" : AppRow.ago(entry.lastUsed))
                    .foregroundStyle(.secondary).lineLimit(1)
            }
            .width(min: 56, ideal: 76, max: 140)
            TableColumn(Text(verbatim: "")) { entry in
                MoreButton(result: entry.result, group: entry.group)
            }
            .width(24)
        }
        .contextMenu(forSelectionType: URL.self) { urls in
            if let entry = rows.first(where: { urls.contains($0.id) }) {
                AppMenu(result: entry.result, group: entry.group)
            }
        }
        .overlay {
            if rows.isEmpty, !search.isEmpty { ContentUnavailableView.search(text: search) }
        }
    }
}

/// One table row, with its columns as sortable text.
struct AppEntry: Identifiable {
    let result: CheckResult
    let group: Group
    let status: String
    var statusHelp: String?
    let source: String

    var id: URL { result.app.url }
    var name: String { result.app.displayName }
    var version: String { result.app.version.isEmpty ? "–" : result.app.version }
    var lastUsed: Date { result.app.lastUsed ?? .distantPast }
    var isUnchecked: Bool { group == .unknown || group == .selfUpdating }

    /// The file name too: people who know an app as "lghub" should still find Logitech G HUB.
    func matches(_ text: String) -> Bool {
        name.localizedStandardContains(text) || result.app.name.localizedStandardContains(text)
    }
}

extension AppModel {
    var entries: [AppEntry] {
        Group.allCases.flatMap { group in
            items(in: group).map { result in
                AppEntry(result: result, group: group, status: status(of: result, in: group),
                         statusHelp: result.sourceIsBehind
                            ? String(format: NSLocalizedString("The newest version its source lists is %@, older than the one installed.", comment: ""), result.latest ?? "")
                            : nil,
                         source: sourceName(result) ?? "–")
            }
        }
    }

    /// "Sparkle", or "GitHub (your source)" for a source the user added.
    func sourceName(_ result: CheckResult) -> String? {
        guard let source = result.source else { return nil }
        guard localRecipeIDs.contains(result.app.bundleID) else { return source.rawValue }
        return String(format: NSLocalizedString("%@ (your source)", comment: ""), source.rawValue)
    }

    private func status(of result: CheckResult, in group: Group) -> String {
        if case .failed(let message) = jobs[result.app.url] { return message }
        if awaitingRelaunch.contains(result.app.url), group != .ignored { return NSLocalizedString("Relaunch to Finish", comment: "") }
        switch group {
        case .updates: return NSLocalizedString("Update Available", comment: "")
        case .review: return NSLocalizedString("Needs a Look", comment: "")
        case .current: return NSLocalizedString("Up to Date", comment: "")
        case .selfUpdating: return NSLocalizedString("Updates Itself", comment: "")
        case .unknown: return NSLocalizedString(result.sourceIsBehind ? "Newer Than Source" : "Not Found", comment: "")
        case .ignored:
            guard let version = skippedVersion(result) else { return NSLocalizedString("Ignored", comment: "") }
            return String(format: NSLocalizedString("Skipping version %@", comment: ""), version)
        }
    }
}
