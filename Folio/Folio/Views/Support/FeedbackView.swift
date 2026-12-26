import MessageUI
import SwiftUI
import UIKit

/// A short note to the people who make Folio. Nothing is attached and nothing
/// is sent by itself: the person sees the whole message and sends it.
struct FeedbackView: View {
    enum Topic: String, CaseIterable, Identifiable {
        case broken, form, purchase, idea, other
        var id: String { rawValue }

        var title: String {
            switch self {
            case .broken: return String(localized: "Something didn't work")
            case .form: return String(localized: "A form wasn't filled right")
            case .purchase: return String(localized: "Buying or restoring Pro")
            case .idea: return String(localized: "An idea")
            case .other: return String(localized: "Something else")
            }
        }
    }

    @State private var topic: Topic = .broken
    @State private var message = ""
    @State private var includeVersions = true
    @State private var showMail = false
    @State private var showShare = false
    @State private var sent = false
    @FocusState private var isWriting: Bool

    private var details: String {
        let device = UIDevice.current
        return String(localized: "Folio \(Bundle.main.shortVersion) · \(device.model) · \(device.systemName) \(device.systemVersion) · \(Locale.current.identifier)")
    }

    private var subject: String { String(localized: "Folio feedback: \(topic.title)") }

    var body: some View {
        Form {
            Section {
                Picker("About", selection: $topic) {
                    ForEach(Topic.allCases) { topic in
                        Text(topic.title).tag(topic)
                    }
                }
                TextField("What happened, or what would help?", text: $message, axis: .vertical)
                    .lineLimit(5...12)
                    .focused($isWriting)
            } footer: {
                Text("Please leave out personal details and anything from your documents. Folio never attaches files.")
            }

            Section {
                Toggle("Include app and iOS version", isOn: $includeVersions)
                if includeVersions {
                    Text(details)
                        .font(.footnote)
                        .foregroundStyle(FolioTheme.quietInk)
                }
            } footer: {
                Text(SupportConfig.email == nil
                     ? "You choose how to send it: Mail, Messages or any app you like."
                     : "It opens in Mail so you can read it before sending.")
            }

            Section {
                Button {
                    isWriting = false
                    if SupportConfig.email != nil, MFMailComposeViewController.canSendMail() {
                        showMail = true
                    } else {
                        showShare = true
                    }
                } label: {
                    Text("Write the message").fontWeight(.semibold)
                }
                .disabled(message.trimmed.isEmpty)
            }
        }
        .navigationTitle("Send feedback")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showMail) {
            MailComposer(recipient: SupportConfig.email ?? "", subject: subject, body: text) { didSend in
                showMail = false
                if didSend { finish() }
            }
            .ignoresSafeArea()
        }
        .sheet(isPresented: $showShare) {
            ShareSheet(items: [text]) { completed in
                showShare = false
                if completed { finish() }
            }
        }
        .alert("Thank you", isPresented: $sent) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Every note is read.")
        }
    }

    /// Exactly what leaves the phone.
    var text: String {
        var lines = [subject, "", message.trimmed]
        if includeVersions { lines += ["", details] }
        return lines.joined(separator: "\n")
    }

    private func finish() {
        message = ""
        sent = true
    }
}

/// Mail's own compose screen, so the person sends it, not Folio.
struct MailComposer: UIViewControllerRepresentable {
    let recipient: String
    let subject: String
    let body: String
    var onFinish: (Bool) -> Void

    func makeUIViewController(context: Context) -> MFMailComposeViewController {
        let controller = MFMailComposeViewController()
        controller.mailComposeDelegate = context.coordinator
        controller.setToRecipients([recipient])
        controller.setSubject(subject)
        controller.setMessageBody(body, isHTML: false)
        return controller
    }

    func updateUIViewController(_ controller: MFMailComposeViewController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(onFinish: onFinish) }

    final class Coordinator: NSObject, MFMailComposeViewControllerDelegate {
        let onFinish: (Bool) -> Void
        init(onFinish: @escaping (Bool) -> Void) { self.onFinish = onFinish }

        func mailComposeController(_ controller: MFMailComposeViewController, didFinishWith result: MFMailComposeResult, error: Error?) {
            onFinish(result == .sent)
        }
    }
}
