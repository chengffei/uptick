import Foundation

/// Reads versions from the download links vendors put on their own pages.
enum DownloadPage {
    /// The newest link on a page. The whole match is the link, its first group the version.
    static func latest(in html: String, page: URL, match: String) -> (version: String, url: URL)? {
        groups(match, in: html).compactMap { whole, version -> (version: String, url: URL)? in
            guard version.first?.isNumber == true,
                  let url = URL(string: whole.replacingOccurrences(of: "&amp;", with: "&"), relativeTo: page)?.absoluteURL,
                  url.scheme == "https" else { return nil }
            return (version, url)
        }
        .max { Version($0.version) < Version($1.version) }
    }

    /// Every match with its first group.
    static func groups(_ pattern: String, in text: String) -> [(whole: String, group: String)] {
        guard let regex = try? NSRegularExpression(pattern: pattern), regex.numberOfCaptureGroups >= 1 else { return [] }
        return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { m in
            guard let whole = Range(m.range, in: text), let group = Range(m.range(at: 1), in: text) else { return nil }
            return (String(text[whole]), String(text[group]))
        }
    }

    static let packages = ["dmg", "zip", "pkg"]
    private static let versionPattern = #"[0-9]+(?:\.[0-9]+)+"#

    /// Writes the `match` for a page someone pasted: finds its Mac download and replaces what
    /// changes between releases (the version, build numbers, hashes) with patterns.
    static func guessMatch(in html: String, appName: String, arm64: Bool) -> String? {
        let links = groups(#"([^"'\s<>()=]+\.(?:dmg|zip|pkg))(?=["'\s<>?&])"#, in: html).map(\.group)
        func score(_ link: String) -> Int? {
            let name = fileName(link).lowercased()
            guard name.range(of: versionPattern, options: .regularExpression) != nil,
                  name.range(of: #"win(?!e)|linux|android|\.exe"#, options: .regularExpression) == nil else { return nil }
            let mac = name.hasSuffix(".dmg") || name.contains("mac") || name.contains("osx") || name.contains("darwin")
            // A zip or pkg that never says Mac may be for anything.
            guard mac || name.hasSuffix(".pkg") else { return nil }
            func squash(_ s: String) -> String { s.lowercased().filter { $0.isLetter || $0.isNumber } }
            let arm = ["arm64", "aarch64", "apple", "silicon"].contains { name.contains($0) }
            let intel = ["x64", "x86_64", "intel", "amd64"].contains { name.contains($0) }
            return (squash(name).contains(squash(appName)) ? 4 : 0) + (arm ? (arm64 ? 2 : -8) : 0)
                + (intel ? (arm64 ? -2 : 2) : 0) + (name.hasSuffix(".dmg") ? 1 : 0)
        }
        let scored = links.compactMap { link in score(link).map { (link, $0) } }
        guard let best = scored.max(by: { $0.1 < $1.1 }), best.1 >= 0, let name = pattern(forFile: fileName(best.0)) else { return nil }
        return #"[^"'\s<>()=]*"# + name
    }

    /// "QuarkMac_V7.7.0.1113_(Build2657224).dmg" → `QuarkMac_V([0-9]+(?:\.[0-9]+)+)_\(Build[0-9a-f]+\)\.dmg`
    static func pattern(forFile name: String) -> String? {
        guard let version = name.range(of: versionPattern, options: .regularExpression) else { return nil }
        func general(_ text: Substring) -> String {
            var out = "", rest = text
            // Build numbers and hashes; short runs such as the 64 of arm64 stay as they are.
            while let run = rest.range(of: #"(?<![0-9A-Za-z])[0-9a-f]*[0-9][0-9a-f]*(?![0-9A-Za-z])|[0-9]{4,}"#, options: .regularExpression) {
                out += NSRegularExpression.escapedPattern(for: String(rest[..<run.lowerBound]))
                out += rest[run].count >= 4 ? "[0-9a-f]+" : NSRegularExpression.escapedPattern(for: String(rest[run]))
                rest = rest[run.upperBound...]
            }
            return out + NSRegularExpression.escapedPattern(for: String(rest))
        }
        return general(name[..<version.lowerBound]) + "(" + versionPattern + ")" + general(name[version.upperBound...])
    }

    static func fileName(_ link: String) -> String { String(link.split(separator: "/").last ?? "") }
}
