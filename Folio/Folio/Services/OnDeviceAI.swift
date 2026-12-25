import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Apple's on-device language model (iOS 26, Apple Intelligence devices).
/// Nothing leaves the phone. Every caller has a non-AI fallback, so this
/// returns nil whenever the model is missing, busy or declines.
enum OnDeviceAI {
    struct BriefDraft: Equatable {
        var kind: String
        var summary: String
        var keyDates: [(what: String, when: String)]

        static func == (lhs: BriefDraft, rhs: BriefDraft) -> Bool {
            lhs.kind == rhs.kind && lhs.summary == rhs.summary
                && lhs.keyDates.map(\.what) == rhs.keyDates.map(\.what)
                && lhs.keyDates.map(\.when) == rhs.keyDates.map(\.when)
        }
    }

    struct PlanStep: Equatable {
        var action: String
        var pages: [Int]
        var text: String
    }

    static var isAvailable: Bool {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, *) {
            if case .available = SystemLanguageModel.default.availability { return true }
        }
        #endif
        return false
    }

    /// The model reads about 3,000 characters well; beyond that it slows down
    /// and the context window fills.
    static func excerpt(of text: String, limit: Int = 3000) -> String {
        let collapsed = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
        return String(collapsed.prefix(limit))
    }

    /// The brief is shown in the app's language, whatever the form is in.
    private static var language: String {
        Bundle.main.preferredLocalizations.first?.hasPrefix("zh") == true ? " Write in Simplified Chinese." : ""
    }

    static func draftBrief(from documentText: String, today: Date = .now) async -> BriefDraft? {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, *), isAvailable {
            let instructions = """
            You read documents for a busy person and say what matters in plain words. \
            Only use facts that appear in the document. Never invent dates or amounts.\(language)
            """
            let prompt = """
            Today is \(today.formatted(date: .long, time: .omitted)).
            Here is the start of a document:
            ---
            \(excerpt(of: documentText))
            ---
            Say what kind of document it is, the one thing the reader must know or do, \
            and any deadlines or key dates in it.
            """
            do {
                let session = LanguageModelSession(instructions: instructions)
                let response = try await session.respond(to: prompt, generating: GeneratedBrief.self)
                let brief = response.content
                return BriefDraft(
                    kind: brief.kind.trimmed,
                    summary: brief.summary.trimmed,
                    keyDates: brief.keyDates.map { (what: $0.what.trimmed, when: $0.when.trimmed) }
                )
            } catch {
                return nil
            }
        }
        #endif
        return nil
    }

    static let planActions = [
        "fill", "sign", "initial", "redact", "delete_pages", "rotate_pages",
        "go_to_page", "find", "share_safely", "recognize_text", "add_blank_page",
    ]

    static func plan(_ request: String, pageCount: Int) async -> [PlanStep]? {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, *), isAvailable {
            let instructions = """
            You turn a request about a PDF into a short list of steps for a PDF editor. \
            Use only the allowed actions. Page numbers start at 1. The document has \(pageCount) pages. \
            fill: fill in the form with the user's saved details. sign / initial: put the user's \
            signature or initials on the given pages, or wherever the form asks when no page is given. \
            redact: permanently black out text; put what to black out in text (for example email, \
            phone, card number, SSN, account number, or exact words). delete_pages, rotate_pages, \
            go_to_page: act on the given pages. find: search for text. share_safely: check the file \
            and share it. recognize_text: make scanned pages searchable. add_blank_page: add an empty page.
            """
            do {
                let session = LanguageModelSession(instructions: instructions)
                let response = try await session.respond(to: request, generating: GeneratedPlan.self)
                let steps = response.content.steps.map {
                    PlanStep(action: $0.action, pages: $0.pages, text: $0.text.trimmed)
                }
                return steps.isEmpty ? nil : steps
            } catch {
                return nil
            }
        }
        #endif
        return nil
    }
}

#if canImport(FoundationModels)
@available(iOS 26.0, *)
@Generable
struct GeneratedBrief {
    @Guide(description: "What kind of document this is, in 2 to 4 words, for example Lease agreement, Invoice, Job application")
    var kind: String

    @Guide(description: "One plain sentence under 20 words: the one thing the reader must know or do")
    var summary: String

    @Guide(description: "Deadlines or key dates written in the document, at most 3", .maximumCount(3))
    var keyDates: [GeneratedKeyDate]
}

@available(iOS 26.0, *)
@Generable
struct GeneratedKeyDate {
    @Guide(description: "What happens on this date in 2 to 5 words, for example Rent due or Offer expires")
    var what: String

    @Guide(description: "The date exactly as written in the document")
    var when: String
}

@available(iOS 26.0, *)
@Generable
struct GeneratedPlan {
    @Guide(description: "The steps to carry out, in order, at most 6", .maximumCount(6))
    var steps: [GeneratedStep]
}

@available(iOS 26.0, *)
@Generable
struct GeneratedStep {
    @Guide(description: "The action", .anyOf(["fill", "sign", "initial", "redact", "delete_pages", "rotate_pages", "go_to_page", "find", "share_safely", "recognize_text", "add_blank_page"]))
    var action: String

    @Guide(description: "Page numbers starting at 1 that this step is about, or empty")
    var pages: [Int]

    @Guide(description: "Text to search for or black out, or the kind of detail such as email or account number, or empty")
    var text: String
}
#endif
