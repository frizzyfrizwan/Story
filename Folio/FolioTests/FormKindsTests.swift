import PDFKit
import XCTest
@testable import Folio

/// The awkward forms people really get: several applicants, witnesses,
/// photos of paper, faint print, and files Folio can't open.
@MainActor
final class FormKindsTests: XCTestCase {
    private var library: LibraryStore!
    private var created: [UUID] = []

    override func setUp() async throws { library = LibraryStore() }
    override func tearDown() async throws { created.forEach(library.delete) }

    private func model(_ document: PDFDocument) async throws -> EditorViewModel {
        let record = try await library.add(document: document, name: "Kinds \(UUID().uuidString.prefix(5))", isScanned: false)
        created.append(record.id)
        return EditorViewModel(record: record, document: document, library: library)
    }

    private func line(_ text: String, _ x: CGFloat, _ y: CGFloat, size: CGFloat = 12) -> Fixture.Line {
        Fixture.Line(text: text, at: CGPoint(x: x, y: y), size: size)
    }

    private func words(_ spots: [FormFieldSpot], _ roles: FormRoles) -> String {
        spots.map { "\($0.label) | \(String(describing: $0.party)) | \(roles.owner(of: $0))" }.joined(separator: "\n")
    }

    func testTheSecondApplicantTheWitnessAndTheAgentAreNeverSignedFor() {
        let blank = "______________________________"
        let document = Fixture.document([[
            line("Applicant signature: \(blank)", 64, 120),
            line("Co-applicant signature: \(blank)", 64, 170),
            line("Guarantor signature: \(blank)", 64, 220),
            line("Witness signature: \(blank)", 64, 270),
            line("Notary signature: \(blank)", 64, 320),
            line("Landlord signature: \(blank)", 64, 370),
        ]])
        let spots = FormDetector.detect(in: document).sorted { $0.rect.minY > $1.rect.minY }
        let roles = FormRoles(spots: spots)
        XCTAssertEqual(spots.count, 6, words(spots, roles))
        XCTAssertEqual(roles.owner(of: spots[0]), .mine)
        XCTAssertEqual(roles.choices.count, 6, "“Filling in as” can be changed to any of them")
        for spot in spots.dropFirst() {
            XCTAssertNotEqual(roles.owner(of: spot), .mine, "\(spot.label) starts switched off")
        }
        let items = EditorViewModel.fillItems(for: spots, profile: SampleForm.profile(.english))
        XCTAssertLessThanOrEqual(items.filter { $0.isOn && $0.spot.field.isMark }.count, 1, "Never two signatures on by default")
    }

    func testNumberedApplicantsAreTwoPeople() {
        let document = Fixture.document([[
            line("Applicant 1", 64, 100, size: 15),
            line("Full name: ______________________", 64, 130),
            line("Signature: ______________________", 64, 160),
            line("Applicant 2", 64, 230, size: 15),
            line("Full name: ______________________", 64, 260),
            line("Signature: ______________________", 64, 290),
        ]])
        let spots = FormDetector.detect(in: document).sorted { $0.rect.minY > $1.rect.minY }
        let items = EditorViewModel.fillItems(for: spots, profile: SampleForm.profile(.english))
        let signing = items.filter { $0.isOn && $0.spot.field.isMark }
        XCTAssertEqual(signing.count, 1, "The second applicant signs for themselves: \(signing.map(\.spot.label))")
        let names = items.filter { $0.isOn && $0.spot.field == .fullName }
        XCTAssertEqual(names.count, 1, "The second applicant isn't you")

        // Someone filling in as the second applicant gets the other half.
        let second = EditorViewModel.fillItems(for: spots, profile: SampleForm.profile(.english), me: .coApplicant).filter(\.isOn)
        XCTAssertEqual(second.map(\.spot.id), spots.suffix(2).map(\.id))
    }

    func testTheWaysFormsNumberPeople() {
        for text in ["Applicant 2", "Applicant #2", "Applicant No. 2 signature", "Tenant 2", "TENANT TWO", "Second tenant", "Borrower II", "申请人2", "申请人二", "第二申请人"] {
            XCTAssertEqual(FormParty.named(in: text), .coApplicant, text)
        }
        for text in ["Applicant", "Applicant 1", "Applicant information", "Section 2: Applicant", "Applicant 2 years at this address", "申请人", "申请人1"] {
            XCTAssertEqual(FormParty.named(in: text), .applicant, text)
        }
        XCTAssertEqual(FormParty.named(in: "Tenant 1"), .tenant)
    }

    func testTheSameSignatureLineTwiceIsSignedOnce() {
        let document = Fixture.document([[
            line("Applicant signature: ______________________   Date: ____________", 64, 120),
            line("Applicant signature: ______________________   Date: ____________", 64, 170),
        ]])
        let spots = FormDetector.detect(in: document).sorted { ($0.rect.midY, -$0.rect.minX) > ($1.rect.midY, -$1.rect.minX) }
        XCTAssertEqual(spots.map(\.field), [.signature, .date, .signature, .date])
        let items = EditorViewModel.fillItems(for: spots, profile: SampleForm.profile(.english))
        XCTAssertEqual(items.map(\.isOn), [true, true, false, false], "The second row waits for the reader to switch it on")
        XCTAssertEqual(items.last?.owner, .unsure)
    }

    /// One person signs, and the form is opened again to go on. The other
    /// lines must not turn into theirs because the first one is no longer open.
    func testALineLeftForSomeoneElseStaysTheirsAfterYouSign() async throws {
        let blank = "______________________", date = "Date: ____________"
        // What each form says, which line is signed first, and as whom.
        let forms: [(name: String, lines: [String], signs: Int, me: FormParty?)] = [
            ("two applicants", ["Applicant signature: \(blank)   \(date)", "Applicant signature: \(blank)   \(date)"], 0, nil),
            ("two applicants, second one first", ["Applicant signature: \(blank)   \(date)", "Applicant signature: \(blank)   \(date)"], 1, nil),
            ("no names", ["Signature: \(blank)   \(date)", "Signature: \(blank)   \(date)"], 0, nil),
            ("no names, second one first", ["Signature: \(blank)   \(date)", "Signature: \(blank)   \(date)"], 1, nil),
            ("no names, date below", ["Signature: \(blank)", date, "Signature: \(blank)", date], 0, nil),
            ("customer and employee, as customer", ["Customer signature: \(blank)   \(date)", "Employee signature: \(blank)   \(date)"], 0, .customer),
            ("customer and employee, not said", ["Customer signature: \(blank)   \(date)", "Employee signature: \(blank)   \(date)"], 0, nil),
            ("buyer and seller, as buyer", ["Buyer signature: \(blank)   \(date)", "Seller signature: \(blank)   \(date)"], 0, .buyer),
            ("applicant and co-applicant", ["Applicant signature: \(blank)   \(date)", "Co-applicant signature: \(blank)   \(date)"], 0, nil),
        ]
        for form in forms {
            for turned in [false, true] {
                let upright = Fixture.document([form.lines.enumerated().map { line($1, 64, 120 + CGFloat($0) * 60) }])
                let model = try await model(turned ? Fixture.turnedToRead(upright) : upright)
                model.formParty = form.me
                let name = "\(form.name)\(turned ? ", turned" : "")"
                let before = await model.detectFormFields().sorted { ($0.rect.midY, -$0.rect.minX) > ($1.rect.midY, -$1.rect.minX) }
                XCTAssertEqual(before.filter(\.field.isMark).count, 2, name)
                let mark = try XCTUnwrap(SignaturePadView.renderTyped("Jane Appleseed")?.trimmedToOpaqueBounds())
                // Their own row: the line, and the date that goes with it.
                let signed = before.filter(\.field.isMark)[form.signs]
                let own = [signed, try XCTUnwrap(before.filter { $0.field == .date }[form.signs])]
                let items = EditorViewModel.fillItems(for: before, profile: SampleForm.profile(.english), me: form.me).map { item in
                    var item = item
                    item.isOn = own.contains { $0.id == item.spot.id }
                    return item
                }
                XCTAssertEqual(model.applyFill(items, signature: mark, initials: mark), 2, name)

                let after = await model.detectFormFields()
                XCTAssertEqual(after.count, 2, "\(name): the other line and its date are still open")
                let again = EditorViewModel.fillItems(for: after, profile: SampleForm.profile(.english), me: form.me)
                XCTAssertEqual(again.filter(\.isOn).map(\.spot.label), [], "\(name): nothing there is filled or signed for them")
                XCTAssertFalse(again.contains { $0.owner == .mine }, name)

                // The same after closing Folio, when it no longer knows who they said they are.
                let later = EditorViewModel.fillItems(for: after, profile: SampleForm.profile(.english))
                XCTAssertEqual(later.filter(\.isOn).map(\.spot.label), [], "\(name), opened again")
            }
        }
    }

    /// Asked to "sign wherever it asks", Ask Folio signs a line by itself only
    /// when it is clearly yours.
    func testAskFolioDoesNotSignTheOtherLineAfterYours() async throws {
        let text = "Applicant signature: ______________________   Date: ____________"
        let model = try await model(Fixture.document([[line(text, 64, 120), line(text, 64, 180)]]))
        let mark = try XCTUnwrap(SignaturePadView.renderTyped("Jane Appleseed")?.trimmedToOpaqueBounds())
        let spots = await model.detectFormFields()
        model.applyFill(EditorViewModel.fillItems(for: spots, profile: SampleForm.profile(.english)), signature: mark, initials: mark)
        let open = await model.detectFormFields().count
        XCTAssertEqual(open, 2)

        let context = EditorViewModel.CommandContext(profile: SampleForm.profile(.english), signature: mark, initials: mark)
        let log = await model.run([.sign(pages: [])], context: context)
        XCTAssertEqual(log, [], "Nothing was signed")
        XCTAssertEqual(model.activeSheet, .fillForm, "It asks whose line it is")
        let stillOpen = await model.detectFormFields().count
        XCTAssertEqual(stillOpen, open)
    }

    /// Being careful about the other line must not cost you your own answers.
    func testYourOwnDetailsAboveTheLineYouSignedStayYours() async throws {
        let text = "Applicant signature: ______________________   Date: ____________"
        let model = try await model(Fixture.document([[
            line("Full name: ______________________", 64, 80), line("Email: ______________________", 64, 110),
            line(text, 64, 200), line(text, 64, 260),
        ]]))
        let mark = try XCTUnwrap(SignaturePadView.renderTyped("Jane Appleseed")?.trimmedToOpaqueBounds())
        let spots = await model.detectFormFields()
        let items = EditorViewModel.fillItems(for: spots, profile: SampleForm.profile(.english))
        XCTAssertEqual(items.filter(\.isOn).count, 4, "Name, email, and the first signature with its date")
        model.applyFill(items.filter { $0.isOn && ($0.spot.field.isMark || $0.spot.field == .date) }, signature: mark, initials: mark)
        let again = EditorViewModel.fillItems(for: await model.detectFormFields(), profile: SampleForm.profile(.english))
        XCTAssertEqual(Set(again.filter(\.isOn).map(\.spot.field)), [.fullName, .email])
    }

    /// The name, date and initials that go with a signature, wherever a form
    /// puts them. `on` is what starts switched on, top to bottom, left to right.
    func testWhatGoesWithASignatureIsForWhoeverSignsThere() async throws {
        let s = "______________________", d = "____________"
        typealias Form = (name: String, lines: [Fixture.Line], me: FormParty?, on: [String])
        func stacked(_ texts: [String]) -> [Fixture.Line] { texts.enumerated().map { line($1, 64, 100 + CGFloat($0) * 40) } }
        let forms: [Form] = [
            ("tenant block, landlord block", stacked(["Tenant signature: \(s)", "Print name: \(s)", "Date: \(d)", "Landlord signature: \(s)", "Print name: \(s)", "Date: \(d)"]),
             nil, ["Tenant signature", "Print name", "Date"]),
            ("landlord block, tenant block", stacked(["Landlord signature: \(s)", "Print name: \(s)", "Date: \(d)", "Tenant signature: \(s)", "Print name: \(s)", "Date: \(d)"]),
             nil, ["Tenant signature", "Print name", "Date"]),
            ("names over the signatures", stacked(["Print name: \(s)", "Tenant signature: \(s)", "Date: \(d)", "Print name: \(s)", "Landlord signature: \(s)", "Date: \(d)"]),
             nil, ["Print name", "Tenant signature", "Date"]),
            ("landlord first, names over the signatures", stacked(["Full name: \(s)", "Print name: \(s)", "Landlord signature: \(s)", "Print name: \(s)", "Tenant signature: \(s)"]),
             nil, ["Full name", "Print name", "Tenant signature"]),
            ("customer and employee", stacked(["Customer signature: \(s)", "Date: \(d)", "Employee signature: \(s)", "Date: \(d)"]),
             .customer, ["Customer signature", "Date"]),
            ("contractor", stacked(["Customer signature: \(s)   Date: \(d)", "Contractor signature: \(s)   Date: \(d)", "Contractor name: \(s)"]),
             nil, ["Customer signature", "Date"]),
            ("authorized", stacked(["Customer signature: \(s)", "Authorized signature: \(s)", "Date: \(d)"]), nil, ["Customer signature"]),
            ("a word above a line without a name", stacked(["Customer", "Signature: \(s)", "Date: \(d)", "Contractor", "Signature: \(s)", "Date: \(d)"]),
             nil, ["Signature", "Date"]),
            ("owner above a word Folio doesn't know", stacked(["OWNER", "Signature: \(s)", "Date: \(d)", "CONTRACTOR", "Signature: \(s)", "Date: \(d)"]), nil, []),
            ("the same the other way round", stacked(["CONTRACTOR", "Signature: \(s)", "Date: \(d)", "OWNER", "Signature: \(s)", "Date: \(d)"]), nil, []),
            ("property owner and contractor", stacked(["PROPERTY OWNER", "Signature: \(s)", "Date: \(d)", "CONTRACTOR", "Signature: \(s)", "Date: \(d)"]), nil, []),
            ("the same, as the owner", stacked(["OWNER", "Signature: \(s)", "Date: \(d)", "CONTRACTOR", "Signature: \(s)", "Date: \(d)"]),
             .owner, ["Signature", "Date"]),
            ("captions under the lines", [
                line("______________________", 64, 140), line("______________________", 330, 140),
                line("Signature (Owner)", 64, 158), line("Signature (Contractor)", 330, 158),
            ], nil, []),
            ("captions under the lines, tenant and landlord", [
                line("______________________", 64, 140), line("______________________", 330, 140),
                line("Signature (Landlord)", 64, 158), line("Signature (Tenant)", 330, 158),
            ], nil, ["Signature"]),
            ("your name on top, the landlord's between the signatures", stacked(["Full name: \(s)", "Email: \(s)", "Landlord signature: \(s)", "Name: \(s)", "Tenant signature: \(s)"]),
             nil, ["Full name", "Email", "Tenant signature"]),
            ("a date on top, the landlord's between the signatures", stacked(["Date: \(d)", "Full name: \(s)", "Email: \(s)", "Landlord signature: \(s)", "Date: \(d)", "Tenant signature: \(s)"]),
             nil, ["Date", "Full name", "Email", "Tenant signature"]),
            ("a title on the line you sign", stacked(["Full name: \(s)", "Title: __________ Signature: \(s) Date: \(d)"]), nil, ["Full name", "Signature", "Date"]),
            ("volunteer", stacked(["Volunteer name: \(s)", "Volunteer phone: \(s)", "Volunteer signature: \(s)"]),
             nil, ["Volunteer name", "Volunteer phone", "Volunteer signature"]),
            ("two applicants with initials", stacked(["Applicant signature: \(s)   Initials: ______", "Applicant signature: \(s)   Initials: ______"]),
             nil, ["Applicant signature", "Initials"]),
            ("tenant and landlord with initials", stacked(["Tenant signature: \(s)   Initials: ______", "Landlord signature: \(s)   Initials: ______"]),
             nil, ["Tenant signature", "Initials"]),
            ("initials on every rule, and once for the landlord", stacked(["1. No smoking. Initials: ______", "2. No pets. Initials: ______", "Tenant signature: \(s)", "Landlord signature: \(s)", "Initials: ______"]),
             nil, ["1. No smoking. Initials", "2. No pets. Initials", "Tenant signature"]),
            ("two applicant blocks", stacked(["Applicant signature: \(s)", "Print name: \(s)", "Date: \(d)", "Applicant signature: \(s)", "Print name: \(s)", "Date: \(d)"]),
             nil, ["Applicant signature", "Print name", "Date"]),
            ("the form's own name, then two blocks", stacked(["Name: \(s)", "Email: \(s)", "Phone: \(s)", "Mobile: \(s)", "Tenant signature: \(s)", "Name: \(s)", "Landlord signature: \(s)", "Name: \(s)"]),
             nil, ["Name", "Email", "Phone", "Mobile", "Tenant signature", "Name"]),
            ("two bare signatures under your details", stacked(["Full name: \(s)", "Phone: \(s)", "Mobile: \(s)", "Signature: \(s)", "Print name: \(s)", "Signature: \(s)", "Print name: \(s)"]),
             nil, ["Full name", "Phone", "Mobile"]),
            ("side by side", [
                line("Full name: \(s)", 64, 80),
                line("Tenant signature: ______________", 64, 140), line("Landlord signature: ______________", 330, 140),
                line("Print name: ______________", 64, 180), line("Print name: ______________", 330, 180),
                line("Date: ______________", 64, 220), line("Date: ______________", 330, 220),
            ], nil, ["Full name", "Tenant signature", "Print name", "Date"]),
            ("side by side, names first", [
                line("Print name: ______________", 64, 100), line("Print name: ______________", 330, 100),
                line("Landlord signature: ______________", 64, 140), line("Tenant signature: ______________", 330, 140),
            ], nil, ["Print name", "Tenant signature"]),
            ("one person", stacked(["Full name: \(s)", "Email: \(s)", "Your signature: \(s)", "Print name: \(s)", "Date: \(d)"]),
             nil, ["Full name", "Email", "Your signature", "Print name", "Date"]),
        ]
        let profile = SampleForm.profile(.english)
        func ordered(_ spots: [FormFieldSpot]) -> [FormFieldSpot] { FormRoles.rows(spots).flatMap { $0 } }
        // iOS 17 reads "Title: ____ Signature" as one line of text, iOS 27 as two.
        func on(_ items: [EditorViewModel.FillItem]) -> [String] { items.filter(\.isOn).map { $0.spot.label.replacingOccurrences(of: "Title ", with: "") } }
        for form in forms {
            for turned in [false, true] {
                let name = "\(form.name)\(turned ? ", turned" : "")"
                let upright = Fixture.document([form.lines])
                let model = try await model(turned ? Fixture.turnedToRead(upright) : upright)
                model.formParty = form.me
                let spots = ordered(await model.detectFormFields())
                let items = EditorViewModel.fillItems(for: spots, profile: profile, me: form.me)
                XCTAssertEqual(on(items), form.on, "\(name)\n\(words(spots, FormRoles(spots: spots, me: form.me)))")
                if form.name.hasPrefix("landlord first") || form.name.hasPrefix("side by side, names") {
                    XCTAssertEqual(items.first { $0.spot.label == "Print name" }?.isOn, false, "\(name): that one goes with the landlord's line")
                }
                if form.name == "side by side" { XCTAssertEqual(spots.count, 7, name) }

                // Everything but the signature is added now, and the signing is
                // left for later. What is open then is still the same people's.
                let mark = try XCTUnwrap(SignaturePadView.renderTyped("Jane Appleseed")?.trimmedToOpaqueBounds())
                let short = try XCTUnwrap(SignaturePadView.renderTyped("JA")?.trimmedToOpaqueBounds())
                let left = on(items.filter { $0.spot.field == .signature })
                model.applyFill(items.filter { $0.spot.field != .signature }, signature: mark, initials: short)
                let again = EditorViewModel.fillItems(for: ordered(await model.detectFormFields()), profile: profile, me: form.me)
                XCTAssertEqual(on(again), left, "\(name), signing later")
                // And when all of yours is done, nothing more is offered.
                model.applyFill(again, signature: mark, initials: short)
                let last = EditorViewModel.fillItems(for: await model.detectFormFields(), profile: profile, me: form.me)
                XCTAssertEqual(last.filter(\.isOn).map(\.spot.label), [], "\(name), all done")
            }
        }
    }

    func testSignersFolioHasNoWordFor() {
        func signer(_ label: String) -> String? { FormParty.unknownSigner(in: label, context: label, isFormField: false) }
        for (label, word) in [
            ("Contractor signature", "contractor"), ("Authorized Signature", "authorized"), ("Provider's signature", "provider"),
            ("Signature of contractor", "contractor"), ("Signature of the lender", "lender"), ("Teacher initials", "teacher"), ("Signature (Contractor)", "contractor"),
            ("Contractor sign here", "contractor"), ("承包人签字", "承包人"), ("施工单位（签章）", "施工单位"),
        ] { XCTAssertEqual(signer(label), word, label) }
        for label in ["Signature", "Your signature", "X Signature", "Sign here", "Please sign here", "Full signature", "Electronic signature",
                      "Signature and date", "1. Signature", "Your initials", "Initials", "本人签名", "签名", "声明人签字", "Signature of person signing", "Signature (required)", "Driver signature"] {
            XCTAssertNil(signer(label), label)
        }
    }

    /// The only line left is one Folio can't place. Asked to sign wherever it
    /// asks, it says so and signs nothing.
    func testAskFolioLeavesTheContractorsLineAlone() async throws {
        let model = try await model(Fixture.document([[line("Contractor signature: ______________________", 64, 120)]]))
        let mark = try XCTUnwrap(SignaturePadView.renderTyped("Jane Appleseed")?.trimmedToOpaqueBounds())
        let context = EditorViewModel.CommandContext(profile: SampleForm.profile(.english), signature: mark, initials: mark)
        _ = await model.run([.sign(pages: [])], context: context)
        XCTAssertEqual(model.activeSheet, .fillForm)
        let open = await model.detectFormFields().count
        XCTAssertEqual(open, 1)
    }

    func testADateBesideSomeoneElsesSignatureIsTheirs() {
        let document = Fixture.document([[
            line("Tenant signature: ____________________   Date: ____________", 64, 120),
            line("Landlord signature: ____________________   Date: ____________", 64, 170),
            line("Date: ____________   Witness signature: ____________________", 64, 220),
        ]])
        let spots = FormDetector.detect(in: document)
        let roles = FormRoles(spots: spots)
        let dates = spots.filter { $0.field == .date }.sorted { $0.rect.minY > $1.rect.minY }
        XCTAssertEqual(dates.map(\.party), [.tenant, .landlord, .witness], words(spots, roles))
        XCTAssertEqual(dates.map { roles.owner(of: $0) }, [.mine, .someoneElse, .someoneElse])
    }

    func testThePageStaysPutWhenAnswersAreAdded() async throws {
        for size in [CGSize(width: 393, height: 700), CGSize(width: 820, height: 1100)] {
            let model = try await model(SampleForm.english())
            let view = PDFView(frame: CGRect(origin: .zero, size: size))
            let window = UIWindow(frame: view.frame)
            window.addSubview(view)
            window.isHidden = false
            view.document = model.document
            view.autoScales = true
            view.layoutDocumentView()
            model.pdfView = view
            func scroll(_ parent: UIView) -> UIScrollView? { parent.subviews.lazy.compactMap { $0 as? UIScrollView ?? scroll($0) }.first }
            let scroller = try XCTUnwrap(scroll(view))
            for y in [0, 160] as [CGFloat] {
                scroller.contentOffset.y = y
                let before = view.convert(CGPoint(x: 20, y: 120), to: try XCTUnwrap(model.document.page(at: 0)))
                let mark = try XCTUnwrap(SignaturePadView.renderTyped("Jane Appleseed"))
                let items = EditorViewModel.fillItems(for: await model.detectFormFields(), profile: SampleForm.profile(.english))
                XCTAssertGreaterThan(model.applyFill(items, signature: mark, initials: mark), 10)
                try await Task.sleep(for: .milliseconds(300))
                let after = view.convert(CGPoint(x: 20, y: 120), to: try XCTUnwrap(model.document.page(at: 0)))
                XCTAssertEqual(before.y, after.y, accuracy: 1.5, "\(size.width) wide, from \(y)")
                model.undo()
                try await Task.sleep(for: .milliseconds(300))
                XCTAssertEqual(before.y, view.convert(CGPoint(x: 20, y: 120), to: try XCTUnwrap(model.document.page(at: 0))).y, accuracy: 1.5, "undo")
            }
        }
    }

    func testABlankWithoutAUsableLabelIsNotGuessed() {
        let document = Fixture.document([[
            line("________________________", 64, 120),
            line("See note 3: ____________", 64, 160),
            line("Reference: ______________", 64, 200),
        ]])
        let spots = FormDetector.detect(in: document)
        let items = EditorViewModel.fillItems(for: spots, profile: SampleForm.profile(.english))
        XCTAssertEqual(items.filter { $0.isOn && !$0.value.isEmpty }.map(\.spot.label), [], "Folio has no answer for these and offers none")
    }

    func testAPhotoOfPaperOffersTheSameBlanksAndKeepsTheOfficeOut() async throws {
        let paper = try XCTUnwrap(DemoSeeder.paperCopy(of: SampleForm.english()))
        XCTAssertEqual((paper.page(at: 0)?.string ?? "").trimmed, "", "A picture only")
        let model = try await model(paper)
        let spots = await model.detectFormFields()
        let roles = FormRoles(spots: spots)
        let fields = Set(spots.filter { roles.owner(of: $0) == .mine || roles.owner(of: $0) == .unsure }.map(\.field))
        for field in [ProfileField.fullName, .email, .phone] {
            XCTAssertTrue(fields.contains(field), "\(field) is read from the photo:\n\(words(spots, roles))")
        }
        let received = spots.filter { $0.label.lowercased().contains("received") }
        XCTAssertTrue(received.allSatisfy { roles.owner(of: $0) == .someoneElse }, words(received, roles))

        // On the photographed line, not near it: compared with where the
        // file the photo was made from says each blank is.
        let exact = FormDetector.detect(in: SampleForm.english()).filter { $0.pageIndex == 0 }
        XCTAssertEqual(Set(spots.map(\.field)), Set(exact.map(\.field)), words(spots, roles))
        for spot in spots {
            let truth = try XCTUnwrap(exact.first { $0.field == spot.field })
            XCTAssertEqual(spot.rect.minX, truth.rect.minX, accuracy: 6, spot.label)
            XCTAssertEqual(spot.rect.width, truth.rect.width, accuracy: 10, spot.label)
            // The paper lies slightly turned, which moves its edges by up to 2.
            XCTAssertEqual(FormFiller.baseline(in: spot.rect), FormFiller.baseline(in: truth.rect), accuracy: 3.5, spot.label)
        }
        XCTAssertEqual(Set(spots.map { ($0.rect.height * 10).rounded() }).count, 1, "Answers on one page are the same size")
        for (i, a) in spots.enumerated() {
            for b in spots.dropFirst(i + 1) { XCTAssertFalse(a.rect.insetBy(dx: 1, dy: 0).intersects(b.rect), "\(a.label) runs into \(b.label)") }
        }

        // Named from the words in the picture, not guessed.
        let scan = await model.scanForm()
        let brief = await DocumentBriefer.brief(for: model.document, spots: scan.spots, readText: scan.readText, useModel: false)
        XCTAssertEqual(brief.kind, "Rental application")
    }

    /// The lines of a Chinese form are often read as 一 or a dash.
    func testAPhotoOfAChineseFormKeepsItsBlanks() async throws {
        XCTAssertEqual(FormDetector.withoutReadLines("姓名:一"), "姓名: ")
        XCTAssertEqual(FormDetector.withoutReadLines("姓名: — 电话: 一一"), "姓名:   电话:   ")
        XCTAssertEqual(FormDetector.withoutReadLines("— 工作单位:"), "  工作单位:")
        XCTAssertEqual(FormDetector.withoutReadLines("-工作单位:"), " 工作单位:")
        XCTAssertEqual(FormDetector.withoutReadLines("一月租金:"), "一月租金:")
        XCTAssertEqual(FormDetector.withoutReadLines("电子邮租:"), "电子邮箱:")
        XCTAssertEqual(FormDetector.withoutReadLines("电子邮件:"), "电子邮箱:")
        XCTAssertEqual(FormDetector.withoutReadLines("电子邮政服务"), "电子邮政服务")
        XCTAssertEqual(FormDetector.withoutReadLines("地址: 解放路一号"), "地址: 解放路一号")
        XCTAssertEqual(FormDetector.withoutReadLines("Phone: 415-555-0182"), "Phone: 415-555-0182")

        let paper = try XCTUnwrap(DemoSeeder.paperCopy(of: SampleForm.chinese()))
        let spots = await (try model(paper)).detectFormFields()
        let fields = Set(spots.map(\.field))
        for field in [ProfileField.fullName, .phone, .email, .address, .dateOfBirth, .company, .signature] {
            XCTAssertTrue(fields.contains(field), "Missing \(field): \(spots.map(\.label))")
        }
        XCTAssertEqual(spots.compactMap(\.datePart), [.year, .month, .day], "\(spots.map(\.label))")
        let parts = spots.filter { $0.datePart != nil }.map(\.rect)
        XCTAssertTrue(zip(parts, parts.dropFirst()).allSatisfy { $0.maxX < $1.minX }, "\(parts)")
        XCTAssertTrue(parts.allSatisfy { $0.width >= 9 }, "\(parts)")
        let sizes = zip(["2026", "12", "25"], parts).map { FormFiller.font(for: $0, in: $1).pointSize }
        XCTAssertLessThan((sizes.max() ?? 0) - (sizes.min() ?? 0), 2.5, "\(sizes) \(parts)")
        XCTAssertFalse(spots.contains { $0.label.contains("-") })
        XCTAssertTrue(spots.allSatisfy { FormRoles(spots: spots).owner(of: $0) != .someoneElse })
        XCTAssertFalse(spots.contains { $0.label.contains("经办") || $0.label.contains("审核") })
    }

    func testASignedPhotoIsStillRecognizedAsSigned() async throws {
        let form = SampleForm.english()
        let first = try await model(form)
        let signature = try XCTUnwrap(SignaturePadView.renderTyped("Jane Appleseed")).trimmedToOpaqueBounds()
        first.applyFill(EditorViewModel.fillItems(for: await first.detectFormFields(), profile: SampleForm.profile(.english)), signature: signature, initials: signature)
        let paper = try XCTUnwrap(DemoSeeder.paperCopy(of: first.document))
        let spots = await (try model(paper)).detectFormFields()
        XCTAssertFalse(spots.contains { $0.field == .signature }, "Someone already signed the paper")
    }

    func testDrawnLinesAreFoundAndWordsAreNot() throws {
        let page = try XCTUnwrap(PDFDocument(data: UIGraphicsPDFRenderer(bounds: CGRect(origin: .zero, size: PDFService.letterSize)).pdfData { context in
            context.beginPage()
            ("Every word of this sentence has short level strokes: TEFLZ 7 = - – e t f" as NSString)
                .draw(at: CGPoint(x: 64, y: 90), withAttributes: [.font: UIFont.systemFont(ofSize: 13)])
            context.cgContext.setLineWidth(0.8)
            context.cgContext.strokeLineSegments(between: [CGPoint(x: 100, y: 200), CGPoint(x: 300, y: 200), CGPoint(x: 100, y: 260), CGPoint(x: 300, y: 266)])
            context.cgContext.stroke(CGRect(x: 100, y: 320, width: 150, height: 24))
        })?.page(at: 0))
        let rules = PrintedRules.find(on: page)
        XCTAssertEqual(rules.count, 4, "\(rules)")
        XCTAssertEqual(rules[0].start.x, 100, accuracy: 2)
        XCTAssertEqual(rules[0].length, 200, accuracy: 3)
        XCTAssertEqual(rules[0].start.y, 792 - 200, accuracy: 1)
        XCTAssertEqual(rules[1].start.y - rules[1].end.y, 6, accuracy: 1)
    }

    func testFaintPrintNeverPutsAnAnswerOffThePage() async throws {
        let faint = try XCTUnwrap(DemoSeeder.paperCopy(of: SampleForm.english(), contrast: 0.22))
        let model = try await model(faint)
        let spots = await model.detectFormFields()
        let page = CGRect(origin: .zero, size: PDFService.letterSize)
        for spot in spots { XCTAssertTrue(page.contains(spot.rect), "\(spot.label) \(spot.rect)") }
        let items = EditorViewModel.fillItems(for: spots, profile: SampleForm.profile(.english))
        model.applyFill(items, signature: nil, initials: nil)
        for note in model.document.page(at: 0)?.annotations ?? [] { XCTAssertTrue(page.contains(note.bounds), "\(note.bounds)") }
    }

    // MARK: Files

    private func file(_ name: String, _ data: Data) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(name) \(UUID().uuidString).pdf")
        try data.write(to: url)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    func testFilesThatArentPDFsSaySoAndAddNothing() async throws {
        let whole = try XCTUnwrap(SampleForm.english().dataRepresentation())
        let count = library.documents.count
        for (name, data) in [("Words", Data("Not a PDF".utf8)), ("Empty", Data()), ("Header only", Data(whole.prefix(64)))] {
            let url = try file(name, data)
            let router = Router()
            await router.open(externalURL: url, library: library)
            XCTAssertNotNil(router.alertMessage, name)
            XCTAssertNil(router.lockedURL, name)
            XCTAssertTrue(router.path.isEmpty, name)
        }
        XCTAssertEqual(library.documents.count, count)
    }

    func testAPDFThatOnlyRestrictsEditingStillOpensAndExports() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Owner \(UUID().uuidString).pdf")
        XCTAssertTrue(SampleForm.english().write(to: url, withOptions: [.ownerPasswordOption: "folio"]))
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        let record = try await library.importFile(at: url)
        created.append(record.id)
        let document = try XCTUnwrap(PDFDocument(url: library.fileURL(for: record.id)))
        XCTAssertFalse(document.isLocked)
        let copy = try ProtectedExport().run(XCTUnwrap(document.dataRepresentation()), plan: .init(title: "Copy"))
        defer { ShareFolder.remove(copy.url) }
        XCTAssertEqual(PDFDocument(url: copy.url)?.isEncrypted, false, "The copy opens for whoever gets it")
        XCTAssertEqual(PDFDocument(url: copy.url)?.pageCount, 3)
    }
}
