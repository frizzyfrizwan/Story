import PDFKit
import UIKit

/// Seeds a sample document when the app is launched with `-demo` (library)
/// or `-demo-open` (library + editor). Used by CI screenshots and for App
/// Store captures; it never runs for real users.
enum DemoSeeder {
    static var isRequested: Bool {
        CommandLine.arguments.contains("-demo") || CommandLine.arguments.contains("-demo-open")
    }

    /// Debug builds launched with `-demo-paywall` show the paywall with the
    /// configured prices, for the App Store in-app purchase screenshot.
    static var showsSamplePrices: Bool {
        #if DEBUG
        return CommandLine.arguments.contains("-demo-paywall")
        #else
        return false
        #endif
    }

    private static var shouldOpenEditor: Bool {
        CommandLine.arguments.contains("-demo-open")
    }

    /// `-demo-open mark|text|pages|sign|find` opens that editor screen too.
    private static var requestedScreen: String? {
        let arguments = CommandLine.arguments
        guard let index = arguments.firstIndex(of: "-demo-open"), index + 1 < arguments.count else { return nil }
        let value = arguments[index + 1]
        return value.hasPrefix("-") ? nil : value
    }

    static let formName = "Rental application"
    static let guideName = "Welcome to Folio"

    static let sampleProfile = MeProfile(
        fullName: "Jane Appleseed",
        email: "jane@appleseed.me",
        phone: "(415) 555-0182",
        street: "48 Ocean View Ave",
        city: "San Francisco",
        state: "CA",
        postalCode: "94110",
        country: "United States",
        dateOfBirth: "04/12/1990",
        company: "Appleseed Studio",
        jobTitle: "Designer"
    )

    @MainActor
    static func seedIfRequested(
        library: LibraryStore,
        settings: AppSettings,
        router: Router,
        me: MeProfileStore,
        signatures: SignatureStore,
        store: StoreService
    ) async {
        guard isRequested else { return }
        settings.hasSeenWelcome = true
        #if DEBUG
        if store.debugUnlock == showsSamplePrices { store.debugUnlock = !showsSamplePrices }
        #endif
        if me.profile.isEmpty { me.save(sampleProfile) }
        if signatures.signatures.isEmpty, let typed = SignaturePadView.renderTyped(sampleProfile.fullName) {
            _ = try? signatures.add(image: typed.trimmedToOpaqueBounds(), label: "Signature")
        }
        if library.documents.first(where: { $0.name == guideName }) == nil {
            _ = try? await library.add(document: makeSampleDocument(), name: guideName, isScanned: false)
        }
        let form: DocumentRecord?
        if let existing = library.documents.first(where: { $0.name == formName }) {
            form = existing
        } else {
            form = try? await library.add(document: makeSampleForm(), name: formName, isScanned: false)
        }
        if shouldOpenEditor, let form {
            router.pendingDemoScreen = requestedScreen
            router.openEditor(form.id)
        }
        if showsSamplePrices {
            router.paywallFeature = nil
            router.showPaywall = true
        }
    }

    /// A three-page rental application: typed blanks, a deadline, a lease
    /// start date, an account number, and signature lines for two parties.
    static func makeSampleForm(today: Date = .now) -> PDFDocument {
        let calendar = Calendar.current
        let returnBy = calendar.date(byAdding: .day, value: 10, to: today) ?? today
        let rentDue = calendar.date(byAdding: .day, value: 30, to: today) ?? today
        let leaseEnds = calendar.date(byAdding: .day, value: 395, to: today) ?? today
        func long(_ date: Date) -> String { date.formatted(date: .long, time: .omitted) }

        let bounds = CGRect(origin: .zero, size: PDFService.letterSize)
        let data = UIGraphicsPDFRenderer(bounds: bounds).pdfData { context in
            let title: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 24, weight: .bold), .foregroundColor: UIColor.black]
            let heading: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 14, weight: .semibold), .foregroundColor: UIColor.black]
            let body: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 11.5), .foregroundColor: UIColor.darkGray]
            let field: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 12), .foregroundColor: UIColor.black]
            func draw(_ text: String, _ x: CGFloat, _ y: CGFloat, _ attributes: [NSAttributedString.Key: Any]) {
                (text as NSString).draw(at: CGPoint(x: x, y: y), withAttributes: attributes)
            }
            func paragraph(_ text: String, _ y: CGFloat, height: CGFloat = 60) {
                (text as NSString).draw(in: CGRect(x: 64, y: y, width: bounds.width - 128, height: height), withAttributes: body)
            }

            context.beginPage()
            draw("Sunset Apartments", 64, 64, heading)
            draw("Rental Application", 64, 84, title)
            paragraph("Please complete every section and return this application to the leasing office by \(long(returnBy)). Applications received after that date may lose the unit to the next applicant.", 124)
            draw("Applicant", 64, 190, heading)
            draw("Full name: ____________________________________________", 64, 220, field)
            draw("Email: ___________________________   Phone: _________________", 64, 252, field)
            draw("Current address: ______________________________________", 64, 284, field)
            draw("City: _____________________   State: ______   ZIP: __________", 64, 316, field)
            draw("Date of birth: _______________   Employer: ____________________", 64, 348, field)
            draw("Holding deposit", 64, 396, heading)
            paragraph("A holding deposit of $500 secures the unit. Pay by transfer to Sunset Apartments LLC, account number 0042-7781-3309, routing 121000358.", 422)
            draw("Applicant signature: ______________________________   Date: ____________", 64, 500, field)
            paragraph("Leasing office: leasing@sunset-apts.com · (415) 555-0133", bounds.height - 96, height: 20)
            draw("Page 1 of 3", bounds.width - 130, bounds.height - 60, body)

            context.beginPage()
            draw("Lease summary", 64, 72, title)
            paragraph("Unit 4B, 220 Sunset Blvd. Monthly rent is $2,150. First month's rent is due on \(long(rentDue)), the day the lease term begins. The lease ends on \(long(leaseEnds)).", 116, height: 80)
            paragraph("Tenant agrees to keep the unit in good condition, to give written notice before moving out, and to allow the landlord reasonable entry for repairs.", 210, height: 60)
            draw("Tenant initials: ________", 64, 300, field)
            draw("Page 2 of 3", bounds.width - 130, bounds.height - 60, body)

            context.beginPage()
            draw("Signatures", 64, 72, title)
            paragraph("By signing, the tenant confirms the information in this application is true and complete.", 116, height: 40)
            for (index, role) in ["Tenant", "Landlord"].enumerated() {
                let y = CGFloat(240 + index * 120)
                draw("____________________________", 64, y, field)
                draw("______________", 380, y, field)
                draw("\(role) Signature", 64, y + 20, body)
                draw("Date", 380, y + 20, body)
            }
            draw("Page 3 of 3", bounds.width - 130, bounds.height - 60, body)
        }
        return PDFDocument(data: data) ?? PDFService.blankDocument()
    }

    static func makeSampleDocument() -> PDFDocument {
        let bounds = CGRect(origin: .zero, size: PDFService.letterSize)
        let data = UIGraphicsPDFRenderer(bounds: bounds).pdfData { context in
            let title: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 30, weight: .bold),
                .foregroundColor: UIColor.black,
            ]
            let body: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 13),
                .foregroundColor: UIColor.darkGray,
            ]
            let heading: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 17, weight: .semibold),
                .foregroundColor: UIColor.black,
            ]

            context.beginPage()
            ("Welcome to Folio" as NSString).draw(at: CGPoint(x: 64, y: 72), withAttributes: title)
            ("The PDF editor that gets out of your way." as NSString)
                .draw(at: CGPoint(x: 64, y: 112), withAttributes: body)

            var y: CGFloat = 160
            for (head, text) in sections {
                (head as NSString).draw(at: CGPoint(x: 64, y: y), withAttributes: heading)
                y += 26
                (text as NSString).draw(
                    in: CGRect(x: 64, y: y, width: bounds.width - 128, height: 80),
                    withAttributes: body
                )
                y += 72
            }
            ("Contact: jane@example.com · (415) 555-0133" as NSString)
                .draw(at: CGPoint(x: 64, y: bounds.height - 96), withAttributes: body)
            ("Page 1 of 2" as NSString)
                .draw(at: CGPoint(x: bounds.width - 140, y: bounds.height - 60), withAttributes: body)

            context.beginPage()
            ("Signature page" as NSString).draw(at: CGPoint(x: 64, y: 72), withAttributes: title)
            ("Tap Sign in the dock, pick a signature, drag it onto the line below and tap Place." as NSString)
                .draw(in: CGRect(x: 64, y: 116, width: bounds.width - 128, height: 60), withAttributes: body)
            let line = UIBezierPath()
            line.move(to: CGPoint(x: 64, y: 360))
            line.addLine(to: CGPoint(x: 360, y: 360))
            UIColor.gray.setStroke()
            line.lineWidth = 1
            line.stroke()
            ("Signed" as NSString).draw(at: CGPoint(x: 64, y: 368), withAttributes: body)
            ("Page 2 of 2" as NSString)
                .draw(at: CGPoint(x: bounds.width - 140, y: bounds.height - 60), withAttributes: body)
        }
        return PDFDocument(data: data) ?? PDFService.blankDocument()
    }

    private static let sections: [(String, String)] = [
        ("Tap any line to retype it",
         "Switch to Text mode and tap this sentence. Folio measures the line, matches the size and paints a clean patch so you can type over it."),
        ("Mark it up",
         "Mark mode gives you a pen, a highlighter and an eraser. One finger draws, two fingers scroll, or use Apple Pencil only."),
        ("Smart Redact",
         "Folio finds emails, phone numbers, card numbers and names, then removes them for good. Try it on the contact line at the bottom of this page."),
        ("Nothing is lost",
         "Your original file is kept the first time you edit, every change can be undone, and nothing ever leaves this device."),
    ]
}
