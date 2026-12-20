import PDFKit
import UIKit

/// The practice form on the home screen. Every detail on it, and the details
/// Folio fills in, are made up. Everything Folio can do is free on it.
enum SampleForm {
    enum Language { case english, chinese }

    /// Chinese when the phone's first language is Chinese.
    static var preferredLanguage: Language {
        (Locale.preferredLanguages.first ?? "").hasPrefix("zh") ? .chinese : .english
    }

    static func name(_ language: Language = preferredLanguage) -> String {
        language == .chinese ? "示例：房屋租赁申请表" : String(localized: "Sample rental application")
    }

    /// Used on the sample when the person hasn't added their own details.
    static func profile(_ language: Language = preferredLanguage) -> MeProfile {
        switch language {
        case .english:
            return MeProfile(
                fullName: "Jane Appleseed", email: "jane@example.com", phone: "(415) 555-0182",
                street: "48 Ocean View Ave", city: "San Francisco", state: "CA", postalCode: "94110",
                country: "United States", dateOfBirth: "04/12/1990", company: "Appleseed Studio", jobTitle: "Designer"
            )
        case .chinese:
            return MeProfile(
                fullName: "张三", email: "zhangsan@example.com", phone: "138 0000 0000",
                street: "朝阳区示例路 1 号", city: "北京市", state: "", postalCode: "100000",
                country: "中国", dateOfBirth: "1990-04-12", company: "示例科技有限公司", jobTitle: "设计师"
            )
        }
    }

    /// A typed signature in the sample person's name.
    static func signature(_ language: Language = preferredLanguage) -> UIImage? {
        SignaturePadView.renderTyped(profile(language).fullName)?.trimmedToOpaqueBounds()
    }

    static func make(_ language: Language = preferredLanguage, today: Date = .now) -> PDFDocument {
        language == .chinese ? chinese(today: today) : english(today: today)
    }

    // MARK: English

    /// Three pages: typed blanks, a deadline, an account number, a staff-only
    /// box, and signature lines for the tenant and the landlord.
    static func english(today: Date = .now) -> PDFDocument {
        let calendar = Calendar.current
        let returnBy = calendar.date(byAdding: .day, value: 10, to: today) ?? today
        let rentDue = calendar.date(byAdding: .day, value: 30, to: today) ?? today
        let leaseEnds = calendar.date(byAdding: .day, value: 395, to: today) ?? today
        func long(_ date: Date) -> String {
            date.formatted(Date.FormatStyle(date: .long, time: .omitted).locale(Locale(identifier: "en_US")))
        }

        return render { page in
            page.begin()
            page.text("Sunset Apartments", 64, 64, .heading)
            page.text("Rental Application", 64, 84, .title)
            page.paragraph("Please complete every section and return this application to the leasing office by \(long(returnBy)). Applications received after that date may lose the unit to the next applicant.", 124)
            page.text("Applicant", 64, 190, .heading)
            page.text("Full name: ____________________________________________", 64, 220, .field)
            page.text("Email: ___________________________   Phone: _________________", 64, 252, .field)
            page.text("Current address: ______________________________________", 64, 284, .field)
            page.text("City: _____________________   State: ______   ZIP: __________", 64, 316, .field)
            page.text("Date of birth: _______________   Employer: ____________________", 64, 348, .field)
            page.text("Holding deposit", 64, 396, .heading)
            page.paragraph("A holding deposit of $500 secures the unit. Pay by transfer to Sunset Apartments LLC, account number 0042-7781-3309, routing 000123456.", 422)
            page.text("Applicant signature: ______________________________   Date: ____________", 64, 500, .field)
            page.text("For office use only", 64, 560, .heading)
            page.text("Received by: ____________________   Date received: ____________", 64, 588, .field)
            page.paragraph("Leasing office: leasing@example.com · (415) 555-0133", PDFService.letterSize.height - 96, height: 20)
            page.text("Page 1 of 3", PDFService.letterSize.width - 130, PDFService.letterSize.height - 60, .body)

            page.begin()
            page.text("Lease summary", 64, 72, .title)
            page.paragraph("Unit 4B, 220 Sunset Blvd. Monthly rent is $2,150. First month's rent is due on \(long(rentDue)), the day the lease term begins. The lease ends on \(long(leaseEnds)).", 116, height: 80)
            page.paragraph("Tenant agrees to keep the unit in good condition, to give written notice before moving out, and to allow the landlord reasonable entry for repairs.", 210, height: 60)
            page.text("Tenant initials: ________", 64, 300, .field)
            page.text("Page 2 of 3", PDFService.letterSize.width - 130, PDFService.letterSize.height - 60, .body)

            page.begin()
            page.text("Signatures", 64, 72, .title)
            page.paragraph("By signing, the tenant confirms the information in this application is true and complete.", 116, height: 40)
            for (index, role) in ["Tenant", "Landlord"].enumerated() {
                let y = CGFloat(240 + index * 120)
                page.text("____________________________", 64, y, .field)
                page.text("______________", 380, y, .field)
                page.text("\(role) Signature", 64, y + 20, .body)
                page.text("Date", 380, y + 20, .body)
            }
            page.text("Page 3 of 3", PDFService.letterSize.width - 130, PDFService.letterSize.height - 60, .body)
        }
    }

    // MARK: Chinese

    /// The same form as a Chinese landlord would print it: labels with a
    /// full-width colon, dates as 年月日, a staff-only box, and both parties.
    static func chinese(today: Date = .now) -> PDFDocument {
        let returnBy = Calendar.current.date(byAdding: .day, value: 10, to: today) ?? today
        let parts = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day], from: returnBy)
        let deadline = "\(parts.year ?? 2027)年\(parts.month ?? 1)月\(parts.day ?? 1)日"

        return render { page in
            page.begin()
            page.text("阳光公寓", 64, 64, .heading)
            page.text("房屋租赁申请表", 64, 84, .title)
            page.paragraph("请完整填写以下各项，并于\(deadline)前交回租赁办公室。逾期提交的申请可能无法保留房源。", 124)
            page.text("申请人信息", 64, 190, .heading)
            page.text("姓名：______________________", 64, 220, .field)
            page.text("联系电话：__________________   电子邮箱：____________________", 64, 252, .field)
            page.text("现住址：__________________________________________", 64, 284, .field)
            page.text("出生日期：__________________   工作单位：____________________", 64, 316, .field)
            page.text("定金", 64, 370, .heading)
            page.paragraph("定金人民币 2,000 元，请转账至阳光公寓管理有限公司，账号 0000 1234 5678 9012。", 396)
            page.text("申请人签名：____________________   日期：      年    月    日", 64, 470, .field)
            page.text("以下由工作人员填写", 64, 540, .heading)
            page.text("经办人：________________   审核意见：____________________", 64, 568, .field)
            page.paragraph("租赁办公室邮箱：leasing@example.com", PDFService.letterSize.height - 96, height: 20)
            page.text("第 1 页，共 2 页", PDFService.letterSize.width - 150, PDFService.letterSize.height - 60, .body)

            page.begin()
            page.text("签署页", 64, 72, .title)
            page.paragraph("签字即表示承租人确认本申请表所填信息真实、完整。", 116, height: 40)
            page.text("承租人（乙方）签字：________________   日期：      年    月    日", 64, 240, .field)
            page.text("出租人（甲方）签字：________________   日期：      年    月    日", 64, 330, .field)
            page.text("第 2 页，共 2 页", PDFService.letterSize.width - 150, PDFService.letterSize.height - 60, .body)
        }
    }

    // MARK: Drawing

    private enum Style {
        case title, heading, body, field

        var attributes: [NSAttributedString.Key: Any] {
            switch self {
            case .title: return [.font: UIFont.systemFont(ofSize: 24, weight: .bold), .foregroundColor: UIColor.black]
            case .heading: return [.font: UIFont.systemFont(ofSize: 14, weight: .semibold), .foregroundColor: UIColor.black]
            case .body: return [.font: UIFont.systemFont(ofSize: 11.5), .foregroundColor: UIColor.darkGray]
            case .field: return [.font: UIFont.systemFont(ofSize: 12), .foregroundColor: UIColor.black]
            }
        }
    }

    private struct Pages {
        let context: UIGraphicsPDFRendererContext

        func begin() { context.beginPage() }

        func text(_ text: String, _ x: CGFloat, _ y: CGFloat, _ style: Style) {
            (text as NSString).draw(at: CGPoint(x: x, y: y), withAttributes: style.attributes)
        }

        func paragraph(_ text: String, _ y: CGFloat, height: CGFloat = 60) {
            let width = PDFService.letterSize.width - 128
            (text as NSString).draw(in: CGRect(x: 64, y: y, width: width, height: height), withAttributes: Style.body.attributes)
        }
    }

    private static func render(_ draw: (Pages) -> Void) -> PDFDocument {
        let bounds = CGRect(origin: .zero, size: PDFService.letterSize)
        let data = UIGraphicsPDFRenderer(bounds: bounds).pdfData { draw(Pages(context: $0)) }
        return PDFDocument(data: data) ?? PDFService.blankDocument()
    }
}
