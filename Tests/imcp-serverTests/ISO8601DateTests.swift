import Foundation
import XCTest

final class ISO8601DateTests: XCTestCase {
    // MARK: - Times without seconds

    func testTimeWithoutSecondsIsLocalTime() {
        XCTAssertEqual(parse("2026-07-08T10:00"), local(2026, 7, 8, 10, 0))
        XCTAssertEqual(parse("2026-07-08 10:00"), local(2026, 7, 8, 10, 0))
        XCTAssertEqual(parse("2026-12-08T23:59"), local(2026, 12, 8, 23, 59))
        XCTAssertEqual(parse("2028-02-29T12:00"), local(2028, 2, 29, 12, 0))
    }

    func testTimeWithoutSecondsReadsATimeZone() {
        for (zone, expected) in [
            ("Z", "2026-07-08T10:00:00Z"), ("z", "2026-07-08T10:00:00Z"), (" Z", "2026-07-08T10:00:00Z"),
            ("+02:00", "2026-07-08T08:00:00Z"), ("+0200", "2026-07-08T08:00:00Z"), ("+02", "2026-07-08T08:00:00Z"),
            (" +02:00", "2026-07-08T08:00:00Z"), ("-08:00", "2026-07-08T18:00:00Z"), ("-0800", "2026-07-08T18:00:00Z"),
            ("-08", "2026-07-08T18:00:00Z"), ("+05:30", "2026-07-08T04:30:00Z"), ("-03:30", "2026-07-08T13:30:00Z"),
            ("+14:00", "2026-07-07T20:00:00Z"), ("-00:00", "2026-07-08T10:00:00Z"), ("+23:59", "2026-07-07T10:01:00Z"),
        ] {
            for separator in ["T", " "] {
                let day = "2026-07-08\(separator)"
                XCTAssertEqual(parse("\(day)10:00\(zone)"), expected, "\(day)10:00\(zone)")
                // The same string with seconds reads as the same date.
                XCTAssertEqual(parse("\(day)10:00:00\(zone)"), expected, "\(day)10:00:00\(zone)")
            }
        }
    }

    func testTimeWithoutSecondsIsNotDateOnly() {
        for string in ["2026-07-08T10:00", "2026-07-08 00:00", "2026-07-08T00:00Z"] {
            XCTAssertEqual(
                ISO8601DateFormatter.parsedLenientISO8601Date(fromISO8601String: string)?.isDateOnly,
                false,
                string
            )
        }
    }

    func testImpossibleDatesAndTimesWithoutSecondsFail() {
        for dateAndTime in [
            "2026-02-30T10:00", "2026-02-29T10:00", "2026-04-31T10:00", "2026-13-01T10:00", "2026-00-10T10:00",
            "2026-12-00T10:00", "2026-12-08T25:00", "2026-12-08T24:00", "2026-12-08T10:60",
        ] {
            for zone in ["", "Z", "+02:00", "-0800", "+02"] {
                XCTAssertNil(parse(dateAndTime + zone), dateAndTime + zone)
                let spaced = dateAndTime.replacingOccurrences(of: "T", with: " ") + zone
                XCTAssertNil(parse(spaced), spaced)
            }
        }
        for zone in ["+24:00", "+25:00", "+02:60", "+0299", "PST"] {
            XCTAssertNil(parse("2026-12-08T10:00\(zone)"), zone)
        }
    }

    func testOtherStringsFail() {
        for string in ["", "tomorrow", "10:00", "2026-12-08T", "2026-12-08T10", "2026-12-08T10:00 noon"] {
            XCTAssertNil(parse(string), string)
        }
    }

    // MARK: - Other formats

    func testDatesAndTimesWithSeconds() {
        for (string, expected) in [
            ("2026-07-08", local(2026, 7, 8, 0, 0)),
            ("2026-07-08T10:00:30", local(2026, 7, 8, 10, 0, 30)),
            ("2026-07-08 10:00:30", local(2026, 7, 8, 10, 0, 30)),
            ("2026-07-08T10:00:30.500Z", "2026-07-08T10:00:30Z"),
            ("2026-07-08T10:00:30+02:00", "2026-07-08T08:00:30Z"),
        ] {
            XCTAssertEqual(parse(string), expected, string)
        }
    }

    /// The date that a string gives, in UTC.
    private func parse(_ string: String) -> String? {
        ISO8601DateFormatter.lenientDate(fromISO8601String: string)?.formatted(.iso8601)
    }

    /// A date and time in this Mac's time zone, as UTC.
    private func local(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int, _ second: Int = 0) -> String?
    {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        return calendar.date(
            from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute, second: second)
        )?.formatted(.iso8601)
    }
}
