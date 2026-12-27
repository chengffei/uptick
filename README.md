# Uptick — Mac App Updater

A free, open-source way to see which of your Mac apps have updates, as a successor to MacUpdater.

> **Status: early.** The app finds updates, verifies uncertain ones, and installs them. In English, Simplified and Traditional Chinese, Japanese, Korean, German, French and Spanish.

## Install

**One line in Terminal** (recommended):

```sh
curl -fsSL https://raw.githubusercontent.com/chengffei/uptick/main/install.sh | bash
```

The [script](install.sh) downloads the latest release, checks its SHA-256, code signature, bundle ID and developer team, and puts Uptick in Applications. Downloads made this way are not quarantined, so macOS opens Uptick without a warning.

**Or download the disk image**: [Uptick-0.9.1.dmg](https://github.com/chengffei/uptick/releases/download/v0.9.1/Uptick-0.9.1.dmg), then drag Uptick into Applications. Uptick is signed but not notarized, so macOS blocks the first launch: open it, close the warning, then click **Open Anyway** in *System Settings › Privacy & Security*.

**Or with Homebrew**:

```sh
brew tap chengffei/tap
brew trust chengffei/tap
brew install --cask uptick
```

After that, Uptick updates itself: when a new version is out, a bar at the top of the window offers **Update and Relaunch**.

Requires macOS 14 or later.

## How it works

Uptick reads the version of every app in `/Applications` and `~/Applications`, then asks the app's own update channel for the latest release:

1. **Mac App Store**: Apple's public lookup API, using the Mac build's record rather than the iPhone one.
2. **Sparkle**: the app's appcast feed, compared by build number the same way Sparkle does.
3. **Electron**: the `latest-mac.yml` feed declared by electron-updater.
4. **Homebrew Cask**: Homebrew's public cask list, matched by app name. Casks that install a `.pkg` (Zoom, Teams, Office, OneDrive) name no app, so those are matched by the bundle IDs and app paths in their uninstall steps.
5. **Recipes**: for apps that declare none of these, a short file in [`recipes/`](recipes) names the GitHub repository, appcast or download page to check. Uptick downloads the recipe list before each check, so new recipes need no app update. A weekly [GitHub Actions job](.github/workflows/github-apps.yml) adds open-source apps that no other source covers (about 500 so far), after checking that the release really holds that version of the app. The list also includes about 1,000 [Installomator](https://github.com/Installomator/Installomator) labels, matched by app name and Team ID. Labels that download from GitHub releases are checked directly. The rest work out their version with shell, so a daily [GitHub Actions job](.github/workflows/installomator.yml) runs them on a read-only runner and publishes only the resulting versions and download links. Uptick never runs a label's shell.

Apps that still have no source are split in two: **Updates Itself** (the app carries its own updater, such as Squirrel or a vendor helper) and **Not Found**.

When a source uses a different numbering than the app (the source says `8.3`, the app says `147.0`), the result is marked for review instead of reported as an update. `uptick verify` then downloads the package, reads the app inside, checks that it comes from the same developer, and remembers the real version so the question never comes up again.

## Installing updates

Pressing **Update** downloads the package, checks it holds the same app signed by the same developer with a valid signature, quits the app if it is running, moves the old copy to the Trash, and puts the new one in its place. Mac App Store apps open their App Store page instead, because macOS no longer lets other apps install App Store updates. Packages that ship as a `.pkg` are saved to Downloads and opened in Installer.

macOS may ask you to allow Uptick under **Privacy & Security › App Management** the first time it replaces an app.

## Ignoring updates

Right-click an app and choose **Ignore** to stop seeing its updates, or **Skip Version** to hide only the version on offer; the next one shows up again. Ignored apps sit in a collapsed **Ignored** group at the bottom, where right-clicking brings them back. They are left out of **Update All**, the Dock badge and `uptick --updates`.

## Background checks

Off by default. Under **Uptick › Settings…**, **Check in the background** can be set to every day or every week. macOS then starts Uptick once a day at 10:00, or when the Mac next wakes if it was asleep: Uptick checks without opening a window or showing in the Dock, posts one notification if there are updates it has not told you about ("3 updates available", with the app names), and quits. The weekly setting does the check on every seventh day. Nothing stays running and there is no menu bar item. Clicking the notification opens Uptick. The same versions are announced only once, and ignored apps and skipped versions never count. macOS asks for permission to show notifications the first time you turn this on.

The schedule is a LaunchAgent that lives inside the app, at `Uptick.app/Contents/Library/LaunchAgents/com.chengffei.uptick.background-check.plist`, registered through `SMAppService`; nothing is written to `~/Library/LaunchAgents`. macOS lists it under **System Settings › General › Login Items & Extensions**. Setting the option back to **Off** (or running `Uptick.app/Contents/MacOS/Uptick --background-schedule off`) unregisters it and deletes the record of announced versions, `~/Library/Application Support/Uptick/notified.json`. Turn it off before deleting Uptick.

## Removing apps

Checking for updates is also a look over every app you have. Rows show when an app was last opened if that was a month or more ago, and right-clicking any app offers **Move to Trash…**: Uptick quits it and moves it to the Trash, so it can be put back. Settings and caches stay behind; if [Pearcleaner](https://github.com/alienator88/Pearcleaner) or [AppCleaner](https://freemacsoft.net/appcleaner/) is installed, **Uninstall with …** hands the app to it to remove those too.

## Building

Requires macOS 14 or later and Xcode.

```sh
scripts/bundle.sh --open         # builds and opens build/Uptick.app
scripts/make-release.sh          # universal release → dist/Uptick-<version>.dmg and .zip
```

The same engine is available on the command line:

```sh
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift build
.build/debug/uptick              # every app with installed and latest version
.build/debug/uptick --updates    # only apps with an update
.build/debug/uptick verify Lark  # download the update and confirm what it really is
.build/debug/uptick install Lark # install it
```

## Contributing

Contributions are welcome. Code contributions require agreeing to the [Contributor License Agreement](CLA.md). Reports of wrong versions need no agreement: open an issue with the app name, the version Uptick showed, and the version you actually have.

**Add a source for yourself**: click **Add Source…** next to an app Uptick cannot find, and enter its appcast URL or GitHub repository. Uptick checks it once and keeps it on this Mac only (`~/Library/Application Support/Uptick/recipes/`); it wins over the shared recipes. Right-click the app to share it on GitHub or remove it.

**Add an app for everyone**: right-click it in Uptick and choose **Request Support**, which opens a pre-filled issue. To write the recipe yourself, add `recipes/<bundle id>.yml`:

```yaml
id: com.follow.clash
name: FlClash
github: chen08209/FlClash
asset: -macos-.*\.dmg$
```

Name one source:

- `github`: owner/repo. `asset` is an optional regular expression for releases with several files.
- `sparkle`: an appcast URL.
- `page`: the vendor's https download page. `match` is a regular expression for the download link; its first group is the version.
- `link`: an https download link that redirects to a file with the version in its name. `match` reads that name.

If the app keeps its real version outside `Info.plist`, `installed` names the file inside the app (`*` is a wildcard) and `installedMatch` finds the version in it. These two can also stand alone, as in [`com.electron.lark.yml`](recipes/com.electron.lark.yml). `headers` and `follow` are described in `scripts/build-recipes.py`. Run `python3 scripts/build-recipes.py` to validate it.

## License

[GPL-3.0](LICENSE)

---

<sub>Made by Felix Atelier</sub>
