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
            "2026-12-00T10:00", "2026-12-08T25:00", "2026-12-08T24:01", "2026-12-08T10:60",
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

    /// In some time zones, daylight saving time starts at midnight, so a day starts at 1:00.
    func testADateIsTheFirstMomentOfItsDay() throws {
        for (identifier, string, expected) in [
            ("Africa/Cairo", "2026-04-24", "2026-04-23T22:00:00Z"),
            ("Africa/Cairo", "2026-04-23", "2026-04-22T22:00:00Z"),
            ("America/Santiago", "2026-09-06", "2026-09-06T04:00:00Z"),
            ("America/Havana", "2026-03-08", "2026-03-08T05:00:00Z"),
            ("Asia/Beirut", "2026-03-29", "2026-03-28T22:00:00Z"),
            ("America/Los_Angeles", "2026-03-08", "2026-03-08T08:00:00Z"),
        ] {
            let timeZone = try XCTUnwrap(TimeZone(identifier: identifier))
            let date = ISO8601DateFormatter.lenientDate(fromISO8601String: string, timeZone: timeZone)
            XCTAssertEqual(date?.formatted(.iso8601), expected, "\(string) in \(identifier)")
        }
        for string in ["2026-02-29", "2026-02-30", "2026-04-31", "2026-13-01", "2026-00-10", "2026-12-00"] {
            XCTAssertNil(parse(string), string)
        }
    }

    /// `ISO8601DateFormatter` reads February 30 as March 2.
    func testImpossibleDatesAndTimesWithSecondsFail() {
        for dateAndTime in ["2026-02-30T09:00:00", "2026-04-31T09:00:00", "2026-12-08T25:00:00", "2026-12-08T10:60:00"]
        {
            for fraction in ["", ".000"] {
                for zone in ["", "Z", "+00:00", "-0800", "+02"] {
                    let string = dateAndTime + fraction + zone
                    XCTAssertNil(parse(string), string)
                    let spaced = string.replacingOccurrences(of: "T", with: " ")
                    XCTAssertNil(parse(spaced), spaced)
                }
            }
        }
        for zone in ["+99:00", "+24:00", "+02:60"] {
            XCTAssertNil(parse("2026-12-08T10:00:00\(zone)"), zone)
        }
    }

    /// ISO 8601 lets a day end at 24:00, which is when the next day starts.
    func testHour24IsTheStartOfTheNextDay() throws {
        for (string, expected) in [
            ("2026-12-27T24:00:00Z", "2026-12-28T00:00:00Z"),
            ("2026-12-27T24:00Z", "2026-12-28T00:00:00Z"),
            ("2026-12-27 24:00:00.000Z", "2026-12-28T00:00:00Z"),
            ("2026-12-31T24:00:00+02:00", "2026-12-31T22:00:00Z"),
            ("2026-12-27T24:00:00", local(2026, 12, 28, 0, 0)),
        ] {
            XCTAssertEqual(parse(string), expected, string)
        }
        // The next day starts at 1:00 there, because daylight saving time starts at midnight.
        let cairo = try XCTUnwrap(TimeZone(identifier: "Africa/Cairo"))
        XCTAssertEqual(
            ISO8601DateFormatter.lenientDate(fromISO8601String: "2026-04-23T24:00:00", timeZone: cairo),
            ISO8601DateFormatter.lenientDate(fromISO8601String: "2026-04-24", timeZone: cairo)
        )
        for string in [
            "2026-12-27T24:00:01Z", "2026-12-27T24:01:00Z", "2026-12-27T24:00:00.5Z", "2026-02-30T24:00:00Z",
        ] {
            XCTAssertNil(parse(string), string)
        }
    }

    func testFractionsOfASecondAreKept() throws {
        let date = try XCTUnwrap(ISO8601DateFormatter.lenientDate(fromISO8601String: "2026-07-08T10:00:30.250Z"))
        XCTAssertEqual(date.timeIntervalSince1970, 1_783_504_830.25, accuracy: 0.001)
        let local = try XCTUnwrap(ISO8601DateFormatter.lenientDate(fromISO8601String: "2026-07-08T10:00:30.250"))
        XCTAssertEqual(local.timeIntervalSince1970.truncatingRemainder(dividingBy: 1), 0.25, accuracy: 0.001)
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
