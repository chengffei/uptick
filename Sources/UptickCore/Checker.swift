import Foundation

public enum UpdateSource: String, Sendable {
    case appStore = "App Store"
    case sparkle = "Sparkle"
    case electron = "Electron"
    case homebrew = "Homebrew"
    case github = "GitHub"
    case installomator = "Installomator"
    case steam = "Steam"
    case website = "Website"
}

public struct CheckResult: Sendable {
    public enum Status: Sendable {
        case updateAvailable
        case upToDate
        /// No source knows this app.
        case unknown
        /// No source knows this app, but it carries its own updater (Squirrel, an updater helper).
        case selfUpdating
        /// Ships with macOS and updates with it.
        case system
    }

    public let app: InstalledApp
    public internal(set) var status: Status
    public let source: UpdateSource?
    public let latest: String?
    public internal(set) var downloadURL: URL?
    /// App Store product page, for apps the App Store updates itself.
    public internal(set) var storePage: URL? = nil
    /// Set when the App Store record came from another region's store than this Mac's.
    public internal(set) var storeRegion: String? = nil
    /// Homebrew's download for the same app, tried when `downloadURL` fails
    /// (Bilibili's own feed points Macs at a Windows path that answers 404).
    public internal(set) var fallbackDownloadURL: URL? = nil
    /// What the file at `downloadURL`, or at `fallbackDownloadURL`, must hash to, if Homebrew says.
    var downloadSHA256: String? = nil
    var fallbackSHA256: String? = nil
    /// A published `shasum` file naming the download (Uptick's own releases).
    var checksumFile: URL? = nil
    /// When the latest version was published, if the source says (Homebrew does not).
    public internal(set) var releaseDate: Date? = nil
    /// Set when the download is a vendor installer app to open rather than the app itself.
    public internal(set) var installerApp: String? = nil
    /// The vendor ships only an installer, which refuses to run over an installed copy, and the
    /// app has an updater of its own (Logitech G HUB): the update happens inside the app.
    public internal(set) var updatesInApp: Bool = false
    /// False when the answer rests on data known to be shaky: an App Store record shared with the
    /// iPhone app, or installed and latest versions that disagree on the major number.
    public var confident: Bool = true

    /// A source was found, but it serves something older than what is installed, so it cannot say
    /// whether a newer version exists. See `LearnedVersions.apply`.
    public var sourceIsBehind: Bool { status == .unknown && source != nil && latest != nil }

    /// Homebrew's file for the same app, with the checksum that goes with it.
    mutating func setFallback(_ cask: Cask?) {
        fallbackDownloadURL = cask?.downloadURL
        fallbackSHA256 = cask?.sha256
    }

    /// This row once its update is in place, with the app as it now is on disk.
    public func afterInstalling(_ app: InstalledApp) -> CheckResult {
        CheckResult(app: app, status: .upToDate, source: source, latest: latest, downloadURL: downloadURL,
                    fallbackDownloadURL: fallbackDownloadURL, releaseDate: releaseDate)
    }
}

public struct Checker {
    public var session: URLSession
    public var country: String
    public var cacheDirectory: URL
    public var learned: LearnedVersions
    public var localRecipesFolder: URL = LocalRecipes.folder

    public init(session: URLSession = .shared,
                country: String = Locale.current.region?.identifier.lowercased() ?? "us",
                cacheDirectory: URL = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
                    .appendingPathComponent("Uptick"),
                learned: LearnedVersions = .load()) {
        self.session = session
        self.learned = learned
        self.country = country
        self.cacheDirectory = cacheDirectory
    }

    /// `progress` is called with (checked, total) as each app finishes, from any thread.
    public func check(_ apps: [InstalledApp], progress: (@Sendable (Int, Int) -> Void)? = nil) async -> [CheckResult] {
        async let storeVersions = appStoreVersions(for: apps.filter(\.isAppStore))
        async let casks = loadCaskIndex()
        async let recipeIndex = loadRecipes()
        let store = await storeVersions
        let index = await casks
        let recipes = await recipeIndex

        return await withTaskGroup(of: (Int, CheckResult).self) { group in
            for (i, app) in apps.enumerated() {
                group.addTask { (i, await check(app, store: store, casks: index, recipes: recipes)) }
            }
            var results = [CheckResult?](repeating: nil, count: apps.count)
            var done = 0
            for await (i, result) in group {
                results[i] = learned.apply(to: result)
                done += 1
                progress?(done, apps.count)
            }
            return results.compactMap { $0 }
        }
    }

    func check(_ app: InstalledApp, store: [String: StoreRecord], casks: CaskIndex?,
               recipes: RecipeIndex? = nil) async -> CheckResult {
        let app = app.applying(recipes?.recipe(for: app.bundleID)?.versionRule)
        if app.bundleID.hasPrefix("com.apple.") && !app.isAppStore {
            return CheckResult(app: app, status: .system, source: nil, latest: nil, downloadURL: nil)
        }
        if app.version.isEmpty {
            return CheckResult(app: app, status: .unknown, source: nil, latest: nil, downloadURL: nil)
        }
        // Setapp builds (bundle ID ends in -setapp, installed under /Applications/Setapp) are
        // updated by Setapp; the developer's own release would replace a licensed copy.
        if app.isSetapp {
            return CheckResult(app: app, status: .selfUpdating, source: nil, latest: nil, downloadURL: nil)
        }
        // Homebrew only knows the launcher's version, so it must not answer for Steam.
        if app.bundleID == SteamClient.bundleID { return await checkSteam(app) }
        if app.isAppStore, let record = store[app.bundleID] {
            // Only the desktopSoftware entity is reliable for Mac apps; the macSoftware fallback can
            // return the iPhone version of a universal purchase (百度网盘 8.9.7 vs 13.36.0).
            var result = compare(app, latest: record.version, source: .appStore, trusted: app.kind == .iosWrapper || record.desktop)
            result.storePage = record.page
            result.releaseDate = record.releaseDate
            // Found only through the US fallback: the app is missing from the local store,
            // often because it was removed there, so the App Store may refuse the update.
            if record.region != country { result.storeRegion = record.region }
            return result
        }
        // A recipe is curated for this app, so it wins over what the app declares.
        let recipe = recipes?.recipe(for: app.bundleID)
        if let recipe, recipe.auto != true, var result = await check(app, recipe: recipe) {
            result.setFallback(casks?.cask(for: app))
            return result
        }
        if let feed = app.sparkleFeed,
           let data = try? await fetch(feed),
           let item = AppcastItem.best(of: AppcastParser.parse(data), osVersion: ProcessInfo.processInfo.operatingSystemVersion) {
            let display = item.shortVersion ?? item.version ?? ""
            // Sparkle itself decides by CFBundleVersion vs sparkle:version, so do the same.
            let newer: Bool
            if let remote = item.version, let local = app.build {
                newer = Version(local) < Version(remote)
            } else {
                newer = Version(app.version) < Version(display)
            }
            var result = CheckResult(app: app, status: newer ? .updateAvailable : .upToDate,
                                     source: .sparkle, latest: display, downloadURL: item.downloadURL,
                                     confident: sameMajor(app.version, display))
            result.releaseDate = item.pubDate
            result.setFallback(casks?.cask(for: app))
            return result
        }
        if let feed = app.electronFeed, let (latest, download, date) = await electronRelease(feed) {
            var result = compare(app, latest: latest, source: .electron)
            result.downloadURL = download
            result.releaseDate = date
            result.setFallback(casks?.cask(for: app))
            return result
        }
        // A generated recipe was reviewed by nobody and any repository can claim a bundle ID, so
        // the feeds the app itself declares come first. Before Homebrew, whose match can rest on
        // the file name alone; an ID that Homebrew names gets no generated recipe.
        if let recipe, recipe.auto == true, recipe.team == nil || recipe.fits(PackageInspector.teamID(of: app.url)),
           var result = await check(app, recipe: recipe) {
            result.setFallback(casks?.cask(for: app))
            return result
        }
        if let cask = casks?.cask(for: app), let parts = CaskIndex.comparableVersions(cask.version) {
            // Any part matching the installed version or build means we already have it.
            let local = [app.version, app.build].compactMap { $0 }
            let alreadyHave = parts.contains { part in
                local.contains { Version($0) == Version(part) || Self.sameDigits($0, part) }
            }
            let newer: Bool
            if let build = app.build, Self.sameScheme(build, parts[0]) {
                // Microsoft's 16.115.3 (build 16.115.26112915): compare builds, or a 16.115.4
                // already installed would look older than the cask's 16.115.26112915.
                newer = !alreadyHave && Version(build) < Version(parts[0])
            } else {
                newer = !alreadyHave && Version(app.version) < Version(parts[0])
            }
            // A disabled cask that is not newer says nothing; let the later sources answer.
            if newer || !cask.disabled {
                var result = CheckResult(app: app, status: newer ? .updateAvailable : .upToDate,
                                         source: .homebrew, latest: parts[0], downloadURL: cask.downloadURL,
                                         confident: alreadyHave || sameMajor(app.version, parts[0]))
                result.downloadSHA256 = cask.sha256
                result.installerApp = cask.installerApp
                result.updatesInApp = cask.installerApp != nil && app.hasOwnUpdater
                return result
            }
        }
        // Imported Installomator recipes only fill gaps, after every source the app declares.
        if let recipe = recipes?.importedRecipe(for: app, teamID: PackageInspector.teamID(of:)),
           let result = await check(app, recipe: recipe) {
            return result
        }
        // A background helper no source knows ships with the tool that installed it
        // (Claude Code URL Handler); there is nothing for the user to update, so hide it.
        if app.backgroundOnly {
            return CheckResult(app: app, status: .system, source: nil, latest: nil, downloadURL: nil)
        }
        return CheckResult(app: app, status: app.hasOwnUpdater ? .selfUpdating : .unknown,
                           source: nil, latest: nil, downloadURL: nil)
    }

    private func checkSteam(_ app: InstalledApp) async -> CheckResult {
        // "6.1" means the client is not there yet: Steam fetches the newest one on first launch.
        guard app.version.count >= 10, let data = try? await fetch(SteamClient.remote),
              let latest = SteamClient.version(inManifest: String(decoding: data, as: UTF8.self)) else {
            return CheckResult(app: app, status: .selfUpdating, source: nil, latest: nil, downloadURL: nil)
        }
        var result = compare(app, latest: latest, source: .steam)
        result.confident = true  // Build times, so the whole number is the "major" version.
        result.releaseDate = TimeInterval(latest).map(Date.init(timeIntervalSince1970:))
        result.updatesInApp = true
        return result
    }

    public func check(_ app: InstalledApp, recipe: Recipe) async -> CheckResult? {
        if let version = recipe.version, let url = recipe.url {
            #if arch(arm64)
            let download = url
            #else
            let download = recipe.urlIntel ?? url
            #endif
            var result: CheckResult
            if recipe.versionKey == "build", let build = app.build {
                result = CheckResult(app: app, status: Version(build) < Version(version) ? .updateAvailable : .upToDate,
                                     source: .installomator, latest: version, downloadURL: nil,
                                     confident: sameMajor(build, version))
            } else {
                result = compare(app, latest: version, source: .installomator)
            }
            result.downloadURL = download
            result.installerApp = recipe.installer
            result.updatesInApp = recipe.installer != nil && app.hasOwnUpdater
            return result
        }
        if let feed = recipe.sparkle {
            guard let data = try? await fetch(feed),
                  let item = AppcastItem.best(of: AppcastParser.parse(data), osVersion: ProcessInfo.processInfo.operatingSystemVersion)
            else { return nil }
            let display = item.shortVersion ?? item.version ?? ""
            var result = compare(app, latest: display, source: .sparkle)
            result.downloadURL = item.downloadURL
            result.releaseDate = item.pubDate
            return result
        }
        if let match = recipe.match, recipe.page != nil || recipe.link != nil {
            return await checkWebsite(app, recipe: recipe, match: match)
        }
        guard let slug = recipe.github, case let parts = slug.split(separator: "/"), parts.count == 2 else { return nil }
        let owner = String(parts[0]), repo = String(parts[1])
        guard let (page, final) = try? await fetchWithURL(URL(string: "https://github.com/\(owner)/\(repo)/releases/latest")!) else { return nil }
        var latestTag = GitHubRelease.latestTag(from: final)
        if latestTag == nil, recipe.prerelease == true,
           let feed = try? await fetch(URL(string: "https://github.com/\(owner)/\(repo)/releases.atom")!) {
            latestTag = GitHubRelease.newestTag(inFeed: String(decoding: feed, as: UTF8.self))
        }
        guard let tag = latestTag?.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
              let html = try? await fetch(URL(string: "https://github.com/\(owner)/\(repo)/releases/expanded_assets/\(tag)")!),
              let text = String(data: html, encoding: .utf8) else { return nil }
        #if arch(arm64)
        let arm64 = true
        #else
        let arm64 = false
        #endif
        let names = GitHubRelease.assetNames(in: text, owner: owner, repo: repo, tag: tag)
        guard let asset = GitHubRelease.pickAsset(names, pattern: recipe.asset, arm64: arm64) else { return nil }
        var result = compare(app, latest: GitHubRelease.version(fromTag: tag), source: .github)
        result.releaseDate = GitHubRelease.publishedDate(in: String(decoding: page, as: UTF8.self))
            ?? GitHubRelease.publishedDate(in: text)
        let encoded = asset.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? asset
        result.downloadURL = URL(string: "https://github.com/\(owner)/\(repo)/releases/download/\(tag)/\(encoded)")
        return result
    }

    private func checkWebsite(_ app: InstalledApp, recipe: Recipe, match: String) async -> CheckResult? {
        let arm64 = MacPlatform.current.arm64
        var latest: String, download: URL?, date: Date?
        if let link = recipe.link {
            guard let file = try? await redirectTarget(link), file.scheme == "https",
                  let version = DownloadPage.groups(match, in: file.lastPathComponent).first?.group else { return nil }
            (latest, download) = (version, file)
        } else {
            guard let page = recipe.page,
                  let data = try? await fetch(page, headers: recipe.headerFields(arm64: arm64)) else { return nil }
            let text = String(decoding: data, as: UTF8.self)
            if recipe.follow == "electron" {
                guard let folder = DownloadPage.groups(match, in: text).first.flatMap({ URL(string: $0.group) }),
                      folder.scheme == "https", let release = await electronManifest(folder) else { return nil }
                (latest, download, date) = release
            } else {
                guard let found = DownloadPage.latest(in: text, page: page, match: match) else { return nil }
                (latest, download) = found
            }
        }
        var result = compare(app, latest: latest, source: .website)
        result.downloadURL = download
        result.installerApp = recipe.installer
        result.releaseDate = date
        return result
    }

    /// Where a link ends after redirects. Stops at the response headers, so a link straight to a
    /// 200 MB disk image costs nothing.
    func redirectTarget(_ url: URL) async throws -> URL {
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.setValue("Uptick", forHTTPHeaderField: "User-Agent")
        let (bytes, response) = try await session.bytes(for: request)
        bytes.task.cancel()
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode), let final = http.url else {
            throw URLError(.badServerResponse)
        }
        return final
    }

    /// Turns the address someone pasted into a recipe: an appcast, a download link that redirects to
    /// the newest file, or a page that links to it. Nil when no version could be read.
    public func workingRecipe(_ recipe: Recipe, for app: InstalledApp) async -> Recipe? {
        if await check(app, recipe: recipe) != nil { return recipe }
        guard let url = recipe.sparkle, url.scheme == "https", let final = try? await redirectTarget(url) else { return nil }
        var website = Recipe(id: recipe.id, name: recipe.name)
        if DownloadPage.packages.contains(final.pathExtension.lowercased()) {
            // A link that already names one version would never show another.
            guard final.lastPathComponent != url.lastPathComponent else { return nil }
            website.link = url
            website.match = DownloadPage.pattern(forFile: final.lastPathComponent)
        } else if let html = try? await fetch(url) {
            website.page = url
            website.match = DownloadPage.guessMatch(in: String(decoding: html, as: UTF8.self), appName: app.name,
                                                    arm64: MacPlatform.current.arm64)
        }
        guard website.match != nil, await check(app, recipe: website) != nil else { return nil }
        return website
    }

    /// Downloads the recipe index; falls back to the last copy, then the one inside the app.
    func loadRecipes() async -> RecipeIndex? {
        let downloaded = await loadDownloadedRecipes()
        let local = LocalRecipes.load(from: localRecipesFolder)
        guard !local.isEmpty else { return downloaded }
        // Local recipes first: RecipeIndex keeps the first recipe for each id.
        return RecipeIndex(local + (downloaded?.all ?? []))
    }

    func loadDownloadedRecipes() async -> RecipeIndex? {
        // UPTICK_RECIPES=path/to/index.json tests a local index before it is pushed.
        if let local = ProcessInfo.processInfo.environment["UPTICK_RECIPES"],
           let data = try? Data(contentsOf: URL(fileURLWithPath: local)) {
            return try? RecipeIndex(json: data)
        }
        let file = cacheDirectory.appendingPathComponent("recipes.json")
        for remote in RecipeIndex.remotes {
            if let data = try? await fetch(remote, timeout: 10), let index = try? RecipeIndex(json: data) {
                try? FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
                try? data.write(to: file, options: .atomic)
                return index
            }
        }
        for local in [file, RecipeIndex.bundled].compactMap({ $0 }) {
            if let data = try? Data(contentsOf: local), let index = try? RecipeIndex(json: data) { return index }
        }
        return nil
    }

    func compare(_ app: InstalledApp, latest: String, source: UpdateSource, trusted: Bool = true) -> CheckResult {
        let newer = Version(app.version) < Version(latest)
        return CheckResult(app: app, status: newer ? .updateAvailable : .upToDate,
                           source: source, latest: latest, downloadURL: nil,
                           confident: trusted && sameMajor(app.version, latest))
    }

    /// OneDrive's build 26228.1122.0003 is the cask's 26.228.1122.0003 with the dots moved.
    static func sameDigits(_ a: String, _ b: String) -> Bool {
        let da = a.filter(\.isNumber), db = b.filter(\.isNumber)
        return da.count >= 8 && da == db  // long enough that 1.2.10 vs 12.1.0 cannot collide
    }

    /// Both look like Microsoft builds: three or more parts, same count, same major, and a long
    /// build number at the end. XQuartz's build 2.8.56 must not be compared with the cask's 2.8.7.
    static func sameScheme(_ build: String, _ version: String) -> Bool {
        let a = build.split(separator: "."), b = version.split(separator: ".")
        return a.count >= 3 && a.count == b.count && a.first == b.first
            && (a.last?.count ?? 0) >= 5 && (b.last?.count ?? 0) >= 5
    }

    /// A different major number usually means two version schemes (Chromium-style app version
    /// vs marketing version, renumbered releases), not a real gap. Worth a human look either way.
    func sameMajor(_ a: String, _ b: String) -> Bool {
        Version(a).tokens.first == Version(b).tokens.first
    }

    // MARK: - Sources

    /// One batched lookup per store region; falls back to the US store for apps the local store lacks.
    struct StoreRecord: Sendable {
        let version: String
        /// Found through entity=desktopSoftware, which returns the Mac build's metadata.
        let desktop: Bool
        let page: URL?
        /// The store region the record came from.
        var region: String = ""
        var releaseDate: Date? = nil
    }

    /// Batched lookups per store region, local region first, then the US store for apps it lacks.
    /// Mac apps try entity=desktopSoftware before the broader macSoftware (same order as Latest).
    func appStoreVersions(for apps: [InstalledApp]) async -> [String: StoreRecord] {
        var found: [String: StoreRecord] = [:]
        for region in [country] + (country == "us" ? [] : ["us"]) {
            for entity in ["desktopSoftware", "macSoftware"] {
                let mac = apps.filter { $0.kind == .mac && found[$0.bundleID] == nil }.map(\.bundleID)
                guard !mac.isEmpty else { break }
                await lookup([.init(name: "bundleId", value: mac.joined(separator: ",")), .init(name: "entity", value: entity)],
                             region: region, desktop: entity == "desktopSoftware", into: &found)
            }
            let ios = apps.filter { $0.kind == .iosWrapper && found[$0.bundleID] == nil }.compactMap(\.appStoreItemID)
            if !ios.isEmpty {
                await lookup([.init(name: "id", value: ios.map(String.init).joined(separator: ","))],
                             region: region, desktop: false, into: &found)
            }
        }
        return found
    }

    private func lookup(_ query: [URLQueryItem], region: String, desktop: Bool, into found: inout [String: StoreRecord]) async {
        var components = URLComponents(string: "https://itunes.apple.com/lookup")!
        components.queryItems = query + [.init(name: "country", value: region)]
        guard let data = try? await fetch(components.url!),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let results = json["results"] as? [[String: Any]] else { return }
        for result in results {
            if let id = result["bundleId"] as? String, let version = result["version"] as? String, found[id] == nil {
                found[id] = StoreRecord(version: version, desktop: desktop,
                                        page: (result["trackViewUrl"] as? String).flatMap(URL.init(string:)),
                                        region: region,
                                        releaseDate: (result["currentVersionReleaseDate"] as? String).flatMap(ReleaseDate.iso8601))
            }
        }
    }

    func electronRelease(_ feed: ElectronFeed) async -> (version: String, download: URL?, date: Date?)? {
        switch feed {
        case .generic(let base):
            return await electronManifest(base)
        case .github(let owner, let repo):
            // electron-builder uploads latest-mac.yml as a release asset; the fixed
            // latest/download path also avoids the anonymous API limit.
            let base = URL(string: "https://github.com/\(owner)/\(repo)/releases/latest/download")!
            if let found = await electronManifest(base) { return found }
            guard let data = try? await fetch(URL(string: "https://api.github.com/repos/\(owner)/\(repo)/releases/latest")!),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let tag = json["tag_name"] as? String else { return nil }
            return (tag, nil, (json["published_at"] as? String).flatMap(ReleaseDate.iso8601))
        }
    }

    func electronManifest(_ base: URL) async -> (version: String, download: URL?, date: Date?)? {
        guard let data = try? await fetch(base.appendingPathComponent("latest-mac.yml")),
              let text = String(data: data, encoding: .utf8) else { return nil }
        let fields = SimpleYAML.fields(text)
        guard let version = fields["version"] else { return nil }
        #if arch(arm64)
        let arm64 = true
        #else
        let arm64 = false
        #endif
        let download = SimpleYAML.macDownload(text, arm64: arm64)
            .flatMap { URL(string: $0, relativeTo: base.appendingPathComponent("")) }
        return (version, download?.absoluteURL, fields["releaseDate"].flatMap(ReleaseDate.iso8601))
    }

    /// Homebrew's cask list is ~20 MB, so keep a copy for a day and fall back to a stale one offline.
    func loadCaskIndex() async -> CaskIndex? {
        let file = cacheDirectory.appendingPathComponent("cask.json")
        let age = (try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
            .map { Date().timeIntervalSince($0) } ?? .infinity
        if age > 24 * 3600, let data = try? await fetch(CaskIndex.remote, timeout: 60) {
            try? FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
            try? data.write(to: file, options: .atomic)
        }
        guard let data = try? Data(contentsOf: file) else { return nil }
        return try? CaskIndex(json: data)
    }

    /// Like `fetch`, also returning the URL after redirects.
    func fetchWithURL(_ url: URL, timeout: TimeInterval = 15) async throws -> (Data, URL) {
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.setValue("Uptick", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode), let final = http.url else {
            throw URLError(.badServerResponse)
        }
        return (data, final)
    }

    func fetch(_ url: URL, timeout: TimeInterval = 15, headers: [String: String] = [:]) async throws -> Data {
        var request = URLRequest(url: url, timeoutInterval: timeout)
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        request.setValue("Uptick", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
        }
        return data
    }
}
