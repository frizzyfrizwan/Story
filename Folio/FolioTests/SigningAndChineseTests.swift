import PDFKit
import XCTest
@testable import Folio

// MARK: - Whose line is it

@MainActor
final class FormRolesTests: XCTestCase {
    private func spot(_ label: String, _ field: ProfileField = .signature, page: Int = 0, section: FormParty? = nil) -> FormFieldSpot {
        FormFieldSpot(pageIndex: page, field: field, label: label, rect: CGRect(x: 0, y: 0, width: 100, height: 14), widget: nil, section: section)
    }

    func testPartiesAreNamedInEnglishAndChinese() {
        XCTAssertEqual(FormParty.named(in: "Tenant Signature"), .tenant)
        XCTAssertEqual(FormParty.named(in: "Co-applicant signature"), .coApplicant, "Not read as applicant")
        XCTAssertEqual(FormParty.named(in: "Landlord's signature"), .landlord)
        XCTAssertEqual(FormParty.named(in: "FOR OFFICE USE ONLY"), .office)
        XCTAssertEqual(FormParty.named(in: "Witness"), .witness)
        XCTAssertEqual(FormParty.named(in: "承租人（乙方）签字"), .tenant)
        XCTAssertEqual(FormParty.named(in: "出租人（甲方）签字"), .landlord)
        XCTAssertEqual(FormParty.named(in: "共同申请人签名"), .coApplicant)
        XCTAssertEqual(FormParty.named(in: "以下由工作人员填写"), .office)
        XCTAssertEqual(FormParty.named(in: "紧急联系人电话"), .contact)
        XCTAssertNil(FormParty.named(in: "Signature"))
        XCTAssertNil(FormParty.named(in: "Management fees"), "Words inside other words don't count")
    }

    func testOtherPeoplesLinesStartOff() {
        let spots = [spot("Tenant Signature"), spot("Landlord Signature"), spot("Date received", .date, section: .office)]
        let roles = FormRoles(spots: spots)
        XCTAssertEqual(roles.owner(of: spots[0]), .mine)
        XCTAssertEqual(roles.owner(of: spots[1]), .someoneElse)
        XCTAssertEqual(roles.owner(of: spots[2]), .someoneElse)
        XCTAssertFalse(roles.needsChoice)
        let items = EditorViewModel.fillItems(for: spots, profile: SampleForm.profile(.english))
        XCTAssertEqual(items.map(\.isOn), [true, false, false])
    }

    func testTwoPeopleOnOnePageNeedAnAnswer() {
        let spots = [spot("Applicant signature"), spot("Co-applicant signature")]
        XCTAssertEqual(FormRoles(spots: spots).owner(of: spots[0]), .mine)
        XCTAssertEqual(FormRoles(spots: spots).owner(of: spots[1]), .someoneElse)

        let either = [spot("Buyer signature"), spot("Seller signature")]
        let roles = FormRoles(spots: either)
        XCTAssertTrue(roles.needsChoice)
        XCTAssertEqual(roles.owner(of: either[0]), .unsure)
        XCTAssertFalse(EditorViewModel.fillItems(for: either, profile: SampleForm.profile(.english)).contains(where: \.isOn), "Nothing is signed until the person says who they are")

        let asSeller = FormRoles(spots: either, me: .seller)
        XCTAssertEqual(asSeller.owner(of: either[1]), .mine)
        XCTAssertEqual(asSeller.owner(of: either[0]), .someoneElse)
        XCTAssertEqual(Set(asSeller.choices), [.buyer, .seller])
    }

    func testTwoBareSignatureLinesOnOnePageAreUnclear() {
        let spots = [spot("Signature"), spot("Signature"), spot("Signature", page: 1)]
        let roles = FormRoles(spots: spots)
        XCTAssertEqual(roles.owner(of: spots[0]), .unsure)
        XCTAssertEqual(roles.owner(of: spots[2]), .mine)
    }

    func testWordsNamingTheFieldDontMakeItSomeoneElses() {
        XCTAssertNil(spot("Employer:", .company).party, "“Employer:” asks for your employer")
        XCTAssertEqual(spot("Employer signature").party, .employer)
    }

    func testTheSampleFormKeepsToTheTenant() {
        let spots = FormDetector.detect(in: DemoSeeder.makeSampleForm())
        let roles = FormRoles(spots: spots)
        let office = spots.filter { $0.pageIndex == 0 && $0.rect.midY < 230 }
        XCTAssertTrue(office.allSatisfy { roles.owner(of: $0) == .someoneElse }, "\(office.map { "\($0.label) \(String(describing: $0.party))" })")
        let landlord = spots.filter { $0.pageIndex == 2 && $0.label.contains("Landlord") }
        XCTAssertFalse(landlord.isEmpty)
        XCTAssertTrue(landlord.allSatisfy { roles.owner(of: $0) == .someoneElse })
    }
}

// MARK: - Sections

final class SectionHeadingTests: XCTestCase {
    func testBlanksUnderAStaffOnlyHeadingAreSomeoneElses() {
        let document = Fixture.document([[
            Fixture.Line(text: "Your details", at: CGPoint(x: 64, y: 80), size: 15),
            Fixture.Line(text: "Full name: ______________________", at: CGPoint(x: 64, y: 110), size: 12),
            Fixture.Line(text: "Date: ____________", at: CGPoint(x: 64, y: 140), size: 12),
            Fixture.Line(text: "For office use only", at: CGPoint(x: 64, y: 200), size: 15),
            Fixture.Line(text: "Name: ______________________", at: CGPoint(x: 64, y: 230), size: 12),
            Fixture.Line(text: "Date: ____________", at: CGPoint(x: 64, y: 260), size: 12),
            Fixture.Line(text: "Landlord information", at: CGPoint(x: 64, y: 320), size: 15),
            Fixture.Line(text: "Phone: ______________________", at: CGPoint(x: 64, y: 350), size: 12),
        ]])
        let spots = FormDetector.detect(in: document).sorted { $0.rect.minY > $1.rect.minY }
        XCTAssertEqual(spots.map(\.section), [nil, nil, .office, .office, .landlord], "\(spots.map { "\($0.label) \(String(describing: $0.section))" })")
        XCTAssertEqual(spots.map(\.isLikelyForSomeoneElse), [false, false, true, true, true])
    }
}

// MARK: - Turned pages

final class TurnedPageDetectionTests: XCTestCase {
    /// A page scanned sideways, then turned in Folio so it reads upright.
    private func turnedToRead() throws -> PDFDocument {
        let source = Fixture.document([[Fixture.Line(text: "Full name: ______________________", at: CGPoint(x: 64, y: 120), size: 12)]])
        let page = try XCTUnwrap(source.page(at: 0))
        page.rotation = 90
        let sideways = try XCTUnwrap(PDFService.flatten(page: page)?.dataRepresentation)
        let document = try XCTUnwrap(PDFDocument(data: sideways))
        document.page(at: 0)?.rotation = 270
        return document
    }

    func testBlanksOnATurnedPageAreFoundWhereTheyShow() throws {
        let document = try turnedToRead()
        let spots = FormDetector.detect(in: document)
        let name = try XCTUnwrap(spots.first { $0.field == .fullName }, "\(spots.map(\.label))")
        XCTAssertTrue(name.isOnUprightCopy)
        XCTAssertTrue(CGRect(origin: .zero, size: CGSize(width: 612, height: 792)).contains(name.rect), "\(name.rect)")
        XCTAssertGreaterThan(name.rect.width, name.rect.height, "The blank runs along the line as it is read")
    }

    func testAPageShownSidewaysOffersNoBlanks() {
        // Words running up the screen: nothing can be typed along them, so
        // Folio fills nothing there rather than guess.
        let document = Fixture.document([[Fixture.Line(text: "Full name: ______________________", at: CGPoint(x: 64, y: 120), size: 12)]])
        document.page(at: 0)?.rotation = 90
        XCTAssertEqual(FormDetector.detect(in: document).map(\.label), [])
    }

    func testLookAlikeRadicalsReadAsCharacters() {
        XCTAssertEqual("签署⻚".foldingWidth, "签署页")
        XCTAssertEqual("第 2 ⻚，共 2 ⻚".foldingWidth, "第 2 页,共 2 页")
        XCTAssertEqual("签署⻚".foldingWidth.utf16.count, "签署⻚".utf16.count)
    }
}

// MARK: - Chinese

@MainActor
final class ChineseFormTests: XCTestCase {
    func testChineseLabelsAreRecognised() {
        XCTAssertEqual(FormDetector.classify("姓名"), .fullName)
        XCTAssertEqual(FormDetector.classify("联系电话"), .phone)
        XCTAssertEqual(FormDetector.classify("电子邮箱"), .email)
        XCTAssertEqual(FormDetector.classify("现住址"), .address)
        XCTAssertEqual(FormDetector.classify("出生日期"), .dateOfBirth)
        XCTAssertEqual(FormDetector.classify("签名"), .signature)
        XCTAssertEqual(FormDetector.classify("日期"), .date)
    }

    func testTheChineseSampleForm() throws {
        let document = SampleForm.chinese()
        let spots = FormDetector.detect(in: document)
        let first = spots.filter { $0.pageIndex == 0 }
        let fields = Set(first.map(\.field))
        for field in [ProfileField.fullName, .phone, .email, .address, .dateOfBirth, .company, .signature, .date] {
            XCTAssertTrue(fields.contains(field), "Missing \(field). Found \(first.map { "\($0.label)=\($0.field)" })")
        }
        let dateParts = first.filter { $0.field == .date }.compactMap(\.datePart)
        XCTAssertEqual(dateParts, [.year, .month, .day], "年、月、日 each get their own blank")

        let roles = FormRoles(spots: spots)
        let second = spots.filter { $0.pageIndex == 1 && $0.field == .signature }
        XCTAssertEqual(second.count, 2, "\(spots.filter { $0.pageIndex == 1 }.map(\.label))")
        XCTAssertEqual(second.map { roles.owner(of: $0) }.sorted { "\($0)" < "\($1)" }, [.mine, .someoneElse])

        // The landlord's 年、月、日 are the landlord's to fill in.
        let dates = spots.filter { $0.pageIndex == 1 && $0.field == .date }
        XCTAssertEqual(dates.map { roles.owner(of: $0) }, [.mine, .mine, .mine, .someoneElse, .someoneElse, .someoneElse], "\(dates.map(\.label))")

        let items = EditorViewModel.fillItems(for: spots, profile: SampleForm.profile(.chinese), today: Date(timeIntervalSince1970: 1_798_804_800))
        let values = Dictionary(items.filter(\.isOn).map { ("\($0.spot.field)\($0.spot.datePart.map { "\($0)" } ?? "")-\($0.spot.pageIndex)", $0.value) }, uniquingKeysWith: { a, _ in a })
        XCTAssertEqual(values["fullName-0"], "张三")
        XCTAssertEqual(values["address-0"], "北京市朝阳区示例路 1 号")
        XCTAssertEqual(values["dateyear-0"], "2027")
        XCTAssertEqual(values["datemonth-0"], "1")
        // Nothing runs into 年, 月 or 日.
        for item in items where item.spot.datePart != nil {
            let font = FormFiller.font(for: "2026", in: item.spot.rect)
            let width = ("2026" as NSString).size(withAttributes: [.font: font]).width
            if item.spot.datePart == .year { XCTAssertLessThanOrEqual(width, item.spot.rect.width + 0.5, item.spot.label) }
            XCTAssertGreaterThanOrEqual(font.pointSize, 7)
        }
    }

    func testChineseTextKeepsItsCharactersAfterSaving() async throws {
        let document = Fixture.document(["姓名："])
        let page = try XCTUnwrap(document.page(at: 0))
        let font = EditorViewModel.textFont(size: 12, bold: false, for: "张三")
        XCTAssertTrue(font.fontName.hasPrefix("PingFang"), font.fontName)
        page.addAnnotation(FormFiller.textAnnotation("张三", in: CGRect(x: 120, y: 650, width: 120, height: 16), visible: page.bounds(for: .cropBox)))
        let reopened = try XCTUnwrap(PDFDocument(data: try XCTUnwrap(document.dataRepresentation())))
        let note = try XCTUnwrap(reopened.page(at: 0)?.annotations.first { EditorViewModel.normalizedType(of: $0) == "FreeText" })
        XCTAssertEqual(note.contents, "张三")
        let flat = try XCTUnwrap(reopened.page(at: 0).flatMap(PDFService.flatten(page:)))
        XCTAssertTrue(flat.string?.contains("张三") ?? false, "Drawn into the page, the name is real text: \(flat.string ?? "")")
    }

    func testChineseNamesAndAddresses() {
        var profile = MeProfile(fullName: "张三")
        XCTAssertEqual(profile.lastName, "张")
        XCTAssertEqual(profile.firstName, "三")
        profile.fullName = "欧阳娜娜"
        XCTAssertEqual(profile.lastName, "欧阳")
        XCTAssertEqual(profile.firstName, "娜娜")
        profile.fullName = "Jane Appleseed"
        XCTAssertEqual(profile.lastName, "Appleseed")
        let address = MeProfile(street: "朝阳区示例路1号", city: "北京市", state: "")
        XCTAssertEqual(address.fullAddress, "北京市朝阳区示例路1号")
        XCTAssertEqual(MeProfile(dateOfBirth: "1990-04-12").value(for: .dateOfBirth, part: .month), "4")
    }

    func testFullWidthCharactersFoldWithoutMovingRanges() {
        let text = "账号：０１２３－４５"
        XCTAssertEqual(text.foldingWidth, "账号:0123-45")
        XCTAssertEqual((text.foldingWidth as NSString).length, (text as NSString).length)
    }
}

// MARK: - Saved data and prompts

final class CompatibilityTests: XCTestCase {
    func testLibrariesSavedByVersionOneStillOpen() throws {
        let old = """
        {"id":"7B0D1E0E-8D4B-4B0C-9E7A-0F7A2C3B4D5E","name":"Lease","createdAt":0,"modifiedAt":0,"pageCount":2,
         "fileSize":1200,"isScanned":false,"hasTextLayer":true,"hasOriginalBackup":false,"textSnippet":""}
        """
        let record = try JSONDecoder().decode(DocumentRecord.self, from: Data(old.utf8))
        XCTAssertFalse(record.isSampleDocument)
        XCTAssertNil(record.pendingBlanks)
        let again = try JSONDecoder().decode(DocumentRecord.self, from: JSONEncoder().encode(record))
        XCTAssertEqual(again.name, "Lease")
    }

    func testReviewPromptWaitsForTwoFinishedCopiesAndAsksOncePerVersion() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertFalse(ReviewPrompt.shouldAsk(finishedExports: 1, askedVersion: nil, askedAt: nil, version: "1.0.1", now: now))
        XCTAssertTrue(ReviewPrompt.shouldAsk(finishedExports: 2, askedVersion: nil, askedAt: nil, version: "1.0.1", now: now))
        XCTAssertFalse(ReviewPrompt.shouldAsk(finishedExports: 9, askedVersion: "1.0.1", askedAt: now, version: "1.0.1", now: now))
        XCTAssertFalse(ReviewPrompt.shouldAsk(finishedExports: 9, askedVersion: "1.0.1", askedAt: now, version: "1.1", now: now.addingTimeInterval(30 * 86_400)))
        XCTAssertTrue(ReviewPrompt.shouldAsk(finishedExports: 9, askedVersion: "1.0.1", askedAt: now, version: "1.1", now: now.addingTimeInterval(130 * 86_400)))
    }

}
