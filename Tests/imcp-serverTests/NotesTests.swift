import Foundation
import TopoText
import XCTest

final class NotesTests: XCTestCase {
    private typealias Attachment = TopoText.Note.Attachment
    private typealias Content = TopoText.Note.Content
    private typealias Paragraph = TopoText.Note.Paragraph
    private typealias Run = TopoText.Note.TextRun

    private func attachment(_ id: String, type: String, text: String? = nil, url: String? = nil) -> Run {
        Run(
            text: "\u{FFFC}",
            attachment: Attachment(
                id: Attachment.ID(id)!,
                typeIdentifier: type,
                displayText: text,
                title: "Title \(id)",
                url: url.flatMap(URL.init(string:)),
                fileName: type == "public.jpeg" ? "\(id).jpg" : nil
            )
        )
    }

    private var sample: Content {
        let linked = Run(text: "docs", link: "https://example.com/docs")
        return Content(paragraphs: [
            Paragraph(style: .init(kind: .title), runs: [Run(text: "Trip plan")]),
            Paragraph(
                runs: [
                    Run(text: "Book "),
                    attachment("T1", type: "com.apple.notes.inlinetextattachment.hashtag", text: "#Travel"),
                    Run(text: " and "),
                    attachment("T2", type: "com.apple.notes.inlinetextattachment.hashtag", text: "#travel"),
                    Run(text: " "),
                    linked,
                ]
            ),
            Paragraph(style: .init(kind: .checklist), runs: [Run(text: "Passport")]),
            Paragraph(runs: [attachment("I1", type: "public.jpeg")]),
            Paragraph(runs: [attachment("TB", type: "com.apple.notes.table")]),
            Paragraph(runs: [attachment("W1", type: "public.url", url: "https://example.org/a")]),
        ])
    }

    func testTraitsReadTagsFeaturesWordsAndLinks() {
        let traits = NoteTraits(content: sample)
        // The tag appears twice with different case, and counts once.
        XCTAssertEqual(traits.tags, ["#Travel"])
        XCTAssertEqual(traits.features, [.attachment, .checklist, .table, .link, .image])
        XCTAssertEqual(traits.links, ["https://example.com/docs", "https://example.org/a"])
        // "Trip plan", "Book  and  docs" (tags are not words), "Passport".
        XCTAssertEqual(traits.wordCount, 2 + 3 + 1)
    }

    func testFilterAppliesEveryCondition() {
        let traits = NoteTraits(content: sample)
        // Tags come from the database's tag records, the same ones `keywords` uses.
        let tags = [TopoText.Note.Tag("#Travel")!]
        XCTAssertTrue(
            NoteFilter(tags: ["#travel"], features: [.table, .checklist]).matches(tags: tags)
        )
        XCTAssertTrue(NoteFilter(tags: ["#travel"]).matches(tags: tags))
        XCTAssertFalse(NoteFilter(tags: ["travel", "work"]).matches(tags: tags))
        XCTAssertFalse(NoteFilter(features: [.drawing]).matches(traits))
        XCTAssertTrue(NoteFilter(minimumWords: 6, maximumWords: 6).matches(traits))
        XCTAssertFalse(NoteFilter(minimumWords: 7).matches(traits))
        XCTAssertFalse(NoteFilter(maximumWords: 5).matches(traits))
        XCTAssertTrue(NoteFilter().isEmpty)
        XCTAssertFalse(NoteFilter(isPinned: true).needsContents)
        // A tag filter reads tag records, not the note's text.
        XCTAssertTrue(NoteFilter(tags: ["a"]).needsTags)
        XCTAssertFalse(NoteFilter(tags: ["a"]).needsContents)
    }

    func testFilterMatchesFlagsAndCreationRange() {
        let day = Date(timeIntervalSinceReferenceDate: 100_000)
        let filter = NoteFilter(isPinned: true, createdStart: day, createdEnd: day.addingTimeInterval(60))
        XCTAssertTrue(filter.matches(isPinned: true, isLocked: false, creationDate: day))
        XCTAssertFalse(filter.matches(isPinned: false, isLocked: false, creationDate: day))
        // The end of the range is exclusive, and a note without a date can't be in a range.
        XCTAssertFalse(filter.matches(isPinned: true, isLocked: false, creationDate: day.addingTimeInterval(60)))
        XCTAssertFalse(filter.matches(isPinned: true, isLocked: false, creationDate: nil))
        XCTAssertFalse(NoteFilter(isLocked: false).matches(isPinned: false, isLocked: true, creationDate: nil))
    }

    func testNormalizedTag() {
        XCTAssertEqual(NoteFilter.normalizedTag(" ##Groceries "), "Groceries")
        XCTAssertNil(NoteFilter.normalizedTag("#"))
    }

    func testAttachmentValuesLeaveOutInlineTextAndReportSizes() {
        let values = attachmentValues(in: sample) { $0.fileName == nil ? nil : 2_048 }.values
        XCTAssertEqual(values.count, 3)
        let image = values.compactMap(\.objectValue).first { $0["kind"] == "image" }
        XCTAssertEqual(image?["name"], "I1.jpg")
        XCTAssertEqual(image?["encodingFormat"], "public.jpeg")
        XCTAssertEqual(image?["contentSize"], .int(2_048))
        let web = values.compactMap(\.objectValue).first { $0["kind"] == "webLink" }
        XCTAssertEqual(web?["url"], "https://example.org/a")
        XCTAssertNil(web?["contentSize"])
    }

    private func scan(_ id: String, type: String, recognized: String?) -> Run {
        Run(
            text: "\u{FFFC}",
            attachment: Attachment(id: Attachment.ID(id)!, typeIdentifier: type, recognizedText: recognized)
        )
    }

    func testRecognizedTextIsLabeledTrimmedAndOmittedWhenEmpty() {
        let image = Attachment(id: Attachment.ID("I1")!, typeIdentifier: "public.jpeg", recognizedText: "  Receipt\n")
        XCTAssertEqual(recognizedTextProperties(of: image), ["recognizedText": "Receipt"])
        for empty in [nil, "", " \n "] {
            let blank = Attachment(id: Attachment.ID("I2")!, typeIdentifier: "public.jpeg", recognizedText: empty)
            XCTAssertTrue(recognizedTextProperties(of: blank).isEmpty)
        }
    }

    func testRecognizedTextKeepsOnlyTheFirstReadingOfEachLine() {
        // As Notes stores it: each line, then its other readings indented by a tab.
        let stored =
            "pick up the dry cleaning\n\tpick up the dry c1eaning\n\tpick upthe dry cleaning\nthen the bank\n\tthen the bark"
        let image = Attachment(id: Attachment.ID("I1")!, typeIdentifier: "public.png", recognizedText: stored)
        XCTAssertEqual(
            recognizedTextProperties(of: image),
            ["recognizedText": "pick up the dry cleaning\nthen the bank"]
        )
        let onlyAlternates = Attachment(id: Attachment.ID("I2")!, recognizedText: "\tstray reading")
        XCTAssertTrue(recognizedTextProperties(of: onlyAlternates).isEmpty)
    }

    func testRecognizedTextIsCutAndFlaggedPastTheLimit() {
        let long = Attachment(id: Attachment.ID("I1")!, recognizedText: String(repeating: "a", count: 25))
        let cut = recognizedTextProperties(of: long, limit: 10)
        XCTAssertEqual(cut["recognizedText"], .string(String(repeating: "a", count: 10)))
        XCTAssertEqual(cut["recognizedTextTruncated"], true)
        let exact = recognizedTextProperties(of: long, limit: 25)
        XCTAssertNil(exact["recognizedTextTruncated"])
    }

    func testAttachmentValuesAndImageTextCarryRecognizedText() {
        let content = Content(paragraphs: [
            Paragraph(runs: [scan("I1", type: "public.jpeg", recognized: "Invoice total")]),
            Paragraph(runs: [scan("I1", type: "public.jpeg", recognized: "Invoice total")]),
            Paragraph(runs: [scan("I2", type: "public.png", recognized: nil)]),
            Paragraph(runs: [attachment("T1", type: "com.apple.notes.inlinetextattachment.hashtag", text: "#bills")]),
        ])
        let listedResult = attachmentValues(in: content) { _ in nil }
        let listed = listedResult.values.compactMap(\.objectValue)
        XCTAssertFalse(listedResult.recognizedTextTruncated)
        XCTAssertEqual(listed.count, 2)
        XCTAssertEqual(listed[0]["recognizedText"], "Invoice total")
        XCTAssertNil(listed[1]["recognizedText"])

        let imageTextResult = imageTextValues(in: content)
        let imageText = imageTextResult.values.compactMap(\.objectValue)
        XCTAssertFalse(imageTextResult.truncated)
        XCTAssertEqual(imageText.count, 1)
        XCTAssertEqual(imageText[0]["@id"], .string("I1"))
        XCTAssertEqual(imageText[0]["kind"], "image")
        XCTAssertEqual(imageText[0]["recognizedText"], "Invoice total")
    }

    func testHandwritingTextIsLabeledSeparatelyFromRecognizedText() {
        let drawing = Attachment(
            id: Attachment.ID("D1")!,
            typeIdentifier: "com.apple.paper",
            recognizedText: "Sketch label",
            handwritingText: "  buy milk\n\tbuy m1lk\neggs "
        )
        XCTAssertEqual(handwritingTextProperties(of: drawing), ["handwritingText": "buy milk\neggs"])
        XCTAssertEqual(recognizedTextProperties(of: drawing), ["recognizedText": "Sketch label"])
        let blank = Attachment(id: Attachment.ID("D2")!, handwritingText: " \n")
        XCTAssertTrue(handwritingTextProperties(of: blank).isEmpty)
        let long = Attachment(id: Attachment.ID("D3")!, handwritingText: String(repeating: "a", count: 25))
        let cut = handwritingTextProperties(of: long, limit: 10)
        XCTAssertEqual(cut["handwritingText"], .string(String(repeating: "a", count: 10)))
        XCTAssertEqual(cut["handwritingTextTruncated"], true)
    }

    func testAttachmentValuesAndImageTextCarryHandwritingText() {
        let drawing = Run(
            text: "\u{FFFC}",
            attachment: Attachment(
                id: Attachment.ID("D1")!,
                typeIdentifier: "com.apple.paper",
                handwritingText: "buy milk"
            )
        )
        let content = Content(paragraphs: [Paragraph(runs: [drawing])])
        let listed = attachmentValues(in: content) { _ in nil }.values.compactMap(\.objectValue)
        XCTAssertEqual(listed[0]["handwritingText"], "buy milk")
        XCTAssertNil(listed[0]["recognizedText"])
        let imageText = imageTextValues(in: content).values.compactMap(\.objectValue)
        XCTAssertEqual(imageText.count, 1)
        XCTAssertEqual(imageText[0]["@id"], .string("D1"))
        XCTAssertEqual(imageText[0]["handwritingText"], "buy milk")
    }

    func testWholeResultLimitCapsRecognizedTextAcrossAttachments() {
        let content = Content(paragraphs: [
            Paragraph(runs: [scan("I1", type: "public.jpeg", recognized: String(repeating: "a", count: 8))]),
            Paragraph(runs: [scan("I2", type: "public.jpeg", recognized: String(repeating: "b", count: 8))]),
            Paragraph(runs: [scan("I3", type: "public.jpeg", recognized: String(repeating: "c", count: 8))]),
        ])

        let imageText = imageTextValues(in: content, limit: 10, totalLimit: 12)
        XCTAssertTrue(imageText.truncated)
        let imageObjects = imageText.values.compactMap(\.objectValue)
        XCTAssertEqual(imageObjects.count, 2)
        XCTAssertEqual(imageObjects[0]["recognizedText"], .string(String(repeating: "a", count: 8)))
        XCTAssertNil(imageObjects[0]["recognizedTextTruncated"])
        XCTAssertEqual(imageObjects[1]["recognizedText"], .string(String(repeating: "b", count: 4)))
        XCTAssertEqual(imageObjects[1]["recognizedTextTruncated"], true)

        let attachments = attachmentValues(in: content, recognizedTextLimit: 10, recognizedTextTotalLimit: 12) { _ in
            nil
        }
        XCTAssertTrue(attachments.recognizedTextTruncated)
        let attachmentObjects = attachments.values.compactMap(\.objectValue)
        // Every attachment stays in the list; only the text past the total limit is left out.
        XCTAssertEqual(attachmentObjects.count, 3)
        XCTAssertEqual(attachmentObjects[0]["recognizedText"], .string(String(repeating: "a", count: 8)))
        XCTAssertEqual(attachmentObjects[1]["recognizedText"], .string(String(repeating: "b", count: 4)))
        XCTAssertEqual(attachmentObjects[1]["recognizedTextTruncated"], true)
        XCTAssertNil(attachmentObjects[2]["recognizedText"])
    }

    func testWholeResultLimitFlagsOnlyWhenTextIsLeftOut() {
        let exact = Content(paragraphs: [
            Paragraph(runs: [scan("I1", type: "public.jpeg", recognized: String(repeating: "a", count: 6))]),
            Paragraph(runs: [scan("I2", type: "public.jpeg", recognized: String(repeating: "b", count: 6))]),
            Paragraph(runs: [scan("I3", type: "public.png", recognized: nil)]),
        ])
        XCTAssertFalse(imageTextValues(in: exact, limit: 10, totalLimit: 12).truncated)
        XCTAssertFalse(
            attachmentValues(in: exact, recognizedTextLimit: 10, recognizedTextTotalLimit: 12) { _ in nil }
                .recognizedTextTruncated
        )

        let overflow = Content(paragraphs: [
            Paragraph(runs: [scan("I1", type: "public.jpeg", recognized: String(repeating: "a", count: 6))]),
            Paragraph(runs: [scan("I2", type: "public.jpeg", recognized: String(repeating: "b", count: 6))]),
            Paragraph(runs: [scan("I3", type: "public.png", recognized: "left out")]),
        ])
        let imageOverflow = imageTextValues(in: overflow, limit: 10, totalLimit: 12)
        XCTAssertTrue(imageOverflow.truncated)
        XCTAssertEqual(imageOverflow.values.count, 2)
        let attachmentOverflow = attachmentValues(
            in: overflow,
            recognizedTextLimit: 10,
            recognizedTextTotalLimit: 12
        ) { _ in nil }
        XCTAssertTrue(attachmentOverflow.recognizedTextTruncated)
        XCTAssertEqual(attachmentOverflow.values.count, 3)
        XCTAssertNil(attachmentOverflow.values[2].objectValue?["recognizedText"])

        // Cutting one attachment at the per-attachment limit does not flag the whole-result limit.
        let singleLong = Content(paragraphs: [
            Paragraph(runs: [scan("I1", type: "public.jpeg", recognized: String(repeating: "a", count: 15))])
        ])
        let singleResult = imageTextValues(in: singleLong, limit: 10, totalLimit: 20)
        XCTAssertFalse(singleResult.truncated)
        XCTAssertEqual(singleResult.values[0].objectValue?["recognizedTextTruncated"], true)
    }

    func testFolderPathStopsAtUnknownParentsAndLoops() {
        let a = TopoText.Folder.ID("A")!
        let b = TopoText.Folder.ID("B")!
        let c = TopoText.Folder.ID("C")!
        let nodes = [
            FolderNode(id: a, name: "Work", parentID: nil),
            FolderNode(id: b, name: "Plans", parentID: a),
            FolderNode(id: c, name: "Orphan", parentID: TopoText.Folder.ID("missing")!),
        ]
        XCTAssertEqual(folderPath(of: b, in: nodes), "Work/Plans")
        XCTAssertEqual(folderPath(of: c, in: nodes), "Orphan")
        XCTAssertNil(folderPath(of: TopoText.Folder.ID("Z")!, in: nodes))
        let loop = [FolderNode(id: a, name: "A", parentID: b), FolderNode(id: b, name: "B", parentID: a)]
        XCTAssertEqual(folderPath(of: a, in: loop), "B/A")
    }

    func testStatisticsCountRecentlyDeletedApart() {
        var statistics = NoteStatistics()
        let early = Date(timeIntervalSinceReferenceDate: 1_000)
        let late = Date(timeIntervalSinceReferenceDate: 9_000)
        statistics.add(
            isPinned: true,
            isLocked: false,
            isRecentlyDeleted: false,
            account: "iCloud",
            modificationDate: late
        )
        statistics.add(
            isPinned: false,
            isLocked: true,
            isRecentlyDeleted: false,
            account: "iCloud",
            modificationDate: early
        )
        statistics.add(
            isPinned: true,
            isLocked: false,
            isRecentlyDeleted: true,
            account: "iCloud",
            modificationDate: nil
        )
        let object = statistics.value.objectValue
        XCTAssertEqual(object?["numberOfItems"], .int(2))
        XCTAssertEqual(object?["numberOfPinnedItems"], .int(1))
        XCTAssertEqual(object?["numberOfLockedItems"], .int(1))
        XCTAssertEqual(object?["numberOfRecentlyDeletedItems"], .int(1))
        XCTAssertEqual(object?["numberOfItemsByAccount"]?.objectValue?["iCloud"], .int(2))
        XCTAssertEqual(object?["oldestDateModified"], .string(early.formatted(.iso8601)))
        XCTAssertNil(object?["description"])
    }

    func testNoteURLUsesTheIdentifier() {
        XCTAssertEqual(
            noteURL(for: TopoText.Note.ID("ABC-123")!),
            "notes://showNote?identifier=ABC-123"
        )
    }

    // MARK: - Search

    private struct FakeNote: FilterableNote {
        var id: TopoText.Note.ID
        var isPinned = false
        var isLocked = false
        var creationDate: Date?
    }

    /// Notes numbered 0..<count, newest first. Every `matchEvery`th note matches the text query.
    /// An unreadable note is reported as unreadable and matches only if its number does,
    /// as a note whose text can't be read can't match a text query.
    private final class FakeSource: NoteSearchSource {
        let count: Int
        let matchEvery: Int
        var unreadable: Set<Int> = []
        var tagsAvailable = true
        var requests: [TopoText.Note.FetchRequest] = []
        var scanned = 0

        init(count: Int, matchEvery: Int) {
            self.count = count
            self.matchEvery = matchEvery
        }

        private func position(of cursor: TopoText.Note.FetchRequest.Cursor?) -> Int {
            guard let cursor else { return 0 }
            return Int(cursor.description.split(separator: ":")[2])!
        }

        func search(_ request: TopoText.Note.FetchRequest) throws -> SearchPage<FakeNote> {
            requests.append(request)
            var index = position(of: request.cursor)
            var notes: [FakeNote] = []
            var ids: [TopoText.Note.ID] = []
            var examined = 0
            while index < count, examined < request.scanLimit, notes.count < request.limit {
                examined += 1
                if unreadable.contains(index) { ids.append(.init("N\(index)")!) }
                if index % matchEvery == 0 {
                    notes.append(FakeNote(id: .init("N\(index)")!))
                }
                index += 1
            }
            scanned += examined
            return SearchPage(
                notes: notes,
                nextCursor: index < count ? .init("s:1:\(index)") : nil,
                scannedNoteCount: examined,
                unreadableNoteIDs: ids
            )
        }

        func tags(for ids: [TopoText.Note.ID]) throws -> [TopoText.Note.ID: [TopoText.Note.Tag]]? {
            tagsAvailable ? [:] : nil
        }

        func content(for id: TopoText.Note.ID) throws -> TopoText.Note.Content {
            throw NotesError.noteNotFound(id)
        }
    }

    func testSearchNeverScansPastTheBudgetWithASparseFilter() throws {
        // Matches are sparse and the filter rejects them all, so the search keeps asking for more.
        let source = FakeSource(count: 20_000, matchEvery: 300)
        let request = TopoText.Note.FetchRequest(query: "x", limit: 30)
        let page = try searchNotes(
            request,
            filter: NoteFilter(isPinned: true),
            scanLimit: 2_500,
            contentReadLimit: 500,
            in: source
        )
        XCTAssertLessThanOrEqual(source.scanned, 2_500)
        XCTAssertEqual(page.stoppedEarly, .metadataScan)
        XCTAssertNotNil(page.nextCursor)
    }

    func testSearchKeepsUnreadableNotesOnceWhetherOrNotTheyMatch() throws {
        // N0 matches and N3 doesn't; both are reported, and only N0 is returned.
        let source = FakeSource(count: 10, matchEvery: 1_000)
        source.unreadable = [0, 3]
        let page = try searchNotes(
            TopoText.Note.FetchRequest(query: "x", limit: 10),
            filter: NoteFilter(),
            scanLimit: 100,
            contentReadLimit: 500,
            in: source
        )
        XCTAssertEqual(page.unreadableNoteIDs.map(\.description), ["N0", "N3"])
        XCTAssertEqual(page.notes.map(\.id.description), ["N0"])
    }

    func testSearchReportsAnUnreadableNoteOnceWhenItsContentsAreNeeded() throws {
        let source = FakeSource(count: 10, matchEvery: 1_000)
        source.unreadable = [0]
        // The filter needs contents, and the fake can't supply them, so N0 is
        // unreadable both in the search and when its contents are read.
        let page = try searchNotes(
            TopoText.Note.FetchRequest(query: "x", limit: 10),
            filter: NoteFilter(minimumWords: 1),
            scanLimit: 100,
            contentReadLimit: 500,
            in: source
        )
        XCTAssertEqual(page.unreadableNoteIDs.map(\.description), ["N0"])
        XCTAssertTrue(page.notes.isEmpty)
    }

    func testSearchCarriesTheCursorOfThePage() throws {
        let source = FakeSource(count: 100, matchEvery: 1)
        let page = try searchNotes(
            TopoText.Note.FetchRequest(limit: 5),
            filter: NoteFilter(),
            scanLimit: 2_000,
            contentReadLimit: 500,
            in: source
        )
        XCTAssertEqual(page.notes.count, 5)
        XCTAssertEqual(page.nextCursor?.description, "s:1.0:5")
        let next = try searchNotes(
            TopoText.Note.FetchRequest(limit: 5, cursor: page.nextCursor),
            filter: NoteFilter(),
            scanLimit: 2_000,
            contentReadLimit: 500,
            in: source
        )
        XCTAssertEqual(next.notes.first?.id.description, "N5")
    }

    func testTagFilterFailsWhenTagRecordsCannotBeRead() {
        let source = FakeSource(count: 10, matchEvery: 1)
        source.tagsAvailable = false
        XCTAssertThrowsError(
            try searchNotes(
                TopoText.Note.FetchRequest(limit: 5),
                filter: NoteFilter(tags: ["a"]),
                scanLimit: 100,
                contentReadLimit: 500,
                in: source
            )
        ) { XCTAssertTrue($0 is NoteTagsUnavailableError) }
    }

    func testFindsTheFolderAndNoteAScriptCreated() {
        let a = TopoText.Folder.ID("A")!
        let b = TopoText.Folder.ID("B")!
        let c = TopoText.Folder.ID("C")!
        let nodes = [
            FolderNode(id: a, name: "Work", parentID: nil, accountName: "iCloud"),
            FolderNode(id: b, name: "Ideas", parentID: a, accountName: "iCloud"),
            FolderNode(id: c, name: "Ideas", parentID: nil, accountName: "On My Mac"),
        ]
        XCTAssertEqual(
            folderIDs(atPath: ["Work", "Ideas"], defaultFolderName: "", accountName: "iCloud", among: nodes),
            [b]
        )
        XCTAssertEqual(folderIDs(atPath: [], defaultFolderName: "Ideas", accountName: "On My Mac", among: nodes), [c])

        let now = Date()
        let one = NoteCandidate(id: .init("1")!, title: "Plan", creationDate: now)
        let old = NoteCandidate(id: .init("2")!, title: "Plan", creationDate: now.addingTimeInterval(-3_600))
        let other = NoteCandidate(id: .init("3")!, title: "Plan B", creationDate: now)
        XCTAssertEqual(
            uniqueNewNoteID(title: "Plan", createdAfter: now.addingTimeInterval(-60), among: [one, old, other]),
            .init("1")!
        )
        // Two new notes with the title: no guess.
        let twin = NoteCandidate(id: .init("4")!, title: "Plan", creationDate: now)
        XCTAssertNil(uniqueNewNoteID(title: "Plan", createdAfter: now.addingTimeInterval(-60), among: [one, twin]))
        XCTAssertNil(uniqueNewNoteID(title: "Plan", createdAfter: now.addingTimeInterval(-60), among: [old]))
    }
}
