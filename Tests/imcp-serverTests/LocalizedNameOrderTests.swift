import Foundation
import XCTest

final class LocalizedNameOrderTests: XCTestCase {
    private struct Item: Equatable {
        var name: String
        var id: String
    }

    private func names(_ names: [String]) -> [String] {
        names.sorted(byLocalizedName: { $0 }, tieBreaker: { $0 })
    }

    func testIgnoresCase() {
        XCTAssertEqual(names(["Banana", "apple", "Cherry"]), ["apple", "Banana", "Cherry"])
    }

    func testComparesNumbersByValue() {
        XCTAssertEqual(names(["Item 10", "Item 2", "Item 1"]), ["Item 1", "Item 2", "Item 10"])
    }

    func testSortsLettersWithDiacriticsAmongTheirBaseLetters() {
        XCTAssertEqual(names(["Zebra", "Éclair", "Apple", "Egg"]), ["Apple", "Éclair", "Egg", "Zebra"])
    }

    func testBreaksTiesWithTheTieBreaker() {
        let items = [
            Item(name: "Work", id: "C"),
            Item(name: "Home", id: "B"),
            Item(name: "Work", id: "A"),
        ]
        for permutation in [items, items.reversed(), [items[1], items[0], items[2]]] {
            XCTAssertEqual(
                permutation.sorted(byLocalizedName: \.name, tieBreaker: \.id),
                [Item(name: "Home", id: "B"), Item(name: "Work", id: "A"), Item(name: "Work", id: "C")]
            )
        }
    }

    func testPrecedes() {
        XCTAssertTrue(String.localizedStandardPrecedes(("apple", "2"), ("Banana", "1")))
        XCTAssertTrue(String.localizedStandardPrecedes(("Item 2", "2"), ("Item 10", "1")))
        XCTAssertTrue(String.localizedStandardPrecedes(("Work", "A"), ("Work", "B")))
        XCTAssertFalse(String.localizedStandardPrecedes(("Work", "A"), ("Work", "A")))
    }
}
