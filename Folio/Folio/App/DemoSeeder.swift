#if DEBUG
import PDFKit
import UIKit

/// Seeds a sample document when the app is launched with `-demo` (library)
/// or `-demo-open` (library + editor). Used by CI screenshots and for App
/// Store captures; it never runs for real users.
enum DemoSeeder {
    static var isRequested: Bool {
        CommandLine.arguments.contains("-demo") || CommandLine.arguments.contains("-demo-open")
    }

    /// `-demo-paywall` opens the paywall, for the in-app purchase screenshot.
    /// Launch with `-store-scenario both` so it shows the configured prices.
    static var showsPaywall: Bool {
        CommandLine.arguments.contains("-demo-paywall")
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

    /// `-fixture-reset` starts like a new install: no documents, no details,
    /// no signature, the free form not used.
    @MainActor
    static func resetIfRequested() {
        guard CommandLine.arguments.contains("-fixture-reset") else { return }
        for place in [FileManager.SearchPathDirectory.documentDirectory, .applicationSupportDirectory] {
            let folder = FileManager.default.urls(for: place, in: .userDomainMask)[0].appendingPathComponent("Folio", isDirectory: true)
            try? FileManager.default.removeItem(at: folder)
        }
        if let id = Bundle.main.bundleIdentifier { UserDefaults.standard.removePersistentDomain(forName: id) }
        for scenario in ScriptedStoreBackend.Scenario.allCases {
            UserDefaults(suiteName: "store.scripted.\(scenario.rawValue)")?.removePersistentDomain(forName: "store.scripted.\(scenario.rawValue)")
        }
    }

    /// `-fixture-import "Name"` opens a made-up form the way Files and Mail
    /// do: as a copy in Folio's Inbox. `-fixture-details` adds made-up
    /// details and a signature first, as a returning person would have.
    @MainActor
    static func importIfRequested(library: LibraryStore, router: Router, me: MeProfileStore, signatures: SignatureStore) async {
        let arguments = CommandLine.arguments
        if arguments.contains("-fixture-details") {
            let profile = isChinese ? SampleForm.profile(.chinese) : sampleProfile
            if me.profile.isEmpty { me.save(profile) }
            if signatures.signatures.isEmpty, let typed = SignaturePadView.renderTyped(profile.fullName) {
                _ = try? signatures.add(image: typed.trimmedToOpaqueBounds(), label: "Signature")
            }
        }
        guard let index = arguments.firstIndex(of: "-fixture-import"), index + 1 < arguments.count else { return }
        let inbox = library.rootURL.deletingLastPathComponent().appendingPathComponent("Inbox", isDirectory: true)
        try? FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
        let url = inbox.appendingPathComponent("\(arguments[index + 1]).pdf")
        var form = isChinese ? SampleForm.chinese() : makeSampleForm()
        if arguments.contains("-fixture-paper"), let paper = paperCopy(of: form) { form = paper }
        let options: [PDFDocumentWriteOption: Any] = arguments.contains("-fixture-locked")
            ? [.userPasswordOption: "folio", .ownerPasswordOption: "folio"] : [:]
        guard form.write(to: url, withOptions: options) else { return }
        await router.open(externalURL: url, library: library)
    }

    /// `-fixture-paper`: the first page as a phone would photograph the
    /// printed form. A picture, slightly turned and unevenly lit, with no
    /// text in the file, so everything Folio shows on it was read from it.
    static func paperCopy(of form: PDFDocument, contrast: CGFloat = 1) -> PDFDocument? {
        guard let page = form.page(at: 0) else { return nil }
        let size = PDFService.letterSize
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2.5
        format.opaque = true
        let photo = UIGraphicsImageRenderer(size: size, format: format).image { context in
            let cg = context.cgContext
            UIColor(red: 0.90, green: 0.88, blue: 0.84, alpha: 1).setFill()
            context.fill(CGRect(origin: .zero, size: size))
            cg.saveGState()
            cg.translateBy(x: size.width / 2, y: size.height / 2)
            cg.rotate(by: 0.007)
            cg.translateBy(x: -size.width / 2, y: -size.height / 2)
            cg.setBlendMode(.multiply)
            cg.setAlpha(0.86 * contrast)
            PDFService.render(page: page, scale: 2.5).draw(in: CGRect(origin: .zero, size: size))
            cg.restoreGState()
            // Light falls off towards one corner, as it does on a desk.
            let shade = [UIColor.black.withAlphaComponent(0).cgColor, UIColor.black.withAlphaComponent(0.16).cgColor] as CFArray
            if let falloff = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: shade, locations: [0.35, 1]) {
                cg.drawRadialGradient(falloff, startCenter: CGPoint(x: 180, y: 200), startRadius: 0, endCenter: CGPoint(x: 180, y: 200), endRadius: 980, options: [])
            }
        }
        let data = UIGraphicsPDFRenderer(bounds: CGRect(origin: .zero, size: size)).pdfData { context in
            context.beginPage()
            UIImage(data: photo.jpegData(compressionQuality: 0.8) ?? Data())?.draw(in: CGRect(origin: .zero, size: size))
        }
        return PDFDocument(data: data)
    }

    static let formName = "Rental application"
    static let guideName = "Welcome to Folio"

    static var sampleProfile: MeProfile { SampleForm.profile(.english) }

    /// `-demo-zh` uses the Chinese practice form and made-up Chinese details.
    private static var isChinese: Bool { CommandLine.arguments.contains("-demo-zh") }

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
        // A scripted store decides Pro by itself; otherwise screenshots show Pro.
        if ScriptedStoreBackend.requested == nil, store.debugUnlock == showsPaywall { store.debugUnlock = !showsPaywall }
        let profile = isChinese ? SampleForm.profile(.chinese) : sampleProfile
        // Swap freely between the two made-up profiles, never over real details.
        let madeUp = [SampleForm.profile(.english), SampleForm.profile(.chinese)]
        if me.profile != profile, me.profile.isEmpty || madeUp.contains(me.profile) { me.save(profile) }
        if signatures.signatures.isEmpty, let typed = SignaturePadView.renderTyped(sampleProfile.fullName) {
            _ = try? signatures.add(image: typed.trimmedToOpaqueBounds(), label: "Signature")
        }
        if library.documents.first(where: { $0.name == guideName }) == nil {
            _ = try? await library.add(document: makeSampleDocument(), name: guideName, isScanned: false)
        }
        let name = isChinese ? SampleForm.name(.chinese) : formName
        let form: DocumentRecord?
        if let existing = library.documents.first(where: { $0.name == name }) {
            form = existing
        } else {
            let document = isChinese ? SampleForm.chinese() : makeSampleForm()
            form = try? await library.add(document: document, name: name, isScanned: false, isSample: isChinese || CommandLine.arguments.contains("-demo-sample"))
        }
        if shouldOpenEditor, let form {
            router.pendingDemoScreen = requestedScreen
            router.openEditor(form.id)
        }
        if showsPaywall {
            router.paywallFeature = nil
            router.showPaywall = true
        }
    }

    /// The English practice form, for tests and screenshots.
    static func makeSampleForm(today: Date = .now) -> PDFDocument {
        SampleForm.english(today: today)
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
        ("Black out private text",
         "Folio looks for emails, phone numbers, card and ID numbers, and blacks out the ones you choose for good. Try it on the contact line at the bottom of this page."),
        ("Nothing is lost",
         "Your original file is kept the first time you edit, every change can be undone, and nothing ever leaves this device."),
    ]
}
#endif
