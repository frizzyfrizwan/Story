import PDFKit
import XCTest
@testable import Folio

/// The free first form: whose it is, when it is used up, and what gives it back.
@MainActor
final class FirstFormTests: XCTestCase {
    private var library: LibraryStore!
    private var defaults: UserDefaults!
    private var created: [UUID] = []

    override func setUp() async throws {
        library = LibraryStore()
        defaults = .fresh()
        // Another test's leftovers must not look like a started form.
        for record in library.documents where record.holdsFreeAnswers { library.setFreeFillPages([], for: record.id) }
    }

    override func tearDown() async throws {
        for id in Set(created) { library.delete(id) }
        created = []
    }

    private func offer(isOn: Bool = true) -> FirstFormOffer { FirstFormOffer(library: library, isOn: isOn, defaults: defaults) }

    private func open(_ record: DocumentRecord) throws -> EditorViewModel {
        EditorViewModel(record: record, document: try XCTUnwrap(PDFDocument(url: library.fileURL(for: record.id))), library: library)
    }

    private func makeForm(_ name: String = "Form", sample: Bool = false) async throws -> EditorViewModel {
        let record = try await library.add(document: SampleForm.english(), name: "\(name) \(UUID().uuidString.prefix(5))", isScanned: false, isSample: sample)
        created.append(record.id)
        return try open(record)
    }

    private func signature() throws -> UIImage {
        try XCTUnwrap(SignaturePadView.renderTyped("Jane Appleseed")).trimmedToOpaqueBounds()
    }

    /// Only typed answers on page 1, or everything, as the fill screen does.
    @discardableResult
    private func fill(_ model: EditorViewModel, onlyTyping: Bool = false, free: Bool = true) async throws -> Int {
        let spots = await model.detectFormFields()
        let items = EditorViewModel.fillItems(for: spots, profile: SampleForm.profile(.english)).filter { !onlyTyping || !$0.spot.field.isMark }
        return model.applyFill(items, signature: try signature(), initials: try signature(), asFreeForm: free)
    }

    private func sendCopy(_ source: ShareSource, completed: Bool = true, offer: FirstFormOffer, isPro: Bool = false, settings: AppSettings? = nil) async throws -> ShareReviewModel {
        let review = ShareReviewModel(source: source)
        review.start()
        try await wait { review.stage == .review }
        review.build()
        try await wait { if case .ready = review.stage { true } else { false } }
        _ = review.handOver(completed, settings: settings ?? AppSettings(defaults: defaults), offer: offer, isPro: isPro)
        return review
    }

    private func wait(_ condition: () -> Bool) async throws {
        for _ in 0..<600 where !condition() { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertTrue(condition())
    }

    // MARK: The switch

    func testTheOfferIsOnInThisBuildAndCanBeSwitchedOff() async throws {
        XCTAssertTrue(FeatureOptions.firstRealFormFreeByDefault)
        let model = try await makeForm()
        XCTAssertEqual(offer().access(to: model.record), .open)
        XCTAssertEqual(offer(isOn: false).access(to: model.record), .usedUp)
        XCTAssertFalse(offer(isOn: false).isUnused)
    }

    /// Rolling back with a form half done: nothing is lost or locked, and
    /// switching the offer on again finds everything as it was.
    func testRollingBackKeepsUnfinishedWork() async throws {
        let model = try await makeForm()
        try await fill(model)
        await model.saveNow()
        let off = offer(isOn: false)
        let reopened = try open(try XCTUnwrap(library.document(id: model.record.id)))
        XCTAssertTrue(reopened.document.string?.contains("Jane Appleseed") == true || reopened.document.allPages.contains { !$0.annotations.isEmpty })
        XCTAssertEqual(off.access(to: reopened.record), .usedUp)
        _ = try await sendCopy(reopened.shareSource(), offer: off)
        XCTAssertEqual(offer().access(to: reopened.record), .mine, "Sending it is noted, so switching back on doesn't give a second form")
        let next = try await makeForm("Next")
        XCTAssertEqual(offer().access(to: next.record), .usedUp)
    }

    // MARK: Starting and finishing

    func testFillingStartsItAndOnlyASentCopyUsesItUp() async throws {
        let model = try await makeForm()
        let next = try await makeForm("Next")
        let offer = offer()
        try await fill(model)
        XCTAssertEqual(offer.access(to: model.record), .mine)
        XCTAssertEqual(offer.access(to: next.record), .startedElsewhere(try XCTUnwrap(library.document(id: model.record.id))))
        XCTAssertNil(offer.finishedID, "Filling isn't finishing")

        // Making the copy, looking at it and cancelling the share sheet.
        let settings = AppSettings(defaults: defaults)
        let cancelled = try await sendCopy(model.shareSource(), completed: false, offer: offer, settings: settings)
        XCTAssertNil(offer.finishedID)
        XCTAssertEqual(settings.finishedExports, 0)

        // The same copy is sent after all, and iOS reports it twice.
        XCTAssertTrue(cancelled.handOver(true, settings: settings, offer: offer, isPro: false))
        XCTAssertFalse(cancelled.handOver(true, settings: settings, offer: offer, isPro: false))
        XCTAssertEqual(offer.finishedID, model.record.id)
        XCTAssertEqual(settings.finishedExports, 1, "Reported twice, counted once")
        cancelled.discardFile()

        XCTAssertEqual(offer.access(to: model.record), .mine, "The finished form can still be changed and sent again")
        XCTAssertEqual(offer.access(to: next.record), .usedUp, "The next real form is where Pro comes in")
        XCTAssertFalse(offer.isUnused)
    }

    func testThePracticeFormNeverTouchesTheOffer() async throws {
        let practice = try await makeForm("Practice", sample: true)
        let offer = offer()
        let settings = AppSettings(defaults: defaults)
        try await fill(practice, free: false)
        _ = try await sendCopy(practice.shareSource(), offer: offer, settings: settings)
        XCTAssertNil(offer.finishedID)
        XCTAssertEqual(settings.finishedExports, 0, "Practice doesn't count towards a rating request either")
        let copy = try await library.duplicate(practice.record.id)
        created.append(copy.id)
        XCTAssertTrue(copy.isSampleDocument, "A copy of the practice form is still practice")
        let mine = try await makeForm()
        XCTAssertEqual(offer.access(to: mine.record), .open)
    }

    func testAProOwnerNeverUsesItUp() async throws {
        let model = try await makeForm()
        let offer = offer()
        // Started free, bought Pro half way, finished as an owner.
        try await fill(model, onlyTyping: true)
        _ = try await sendCopy(model.shareSource(), offer: offer, isPro: true)
        XCTAssertNil(offer.finishedID)
        let other = try await makeForm("Other")
        try await fill(other, free: false)
        XCTAssertFalse(other.record.holdsFreeAnswers)
    }

    func testACopyWithoutFolioAnswersDoesNotCount() async throws {
        let offer = offer()
        let byHand = try await makeForm("By hand")
        _ = try await sendCopy(byHand.shareSource(), offer: offer)
        XCTAssertNil(offer.finishedID)

        // One page of the free form that Folio didn't touch.
        let model = try await makeForm()
        let spots = await model.detectFormFields()
        let items = EditorViewModel.fillItems(for: spots, profile: SampleForm.profile(.english)).filter { $0.spot.pageIndex == spots[0].pageIndex }
        model.applyFill(items, signature: try signature(), initials: try signature(), asFreeForm: true)
        let filled = try XCTUnwrap(model.record.freeFillPages)
        let untouched = try XCTUnwrap(model.document.pageIndices.first { !filled.contains($0) })
        XCTAssertFalse(model.shareSource(pages: [untouched]).hasFreeAnswers)
        XCTAssertTrue(model.shareSource(pages: [untouched, filled[0]]).hasFreeAnswers)
        _ = try await sendCopy(model.shareSource(pages: [untouched]), offer: offer)
        XCTAssertNil(offer.finishedID)
    }

    // MARK: Giving it back

    func testUndoRestoreAndDeleteGiveItBack() async throws {
        let next = try await makeForm("Next")
        let offer = offer()
        for onlyTyping in [true, false] {
            let model = try await makeForm()
            try await fill(model, onlyTyping: onlyTyping)
            XCTAssertNotEqual(offer.access(to: next.record), .open)
            model.undo()
            XCTAssertFalse(model.record.holdsFreeAnswers)
            XCTAssertFalse(model.shareSource().hasFreeAnswers, "An undone fill isn't in the copy")
            XCTAssertEqual(offer.access(to: next.record), .open)
            model.redo()
            XCTAssertTrue(model.record.holdsFreeAnswers)
            await model.saveNow()
            await model.revertToOriginal()
            XCTAssertEqual(offer.access(to: next.record), .open)
            try await fill(model, onlyTyping: onlyTyping)
            library.delete(model.record.id)
            XCTAssertEqual(offer.access(to: next.record), .open)
        }
    }

    func testDeletingAFinishedFormDoesNotGiveAnother() async throws {
        let model = try await makeForm()
        let offer = offer()
        try await fill(model)
        _ = try await sendCopy(model.shareSource(), offer: offer)
        library.delete(model.record.id)
        let next = try await makeForm("Next")
        XCTAssertEqual(offer.access(to: next.record), .usedUp)
        XCTAssertEqual(self.offer().access(to: next.record), .usedUp, "Also after Folio restarts")
    }

    func testMovingToAnotherFormKeepsTheFirstOneAndStopsThere() async throws {
        let first = try await makeForm("First"), second = try await makeForm("Second"), third = try await makeForm("Third")
        let offer = offer()
        try await fill(first)
        try await fill(second)
        XCTAssertTrue(first.record.holdsFreeAnswers, "The answers in the first form stay")
        XCTAssertEqual(offer.access(to: first.record), .mine)
        XCTAssertEqual(offer.access(to: second.record), .mine)
        XCTAssertEqual(offer.access(to: third.record), .usedUp, "Moving on isn't a way to fill any number of forms")
        // Giving one up makes room again.
        library.delete(first.record.id)
        if case .startedElsewhere = offer.access(to: third.record) {} else { XCTFail() }
        // Finishing one uses the offer up. The other keeps its answers and can still be sent.
        _ = try await sendCopy(second.shareSource(), offer: offer)
        XCTAssertEqual(offer.access(to: third.record), .usedUp)
    }

    /// A duplicate holds the same answers, so it is not a second free form.
    func testADuplicateIsTheSameFreeForm() async throws {
        let first = try await makeForm("First"), second = try await makeForm("Second"), third = try await makeForm("Third")
        let offer = offer()
        try await fill(first)
        await first.saveNow()
        let twin = try await library.duplicate(first.record.id)
        let again = try await library.duplicate(twin.id)
        defer { [twin, again].forEach { library.delete($0.id) } }
        XCTAssertEqual(offer.access(to: twin), .mine)
        XCTAssertTrue(offer.isUnused, "Home still says the first form is free, and it is")
        if case .startedElsewhere = offer.access(to: second.record) {} else { XCTFail("Nothing was finished, so the offer can still move") }

        try await fill(second)
        XCTAssertEqual(offer.access(to: third.record), .usedUp)
        XCTAssertFalse(offer.isUnused, "Home stops promising what the next form can't have")
        XCTAssertTrue(offer.isHeldTwice)
        // What the screen says to do about it works.
        await second.saveNow()
        await second.revertToOriginal()
        if case .startedElsewhere = offer.access(to: third.record) {} else { XCTFail() }
        XCTAssertTrue(offer.isUnused)
        // It also holds after Folio restarts, and once a copy is sent.
        XCTAssertEqual(LibraryStore().document(id: again.id)?.freeFormID, first.record.id)
        _ = try await sendCopy(first.shareSource(), offer: offer)
        XCTAssertFalse(offer.isHeldTwice)
        XCTAssertEqual(offer.access(to: third.record), .usedUp)
        // Sending a corrected copy of the same form stays free, from either.
        XCTAssertEqual(offer.access(to: twin), .mine)
        XCTAssertEqual(self.offer().access(to: again), .mine)
    }

    /// "Restore original" on a duplicate brings back the empty form. If it
    /// brought back the answers, they would no longer count as free ones.
    func testADuplicateRestoresToTheEmptyForm() async throws {
        let first = try await makeForm("First")
        let blank = try XCTUnwrap(first.document.page(at: 0)?.annotations.count)
        let offer = offer()
        try await fill(first)
        await first.saveNow()
        let twin = try await library.duplicate(first.record.id)
        defer { library.delete(twin.id) }
        XCTAssertGreaterThan(PDFDocument(url: library.fileURL(for: twin.id))?.page(at: 0)?.annotations.count ?? 0, blank)
        XCTAssertTrue(twin.hasOriginalBackup)
        let restored = try await library.revertToOriginal(twin.id)
        XCTAssertEqual(restored.page(at: 0)?.annotations.count, blank)
        XCTAssertEqual(library.document(id: twin.id)?.holdsFreeAnswers, false)
        XCTAssertEqual(offer.access(to: first.record), .mine)
    }

    // MARK: Edits, restarts, upgrades

    func testTheMarkFollowsThePagesThroughOtherEdits() async throws {
        let model = try await makeForm()
        try await fill(model)
        let filled = try XCTUnwrap(model.record.freeFillPages)
        XCTAssertFalse(filled.isEmpty)
        model.insertBlankPage(after: -1)
        XCTAssertEqual(model.record.freeFillPages, filled.map { $0 + 1 })
        model.reorder(to: Array(model.document.pageIndices.reversed()))
        let last = model.pageCount - 1
        XCTAssertEqual(model.record.freeFillPages, filled.map { last - ($0 + 1) }.sorted())
        model.undo()
        model.duplicate(page: filled[0] + 1)
        XCTAssertEqual(model.record.freeFillPages?.count, filled.count + 1, "A copied page has the answers too")
        model.delete(pages: try XCTUnwrap(model.record.freeFillPages))
        XCTAssertFalse(model.record.holdsFreeAnswers, "With those pages gone nothing free is left")
    }

    func testAnUnfinishedFormSurvivesARestart() async throws {
        let model = try await makeForm()
        try await fill(model)
        await model.saveNow()
        // Folio starts again and reads everything from disk.
        let freshLibrary = LibraryStore()
        let freshOffer = FirstFormOffer(library: freshLibrary, isOn: true, defaults: defaults)
        let record = try XCTUnwrap(freshLibrary.document(id: model.record.id))
        XCTAssertEqual(record.freeFillPages, model.record.freeFillPages)
        XCTAssertEqual(freshOffer.access(to: record), .mine)
        let reopened = EditorViewModel(record: record, document: try XCTUnwrap(PDFDocument(url: freshLibrary.fileURL(for: record.id))), library: freshLibrary)
        _ = try await sendCopy(reopened.shareSource(), offer: freshOffer)
        XCTAssertEqual(freshOffer.finishedID, record.id)
        XCTAssertEqual(offer().finishedID, record.id, "Used up is remembered")
    }

    func testANoteFromVersion101CarriesOnAsUnfinished() async throws {
        let model = try await makeForm()
        defaults.set(model.record.id.uuidString, forKey: FirstFormOffer.oldKey)
        let offer = offer()
        XCTAssertNil(defaults.string(forKey: FirstFormOffer.oldKey))
        XCTAssertNil(offer.finishedID)
        XCTAssertEqual(offer.access(to: try XCTUnwrap(library.document(id: model.record.id))), .mine)

        // The form it named is gone: nothing is held against anyone.
        library.setFreeFillPages([], for: model.record.id)
        defaults.set(UUID().uuidString, forKey: FirstFormOffer.oldKey)
        XCTAssertEqual(self.offer().access(to: model.record), .open)
    }

    func testAFinishedFormCannotGrowIntoASecondOne() async throws {
        let model = try await makeForm()
        let offer = offer()
        try await fill(model)
        _ = try await sendCopy(model.shareSource(), offer: offer)
        XCTAssertEqual(offer.access(to: model.record), .mine)
        model.insert(document: SampleForm.english(), at: model.pageCount, name: "Merge")
        await model.saveNow()
        XCTAssertEqual(offer.access(to: model.record), .usedUp)
        XCTAssertTrue(model.shareSource().hasFreeAnswers)
    }

    func testAnEditableExportCountsOnlyWhenItHoldsAnswers() async throws {
        let offer = offer()
        let model = try await makeForm()
        offer.noteFinished(model.record.id, hasFreeAnswers: model.record.holdsFreeAnswers, isPro: false)
        XCTAssertNil(offer.finishedID)
        try await fill(model)
        offer.noteFinished(model.record.id, hasFreeAnswers: model.record.holdsFreeAnswers, isPro: false)
        XCTAssertEqual(offer.finishedID, model.record.id)
    }

    // MARK: The finished copy

    func testTheSentCopyHoldsTheAnswersAndTheDocumentStaysEditable() async throws {
        let model = try await makeForm()
        let spots = await model.detectFormFields()
        var items = EditorViewModel.fillItems(for: spots, profile: SampleForm.profile(.english))
        let index = try XCTUnwrap(items.firstIndex { $0.value == "Jane Appleseed" })
        items[index].value = "Jane Q. Appleseed"
        model.applyFill(items, signature: try signature(), initials: try signature(), asFreeForm: true)
        let review = try await sendCopy(model.shareSource(), offer: offer())
        guard case .ready(let file) = review.stage else { return XCTFail() }
        let copy = try XCTUnwrap(PDFDocument(url: file.url))
        XCTAssertEqual(copy.pageCount, model.pageCount)
        XCTAssertTrue(copy.string?.contains("Jane Q. Appleseed") == true, "The corrected answer is in the copy")
        XCTAssertFalse(copy.string?.localizedCaseInsensitiveContains("Folio") == true, "No mark of Folio's is added")
        XCTAssertTrue(copy.allPages.allSatisfy(\.annotations.isEmpty), "The edits are locked in")
        XCTAssertTrue(model.canUndo)
        let original = try XCTUnwrap(PDFDocument(url: library.originalURL(for: model.record.id)))
        XCTAssertFalse(original.string?.contains("Jane Q. Appleseed") == true, "The original is kept as it came")
        review.discardFile()
    }
}

// MARK: - Not losing work

@MainActor
final class SafeSavingTests: XCTestCase {
    private var library: LibraryStore!

    override func setUp() async throws { library = LibraryStore() }

    private func add(_ name: String) async throws -> DocumentRecord {
        try await library.add(document: SampleForm.english(), name: "\(name) \(UUID().uuidString.prefix(5))", isScanned: false)
    }

    func testRenamingWhileSavingIsKept() async throws {
        let record = try await add("Saving")
        defer { library.delete(record.id) }
        let document = try XCTUnwrap(PDFDocument(url: library.fileURL(for: record.id)))
        async let saved = library.persist(document, for: record.id)
        await Task.yield()
        let name = "Renamed \(UUID().uuidString.prefix(5))"
        library.rename(record.id, to: name)
        _ = try await saved
        XCTAssertEqual(library.document(id: record.id)?.name, name)
    }

    func testDeletingWhileSavingLeavesNoFileBehind() async throws {
        let record = try await add("Deleting")
        let document = try XCTUnwrap(PDFDocument(url: library.fileURL(for: record.id)))
        let saving = Task { try await library.persist(document, for: record.id) }
        await Task.yield()
        library.delete(record.id)
        _ = await saving.result
        XCTAssertNil(library.document(id: record.id))
        XCTAssertFalse(FileManager.default.fileExists(atPath: library.fileURL(for: record.id).path))
    }

    func testAFileOpenedFromAnotherAppLeavesNoSecondCopy() async throws {
        let documents = library.rootURL.deletingLastPathComponent()
        let inbox = documents.appendingPathComponent("Inbox", isDirectory: true)
        try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
        let received = inbox.appendingPathComponent("Lease \(UUID().uuidString.prefix(5)).pdf")
        XCTAssertTrue(SampleForm.english().write(to: received))
        let record = try await library.importFile(at: received)
        XCTAssertFalse(FileManager.default.fileExists(atPath: received.path))
        library.delete(record.id)

        // A file that isn't in the Inbox is someone's own and stays.
        let theirs = FileManager.default.temporaryDirectory.appendingPathComponent("Theirs \(UUID().uuidString).pdf")
        XCTAssertTrue(SampleForm.english().write(to: theirs))
        let second = try await library.importFile(at: theirs)
        XCTAssertTrue(FileManager.default.fileExists(atPath: theirs.path))
        library.delete(second.id)
        try? FileManager.default.removeItem(at: theirs)
    }

    func testALockedFileFromAnotherAppAsksForItsPassword() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Locked \(UUID().uuidString).pdf")
        XCTAssertTrue(SampleForm.english().write(to: url, withOptions: [.userPasswordOption: "folio", .ownerPasswordOption: "folio"]))
        defer { try? FileManager.default.removeItem(at: url) }
        let router = Router()
        await router.open(externalURL: url, library: library)
        XCTAssertEqual(router.lockedURL, url)
        XCTAssertNil(router.alertMessage)
        XCTAssertTrue(router.path.isEmpty)
        let record = try await library.importFile(at: url, password: "folio")
        defer { library.delete(record.id) }
        XCTAssertEqual(record.pageCount, 3)
    }

    func testOnlyOneWindowEditsADocument() async throws {
        let record = try await add("Windows")
        defer { library.delete(record.id) }
        let document = try XCTUnwrap(PDFDocument(url: library.fileURL(for: record.id)))
        let first = EditorViewModel(record: record, document: document, library: library)
        library.openEditor(first)
        first.insertBlankPage(after: 0)
        XCTAssertTrue(library.editors[record.id] === first)
        // The second window takes over: everything is written first.
        await first.saveEverything()
        library.closeEditor(first)
        XCTAssertNil(library.editors[record.id])
        XCTAssertEqual(PDFDocument(url: library.fileURL(for: record.id))?.pageCount, 4)
        let second = EditorViewModel(record: record, document: document, library: library)
        library.openEditor(second)
        library.closeEditor(first)
        XCTAssertTrue(library.editors[record.id] === second, "A window that let go can't close another one's editor")
        // Work that ends late in the first window isn't written over the second one's.
        first.insertBlankPage(after: 0)
        await first.saveEverything()
        XCTAssertEqual(PDFDocument(url: library.fileURL(for: record.id))?.pageCount, 4)
        // Nor after the second window is done with it.
        first.retire()
        library.closeEditor(second)
        first.insertBlankPage(after: 0)
        await first.saveEverything()
        XCTAssertEqual(PDFDocument(url: library.fileURL(for: record.id))?.pageCount, 4, "What was open there is out of date")
    }

    /// Reading text or adding pages takes a while. Another window waits for it.
    func testAnotherWindowWaitsForWorkUnderWay() async throws {
        let record = try await add("Busy")
        defer { library.delete(record.id) }
        let document = try XCTUnwrap(PDFDocument(url: library.fileURL(for: record.id)))
        let first = EditorViewModel(record: record, document: document, library: library)
        library.openEditor(first)
        let photo = UIGraphicsImageRenderer(size: CGSize(width: 600, height: 800)).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 600, height: 800))
        }
        let work = Task { await first.appendPages(from: [photo], recognizeText: true, pageSize: .letter) }
        while !first.isBusy { await Task.yield() }
        let isSaved = await first.handOver()
        XCTAssertTrue(isSaved)
        XCTAssertFalse(first.isBusy)
        XCTAssertEqual(PDFDocument(url: library.fileURL(for: record.id))?.pageCount, 4, "The page that was being added is in the file")
        await work.value
    }

    /// Restoring the original wins over a save that had already begun.
    func testRestoringWhileSavingBringsBackTheOriginal() async throws {
        let record = try await add("Restore")
        defer { library.delete(record.id) }
        let document = try XCTUnwrap(PDFDocument(url: library.fileURL(for: record.id)))
        let model = EditorViewModel(record: record, document: document, library: library)
        model.insertBlankPage(after: 0)
        await model.saveNow()
        model.insertBlankPage(after: 0)
        let save = Task { await model.saveNow() }
        await Task.yield()
        await model.revertToOriginal()
        await save.value
        try await Task.sleep(for: .milliseconds(1300))
        XCTAssertEqual(PDFDocument(url: library.fileURL(for: record.id))?.pageCount, 3)
        XCTAssertEqual(model.pageCount, 3)
    }
}
