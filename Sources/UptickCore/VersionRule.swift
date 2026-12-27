import Foundation

/// Where an app keeps its real version, when Info.plist holds something else. Lark puts its Chromium
/// version there, the same from 8.3 to 8.12; MAXHUB leaves out the last part of 6.7.8.23.
/// Applied to the installed app and to the app inside a download alike, so the two can be compared.
public struct VersionRule: Sendable, Equatable {
    /// Path inside the app. `*` stands for any one file or folder name, or part of it.
    let file: String
    /// Regular expression whose first group is the version.
    let match: String

    func version(in app: URL) -> String? {
        guard !file.split(separator: "/").contains(".."), let regex = try? NSRegularExpression(pattern: match),
              regex.numberOfCaptureGroups >= 1 else { return nil }
        for found in files(in: app) {
            guard let text = (try? Data(contentsOf: found)).map({ String(decoding: $0, as: UTF8.self) }),
                  let m = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
                  let group = Range(m.range(at: 1), in: text), text[group].first?.isNumber == true else { continue }
            return String(text[group])
        }
        return nil
    }

    private func files(in app: URL) -> [URL] {
        file.split(separator: "/").reduce([app]) { folders, part in
            guard part.contains("*") else { return folders.map { $0.appendingPathComponent(String(part)) } }
            let pattern = "^" + part.split(separator: "*", omittingEmptySubsequences: false)
                .map { NSRegularExpression.escapedPattern(for: String($0)) }.joined(separator: ".*") + "$"
            return folders.flatMap { folder in
                ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted()
                    .filter { $0.range(of: pattern, options: .regularExpression) != nil }
                    .map { folder.appendingPathComponent($0) }
            }
        }
    }
}
