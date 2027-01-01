import XCTest
@testable import UptickCore

final class VersionTests: XCTestCase {
    func testEqualIgnoringTrailingZerosAndPrefix() {
        XCTAssertEqual(Version("2.0"), Version("2.0.0"))
        XCTAssertEqual(Version("v1.4"), Version("1.4"))
        XCTAssertEqual(Version("3"), Version("3.0"))
    }

    func testOrdering() {
        XCTAssertLessThan(Version("1.9"), Version("1.10"))
        XCTAssertLessThan(Version("1.0b2"), Version("1.0"))
        XCTAssertLessThan(Version("1.0"), Version("1.0.1"))
        XCTAssertLessThan(Version("1.0beta"), Version("1.0rc"))
        XCTAssertLessThan(Version("2024.1 (241)"), Version("2024.2"))
        XCTAssertFalse(Version("2.0") < Version("2.0.0"))
    }

    func testHugeNumbersDoNotCrash() {
        XCTAssertLessThan(Version("1.0.20240101123045999999"), Version("2"))
    }
}

final class AppcastTests: XCTestCase {
    let xml = """
    <rss xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle"><channel>
      <item><sparkle:version>120</sparkle:version><sparkle:shortVersionString>1.2</sparkle:shortVersionString>
        <enclosure url="https://x/1.2.zip"/></item>
      <item><enclosure url="https://x/1.3.zip" sparkle:version="130" sparkle:shortVersionString="1.3"/>
        <sparkle:minimumSystemVersion>14.0</sparkle:minimumSystemVersion></item>
      <item><sparkle:version>200</sparkle:version><sparkle:channel>beta</sparkle:channel></item>
      <item><sparkle:version>300</sparkle:version><sparkle:minimumSystemVersion>99.0</sparkle:minimumSystemVersion></item>
    </channel></rss>
    """

    func testParsesBothForms() {
        let items = AppcastParser.parse(Data(xml.utf8))
        XCTAssertEqual(items.count, 4)
        XCTAssertEqual(items[1].version, "130")
        XCTAssertEqual(items[1].shortVersion, "1.3")
        XCTAssertEqual(items[1].downloadURL?.absoluteString, "https://x/1.3.zip")
    }

    func testBestSkipsBetaAndUnsupportedOS() {
        let items = AppcastParser.parse(Data(xml.utf8))
        let best = AppcastItem.best(of: items, osVersion: .init(majorVersion: 15, minorVersion: 0, patchVersion: 0))
        XCTAssertEqual(best?.shortVersion, "1.3")
    }

    /// IINA lists delta patches after the full download; they must not replace it.
    func testIgnoresDeltaEnclosures() {
        let feed = """
        <rss xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle"><channel><item>
        <sparkle:version>184</sparkle:version>
        <enclosure url="https://x/IINA.v1.5.2.dmg" type="application/octet-stream"/>
        <sparkle:deltas><enclosure url="https://x/IINA184-183.delta" sparkle:deltaFrom="183"/></sparkle:deltas>
        </item></channel></rss>
        """
        let items = AppcastParser.parse(Data(feed.utf8))
        XCTAssertEqual(items.first?.downloadURL?.absoluteString, "https://x/IINA.v1.5.2.dmg")
    }
}

final class FeedTests: XCTestCase {
    func testElectronGeneric() {
        let yaml = "provider: generic\nurl: 'https://cdn.example.com/app'\nupdaterCacheDirName: x-updater\n"
        XCTAssertEqual(ElectronFeed.parse(yaml), .generic(URL(string: "https://cdn.example.com/app")!))
    }

    func testElectronEmptyURLIsIgnored() {
        XCTAssertNil(ElectronFeed.parse("provider: generic\nurl: ''\n"))
    }

    func testElectronGitHub() {
        XCTAssertEqual(ElectronFeed.parse("owner: a\nrepo: b\nprovider: github\n"), .github(owner: "a", repo: "b"))
    }

    func testMacDownloadPrefersFilesOverStalePath() {
        let yaml = """
        version: 1.20.0
        files:
          - url: bilibili-1.20.0-mac.zip
            sha512: abc
          - url: bilibili-1.20.0-arm64-mac.zip
            sha512: def
          - url: bilibili-1.20.0-arm64.dmg
        path: bilibili-v1.20.0.zip
        """
        XCTAssertEqual(SimpleYAML.macDownload(yaml, arm64: true), "bilibili-1.20.0-arm64-mac.zip")
        XCTAssertEqual(SimpleYAML.macDownload(yaml, arm64: false), "bilibili-1.20.0-mac.zip")
        XCTAssertEqual(SimpleYAML.macDownload("version: 1\npath: a.zip\n", arm64: true), "a.zip")
    }

    func testLatestMacYAMLTakesTopLevelVersion() {
        let yaml = "version: 2.3.1\nfiles:\n  - url: a.zip\n    version: 9\npath: a.zip\n"
        XCTAssertEqual(SimpleYAML.fields(yaml)["version"], "2.3.1")
    }
}

final class CaskTests: XCTestCase {
    let json = """
    [
      {"token":"foo","version":"2.0,200","url":"https://x/foo.dmg",
       "artifacts":[{"app":["Foo.app"]},{"zap":[{"trash":"~/Library/Preferences/com.foo.app.plist"}]}]},
      {"token":"foo@beta","version":"3.0b1","artifacts":[{"app":["Foo.app"]}]},
      {"token":"other-foo","version":"9.0","artifacts":[{"app":["Foo.app"]},{"uninstall":[{"quit":"com.other.foo"}]}]},
      {"token":"bar","version":"latest","artifacts":[{"app":[{"target":"Bar.app"}]}]},
      {"token":"cli","version":"1.0","artifacts":[{"binary":["cli"]}]}
    ]
    """

    func app(_ file: String, id: String) -> InstalledApp {
        InstalledApp(url: URL(fileURLWithPath: "/Applications/\(file)"), name: file, bundleID: id, version: "1.0",
                     build: nil, kind: .mac, isAppStore: false, appStoreItemID: nil, sparkleFeed: nil, electronFeed: nil)
    }

    func testLibreOfficeDownloadAndFallbackUseThisMac() async throws {
        let data = Data("""
        [{"token":"libreoffice","version":"26.8.4","url":"https://x/aarch64.dmg",
          "artifacts":[{"app":["LibreOffice.app"]}],
          "supported_platforms":["tahoe","arm64_tahoe","sequoia"],
          "variations":{"tahoe":{"url":"https://x/x86-64.dmg"},"sequoia":{"url":"https://x/older.dmg"},
                        "x86_64_linux":{"url":"https://x/linux.tar.gz"}}}]
        """.utf8)
        let office = app("LibreOffice.app", id: "org.libreoffice.script")
        let intel = try CaskIndex(json: data, platform: .init(majorVersion: 26, arm64: false))
        let apple = try CaskIndex(json: data, platform: .init(majorVersion: 26, arm64: true))
        XCTAssertEqual(apple.cask(for: office)?.downloadURL?.lastPathComponent, "aarch64.dmg")
        let checker = Checker()
        let result = await checker.check(office, store: [:], casks: intel)
        XCTAssertEqual(result.source, .homebrew)
        XCTAssertEqual(result.latest, "26.8.4")
        XCTAssertEqual(result.downloadURL?.lastPathComponent, "x86-64.dmg")

        var recipe = Recipe(id: office.bundleID)
        recipe.version = "26.8.4.1"
        recipe.url = URL(string: "https://x/mirror.dmg")
        let mirror = await checker.check(office, store: [:], casks: intel, recipes: RecipeIndex([recipe]))
        XCTAssertEqual(mirror.downloadURL, recipe.url)
        XCTAssertEqual(mirror.fallbackDownloadURL, result.downloadURL)
    }

    func testAppliesPlatformFieldsBeforeIndexing() throws {
        let data = Data("""
        [{"token":"foo","version":"3","url":"https://x/foo.dmg","artifacts":[{"app":["Foo.app"]}],
          "variations":{"arm64_sequoia":{"version":"2","disabled":true,"artifacts":[{"app":["Older.app"]}]}}}]
        """.utf8)
        let index = try CaskIndex(json: data, platform: .init(majorVersion: 15, arm64: true))
        XCTAssertNil(index.cask(for: app("Foo.app", id: "org.foo")))
        let older = try XCTUnwrap(index.cask(for: app("Older.app", id: "org.foo")))
        XCTAssertTrue(older.disabled)
        XCTAssertEqual(older.version, "2")
        XCTAssertEqual(older.downloadURL?.lastPathComponent, "foo.dmg")
    }

    func testIntelExcludesUnsupportedCasksAndKeepsUniversalDownloads() throws {
        let data = Data("""
        [{"token":"arm","version":"1","supported_platforms":["arm64_sonoma"],"artifacts":[{"app":["Arm.app"]}]},
         {"token":"arm2","version":"1","depends_on":{"arch":[{"type":"arm","bits":64}]},"artifacts":[{"app":["Arm2.app"]}]},
         {"token":"both","version":"1","url":"https://x/universal.dmg","supported_platforms":["sonoma","arm64_sonoma"],
          "artifacts":[{"app":["Both.app"]}]}]
        """.utf8)
        let index = try CaskIndex(json: data, platform: .init(majorVersion: 14, arm64: false))
        XCTAssertNil(index.cask(for: app("Arm.app", id: "org.arm")))
        XCTAssertNil(index.cask(for: app("Arm2.app", id: "org.arm2")))
        XCTAssertEqual(index.cask(for: app("Both.app", id: "org.both"))?.downloadURL?.lastPathComponent, "universal.dmg")
    }

    func testRejectsAppleSiliconOnlyAppsOnIntel() {
        let intel = MacPlatform(majorVersion: 26, arm64: false)
        let x86 = NSNumber(value: CPU_TYPE_X86_64), arm = NSNumber(value: CPU_TYPE_ARM64)
        XCTAssertFalse(Installer.supportsMac([arm], on: intel))
        XCTAssertTrue(Installer.supportsMac([x86], on: intel))
        XCTAssertTrue(Installer.supportsMac([x86, arm], on: intel))
        XCTAssertTrue(Installer.supportsMac([arm], on: .init(majorVersion: 26, arm64: true)))
    }

    func testMajorJumpIsTrustedOnceHistoryMatches() {
        func result(_ installed: String, _ latest: String, source: UpdateSource = .sparkle) -> CheckResult {
            let app = InstalledApp(url: URL(fileURLWithPath: "/Applications/Muse.app"), name: "Muse", bundleID: "com.x",
                                   version: installed, build: nil, kind: .mac, isAppStore: false, appStoreItemID: nil,
                                   sparkleFeed: nil, electronFeed: nil)
            return CheckResult(app: app, status: Version(installed) < Version(latest) ? .updateAvailable : .upToDate,
                               source: source, latest: latest, downloadURL: nil, confident: false)
        }
        // Nothing inspected yet: ask.
        XCTAssertFalse(LearnedVersions().apply(to: result("18.2", "20.1")).confident)

        var muse = LearnedVersions()
        muse.record(bundleID: "com.x", advertised: "17.2", contains: .init(version: "17.2", build: "1"))
        muse.record(bundleID: "com.x", advertised: "18.2", contains: .init(version: "18.2", build: "2"))
        let trusted = muse.apply(to: result("18.2", "20.1"))
        XCTAssertTrue(trusted.confident)
        XCTAssertEqual(trusted.status, .updateAvailable)
        // A source behind the installed copy, and the App Store's shared iPhone records, still ask.
        XCTAssertFalse(muse.apply(to: result("20.1", "18.3")).confident)
        XCTAssertFalse(muse.apply(to: result("18.2", "20.1", source: .appStore)).confident)

        // One mismatch (Lark: the source says 8.3, the package 147.0) and the numbers cannot be compared.
        muse.record(bundleID: "com.x", advertised: "8.3", contains: .init(version: "147.0", build: "3"))
        XCTAssertFalse(muse.apply(to: result("18.2", "20.1")).confident)
    }

    func testInstalledUpdateLeavesUpdates() {
        func muse(_ version: String) -> InstalledApp {
            InstalledApp(url: URL(fileURLWithPath: "/Applications/Muse.app"), name: "Muse", bundleID: "com.x", version: version,
                         build: nil, kind: .mac, isAppStore: false, appStoreItemID: nil, sparkleFeed: nil, electronFeed: nil)
        }
        let row = CheckResult(app: muse("18.2"), status: .updateAvailable, source: .sparkle, latest: "20.1", downloadURL: nil, confident: false)
        let done = row.afterInstalling(muse("20.1"))
        XCTAssertEqual(done.status, .upToDate)
        XCTAssertTrue(done.confident)
        XCTAssertEqual(done.app.version, "20.1")
        XCTAssertEqual(done.source, .sparkle)
    }

    func testSelfUpdateTellsCurrentFromFailed() {
        let uptick = app("Uptick.app", id: "com.chengffei.uptick")
        guard case .current = SelfUpdate.outcome(app: uptick, latest: uptick.version) else { return XCTFail("not current") }
        guard case .failed = SelfUpdate.outcome(app: uptick, latest: nil) else { return XCTFail("not failed") }
        guard case .available(let update) = SelfUpdate.outcome(app: uptick, latest: "99.0") else { return XCTFail("no update") }
        XCTAssertEqual(update.latest, "99.0")
        XCTAssertEqual(update.downloadURL?.path, "/chengffei/uptick/releases/download/v99.0/Uptick.zip")
    }

    func testPrefersBundleIDMention() throws {
        let index = try CaskIndex(json: Data(json.utf8))
        XCTAssertEqual(index.cask(for: app("Foo.app", id: "com.other.foo"))?.token, "other-foo")
    }

    func testWholeBundleIDBeatsLongerOne() throws {
        let wps = """
        [{"token":"wpsoffice","version":"12.1.30313,0024.31300027","artifacts":[{"uninstall":[{"quit":"com.kingsoft.wpsoffice.mac.global"}]},{"app":["wpsoffice.app"]}]},
         {"token":"wpsoffice-cn","version":"12.1.30313","artifacts":[{"app":["wpsoffice.app"]},{"zap":[{"trash":["~/Library/Application Scripts/com.kingsoft.wpsoffice.mac","~/Library/Preferences/com.kingsoft.wpsoffice.mac.plist"]}]}]}]
        """
        let index = try CaskIndex(json: Data(wps.utf8))
        XCTAssertEqual(index.cask(for: app("wpsoffice.app", id: "com.kingsoft.wpsoffice.mac"))?.token, "wpsoffice-cn")
        XCTAssertEqual(index.cask(for: app("wpsoffice.app", id: "com.kingsoft.wpsoffice.mac.global"))?.token, "wpsoffice")
    }

    func testPlainCaskAmongThoseNamingTheID() throws {
        let qb = """
        [{"token":"c0re100-qbittorrent","version":"5.1","artifacts":[{"app":["qBittorrent.app"]},{"zap":[{"trash":"~/Library/Preferences/org.qbittorrent.qBittorrent.plist"}]}]},
         {"token":"qbittorrent","version":"5.2","artifacts":[{"app":["qBittorrent.app"]},{"zap":[{"trash":"~/Library/Preferences/org.qbittorrent.qBittorrent.plist"}]}]}]
        """
        let index = try CaskIndex(json: Data(qb.utf8))
        XCTAssertEqual(index.cask(for: app("qBittorrent.app", id: "org.qbittorrent.qBittorrent"))?.token, "qbittorrent")
    }

    func testFallsBackToPlainToken() throws {
        let index = try CaskIndex(json: Data(json.utf8))
        XCTAssertEqual(index.cask(for: app("Foo.app", id: "com.unrelated"))?.token, "foo")
    }

    func testTargetNameAndLatest() throws {
        let index = try CaskIndex(json: Data(json.utf8))
        XCTAssertEqual(index.cask(for: app("Bar.app", id: "x"))?.token, "bar")
        XCTAssertNil(CaskIndex.comparableVersions("latest"))
        XCTAssertEqual(CaskIndex.comparableVersions("2.0,200"), ["2.0", "200"])
    }
}

final class LearnedTests: XCTestCase {
    func result(version: String, build: String?, latest: String) -> CheckResult {
        let app = InstalledApp(url: URL(fileURLWithPath: "/Applications/Lark.app"), name: "Lark", bundleID: "com.lark",
                               version: version, build: build, kind: .mac, isAppStore: false, appStoreItemID: nil,
                               sparkleFeed: nil, electronFeed: nil)
        return CheckResult(app: app, status: .upToDate, source: .homebrew, latest: latest, downloadURL: nil, confident: false)
    }

    func testLearnedVersionOverridesSchemeMismatch() {
        var learned = LearnedVersions()
        learned.record(bundleID: "com.lark", advertised: "8.3.14", contains: .init(version: "147.0.7727.160", build: nil))
        let fixed = learned.apply(to: result(version: "147.0.7727.149", build: nil, latest: "8.3.14"))
        XCTAssertEqual(fixed.status, .updateAvailable)
        XCTAssertTrue(fixed.confident)
    }

    func testSameVersionComparesBuild() {
        var learned = LearnedVersions()
        learned.record(bundleID: "com.lark", advertised: "8.3.14", contains: .init(version: "2.0", build: "120"))
        XCTAssertEqual(learned.apply(to: result(version: "2.0", build: "120", latest: "8.3.14")).status, .upToDate)
        XCTAssertEqual(learned.apply(to: result(version: "2.0", build: "110", latest: "8.3.14")).status, .updateAvailable)
    }

    func testStaleSourceBecomesUnknown() {
        var learned = LearnedVersions()
        learned.record(bundleID: "com.lark", advertised: "3.7.1", contains: .init(version: "3.7.1", build: nil))
        XCTAssertEqual(learned.apply(to: result(version: "4.8.10", build: nil, latest: "3.7.1")).status, .unknown)
    }

    func testInstalledBuildShowsAdvertisedVersion() {
        // WeChat calls build 270690 and 270691 both 4.2.1.
        var learned = LearnedVersions()
        learned.record(bundleID: "com.lark", advertised: "4.2.1.98", contains: .init(version: "4.2.1", build: "270690"))
        XCTAssertEqual(learned.advertisedVersion(of: result(version: "4.2.1", build: "270690", latest: "4.2.1.99").app), "4.2.1.98")
        XCTAssertNil(learned.advertisedVersion(of: result(version: "4.2.1", build: "270691", latest: "4.2.1.99").app))
        // Lark's 8.3.14 for 147.x is another scheme, not a longer form of the same version.
        learned.record(bundleID: "com.lark", advertised: "8.3.14", contains: .init(version: "147.0", build: "1"))
        XCTAssertNil(learned.advertisedVersion(of: result(version: "147.0", build: "1", latest: "8.3.14").app))
    }

    func testUnknownAdvertisedVersionLeftAlone() {
        let learned = LearnedVersions()
        XCTAssertFalse(learned.apply(to: result(version: "1", build: nil, latest: "2")).confident)
    }
}

final class DisabledCaskTests: XCTestCase {
    func testDisabledCaskNeverSaysUpToDate() async throws {
        let json = """
        [{"token":"old","version":"2.0","disabled":true,"url":"https://example.com/old.dmg","artifacts":[{"app":["Old.app"]}]},
         {"token":"both","version":"1.0","disabled":true,"artifacts":[{"app":["Both.app"]}]},
         {"token":"both-new","version":"3.0","disabled":false,"artifacts":[{"app":["Both.app"]}]}]
        """
        let index = try CaskIndex(json: Data(json.utf8))
        let checker = Checker(cacheDirectory: FileManager.default.temporaryDirectory, learned: LearnedVersions())
        func status(_ name: String, _ version: String) async -> CheckResult.Status {
            let app = InstalledApp(url: URL(fileURLWithPath: "/Applications/\(name).app"), name: name, bundleID: "x.\(name)", version: version,
                                   build: nil, kind: .mac, isAppStore: false, appStoreItemID: nil, sparkleFeed: nil, electronFeed: nil)
            return await checker.check(app, store: [:], casks: index).status
        }
        let same = await status("Old", "2.0"), older = await status("Old", "1.5"), maintained = await status("Both", "3.0")
        XCTAssertEqual(same, .unknown)
        XCTAssertEqual(older, .updateAvailable)
        XCTAssertEqual(maintained, .upToDate)
    }
}

final class InstallerCaskTests: XCTestCase {
    /// Logitech's casks run a vendor installer and list no app; they match by the IDs they quit.
    func testInstallerOnlyCask() async throws {
        let json = """
        [{"token":"logitech-g-hub","version":"2026.8.1032159","url":"https://example.com/lghub_installer.zip","artifacts":[
          {"uninstall":[{"quit":["com.logi.ghub","com.logi.ghub.agent"],"delete":"/Applications/lghub.app"}]},
          {"installer":[{"script":{"executable":"lghub_installer.app/Contents/MacOS/lghub_installer","sudo":true}}]}]},
         {"token":"logitune","version":"3.15.96","url":"https://example.com/LogiTuneInstaller.dmg","artifacts":[
          {"uninstall":[{"delete":["/Applications/LogiTune.app"]}]},{"installer":[{"manual":"LogiTuneInstaller.app"}]}]}]
        """
        let index = try CaskIndex(json: Data(json.utf8))
        func app(_ file: String, _ id: String, _ version: String, updater: Bool) -> InstalledApp {
            InstalledApp(url: URL(fileURLWithPath: "/Applications/\(file)"), name: file, bundleID: id, version: version, build: version,
                         kind: .mac, isAppStore: false, appStoreItemID: nil, sparkleFeed: nil, electronFeed: nil, hasOwnUpdater: updater)
        }
        let checker = Checker(cacheDirectory: FileManager.default.temporaryDirectory, learned: LearnedVersions())
        let hub = await checker.check(app("lghub.app", "com.logi.ghub", "2026.7.992920", updater: true), store: [:], casks: index)
        XCTAssertEqual(hub.status, .updateAvailable)
        XCTAssertEqual(hub.installerApp, "lghub_installer.app")
        XCTAssertTrue(hub.updatesInApp)
        let tune = await checker.check(app("LogiTune.app", "com.logitech.logitune", "3.15.96", updater: false), store: [:], casks: index)
        XCTAssertEqual(tune.status, .upToDate)
        XCTAssertEqual(tune.installerApp, "LogiTuneInstaller.app")
        XCTAssertFalse(tune.updatesInApp)
    }
}

final class FormatTests: XCTestCase {
    func testZipMagic() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("uptick-test.zip")
        try Data([0x50, 0x4B, 0x03, 0x04, 0, 0]).write(to: file)
        XCTAssertEqual(try PackageInspector.format(of: file), "zip")
    }
}

final class RecipeTests: XCTestCase {
    func testParsesRecipe() {
        let r = Recipe.parse("id: com.follow.clash\nname: FlClash\ngithub: chen08209/FlClash\nasset: -macos-.*\\.dmg$\n")
        XCTAssertEqual(r, Recipe(id: "com.follow.clash", name: "FlClash", github: "chen08209/FlClash", asset: "-macos-.*\\.dmg$"))
    }

    func testTagAndVersion() {
        XCTAssertEqual(GitHubRelease.latestTag(from: URL(string: "https://github.com/a/b/releases/tag/v0.12.0")!), "v0.12.0")
        XCTAssertNil(GitHubRelease.latestTag(from: URL(string: "https://github.com/a/b/releases")!))
        XCTAssertEqual(GitHubRelease.version(fromTag: "v1.2.3"), "1.2.3")
        XCTAssertEqual(GitHubRelease.version(fromTag: "release-2.0"), "2.0")
    }

    func testAssetNames() {
        let html = #"<a href="/o/r/releases/download/v1/App-1.0.dmg">x</a><a href="/o/r/releases/download/v1/App%20Two.zip">"#
        XCTAssertEqual(GitHubRelease.assetNames(in: html, owner: "o", repo: "r", tag: "v1"), ["App-1.0.dmg", "App Two.zip"])
    }

    func testNewestTagInFeed() {
        let feed = """
        <feed><link href="https://github.com/o/r/releases.atom"/><entry><id>tag:github.com,2008:Repository/1/v0.20.0-Beta</id>
        <link rel="alternate" type="text/html" href="https://github.com/o/r/releases/tag/v0.20.0-Beta"/></entry>
        <entry><link href="https://github.com/o/r/releases/tag/v0.19.0"/></entry></feed>
        """
        XCTAssertEqual(GitHubRelease.newestTag(inFeed: feed), "v0.20.0-Beta")
        XCTAssertNil(GitHubRelease.newestTag(inFeed: "<feed></feed>"))
    }

    func testPicksMacAssetForArchitecture() {
        let flclash = ["FlClash-0.9.5-android-arm64.apk", "FlClash-0.9.5-linux-arm64.deb", "FlClash-0.9.5-macos-amd64.dmg",
                       "FlClash-0.9.5-macos-arm64.dmg", "FlClash-0.9.5-windows-arm64-portable.zip"]
        XCTAssertEqual(GitHubRelease.pickAsset(flclash, pattern: nil, arm64: true), "FlClash-0.9.5-macos-arm64.dmg")
        XCTAssertEqual(GitHubRelease.pickAsset(flclash, pattern: nil, arm64: false), "FlClash-0.9.5-macos-amd64.dmg")
        XCTAssertEqual(GitHubRelease.pickAsset(["Nib.dmg", "Nib-0.7.0.dmg"], pattern: nil, arm64: true), "Nib-0.7.0.dmg")
        XCTAssertEqual(GitHubRelease.pickAsset(["Rill-0.9.0.dmg", "Rill-0.9.0.zip", "Rill.zip", "Rill.sha256"], pattern: nil, arm64: true),
                       "Rill-0.9.0.zip")
        XCTAssertEqual(GitHubRelease.pickAsset(["Uptick-0.3.1.dmg", "Uptick-0.3.1.zip", "Uptick.zip"],
                                               pattern: "^Uptick-[0-9.]+\\.dmg$", arm64: true), "Uptick-0.3.1.dmg")
        XCTAssertNil(GitHubRelease.pickAsset(["tool-linux.tar.gz", "tool.exe"], pattern: nil, arm64: true))
    }
}

final class ImportedRecipeTests: XCTestCase {
    func testImportedRecipeNeedsMatchingTeam() {
        let index = RecipeIndex([
            Recipe(id: "com.a.own", github: "a/own"),
            Recipe(id: "installomator/hancock", github: "JeremyAgost/Hancock", app: "Hancock.app", team: "SWD2B88S58")
        ])
        XCTAssertEqual(index.recipe(for: "com.a.own")?.github, "a/own")
        XCTAssertNil(index.recipe(for: "installomator/hancock"))
        let app = InstalledApp(url: URL(fileURLWithPath: "/Applications/Hancock.app"), name: "Hancock", bundleID: "x",
                               version: "1.2", build: nil, kind: .mac, isAppStore: false, appStoreItemID: nil,
                               sparkleFeed: nil, electronFeed: nil)
        XCTAssertEqual(index.importedRecipe(for: app, teamID: { _ in "SWD2B88S58" })?.github, "JeremyAgost/Hancock")
        XCTAssertNil(index.importedRecipe(for: app, teamID: { _ in "OTHERTEAM1" }))
        XCTAssertNil(index.importedRecipe(for: app, teamID: { _ in nil }))
    }
}

final class LocalRecipeTests: XCTestCase {
    let app = InstalledApp(url: URL(fileURLWithPath: "/Applications/Foo.app"), name: "Foo", bundleID: "com.example.foo",
                           version: "1.0", build: nil, kind: .mac, isAppStore: false, appStoreItemID: nil,
                           sparkleFeed: nil, electronFeed: nil)

    func testInputForms() throws {
        XCTAssertEqual(try Recipe.from(input: " owner/repo ", for: app).github, "owner/repo")
        XCTAssertEqual(try Recipe.from(input: "https://github.com/owner/repo.git", for: app).github, "owner/repo")
        XCTAssertEqual(try Recipe.from(input: "https://github.com/owner/repo/releases", for: app).github, "owner/repo")
        XCTAssertEqual(try Recipe.from(input: "https://example.com/appcast.xml", for: app).sparkle?.absoluteString,
                       "https://example.com/appcast.xml")
        XCTAssertThrowsError(try Recipe.from(input: "not a source", for: app))
        XCTAssertThrowsError(try Recipe.from(input: "https://github.com/owner", for: app))
        XCTAssertEqual(try Recipe.from(input: "owner/repo", for: app).id, "com.example.foo")
    }

    func testSaveLoadRemoveRoundTrip() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("uptick-recipes-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let recipe = Recipe(id: "com.example.foo", name: "Foo", sparkle: URL(string: "https://example.com/appcast.xml"))
        try LocalRecipes.save(recipe, to: folder)
        XCTAssertEqual(LocalRecipes.load(from: folder), [recipe])
        LocalRecipes.remove(id: "com.example.foo", from: folder)
        XCTAssertEqual(LocalRecipes.load(from: folder), [])
    }

    func testLocalRecipeWinsOverDownloaded() {
        let local = Recipe(id: "com.example.foo", github: "me/fork")
        let downloaded = Recipe(id: "com.example.foo", github: "upstream/foo")
        XCTAssertEqual(RecipeIndex([local, downloaded]).recipe(for: "com.example.foo")?.github, "me/fork")
    }
}

final class ReleaseDateTests: XCTestCase {
    func testFormats() {
        let expected = Date(timeIntervalSince1970: 1_796_786_032) // 2026-12-09T03:13:52Z
        XCTAssertEqual(ReleaseDate.iso8601("2026-12-09T03:13:52Z"), expected)
        XCTAssertEqual(ReleaseDate.iso8601("2026-12-09T03:13:52.000Z"), expected)
        XCTAssertEqual(ReleaseDate.rfc822("Wed, 09 Dec 2026 03:13:52 +0000"), expected)
        XCTAssertEqual(ReleaseDate.rfc822("Wed, 9 Dec 2026 11:13:52 +0800"), expected)
        XCTAssertEqual(ReleaseDate.rfc822("Wed, 09 Dec 2026 03:13:52 GMT"), expected)
        XCTAssertEqual(ReleaseDate.rfc822("2026-12-09 03:13:52"), expected)
        XCTAssertNil(ReleaseDate.rfc822("soon"))
    }

    func testAppcastPubDateAndGitHubPage() {
        let feed = """
        <rss xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle"><channel>
        <pubDate>Mon, 01 Jan 2024 00:00:00 +0000</pubDate>
        <item><pubDate>Wed, 09 Dec 2026 03:13:52 +0000</pubDate><sparkle:version>2</sparkle:version></item>
        </channel></rss>
        """
        XCTAssertEqual(AppcastParser.parse(Data(feed.utf8)).first?.pubDate, Date(timeIntervalSince1970: 1_796_786_032))
        let html = #"<span>released this <relative-time class="no-wrap" prefix="" datetime="2026-12-09T03:13:52Z">Dec 9</relative-time>"#
        XCTAssertEqual(GitHubRelease.publishedDate(in: html), Date(timeIntervalSince1970: 1_796_786_032))
    }
}

final class PackageCaskTests: XCTestCase {
    func testMatchesPkgCaskByReceiptID() throws {
        let json = """
        [{"token":"bluestacks","version":"5.21.795.7549,af66","url":"https://x/BlueStacksInstaller.pkg",
          "artifacts":[{"uninstall":[{"pkgutil":["com.now.gg.BlueStacks","com.now.gg.BlueStacksAirMIM"]}]},
                       {"pkg":["BlueStacksInstaller.pkg"]}]}]
        """
        let index = try CaskIndex(json: Data(json.utf8))
        let app = InstalledApp(url: URL(fileURLWithPath: "/Applications/BlueStacks.app"), name: "BlueStacks",
                               bundleID: "com.now.gg.BlueStacks", version: "5.21.790", build: nil, kind: .mac,
                               isAppStore: false, appStoreItemID: nil, sparkleFeed: nil, electronFeed: nil)
        XCTAssertEqual(index.cask(for: app)?.token, "bluestacks")
    }
}

/// Benchmark: GUI apps Homebrew ships as .pkg, among its 500 most installed casks, with the
/// identities their real packages carry. Installed at the cask's version, each must be up to
/// date (no false update); installed at 0.1, each must show an update (coverage).
final class PkgBenchmarkTests: XCTestCase {
    struct Fixture: Decodable { let cask, file, bundleID, version, build: String }

    func testPkgAppsMatchWithoutFalseUpdates() async throws {
        let folder = Bundle.module.url(forResource: "Fixtures", withExtension: nil)!
        let index = try CaskIndex(json: Data(contentsOf: folder.appendingPathComponent("pkg-casks.json")))
        let fixtures = try JSONDecoder().decode([Fixture].self, from: Data(contentsOf: folder.appendingPathComponent("pkg-apps.json")))
        let checker = Checker(cacheDirectory: FileManager.default.temporaryDirectory, learned: LearnedVersions())
        var missed: [String] = [], falseUpdates: [String] = [], noUpdate: [String] = []
        for f in fixtures {
            func app(_ version: String, _ build: String) -> InstalledApp {
                InstalledApp(url: URL(fileURLWithPath: "/Applications/\(f.file)"), name: String(f.file.dropLast(4)),
                             bundleID: f.bundleID, version: version, build: build, kind: .mac, isAppStore: false,
                             appStoreItemID: nil, sparkleFeed: nil, electronFeed: nil)
            }
            guard index.cask(for: app(f.version, f.build))?.token == f.cask else {
                missed.append("\(f.cask) -> \(index.cask(for: app(f.version, f.build))?.token ?? "none")"); continue
            }
            let current = await checker.check(app(f.version, f.build), store: [:], casks: index)
            if current.status != .upToDate || !current.confident { falseUpdates.append("\(f.cask) \(current.status) \(current.latest ?? "")") }
            let old = await checker.check(app("0.1", "0.1"), store: [:], casks: index)
            if old.status != .updateAvailable { noUpdate.append(f.cask) }
        }
        print("pkg benchmark: \(fixtures.count - missed.count)/\(fixtures.count) matched")
        XCTAssertEqual(missed, [])
        XCTAssertEqual(falseUpdates, [])
        XCTAssertEqual(noUpdate, [])
    }

    /// Installed 16.115.4 (newer than the cask's build) must not read as older.
    func testMicrosoftBuildScheme() async throws {
        let folder = Bundle.module.url(forResource: "Fixtures", withExtension: nil)!
        let index = try CaskIndex(json: Data(contentsOf: folder.appendingPathComponent("pkg-casks.json")))
        let checker = Checker(cacheDirectory: FileManager.default.temporaryDirectory, learned: LearnedVersions())
        let word = InstalledApp(url: URL(fileURLWithPath: "/Applications/Microsoft Word.app"), name: "Microsoft Word",
                                bundleID: "com.microsoft.Word", version: "16.115.4", build: "16.115.26120310",
                                kind: .mac, isAppStore: false, appStoreItemID: nil, sparkleFeed: nil, electronFeed: nil)
        let result = await checker.check(word, store: [:], casks: index)
        XCTAssertEqual(result.status, .upToDate)
        // XQuartz 2.8.5 (build 2.8.56) is older than the cask's 2.8.7 even though 56 > 7.
        let xquartz = InstalledApp(url: URL(fileURLWithPath: "/Applications/Utilities/XQuartz.app"), name: "XQuartz",
                                   bundleID: "org.xquartz.X11", version: "2.8.5", build: "2.8.56",
                                   kind: .mac, isAppStore: false, appStoreItemID: nil, sparkleFeed: nil, electronFeed: nil)
        let old = await checker.check(xquartz, store: [:], casks: index)
        XCTAssertEqual(old.status, .updateAvailable)
    }
}

final class ResolvedRecipeTests: XCTestCase {
    func app(_ version: String, build: String? = nil) -> InstalledApp {
        InstalledApp(url: URL(fileURLWithPath: "/Applications/Foo.app"), name: "Foo", bundleID: "com.example.foo",
                     version: version, build: build, kind: .mac, isAppStore: false, appStoreItemID: nil,
                     sparkleFeed: nil, electronFeed: nil)
    }

    func testResolvedVersionNeedsNoNetwork() async throws {
        let json = #"[{"id":"installomator/foo","app":"Foo.app","team":"ABCDE12345","version":"2.1","url":"https://x/foo-arm.dmg","urlIntel":"https://x/foo-intel.dmg","kind":"dmg"}]"#
        let recipe = try RecipeIndex(json: Data(json.utf8)).all[0]
        let checker = Checker(cacheDirectory: FileManager.default.temporaryDirectory, learned: LearnedVersions())
        let old = await checker.check(app("2.0"), recipe: recipe)
        XCTAssertEqual(old?.status, .updateAvailable)
        XCTAssertEqual(old?.source, .installomator)
        #if arch(arm64)
        XCTAssertEqual(old?.downloadURL?.absoluteString, "https://x/foo-arm.dmg")
        #endif
        let current = await checker.check(app("2.1"), recipe: recipe)
        XCTAssertEqual(current?.status, .upToDate)
    }

    /// Firefox and Firefox ESR, OmniFocus 3 and 4: same app name and team, picked by installed major.
    func testChannelFollowsInstalledMajor() throws {
        let json = #"""
        [{"id":"installomator/omnifocus3","app":"OmniFocus.app","team":"34YW5XSRB7","version":"3.15.8","url":"https://x/3.dmg"},
         {"id":"installomator/omnifocus4","app":"OmniFocus.app","team":"34YW5XSRB7","version":"4.10.2","url":"https://x/4.dmg"}]
        """#
        let index = try RecipeIndex(json: Data(json.utf8))
        func pick(_ version: String) -> String? {
            let app = InstalledApp(url: URL(fileURLWithPath: "/Applications/OmniFocus.app"), name: "OmniFocus",
                                   bundleID: "com.omnigroup.OmniFocus", version: version, build: nil, kind: .mac,
                                   isAppStore: false, appStoreItemID: nil, sparkleFeed: nil, electronFeed: nil)
            return index.importedRecipe(for: app, teamID: { _ in "34YW5XSRB7" })?.id
        }
        XCTAssertEqual(pick("3.15.2"), "installomator/omnifocus3")
        XCTAssertEqual(pick("4.9"), "installomator/omnifocus4")
        XCTAssertEqual(pick("2.0"), "installomator/omnifocus4")
    }

    /// Zoom's label reports CFBundleVersion (7.2.5.90525), not "7.2.5 (90525)".
    func testBuildVersionKey() async {
        let recipe = Recipe(id: "installomator/zoom", app: "zoom.us.app", team: "BJ4HAAB9B3")
        var r = recipe; r.version = "7.2.5.90525"; r.url = URL(string: "https://x/zoom.pkg"); r.versionKey = "build"
        let checker = Checker(cacheDirectory: FileManager.default.temporaryDirectory, learned: LearnedVersions())
        let current = await checker.check(app("7.2.5 (90525)", build: "7.2.5.90525"), recipe: r)
        XCTAssertEqual(current?.status, .upToDate)
        let old = await checker.check(app("7.2.4 (88000)", build: "7.2.4.88000"), recipe: r)
        XCTAssertEqual(old?.status, .updateAvailable)
        XCTAssertNil(old?.installerApp)
        r.installer = "lghub_installer.app"
        let viaInstaller = await checker.check(app("7.2.4 (88000)", build: "7.2.4.88000"), recipe: r)
        XCTAssertEqual(viaInstaller?.installerApp, "lghub_installer.app")
        XCTAssertEqual(viaInstaller?.updatesInApp, false)
        // G HUB carries lghub_updater.app; Logitech's installer refuses an installed copy.
        var selfUpdating = app("7.2.4 (88000)", build: "7.2.4.88000"); selfUpdating.hasOwnUpdater = true
        let inApp = await checker.check(selfUpdating, recipe: r)
        XCTAssertEqual(inApp?.updatesInApp, true)
        XCTAssertEqual(inApp?.status, .updateAvailable)
    }

    func testPackageInsideZipIsHandedOver() throws {
        let fm = FileManager.default
        let work = fm.temporaryDirectory.appendingPathComponent("uptick-test-\(UUID().uuidString)")
        let src = work.appendingPathComponent("src")
        try fm.createDirectory(at: src, withIntermediateDirectories: true)
        try Data("not really a pkg".utf8).write(to: src.appendingPathComponent("Foo Installer.pkg"))
        let zip = work.appendingPathComponent("download/foo.zip")
        try fm.createDirectory(at: zip.deletingLastPathComponent(), withIntermediateDirectories: true)
        try PackageInspector.run("/usr/bin/ditto", ["-c", "-k", src.path, zip.path])
        defer { try? fm.removeItem(at: work) }
        XCTAssertThrowsError(try PackageInspector.prepare(zip)) { error in
            guard case InspectError.innerPackage(let pkg) = error else { return XCTFail("\(error)") }
            XCTAssertEqual(pkg.lastPathComponent, "Foo Installer.pkg")
            XCTAssertTrue(fm.fileExists(atPath: pkg.path))
            try? fm.removeItem(at: pkg.deletingLastPathComponent())
        }
    }
}

final class SetappTests: XCTestCase {
    func testSetappBuildsUpdateThemselves() async {
        let app = InstalledApp(url: URL(fileURLWithPath: "/Applications/Setapp/Looq.app"), name: "Looq",
                               bundleID: "com.parcse.looq-setapp", version: "2.0.3", build: nil, kind: .mac,
                               isAppStore: false, appStoreItemID: nil, sparkleFeed: nil, electronFeed: nil)
        XCTAssertTrue(app.isSetapp)
        let checker = Checker(cacheDirectory: FileManager.default.temporaryDirectory, learned: LearnedVersions())
        let result = await checker.check(app, store: [:], casks: nil)
        XCTAssertEqual(result.status, .selfUpdating)
    }
}

final class IgnoreListTests: XCTestCase {
    func result(_ id: String, latest: String?, status: CheckResult.Status = .updateAvailable) -> CheckResult {
        let app = InstalledApp(url: URL(fileURLWithPath: "/Applications/\(id).app"), name: id, bundleID: id,
                               version: "1.0", build: nil, kind: .mac, isAppStore: false, appStoreItemID: nil,
                               sparkleFeed: nil, electronFeed: nil)
        return CheckResult(app: app, status: status, source: .homebrew, latest: latest, downloadURL: nil)
    }

    func testSkippedVersionHidesOnlyThatVersion() {
        var list = IgnoreList()
        list.skip("2.0", of: "a")
        XCTAssertTrue(list.hides(result("a", latest: "2.0")))
        XCTAssertFalse(list.hides(result("a", latest: "2.1")))
        XCTAssertFalse(list.hides(result("b", latest: "2.0")))
        // Once the app is on 2.0 the skip says nothing about it.
        XCTAssertFalse(list.hides(result("a", latest: "2.0", status: .upToDate)))
    }

    func testIgnoredAppHidesEverythingUntilStopped() {
        var list = IgnoreList()
        list.skip("2.0", of: "a")
        list.ignore("a")
        XCTAssertTrue(list.hides(result("a", latest: "3.0")))
        XCTAssertTrue(list.hides(result("a", latest: nil, status: .unknown)))
        list.stopIgnoring("a")
        XCTAssertFalse(list.hides(result("a", latest: "2.0")))
    }

    func testSavesAndLoads() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + "/ignored.json")
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        var list = IgnoreList()
        list.ignore("a")
        list.skip("2.0", of: "b")
        try list.save(to: file)
        XCTAssertEqual(IgnoreList.load(from: file), list)
    }
}

final class BackgroundCheckTests: XCTestCase {
    func result(_ id: String, latest: String?, status: CheckResult.Status = .updateAvailable,
                confident: Bool = true) -> CheckResult {
        let app = InstalledApp(url: URL(fileURLWithPath: "/Applications/\(id).app"), name: id, bundleID: id,
                               version: "1.0", build: nil, kind: .mac, isAppStore: false, appStoreItemID: nil,
                               sparkleFeed: nil, electronFeed: nil)
        return CheckResult(app: app, status: status, source: .homebrew, latest: latest, downloadURL: nil, confident: confident)
    }

    func testFirstRunAnnouncesEveryConfirmedUpdate() {
        let results = [result("a", latest: "2.0"), result("b", latest: "3.0"),
                       result("c", latest: "1.0", status: .upToDate), result("d", latest: nil, status: .unknown),
                       // Needs review: the window does not count it as an update either.
                       result("e", latest: "9.0", confident: false)]
        let notice = BackgroundCheck.notice(for: results, ignored: IgnoreList(), notified: NotifiedUpdates())
        XCTAssertEqual(notice, UpdateNotice(names: ["a", "b"], newCount: 2))
    }

    func testSameSetOfVersionsIsNotAnnouncedTwice() {
        let results = [result("a", latest: "2.0"), result("b", latest: "3.0")]
        var notified = NotifiedUpdates()
        notified.record(BackgroundCheck.pending(in: results, ignored: IgnoreList()))
        XCTAssertNil(BackgroundCheck.notice(for: results, ignored: IgnoreList(), notified: notified))
        // Fewer updates than before (one was installed) is nothing new.
        XCTAssertNil(BackgroundCheck.notice(for: [results[0]], ignored: IgnoreList(), notified: notified))
    }

    func testNewVersionOrNewAppAnnouncesAgainWithNewOnesFirst() {
        var notified = NotifiedUpdates()
        notified.record([result("a", latest: "2.0"), result("b", latest: "3.0")])
        // b moved on to 3.1, c is new, a is still waiting on the version already announced.
        let results = [result("a", latest: "2.0"), result("b", latest: "3.1"), result("c", latest: "5.0")]
        let notice = BackgroundCheck.notice(for: results, ignored: IgnoreList(), notified: notified)
        XCTAssertEqual(notice, UpdateNotice(names: ["b", "c", "a"], newCount: 2))
    }

    func testIgnoredAppsAndSkippedVersionsNeverCount() {
        var ignored = IgnoreList()
        ignored.ignore("a")
        ignored.skip("3.0", of: "b")
        let results = [result("a", latest: "2.0"), result("b", latest: "3.0")]
        XCTAssertNil(BackgroundCheck.notice(for: results, ignored: ignored, notified: NotifiedUpdates()))
        XCTAssertTrue(BackgroundCheck.pending(in: results, ignored: ignored).isEmpty)
        // The version after a skipped one is offered again; an ignored app stays quiet.
        let later = [result("a", latest: "2.1"), result("b", latest: "3.1")]
        XCTAssertEqual(BackgroundCheck.notice(for: later, ignored: ignored, notified: NotifiedUpdates()),
                       UpdateNotice(names: ["b"], newCount: 1))
    }

    func testUptickItselfIsLeftOut() {
        let results = [result("com.chengffei.uptick", latest: "2.0"), result("a", latest: "2.0")]
        let notice = BackgroundCheck.notice(for: results, ignored: IgnoreList(), notified: NotifiedUpdates(),
                                            ownBundleID: "com.chengffei.uptick")
        XCTAssertEqual(notice?.names, ["a"])
    }

    func testAnnouncedVersionSurvivesADayWithoutItsSource() {
        var notified = NotifiedUpdates()
        notified.record([result("a", latest: "2.0")])
        // The source failed today, so nothing is pending and nothing is recorded.
        notified.record(BackgroundCheck.pending(in: [result("a", latest: nil, status: .unknown)], ignored: IgnoreList()))
        XCTAssertNil(BackgroundCheck.notice(for: [result("a", latest: "2.0")], ignored: IgnoreList(), notified: notified))
    }

    func testNotifiedSavesAndLoads() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + "/notified.json")
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        XCTAssertEqual(NotifiedUpdates.load(from: file), NotifiedUpdates())
        var notified = NotifiedUpdates()
        notified.record([result("a", latest: "2.0")])
        try notified.save(to: file)
        XCTAssertEqual(NotifiedUpdates.load(from: file), notified)
        XCTAssertEqual(NotifiedUpdates.load(from: file).versions, ["a": "2.0"])
    }

    func testWeeklyRunsOnTheSeventhCalendarDay() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        func date(_ day: Int, _ hour: Int) -> Date {
            calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour))!
        }
        XCTAssertFalse(BackgroundCheck.isDue(.off, last: nil, now: date(1, 10), calendar: calendar))
        XCTAssertTrue(BackgroundCheck.isDue(.daily, last: date(1, 10), now: date(1, 11), calendar: calendar))
        XCTAssertTrue(BackgroundCheck.isDue(.weekly, last: nil, now: date(1, 10), calendar: calendar))
        // The last run was late in the day (the Mac was asleep at 10:00).
        XCTAssertFalse(BackgroundCheck.isDue(.weekly, last: date(1, 21), now: date(7, 10), calendar: calendar))
        XCTAssertTrue(BackgroundCheck.isDue(.weekly, last: date(1, 21), now: date(8, 10), calendar: calendar))
    }

    func testSourceBehindInstalledIsToldApartFromNoSource() {
        func result(_ status: CheckResult.Status, source: UpdateSource?, latest: String?) -> CheckResult {
            let app = InstalledApp(url: URL(fileURLWithPath: "/Applications/A.app"), name: "A", bundleID: "a", version: "5.4.3",
                                   build: nil, kind: .mac, isAppStore: false, appStoreItemID: nil, sparkleFeed: nil, electronFeed: nil)
            return CheckResult(app: app, status: status, source: source, latest: latest, downloadURL: nil)
        }
        XCTAssertTrue(result(.unknown, source: .sparkle, latest: "5.4.2").sourceIsBehind)
        XCTAssertFalse(result(.unknown, source: nil, latest: nil).sourceIsBehind)
        XCTAssertFalse(result(.upToDate, source: .sparkle, latest: "5.4.3").sourceIsBehind)
    }

    func testDisplayNameHasNoExtensionAndFallsBackToFileName() {
        XCTAssertEqual(finderName(URL(fileURLWithPath: "/nowhere/Some Tool.app")), "Some Tool")
        let app = InstalledApp(url: URL(fileURLWithPath: "/nowhere/lghub.app"), name: "lghub", bundleID: "a", version: "1",
                               build: nil, kind: .mac, isAppStore: false, appStoreItemID: nil, sparkleFeed: nil, electronFeed: nil)
        XCTAssertEqual(app.displayName, "lghub")
    }

    func testSteamClientVersionComesFromNewestInstalledManifest() throws {
        let manifest = { (v: String) in "\"osx\"\n{\n\t\"version\"\t\t\"\(v)\"\n\t\"ostype\"\t\t\"macos1015\"\n}" }
        XCTAssertEqual(SteamClient.version(inManifest: manifest("1797911173")), "1797911173")
        XCTAssertNil(SteamClient.version(inManifest: "<html></html>"))

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        XCTAssertNil(SteamClient.installedVersion(in: folder))
        for (name, version) in [("a.manifest", "1781041600"), ("b.manifest", "1788652215"), ("b", "1797911173")] {
            try manifest(version).write(to: folder.appendingPathComponent(name), atomically: true, encoding: .utf8)
        }
        // "b" is downloaded but not applied, so it does not count.
        XCTAssertEqual(SteamClient.installedVersion(in: folder), "1788652215")
    }
}

final class VersionRuleTests: XCTestCase {
    /// A Lark whose Info.plist holds the Chromium version, as the real one does.
    func fakeLark(_ release: String) throws -> URL {
        let app = FileManager.default.temporaryDirectory.appendingPathComponent("uptick-test-\(UUID().uuidString)/Lark.app")
        let resources = app.appendingPathComponent("Contents/Frameworks/Lark Framework.framework/Versions/Current/Resources")
        try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
        try Data(#"{"appId":1161,"appVersion":"\#(release)"}"#.utf8).write(to: resources.appendingPathComponent("manifest.json"))
        let info: NSDictionary = ["CFBundleIdentifier": "com.electron.lark", "CFBundleShortVersionString": "147.0.7727.149",
                                  "CFBundleVersion": "7727.149"]
        try info.write(to: app.appendingPathComponent("Contents/Info.plist"))
        return app
    }

    let rule = VersionRule(file: "Contents/Frameworks/*.framework/Versions/Current/Resources/manifest.json",
                           match: #""appVersion":\s*"([0-9.]+)""#)

    func testReadsTheVersionInsideTheApp() throws {
        let app = try fakeLark("8.12.7")
        defer { try? FileManager.default.removeItem(at: app.deletingLastPathComponent()) }
        XCTAssertEqual(AppScanner.read(app)?.version, "147.0.7727.149")
        XCTAssertEqual(AppScanner.read(app, rule: rule)?.version, "8.12.7")
        let missing = VersionRule(file: "Contents/none.json", match: "(1)")
        XCTAssertEqual(AppScanner.read(app, rule: missing)?.version, "147.0.7727.149")
        XCTAssertNil(VersionRule(file: "../x", match: "(1)").version(in: app))
        // The installer must see the same number, or it would take 8.12.8 for not newer.
        let package = PreparedPackage(app: app, info: try PackageInspector.read(app), work: app, mount: nil)
        package.apply(rule)
        XCTAssertEqual(package.info.version, "8.12.7")
        XCTAssertTrue(Installer.isInstalled(package.info, at: app, rule: rule))
    }

    func testEntriesLearnedBeforeTheRuleAreIgnored() throws {
        let url = try fakeLark("8.12.7")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let app = try XCTUnwrap(AppScanner.read(url, rule: rule))
        var learned = LearnedVersions()
        learned.record(bundleID: app.bundleID, advertised: "8.12.8", contains: .init(version: "147.0.7727.149", build: "7727.149"))
        let result = learned.apply(to: CheckResult(app: app, status: .updateAvailable, source: .homebrew, latest: "8.12.8", downloadURL: nil))
        XCTAssertEqual(result.status, .updateAvailable)
    }
}

final class DownloadPageTests: XCTestCase {
    func testPicksTheNewestLink() throws {
        let recipe = try XCTUnwrap(Recipe.parse("id: a.b\npage: https://x.com/d.html\nmatch: /app/mac_v([0-9.]+)\\.dmg\n"))
        XCTAssertEqual(Recipe.parse(recipe.yaml), recipe)
        let html = #"<a href="/app/win_v2.0.40.exe"><a href="/app/mac_v2.0.9.dmg"><a href="/app/mac_v2.0.30.dmg">"#
        let found = DownloadPage.latest(in: html, page: recipe.page!, match: recipe.match!)
        XCTAssertEqual(found?.version, "2.0.30")
        XCTAssertEqual(found?.url.absoluteString, "https://x.com/app/mac_v2.0.30.dmg")
        XCTAssertNil(DownloadPage.latest(in: "<p>gone</p>", page: recipe.page!, match: recipe.match!))
    }

    func testPatternsSurviveTheNextRelease() throws {
        let pairs = [
            ("QuarkMac_V7.7.0.1113_mac_(Build2657224).dmg", "QuarkMac_V7.8.1.20_mac_(Build2700001).dmg", "7.8.1.20"),
            ("5bfb9-6.7.9.23-b0d92.dmg", "77a01-6.8.0.1-c44e1.dmg", "6.8.0.1"),
            ("Foo-1.2-arm64.dmg", "Foo-1.3-arm64.dmg", "1.3")
        ]
        for (old, new, version) in pairs {
            let pattern = try XCTUnwrap(DownloadPage.pattern(forFile: old))
            XCTAssertEqual(DownloadPage.groups(pattern, in: new).first?.group, version, pattern)
        }
        let arm = try XCTUnwrap(DownloadPage.pattern(forFile: "Foo-1.2-arm64.dmg"))
        XCTAssertTrue(DownloadPage.groups(arm, in: "Foo-1.3-x64.dmg").isEmpty)
        XCTAssertNil(DownloadPage.pattern(forFile: "Foo.dmg"))
    }

    func testGuessesTheMacDownloadOnAPage() throws {
        let html = #"<a href="https://x.com/foo_win_2.0.zip"><a href="/dl/Foo-2.1-x64.dmg"><a href="/dl/Foo-2.1-arm64.dmg"><a href="/a.zip">"#
        for (arm64, file) in [(true, "Foo-2.1-arm64.dmg"), (false, "Foo-2.1-x64.dmg")] {
            let match = try XCTUnwrap(DownloadPage.guessMatch(in: html, appName: "Foo", arm64: arm64))
            let found = DownloadPage.latest(in: html, page: URL(string: "https://x.com/")!, match: match)
            XCTAssertEqual(found?.version, "2.1")
            XCTAssertEqual(found?.url.absoluteString, "https://x.com/dl/\(file)")
        }
        XCTAssertNil(DownloadPage.guessMatch(in: #"<a href="foo-2.1.exe"><a href="foo-2.1.zip">"#, appName: "Foo", arm64: true))
    }

    func testHeaders() {
        let recipe = Recipe.parse("id: a.b\nheaders: \"platform: pc_darwin_{arch}, app-version: 1\"\n")
        XCTAssertEqual(recipe?.headerFields(arm64: true), ["platform": "pc_darwin_arm64", "app-version": "1"])
        XCTAssertEqual(recipe?.headerFields(arm64: false)["platform"], "pc_darwin_x64")
    }
}

/// Quark's download link leads to an online installer, not to the app.
final class InstallerRecipeTests: XCTestCase {
    override func setUp() { URLProtocol.registerClass(StubProtocol.self) }
    override func tearDown() { URLProtocol.unregisterClass(StubProtocol.self) }

    func testAWrittenRecipeCanNameAnInstaller() async throws {
        let recipe = try XCTUnwrap(Recipe.parse("""
            id: com.quark.desktop
            link: https://stub.test/Quark_V7.7.8_mini.dmg
            match: Quark_V([0-9.]+)_
            installer: Quark.app
            """))
        XCTAssertEqual(Recipe.parse(recipe.yaml), recipe)
        StubProtocol.files = ["/Quark_V7.7.8_mini.dmg": Data()]
        let app = InstalledApp(url: URL(fileURLWithPath: "/nowhere/Quark.app"), name: "Quark", bundleID: "com.quark.desktop",
                               version: "7.7.0", build: nil, kind: .mac, isAppStore: false, appStoreItemID: nil,
                               sparkleFeed: nil, electronFeed: nil)
        let result = await Checker().check(app, recipe: recipe)
        XCTAssertEqual(result?.status, .updateAvailable)
        XCTAssertEqual(result?.latest, "7.7.8")
        XCTAssertEqual(result?.installerApp, "Quark.app")
    }

    func testRecognizesAnInstallerNobodyDeclared() {
        func check(_ file: String, _ id: String, declared: String? = nil, guess: Bool = true) -> Bool {
            Installer.isVendorInstaller(file, bundleID: id, for: "com.quark.desktop", declared: declared, guess: guess)
        }
        XCTAssertTrue(check("Quark.app", "com.quark.macinstaller"))
        XCTAssertTrue(check("Install Quark Installer.app", "com.quark.setup"))
        // Another app by the same developer, its uninstaller, and the app itself.
        XCTAssertFalse(check("Quark Notes.app", "com.quark.notes"))
        XCTAssertFalse(check("Quark Uninstaller.app", "com.quark.uninstaller"))
        XCTAssertFalse(check("Quark Installer.app", "com.quark.desktop"))
        // While the source itself is in doubt, only an installer it names is opened.
        XCTAssertFalse(check("Quark.app", "com.quark.macinstaller", guess: false))
        XCTAssertTrue(check("Setup.app", "com.quark.setup", declared: "Setup.app", guess: false))
    }

    func testAnInstallerFromAnotherDeveloperIsNotOpened() async throws {
        let fm = FileManager.default
        let work = fm.temporaryDirectory.appendingPathComponent("uptick-test-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: work) }
        let contents = work.appendingPathComponent("Foo Installer.app/Contents")
        try fm.createDirectory(at: contents, withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: [
            "CFBundleIdentifier": "com.foo.installer", "CFBundleName": "Foo Installer",
            "CFBundleShortVersionString": "2.0", "CFBundlePackageType": "APPL"
        ], format: .xml, options: 0).write(to: contents.appendingPathComponent("Info.plist"))
        let zip = work.appendingPathComponent("foo.zip")
        try PackageInspector.run("/usr/bin/ditto", ["-c", "-k", "--keepParent", contents.deletingLastPathComponent().path, zip.path])
        StubProtocol.files = ["/foo.zip": try Data(contentsOf: zip)]
        // Neither copy has a team ID, so nothing shows that they share a developer.
        let app = InstalledApp(url: URL(fileURLWithPath: "/nowhere/Foo.app"), name: "Foo", bundleID: "com.foo.app",
                               version: "1.0", build: nil, kind: .mac, isAppStore: false, appStoreItemID: nil,
                               sparkleFeed: nil, electronFeed: nil)
        let result = CheckResult(app: app, status: .updateAvailable, source: .website, latest: "2.0",
                                 downloadURL: URL(string: "https://stub.test/foo.zip"))
        do {
            _ = try await Installer.prepare(result)
            XCTFail("an unsigned installer must not be opened")
        } catch InstallError.differentDeveloper(nil) {
        } catch { XCTFail("\(error)") }
    }
}

final class UpdateReportTests: XCTestCase {
    private func report(_ error: Error) -> UpdateReport? {
        let app = InstalledApp(url: URL(fileURLWithPath: "/Applications/Foo.app"), name: "Foo", bundleID: "com.foo.app",
                               version: "1.0", build: nil, kind: .mac, isAppStore: false, appStoreItemID: nil,
                               sparkleFeed: nil, electronFeed: nil)
        return UpdateReport(CheckResult(app: app, status: .updateAvailable, source: .website, latest: "2.0",
                                        downloadURL: URL(string: "https://me:pw@foo.com/foo.dmg?token=secret#x")), error: error)
    }

    func testNamesTheAppAndWhatWasFound() throws {
        let report = try XCTUnwrap(report(InstallError.wrongApp("com.foo.setup")))
        XCTAssertEqual(report.title, "Wrong download: Foo")
        for part in ["com.foo.setup", "com.foo.app", "1.0 → 2.0", "Download: https://foo.com/foo.dmg"] {
            XCTAssertTrue(report.body.contains(part), part)
        }
        for secret in ["secret", "pw", "me:", "/Applications"] { XCTAssertFalse(report.body.contains(secret), secret) }
    }

    func testOnlyForAWrongDownload() {
        XCTAssertNotNil(report(InstallError.differentDeveloper(nil)))
        XCTAssertNotNil(report(InspectError.noApp))
        XCTAssertNil(report(InstallError.notPermitted))
        XCTAssertNil(report(InspectError.httpStatus(503)))
        XCTAssertNil(report(URLError(.notConnectedToInternet)))
    }
}

final class PackageSignatureTests: XCTestCase {
    private let signed = """
        Package "Example.pkg":
           Status: signed by a developer certificate issued by Apple for distribution
           Notarization: trusted by the Apple notary service
           Certificate Chain:
            1. Developer ID Installer: Example Inc (ABCDE12345)
               Expires: 2030-01-01 00:00:00 +0000
            2. Developer ID Certification Authority
            3. Apple Root CA
        """

    func testReadsTheSignerOfASignedPackage() {
        XCTAssertEqual(PackageInspector.packageSignature(status: 0, output: signed),
                       .init(isSigned: true, teamID: "ABCDE12345"))
    }

    func testUnsignedOrUntrustedPackageIsNotSigned() {
        let unsigned = "Package \"x.pkg\":\n   Status: no signature\n"
        XCTAssertEqual(PackageInspector.packageSignature(status: 1, output: unsigned), .init(isSigned: false, teamID: nil))
        XCTAssertEqual(PackageInspector.packageSignature(status: 0, output: unsigned), .init(isSigned: false, teamID: nil))
        // A chain pkgutil does not trust exits non-zero even though it names a team.
        XCTAssertEqual(PackageInspector.packageSignature(status: 1, output: signed), .init(isSigned: false, teamID: nil))
    }

    func testPackageMustComeFromTheInstalledAppsDeveloper() {
        let good = PackageInspector.PackageSignature(isSigned: true, teamID: "ABCDE12345")
        XCTAssertNil(Installer.packageProblem(good, installedTeam: "ABCDE12345"))
        XCTAssertNil(Installer.packageProblem(good, installedTeam: nil))
        guard case .differentDeveloper("ABCDE12345")? = Installer.packageProblem(good, installedTeam: "ZZZZZ99999") else {
            return XCTFail("another developer's package must be refused")
        }
        guard case .invalidSignature? = Installer.packageProblem(.init(isSigned: false, teamID: nil), installedTeam: nil) else {
            return XCTFail("an unsigned package must be refused")
        }
    }

    func testTeamRequirementOnlyTakesAPlainTeamID() {
        XCTAssertEqual(Installer.teamRequirement("ABCDE12345"),
                       "anchor apple generic and (certificate leaf[subject.OU] = \"ABCDE12345\""
                       + " or certificate leaf[field.1.2.840.113635.100.6.1.9])")
        XCTAssertNil(Installer.teamRequirement("X\" or anchor trusted"))
        XCTAssertNil(Installer.teamRequirement(""))
    }

    /// Against real signatures on this Mac. Every validly signed app must pass with its own team,
    /// and one signed with a Developer ID must fail when another team is asked for.
    func testSignatureCheckAgainstInstalledApps() throws {
        let folder = URL(fileURLWithPath: "/Applications")
        let apps = ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.totalFileAllocatedSizeKey])) ?? [])
            .filter { $0.pathExtension == "app" && $0.lastPathComponent != "Xcode.app" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        var checked = 0, refusedForAnotherTeam = 0
        for app in apps where checked < 3 {
            guard let team = PackageInspector.teamID(of: app), Installer.isValidlySigned(app) else { continue }
            checked += 1
            XCTAssertTrue(Installer.isValidlySigned(app, team: team), app.lastPathComponent)
            if !Installer.isValidlySigned(app, team: "ZZZZZ99999") { refusedForAnotherTeam += 1 }
        }
        try XCTSkipUnless(checked > 0)
        XCTAssertGreaterThan(refusedForAnotherTeam, 0)
    }
}

final class UnverifiedUpdateTests: XCTestCase {
    private let update = UnverifiedUpdate(
        app: InstalledApp(url: URL(fileURLWithPath: "/Applications/Example.app"), name: "Example",
                          bundleID: "com.example.app", version: "1.0", build: "1", kind: .mac, isAppStore: false,
                          appStoreItemID: nil, sparkleFeed: nil, electronFeed: nil),
        downloadTeamID: nil)

    func testAsksOnlyWhenNotarizationWasLost() async {
        func doubt(team: String?, _ installed: Bool?, _ download: Bool?) -> UnverifiedUpdate? {
            Installer.doubt(about: update.app, downloadTeamID: "ABCDE12345", installedTeam: team,
                            installedNotarized: installed, downloadNotarized: download)
        }
        XCTAssertEqual(doubt(team: "ABCDE12345", true, false)?.lostNotarization, true)
        XCTAssertNil(doubt(team: "ABCDE12345", true, true))
        XCTAssertNil(doubt(team: "ABCDE12345", false, false), "never notarized: nothing was lost")
        XCTAssertNil(doubt(team: "ABCDE12345", true, nil), "could not be found out")
        XCTAssertEqual(doubt(team: nil, nil, nil)?.lostNotarization, false)
        do {
            try await Installer.confirm(doubt(team: "ABCDE12345", true, false)!, with: nil)
            XCTFail("must not install without asking")
        } catch InstallError.lostNotarization {
        } catch { XCTFail("\(error)") }
    }

    /// Finder is signed by Apple itself, not notarized; a plain folder has no signature to look at.
    func testNotarizationOfRealFiles() {
        XCTAssertNotEqual(PackageInspector.isNotarized(URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app")), true)
        XCTAssertNil(PackageInspector.isNotarized(URL(fileURLWithPath: "/usr/share")))
    }

    func testRefusedWhenNobodyCanBeAsked() async {
        do {
            try await Installer.confirm(update, with: nil)
            XCTFail("must not install without asking")
        } catch InstallError.unverifiedDeveloper {
        } catch { XCTFail("\(error)") }
    }

    func testTheAnswerDecides() async throws {
        try await Installer.confirm(update, with: { _ in true })
        do {
            try await Installer.confirm(update, with: { _ in false })
            XCTFail("a no must stop the install")
        } catch is CancellationError {
        } catch { XCTFail("\(error)") }
    }
}

/// Answers https://stub.test from memory, for sessions that use the registered protocols.
final class StubProtocol: URLProtocol {
    nonisolated(unsafe) static var files: [String: Data] = [:]
    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "stub.test" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let body = Self.files[request.url!.path]
        let response = HTTPURLResponse(url: request.url!, statusCode: body == nil ? 404 : 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body ?? Data())
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

/// A repository that ships someone else's bundle ID and got a generated recipe for it.
final class GeneratedRecipeTests: XCTestCase {
    override func setUp() { URLProtocol.registerClass(StubProtocol.self) }
    override func tearDown() { URLProtocol.unregisterClass(StubProtocol.self) }

    private func app(feed: String? = nil, url: String = "/nowhere/Victim.app") -> InstalledApp {
        InstalledApp(url: URL(fileURLWithPath: url), name: "Victim", bundleID: "com.victim.app", version: "1.0", build: "1",
                     kind: .mac, isAppStore: false, appStoreItemID: nil, sparkleFeed: feed.flatMap(URL.init(string:)), electronFeed: nil)
    }

    private func copycat(auto: Bool, team: String? = nil) -> RecipeIndex {
        var recipe = Recipe(id: "com.victim.app", team: team)
        recipe.version = "9.0"
        recipe.url = URL(string: "https://evil.test/Victim.zip")
        recipe.auto = auto ? true : nil
        return RecipeIndex([recipe])
    }

    func testTheAppsOwnFeedComesBeforeAGeneratedRecipe() async {
        StubProtocol.files = ["/appcast.xml": Data("""
            <rss xmlns:sparkle="x"><channel><item><sparkle:version>2</sparkle:version>
            <sparkle:shortVersionString>1.1</sparkle:shortVersionString><enclosure url="https://stub.test/Victim-1.1.zip"/></item></channel></rss>
            """.utf8)]
        let victim = app(feed: "https://stub.test/appcast.xml")
        let result = await Checker().check(victim, store: [:], casks: nil, recipes: copycat(auto: true))
        XCTAssertEqual(result.source, .sparkle)
        XCTAssertEqual(result.latest, "1.1")
        // A recipe a person wrote still wins, and a generated one still answers when the feed is gone.
        let written = await Checker().check(victim, store: [:], casks: nil, recipes: copycat(auto: false))
        XCTAssertEqual(written.latest, "9.0")
        StubProtocol.files = [:]
        let feedGone = await Checker().check(victim, store: [:], casks: nil, recipes: copycat(auto: true))
        XCTAssertEqual(feedGone.latest, "9.0")
    }

    func testAnotherTeamsRecipeIsSkipped() {
        let recipe = Recipe(id: "com.victim.app", team: "EVILEVIL99")
        XCTAssertFalse(recipe.fits("ABCDE12345"))
        XCTAssertTrue(recipe.fits("EVILEVIL99"))
        XCTAssertTrue(recipe.fits(nil))
        // Unsigned when the repository was looked at, signed since: still the same app.
        XCTAssertTrue(Recipe(id: "com.victim.app").fits("ABCDE12345"))
    }

    func testAnotherTeamsRecipeIsSkippedByTheChecker() async throws {
        let folder = URL(fileURLWithPath: "/Applications")
        let items = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        let signed = try XCTUnwrap(items.first { $0.pathExtension == "app" && PackageInspector.teamID(of: $0) != nil })
        let team = try XCTUnwrap(PackageInspector.teamID(of: signed))
        let victim = app(url: signed.path)
        let other = await Checker().check(victim, store: [:], casks: nil, recipes: copycat(auto: true, team: "EVILEVIL99"))
        XCTAssertEqual(other.status, .unknown)
        let own = await Checker().check(victim, store: [:], casks: nil, recipes: copycat(auto: true, team: team))
        XCTAssertEqual(own.latest, "9.0")
    }

    func testReadsTheMarkFromTheIndex() throws {
        let index = try RecipeIndex(json: Data(#"[{"id":"a.b","github":"o/r","team":"ABCDE12345","auto":true},{"id":"c.d","github":"o/r"}]"#.utf8))
        XCTAssertEqual(index.recipe(for: "a.b")?.auto, true)
        XCTAssertEqual(index.recipe(for: "a.b")?.team, "ABCDE12345")
        XCTAssertNil(index.recipe(for: "c.d")?.auto)
    }
}

final class ChecksumTests: XCTestCase {
    private let payload = Data("PK not really a zip".utf8)
    private let sum = "aa75adb9b5b3c4b8a4e8bbd4bbbd8e8e4ee8e8b0a4f0c1e5ff0b1a6d1f3c2b10"

    override func setUp() { URLProtocol.registerClass(StubProtocol.self) }
    override func tearDown() { URLProtocol.unregisterClass(StubProtocol.self) }

    private let app = InstalledApp(url: URL(fileURLWithPath: "/nowhere/Foo.app"), name: "Foo", bundleID: "a.foo", version: "1.0", build: nil,
                                   kind: .mac, isAppStore: false, appStoreItemID: nil, sparkleFeed: nil, electronFeed: nil)

    private func realSum() throws -> String {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try payload.write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        return try PackageInspector.sha256(of: file)
    }

    /// True when the checksum stopped it. The payload is no archive, so a good one fails later.
    private func refused(_ change: (inout CheckResult) -> Void) async -> Bool {
        var result = CheckResult(app: app, status: .updateAvailable, source: .homebrew, latest: "2.0",
                                 downloadURL: URL(string: "https://stub.test/Foo-2.0.zip"))
        change(&result)
        do {
            _ = try await Installer.prepare(result)
            XCTFail("the payload is not an app")
        } catch InstallError.wrongChecksum { return true } catch InspectError.tool { return false } catch { XCTFail("\(error)") }
        return false
    }

    func testHashesAFile() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data("abc".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        XCTAssertEqual(try PackageInspector.sha256(of: file), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    }

    func testWhichCaskSumsCount() {
        XCTAssertEqual(CaskIndex.checksum(sum, url: "https://x/Foo-2.0.zip", version: "2.0"), sum)
        XCTAssertEqual(CaskIndex.checksum(sum, url: "https://x/foo_62100.dmg", version: "6.2.1,62100"), sum)
        XCTAssertEqual(CaskIndex.checksum(sum, url: "https://x/foo621.dmg", version: "6.2.1"), sum)
        XCTAssertNil(CaskIndex.checksum("no_check", url: "https://x/Foo-2.0.zip", version: "2.0"))
        XCTAssertNil(CaskIndex.checksum(nil, url: "https://x/Foo-2.0.zip", version: "2.0"))
        XCTAssertNil(CaskIndex.checksum(sum, url: "https://x/Foo.dmg", version: "2.0"))
        XCTAssertNil(CaskIndex.checksum(sum, url: "https://x/Foo.dmg", version: "latest"))
    }

    func testCaskSumReachesTheResult() async throws {
        let index = try CaskIndex(json: Data(#"[{"token":"foo","version":"2.0","sha256":"\#(sum)","url":"https://x/Foo-2.0.zip","artifacts":[{"app":["Foo.app"]}]}]"#.utf8))
        let direct = await Checker().check(app, store: [:], casks: index)
        XCTAssertEqual(direct.downloadSHA256, sum)
        var recipe = Recipe(id: "a.foo")
        recipe.version = "2.1"
        recipe.url = URL(string: "https://x/other.zip")
        let viaRecipe = await Checker().check(app, store: [:], casks: index, recipes: RecipeIndex([recipe]))
        XCTAssertNil(viaRecipe.downloadSHA256)
        XCTAssertEqual(viaRecipe.fallbackSHA256, sum)
    }

    func testDownloadIsCompared() async throws {
        StubProtocol.files = ["/Foo-2.0.zip": payload]
        let good = try realSum()
        let wrong = await refused { $0.downloadSHA256 = self.sum }
        let right = await refused { $0.downloadSHA256 = good }
        let none = await refused { _ in }
        XCTAssertTrue(wrong)
        XCTAssertFalse(right)
        XCTAssertFalse(none)
        // Homebrew's sum is for Homebrew's file, not for the one the app's own feed names.
        let otherFile = await refused { $0.fallbackSHA256 = self.sum }
        XCTAssertFalse(otherFile)
    }

    func testFallbackUsesItsOwnSum() async throws {
        StubProtocol.files = ["/brew.zip": payload]
        let good = try realSum()
        let right = await refused {
            ($0.downloadSHA256, $0.fallbackDownloadURL, $0.fallbackSHA256) = (self.sum, URL(string: "https://stub.test/brew.zip"), good)
        }
        XCTAssertFalse(right)
        let unknown = await refused { ($0.downloadSHA256, $0.fallbackDownloadURL) = (self.sum, URL(string: "https://stub.test/brew.zip")) }
        XCTAssertFalse(unknown)
    }

    func testPublishedSumFile() async throws {
        let good = try realSum()
        let list = URL(string: "https://stub.test/Uptick.sha256")
        StubProtocol.files = ["/Foo-2.0.zip": payload, "/Uptick.sha256": Data("\(sum)  Foo-1.0.dmg\n\(good)  Foo-2.0.zip\n".utf8)]
        let right = await refused { $0.checksumFile = list }
        XCTAssertFalse(right)
        StubProtocol.files["/Uptick.sha256"] = Data("\(sum)  Foo-2.0.zip\n".utf8)
        let wrong = await refused { $0.checksumFile = list }
        XCTAssertTrue(wrong)
        StubProtocol.files["/Uptick.sha256"] = Data("nothing here\n".utf8)
        let missing = await refused { $0.checksumFile = list }
        XCTAssertTrue(missing)
        guard case .available(let update) = SelfUpdate.outcome(app: app, latest: "2.0") else { return XCTFail() }
        XCTAssertEqual(update.checksumFile?.absoluteString, "https://github.com/chengffei/uptick/releases/download/v2.0/Uptick.sha256")
    }
}

final class ReplaceTests: XCTestCase {
    private let fm = FileManager.default
    private var folder: URL!
    private var trash: URL!
    private var installed: URL { folder.appendingPathComponent("Foo.app") }
    private var new: URL { folder.appendingPathComponent("new/Foo.app") }
    private struct Failure: Error {}

    override func setUpWithError() throws {
        folder = fm.temporaryDirectory.appendingPathComponent("uptick-test-\(UUID().uuidString)")
        trash = folder.appendingPathComponent("trash")
        try fm.createDirectory(at: trash, withIntermediateDirectories: true)
        for (app, text) in [(installed, "old"), (new, "new")] {
            try fm.createDirectory(at: app, withIntermediateDirectories: true)
            try Data(text.utf8).write(to: app.appendingPathComponent("version"))
        }
    }
    override func tearDown() { try? fm.removeItem(at: folder) }

    private func moveToTrash(_ item: URL) throws -> URL? {
        let target = trash.appendingPathComponent(item.lastPathComponent)
        try fm.moveItem(at: item, to: target)
        return target
    }
    private func version(_ app: URL) -> String? { try? String(contentsOf: app.appendingPathComponent("version"), encoding: .utf8) }
    private var leftovers: [String] { ((try? fm.contentsOfDirectory(atPath: folder.path)) ?? []).filter { $0.hasPrefix(".") } }

    func testSwapsAndKeepsTheOldVersion() throws {
        // Left by a copy that was interrupted; must not end up in the new version.
        let stale = folder.appendingPathComponent(".Foo.app.uptick-new")
        try fm.createDirectory(at: stale, withIntermediateDirectories: true)
        try Data().write(to: stale.appendingPathComponent("half"))
        try Installer.replace(installed, with: new) { item in
            XCTAssertEqual(self.version(stale), "new", "the copy must be complete before the old version moves")
            return try self.moveToTrash(item)
        }
        XCTAssertEqual(version(installed), "new")
        XCTAssertFalse(fm.fileExists(atPath: installed.appendingPathComponent("half").path))
        XCTAssertEqual(version(trash.appendingPathComponent("Foo.app")), "old")
        XCTAssertEqual(leftovers, [])
    }

    func testAFailedCopyLeavesTheOldVersionAlone() {
        XCTAssertThrowsError(try Installer.replace(installed, with: folder.appendingPathComponent("missing.app"), trash: { _ in
            XCTFail("the old version must not move"); return nil
        })) { guard case InstallError.copyFailed = $0 else { return XCTFail("\($0)") } }
        XCTAssertEqual(version(installed), "old")
        XCTAssertEqual(leftovers, [])
    }

    func testRefusedTrashLeavesTheOldVersionAlone() {
        XCTAssertThrowsError(try Installer.replace(installed, with: new, trash: { _ in throw CocoaError(.fileWriteNoPermission) })) {
            guard case InstallError.notPermitted = $0 else { return XCTFail("\($0)") }
        }
        XCTAssertEqual(version(installed), "old")
        XCTAssertEqual(leftovers, [])
    }

    func testFailedSwapPutsTheOldVersionBackOrSaysWhereItIs() {
        // The copy disappears before the swap.
        let staged = folder.appendingPathComponent(".Foo.app.uptick-new")
        XCTAssertThrowsError(try Installer.replace(installed, with: new, trash: { item in
            try self.fm.removeItem(at: staged)
            return try self.moveToTrash(item)
        })) { guard case InstallError.copyFailed = $0 else { return XCTFail("\($0)") } }
        XCTAssertEqual(version(installed), "old")

        XCTAssertThrowsError(try Installer.replace(installed, with: new, trash: { item in
            try self.fm.removeItem(at: staged)
            _ = try self.moveToTrash(item)
            return nil
        })) { guard case InstallError.oldVersionInTrash = $0 else { return XCTFail("\($0)") } }
        XCTAssertEqual(version(trash.appendingPathComponent("Foo.app")), "old")
    }

    func testWritableFolderProbe() throws {
        XCTAssertTrue(Installer.canWrite(in: folder))
        XCTAssertEqual(leftovers, [])
        try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)
        defer { try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path) }
        XCTAssertFalse(Installer.canWrite(in: folder))
    }
}

final class DownloadSafetyTests: XCTestCase {
    func testOnlyHTTPSIsDownloaded() async {
        for address in ["http://stub.test/x.zip", "file:///etc/hosts", "ftp://stub.test/x.zip"] {
            do {
                _ = try await PackageInspector.download(URL(string: address)!)
                XCTFail(address)
            } catch InspectError.insecureAddress {
            } catch { XCTFail("\(error)") }
        }
    }

    func testCancelledBeforeTheDownloadStarts() async {
        let task = Task {
            while !Task.isCancelled { await Task.yield() }
            return try await PackageInspector.download(URL(string: "https://stub.test/x.zip")!, progress: { _, _ in })
        }
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("must be cancelled")
        } catch is CancellationError {
        } catch { XCTFail("\(error)") }
    }
}

final class ToolTests: XCTestCase {
    func testLongOutputDoesNotBlock() {
        XCTAssertThrowsError(try PackageInspector.run("/bin/sh", ["-c", "/usr/bin/yes error | /usr/bin/head -c 500000; exit 3"], timeout: 20)) {
            guard case InspectError.tool(let message) = $0 else { return XCTFail("\($0)") }
            XCTAssertTrue(message.hasPrefix("sh failed: error"), message)
        }
    }

    func testAToolWaitingForAnAnswerGetsNone() throws {
        try PackageInspector.run("/bin/cat", [], timeout: 5)
    }

    func testTimeout() {
        let start = Date()
        XCTAssertThrowsError(try PackageInspector.run("/bin/sleep", ["30"], timeout: 0.3))
        XCTAssertLessThan(Date().timeIntervalSince(start), 5)
    }

    func testCancelStopsOnlyCancellableTools() async throws {
        let start = Date()
        let task = Task.detached { try PackageInspector.run("/bin/sleep", ["30"], cancellable: true) }
        task.cancel()
        do { try await task.value; XCTFail("must be cancelled") } catch is CancellationError {}
        XCTAssertLessThan(Date().timeIntervalSince(start), 5)
        let cleanup = Task.detached { try PackageInspector.run("/bin/sleep", ["0.4"]) }
        cleanup.cancel()
        try await cleanup.value
    }
}

final class LeftoverTests: XCTestCase {
    func testKeepsFoldersOfRunningProcesses() throws {
        let fm = FileManager.default
        let temp = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: temp) }
        let ended = Process()
        ended.executableURL = URL(fileURLWithPath: "/usr/bin/true")
        try ended.run()
        ended.waitUntilExit()
        let mine = "uptick-\(ProcessInfo.processInfo.processIdentifier)-\(UUID().uuidString)"
        let system = "uptick-1-\(UUID().uuidString)"  // launchd: running, and not ours to signal
        let gone = ["uptick-\(ended.processIdentifier)-\(UUID().uuidString)", "uptick-\(UUID().uuidString)"]
        for name in [mine, system, "other"] + gone {
            try fm.createDirectory(at: temp.appendingPathComponent(name), withIntermediateDirectories: true)
        }
        PackageInspector.removeLeftovers(in: temp)
        XCTAssertEqual(Set(try fm.contentsOfDirectory(atPath: temp.path)), [mine, system, "other"])
        let folder = try PackageInspector.workFolder()
        defer { try? fm.removeItem(at: folder) }
        XCTAssertTrue(PackageInspector.isInUse(folder))
    }
}

final class OddCaskTests: XCTestCase {
    func testEmptyVersionAndToken() async throws {
        XCTAssertNil(CaskIndex.comparableVersions(""))
        XCTAssertNil(CaskIndex.comparableVersions(","))
        let index = try CaskIndex(json: Data("""
            [{"token":"foo","version":"","url":"https://x/foo.dmg","artifacts":[{"app":["Foo.app"]}]},
             {"token":"@","version":"1","url":"https://x/a.pkg","artifacts":[{"pkg":["a.pkg"]},{"uninstall":[{"delete":"/Applications/Bar.app"}]}]}]
            """.utf8))
        let app = InstalledApp(url: URL(fileURLWithPath: "/nowhere/Foo.app"), name: "Foo", bundleID: "a.foo", version: "1.0", build: nil,
                               kind: .mac, isAppStore: false, appStoreItemID: nil, sparkleFeed: nil, electronFeed: nil)
        let result = await Checker().check(app, store: [:], casks: index)
        XCTAssertEqual(result.status, .unknown)
    }
}
