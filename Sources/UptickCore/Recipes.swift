import Foundation

/// How to find the latest version of one app that declares no update source of its own.
/// Recipes live in the repository as `recipes/<bundle id>.yml`; `scripts/build-recipes.py`
/// turns them into `recipes/index.json`, which Uptick downloads before each check, so a new
/// recipe reaches users without an app update.
public struct Recipe: Codable, Sendable, Equatable {
    public let id: String
    public var name: String?
    /// "owner/repo": the latest GitHub release.
    public var github: String?
    /// The repository publishes only pre-releases (AeroSpace), which `releases/latest` ignores.
    public var prerelease: Bool?
    /// A Sparkle appcast, for apps that set their feed at run time.
    public var sparkle: URL?
    /// The vendor's download page, for apps published nowhere else. Goes with `match`.
    public var page: URL?
    /// A download link that never changes and redirects to a file with the version in its name.
    /// Goes with `match`, which is tried on the address it ends at.
    public var link: URL?
    /// Regular expression for the download link on `page`. Its first group is the version.
    /// With `follow: electron` that group is an electron-updater folder to read latest-mac.yml from.
    public var match: String?
    public var follow: String?
    /// Sent with the request for `page`: "platform: pc_darwin_{arch}, app-version: 1".
    /// {arch} becomes arm64 or x64.
    public var headers: String?
    /// See `VersionRule`: the file inside the app, and the expression that finds the version in it.
    public var installed: String?
    public var installedMatch: String?
    /// Regular expression the download's file name must match, when the release has several.
    public var asset: String?
    /// Imported recipes (Installomator labels) have no bundle identifier: they match an app
    /// by file name ("Foo.app") and its signing Team ID together.
    public var app: String?
    /// In a generated recipe (`auto`): who signed the repository's app when it was looked at.
    public var team: String?
    /// Generated from a GitHub release by the weekly workflow, not written by a person.
    public var auto: Bool?
    /// Installomator labels that compute their version with shell are resolved daily on GitHub
    /// Actions into these plain values, so Uptick compares and downloads without running anything.
    public var version: String?
    public var url: URL?
    public var urlIntel: URL?
    /// "build" when the version is the app's CFBundleVersion rather than its short version.
    public var versionKey: String?
    /// The download holds this installer app (lghub_installer.app), which Uptick opens instead
    /// of putting it in place of the installed app.
    public var installer: String?

    public init(id: String, name: String? = nil, github: String? = nil, sparkle: URL? = nil, asset: String? = nil,
                app: String? = nil, team: String? = nil) {
        self.id = id
        self.name = name
        self.github = github
        self.sparkle = sparkle
        self.asset = asset
        self.app = app
        self.team = team
    }

    var versionRule: VersionRule? {
        guard let installed, let installedMatch else { return nil }
        return VersionRule(file: installed, match: installedMatch)
    }

    /// False when the installed copy is signed by someone other than the repository's app: then the
    /// repository only shares the bundle ID. Without a team ID on either side there is no telling.
    func fits(_ installedTeam: String?) -> Bool {
        guard let team, let installedTeam else { return true }
        return team == installedTeam
    }

    func headerFields(arm64: Bool) -> [String: String] {
        let pairs = (headers ?? "").split(separator: ",").compactMap { line -> (String, String)? in
            let parts = line.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard parts.count == 2 else { return nil }
            return (parts[0], parts[1].replacingOccurrences(of: "{arch}", with: arm64 ? "arm64" : "x64"))
        }
        return Dictionary(pairs, uniquingKeysWith: { _, last in last })
    }

    /// The recipe as a `.yml` file, the format of `recipes/` in the repository.
    public var yaml: String {
        var lines = ["id: \(id)"]
        if let name { lines.append("name: \(name)") }
        if let github { lines.append("github: \(github)") }
        if let sparkle { lines.append("sparkle: \(sparkle.absoluteString)") }
        if let page { lines.append("page: \(page.absoluteString)") }
        if let link { lines.append("link: \(link.absoluteString)") }
        if let match { lines.append("match: \(match)") }
        if let follow { lines.append("follow: \(follow)") }
        if let headers { lines.append("headers: \(headers)") }
        if let installed { lines.append("installed: \(installed)") }
        if let installedMatch { lines.append("installedMatch: \(installedMatch)") }
        if let asset { lines.append("asset: \(asset)") }
        if let installer { lines.append("installer: \(installer)") }
        return lines.joined(separator: "\n") + "\n"
    }

    public enum InputError: Error, LocalizedError {
        case notASource
        public var errorDescription: String? {
            NSLocalizedString("Enter a download page or appcast (https://…), or a GitHub repository (owner/repo).", comment: "")
        }
    }

    /// What a person typed as a source: a GitHub repository ("owner/repo" or its URL)
    /// or an appcast URL.
    public static func from(input: String, for app: InstalledApp) throws -> Recipe {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let slug = #"^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$"#
        if text.range(of: slug, options: .regularExpression) != nil {
            return Recipe(id: app.bundleID, name: app.name, github: text)
        }
        guard let url = URL(string: text), url.scheme == "https" || url.scheme == "http", let host = url.host else {
            throw InputError.notASource
        }
        if host == "github.com" || host == "www.github.com" {
            let parts = url.pathComponents.filter { $0 != "/" }
            guard parts.count >= 2 else { throw InputError.notASource }
            let repo = parts[1].hasSuffix(".git") ? String(parts[1].dropLast(4)) : parts[1]
            return Recipe(id: app.bundleID, name: app.name, github: "\(parts[0])/\(repo)")
        }
        return Recipe(id: app.bundleID, name: app.name, sparkle: url)
    }

    /// Reads the flat `key: value` lines of a recipe file.
    public static func parse(_ text: String) -> Recipe? {
        let fields = SimpleYAML.fields(text)
        guard let id = fields["id"], !id.isEmpty else { return nil }
        var recipe = Recipe(id: id, name: fields["name"], github: fields["github"],
                            sparkle: fields["sparkle"].flatMap(URL.init(string:)), asset: fields["asset"])
        recipe.page = fields["page"].flatMap(URL.init(string:))
        recipe.link = fields["link"].flatMap(URL.init(string:))
        recipe.match = fields["match"]
        recipe.follow = fields["follow"]
        recipe.headers = fields["headers"]
        recipe.installed = fields["installed"]
        recipe.installedMatch = fields["installedMatch"]
        recipe.installer = fields["installer"]
        return recipe
    }
}

/// Recipes a person added on this Mac. They apply only here and win over downloaded ones.
public enum LocalRecipes {
    public static var folder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Uptick/recipes")
    }

    public static func load(from folder: URL = folder) -> [Recipe] {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "yml" }.sorted { $0.path < $1.path }.compactMap {
            (try? String(contentsOf: $0, encoding: .utf8)).flatMap(Recipe.parse)
        }
    }

    public static func save(_ recipe: Recipe, to folder: URL = folder) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try recipe.yaml.write(to: folder.appendingPathComponent("\(recipe.id).yml"), atomically: true, encoding: .utf8)
    }

    public static func remove(id: String, from folder: URL = folder) {
        try? FileManager.default.removeItem(at: folder.appendingPathComponent("\(id).yml"))
    }
}

public struct RecipeIndex: Sendable {
    public let recipes: [String: Recipe]
    /// Every recipe, in the order given.
    public let all: [Recipe]
    /// Imported recipes by lowercased app file name.
    public let byAppName: [String: [Recipe]]

    public init(_ recipes: [Recipe]) {
        self.all = recipes
        let own = recipes.filter { $0.app == nil }
        self.recipes = Dictionary(own.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        self.byAppName = Dictionary(grouping: recipes.filter { $0.app != nil && $0.team != nil }) { $0.app!.lowercased() }
    }

    /// An imported recipe for this app, only when its Team ID matches the installed copy's.
    public func importedRecipe(for app: InstalledApp, teamID: (URL) -> String?) -> Recipe? {
        guard let candidates = byAppName[app.fileName.lowercased()], let team = teamID(app.url) else { return nil }
        let mine = candidates.filter { $0.team == team }
        guard mine.count > 1 else { return mine.first }
        // Several channels of one app (Firefox and Firefox ESR, OmniFocus 3 and 4): take the one on
        // the installed major version, else the newest.
        func major(_ v: String?) -> Substring? { v?.prefix { $0.isNumber } }
        if let same = mine.first(where: {
            let installed = $0.versionKey == "build" ? (app.build ?? app.version) : app.version
            return major($0.version) == major(installed)
        }) { return same }
        return mine.max { Version($0.version ?? "") < Version($1.version ?? "") }
    }

    public init(json: Data) throws {
        self.init(try JSONDecoder().decode([Recipe].self, from: json))
    }

    public func recipe(for bundleID: String) -> Recipe? { recipes[bundleID] }

    /// GitHub first; jsDelivr mirrors the same file for networks where raw.githubusercontent.com is blocked.
    static let remotes = [
        URL(string: "https://raw.githubusercontent.com/chengffei/uptick/main/recipes/index.json")!,
        URL(string: "https://cdn.jsdelivr.net/gh/chengffei/uptick@main/recipes/index.json")!
    ]

    /// The copy shipped inside Uptick.app, used when nothing could be downloaded.
    static var bundled: URL? { Bundle.main.url(forResource: "recipes", withExtension: "json") }
}

/// Reads the latest release of a GitHub repository from github.com pages, not the API,
/// which allows only 60 anonymous requests an hour.
enum GitHubRelease {
    /// The tag `releases/latest` redirects to, e.g. "v0.12.0".
    static func latestTag(from finalURL: URL) -> String? {
        let parts = finalURL.pathComponents
        guard let i = parts.firstIndex(of: "tag"), i + 1 < parts.count else { return nil }
        return parts[i + 1].removingPercentEncoding ?? parts[i + 1]
    }

    /// The newest tag in a `releases.atom` feed, pre-releases included.
    static func newestTag(inFeed xml: String) -> String? {
        guard let entry = xml.range(of: "<entry>"),
              let start = xml.range(of: "/releases/tag/", range: entry.upperBound..<xml.endIndex),
              let end = xml[start.upperBound...].firstIndex(where: { $0 == "\"" || $0 == "<" }) else { return nil }
        let tag = String(xml[start.upperBound..<end])
        return tag.removingPercentEncoding ?? tag
    }

    /// The first `<relative-time datetime=…>` on a release page: when the release was published.
    static func publishedDate(in html: String) -> Date? {
        guard let start = html.range(of: "<relative-time"),
              let attr = html.range(of: "datetime=\"", range: start.upperBound..<html.endIndex),
              let end = html.range(of: "\"", range: attr.upperBound..<html.endIndex) else { return nil }
        return ReleaseDate.iso8601(String(html[attr.upperBound..<end.lowerBound]))
    }

    /// "v1.2.3" → "1.2.3"; "release-2.0" → "2.0".
    static func version(fromTag tag: String) -> String {
        String(tag.drop { !$0.isNumber })
    }

    /// File names of the assets listed on the release's expanded_assets page.
    static func assetNames(in html: String, owner: String, repo: String, tag: String) -> [String] {
        let pattern = #"href="/[^"/]+/[^"/]+/releases/download/[^"/]+/([^"]+)""#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let range = NSRange(html.startIndex..., in: html)
        var names: [String] = []
        for match in regex.matches(in: html, range: range) {
            guard let r = Range(match.range(at: 1), in: html) else { continue }
            let name = String(html[r]).removingPercentEncoding ?? String(html[r])
            if !names.contains(name) { names.append(name) }
        }
        return names
    }

    /// The Mac download among a release's assets: a dmg or zip that is not for another
    /// system, preferring this Mac's architecture, then universal builds, then the other one.
    static func pickAsset(_ names: [String], pattern: String?, arm64: Bool) -> String? {
        let packages = names.filter { name in
            let lower = name.lowercased()
            guard lower.hasSuffix(".dmg") || lower.hasSuffix(".zip") else { return false }
            let otherSystem = ["windows", "win32", "win64", "-win-", "_win_", "linux", "android", "portable", "source"]
            return !otherSystem.contains { lower.contains($0) }
        }
        var candidates = packages
        if let pattern, let regex = try? NSRegularExpression(pattern: pattern) {
            candidates = names.filter { regex.firstMatch(in: $0, range: NSRange($0.startIndex..., in: $0)) != nil }
        }
        let armWords = ["arm64", "aarch64", "apple-silicon", "applesilicon", "m1"]
        let intelWords = ["x86_64", "x86-64", "amd64", "x64", "intel"]
        func rank(_ name: String) -> Int {
            let lower = name.lowercased()
            let isArm = armWords.contains { lower.contains($0) }
            let isIntel = intelWords.contains { lower.contains($0) }
            let archRank = (isArm && arm64) || (isIntel && !arm64) ? 0 : (!isArm && !isIntel ? 1 : 2)
            // A versioned name first (Nib-0.7.0.dmg over Nib.dmg), then zip, which needs no mounting.
            let versioned = name.contains { $0.isNumber } ? 0 : 1
            let zip = lower.hasSuffix(".zip") ? 0 : 1
            return archRank * 100 + versioned * 10 + zip
        }
        return candidates.min { rank($0) < rank($1) }
    }
}
