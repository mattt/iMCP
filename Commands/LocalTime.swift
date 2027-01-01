import Foundation

/// Dates and times as the text formats print them.
///
/// Tools return times in UTC, but `--start` and `--end` take local days,
/// so text shows local time. `--json` keeps what the tool wrote.
enum LocalTime {
    /// Returns a date from a tool as `2026-12-26` or `2026-12-26 09:30`, or `text` itself if it isn't a date.
    static func text(_ text: String, timeZone: TimeZone = .current) -> String {
        let (day, time) = dayAndTime(text, timeZone: timeZone)
        return time.map { "\(day) \($0)" } ?? day
    }

    /// Returns the day and time in `text`, or `text` itself as the day if it isn't a date.
    static func dayAndTime(_ text: String, timeZone: TimeZone = .current) -> (day: String, time: String?) {
        // A date without a zone is in local time already.
        if let match = text.wholeMatch(of: #/(\d{4}-\d{2}-\d{2})(?:[T ](\d{2}:\d{2})(?::\d{2}(?:\.\d+)?)?)?/#) {
            return (String(match.1), match.2.map(String.init))
        }
        guard
            let date = (try? Date(text, strategy: .iso8601))
                ?? (try? Date(text, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)))
        else { return (text, nil) }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        return (
            String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0),
            String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
        )
    }
}
