import Foundation

/// Parses the date formats update sources use for a release.
enum ReleaseDate {
    /// "2026-12-09T03:13:52Z", with or without fractional seconds (App Store, GitHub, electron-builder).
    static func iso8601(_ text: String) -> Date? {
        let plain = ISO8601DateFormatter()
        if let date = plain.date(from: text) { return date }
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return fractional.date(from: text)
    }

    /// Sparkle's RSS pubDate, "Tue, 09 Dec 2026 10:00:00 +0000", and the variants appcasts use in practice.
    static func rfc822(_ text: String) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        // Formats without a zone (DaisyDisk's "2026-12-12 12:01:21") are read as UTC.
        formatter.timeZone = TimeZone(identifier: "UTC")
        for format in ["EEE, d MMM yyyy HH:mm:ss Z", "EEE, d MMM yyyy HH:mm:ss zzz", "EEE, d MMM yyyy HH:mm Z",
                       "d MMM yyyy HH:mm:ss Z", "EEEE, MMMM d, yyyy HH:mm:ss Z", "yyyy-MM-dd HH:mm:ss Z", "yyyy-MM-dd HH:mm:ss"] {
            formatter.dateFormat = format
            if let date = formatter.date(from: text) { return date }
        }
        return iso8601(text)
    }
}
