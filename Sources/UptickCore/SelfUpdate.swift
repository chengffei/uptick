import Foundation

/// Uptick's own updates come from its GitHub releases. Files downloaded this way carry no
/// quarantine flag, so after the first manual approval later versions open without a prompt.
public enum SelfUpdate {
    public static let repo = "chengffei/uptick"

    /// Reads the latest tag from the releases/latest redirect, which unlike the GitHub API
    /// has no anonymous rate limit.
    public static func latestVersion(session: URLSession = .shared) async -> String? {
        var request = URLRequest(url: URL(string: "https://github.com/\(repo)/releases/latest")!, timeoutInterval: 15)
        request.httpMethod = "HEAD"
        request.setValue("Uptick", forHTTPHeaderField: "User-Agent")
        guard let (_, response) = try? await session.data(for: request),
              let tag = response.url?.lastPathComponent, tag.hasPrefix("v") else { return nil }
        return String(tag.dropFirst())
    }

    /// What a check the user asked for has to tell apart: "current" and "could not find out".
    public enum Outcome: Sendable {
        case available(CheckResult)
        case current
        case failed
    }

    /// An update for the running copy of Uptick, or nil when it is current or GitHub did not answer.
    public static func check(bundle: Bundle = .main, session: URLSession = .shared) async -> CheckResult? {
        guard case .available(let update) = await outcome(bundle: bundle, session: session) else { return nil }
        return update
    }

    public static func outcome(bundle: Bundle = .main, session: URLSession = .shared) async -> Outcome {
        outcome(app: AppScanner.read(bundle.bundleURL), latest: await latestVersion(session: session))
    }

    static func outcome(app: InstalledApp?, latest: String?) -> Outcome {
        guard let app, let latest else { return .failed }
        guard Version(app.version) < Version(latest) else { return .current }
        let folder = "https://github.com/\(repo)/releases/download/v\(latest)"
        var update = CheckResult(app: app, status: .updateAvailable, source: .github, latest: latest,
                                 downloadURL: URL(string: "\(folder)/Uptick.zip"))
        update.checksumFile = URL(string: "\(folder)/Uptick.sha256")
        return .available(update)
    }
}
