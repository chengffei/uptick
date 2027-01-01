import Foundation

/// What to tell the project when an update was refused because its source led to the wrong file:
/// a mistake in Uptick's data, or a change at the vendor, that every user of that app will meet.
public struct UpdateReport: Equatable, Sendable {
    public let title: String
    public let body: String

    /// Nil for failures a report cannot help with, such as no network or no permission.
    public init?(_ result: CheckResult, error: Error) {
        let found: String
        switch error {
        case InstallError.wrongApp(let id): found = "The download contains \(id)"
        case InstallError.differentDeveloper(let team): found = "The download is signed by \(team ?? "nobody")"
        case InstallError.invalidSignature: found = "The download's signature is not valid"
        case InstallError.wrongChecksum: found = "The download does not match its checksum"
        case InspectError.noApp: found = "No app in the download"
        case InspectError.unsupportedFormat(let format): found = "The download is not a zip or dmg (\(format))"
        default: return nil
        }
        let app = result.app
        title = "Wrong download: \(app.name)"
        body = """
            \(found)

            App: \(app.name) (\(app.bundleID))
            Version: \(app.version) → \(result.latest ?? "?")
            Source: \(result.source?.rawValue ?? "?")
            Download: \(result.downloadURL.map(Self.address) ?? "?")
            """
    }

    /// The address without its query or login, which can hold a personal token.
    static func address(_ url: URL) -> String {
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url.host ?? "?" }
        (parts.query, parts.fragment, parts.user, parts.password) = (nil, nil, nil, nil)
        return parts.string ?? url.host ?? "?"
    }
}
