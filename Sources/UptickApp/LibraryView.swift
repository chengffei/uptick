import SwiftUI
import UptickCore

/// Every app in one searchable list, whatever its state. Opened from the Updates page.
struct LibraryView: View {
    enum Order: CaseIterable {
        case name, status, source, lastOpened

        var title: LocalizedStringKey {
            switch self {
            case .name: "Name"
            case .status: "Status"
            case .source: "Source"
            case .lastOpened: "Last Opened"
            }
        }
    }

    @Environment(AppModel.self) private var model
    @Binding var filter: LibraryFilter
    let back: () -> Void
    @State private var search = ""
    @State private var order = Order.name
    @FocusState private var searching: Bool

    var body: some View {
        let rows = shown(model.entries)
        VStack(spacing: 0) {
        header(count: rows.count)
        ScrollView {
            LazyVStack(spacing: 0) {
                if let note {
                    Text(note)
                        .font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.bottom, 8)
                }
                ForEach(rows) { entry in
                    LibraryRow(entry: entry)
                    if entry.id != rows.last?.id { Divider().padding(.leading, 38) }
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 8)
        }
        .softEdges()
        .overlay {
            if rows.isEmpty, !search.isEmpty { ContentUnavailableView.search(text: search) }
        }
        }
    }

    private func header(count: Int) -> some View {
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                Button(action: back) {
                    Image(systemName: "chevron.left").fontWeight(.semibold).frame(width: 14, height: 18)
                }
                .plainGlassButton()
                .buttonBorderShape(.circle)
                .keyboardShortcut(.cancelAction)
                .help("Back")
                .accessibilityLabel(Text("Back"))
                Menu {
                    Picker("Show", selection: $filter) {
                        ForEach(LibraryFilter.allCases, id: \.self) { Text($0.title) }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                } label: {
                    Text(filter.title).font(.title3.bold())
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                Text(verbatim: "\(count)").foregroundStyle(.secondary).monospacedDigit()
                Spacer(minLength: 0)
                Menu {
                    Picker("Sort By", selection: $order) {
                        ForEach(Order.allCases, id: \.self) { Text($0.title) }
                    }
                    .pickerStyle(.inline)
                } label: {
                    Image(systemName: "arrow.up.arrow.down")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("Sort By")
                .accessibilityLabel(Text("Sort By"))
            }
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search", text: $search).textFieldStyle(.plain).focused($searching)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(.quaternary.opacity(0.6), in: .capsule)
            .background {
                Button("Search") { searching = true }
                    .keyboardShortcut("f")
                    .opacity(0)
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 2)
        .padding(.bottom, 2)
    }

    private var note: LocalizedStringKey? {
        switch filter {
        case .all: nil
        case .unchecked: "Uptick can’t read the latest version of these apps. Some update themselves. If you know a source, choose Add Source… from an app’s menu."
        case .ignored: "Uptick offers no updates for these. Right-click an app to stop ignoring it."
        }
    }

    private func shown(_ entries: [AppEntry]) -> [AppEntry] {
        let byName = entries.filter { entry in
            switch filter {
            case .all: true
            case .unchecked: entry.isUnchecked
            case .ignored: entry.group == .ignored
            }
        }
        .filter { search.isEmpty || $0.matches(search) }
        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        // Swift's sort is stable, so equal rows stay in order of name.
        return switch order {
        case .name: byName
        case .status: byName.sorted { $0.status < $1.status }
        case .source: byName.sorted { $0.source < $1.source }
        case .lastOpened: byName.sorted { $0.lastUsed > $1.lastUsed }
        }
    }
}

private struct LibraryRow: View {
    let entry: AppEntry

    private var facts: String {
        var parts = [entry.version]
        if entry.source != "–" { parts.append(entry.source) }
        if entry.lastUsed != .distantPast {
            parts.append(String(format: NSLocalizedString("Opened %@", comment: ""), AppRow.ago(entry.lastUsed)))
        }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        HStack(spacing: 10) {
            AppIcon(app: entry.result.app, size: 28)
            VStack(alignment: .leading, spacing: 1) {
                Text(entry.name).lineLimit(1)
                Text(verbatim: facts).font(.caption.monospacedDigit()).foregroundStyle(.secondary).lineLimit(1)
                    .help(facts)
            }
            Spacer(minLength: 0)
            if entry.group == .current, entry.status == NSLocalizedString("Up to Date", comment: "") {
                Image(systemName: "checkmark").font(.caption.weight(.semibold)).foregroundStyle(Color.uptickGreenText)
                    .help("Up to Date").accessibilityLabel(Text("Up to Date"))
            } else {
                Text(entry.status).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    .help(entry.statusHelp ?? entry.status)
                    .layoutPriority(1)
            }
            MoreButton(result: entry.result, group: entry.group)
        }
        .padding(.vertical, 7)
        .contentShape(Rectangle())
        .contextMenu { AppMenu(result: entry.result, group: entry.group) }
    }
}

/// One row of the list, with its facts as sortable text.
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
        // The others are proper names.
        let name = source == .website ? NSLocalizedString("Website", comment: "") : source.rawValue
        guard localRecipeIDs.contains(result.app.bundleID) else { return name }
        return String(format: NSLocalizedString("%@ (your source)", comment: ""), name)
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
