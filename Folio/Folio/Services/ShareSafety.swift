import PDFKit
import UIKit

/// What "Share safely" found before a document leaves the phone.
struct ShareRiskReport {
    /// Sensitive details still readable in the file.
    var sensitive: [RedactionCandidate]
    /// Pages where Folio's retype patches cover text that is still in the file.
    var patchedPages: [Int]
    /// Author, creator app and similar hidden details.
    var metadataKeys: [String]

    var isClean: Bool { sensitive.isEmpty && patchedPages.isEmpty }

    /// Kinds that are risky to send, most serious first.
    var sensitiveGroups: [(kind: RedactionCandidate.Kind, items: [RedactionCandidate])] {
        let order: [RedactionCandidate.Kind] = [.idNumber, .cardNumber, .accountNumber, .phone, .email, .address]
        return order.compactMap { kind in
            let items = sensitive.filter { $0.kind == kind }
            return items.isEmpty ? nil : (kind, items)
        }
    }
}

enum ShareSafety {
    /// The kinds worth warning about before sharing. Links are not.
    static let watchedKinds: Set<RedactionCandidate.Kind> = [.idNumber, .cardNumber, .accountNumber, .phone, .email, .address]

    static let hiddenMetadataKeys: [PDFDocumentAttribute] = [
        .authorAttribute, .creatorAttribute, .producerAttribute, .keywordsAttribute, .subjectAttribute,
    ]

    /// Safe to call off the main thread.
    static func scan(_ document: PDFDocument) -> ShareRiskReport {
        let sensitive = RedactionFinder.find(in: document, customTerms: [])
            .filter { watchedKinds.contains($0.kind) }
        return ShareRiskReport(
            sensitive: sensitive,
            patchedPages: patchedPages(in: document),
            metadataKeys: presentMetadata(in: document)
        )
    }

    /// A retype patch is an opaque free-text box. Whatever it covers is still
    /// in the file and can be copied out by anyone who receives it.
    static func patchedPages(in document: PDFDocument) -> [Int] {
        document.pageIndices.filter { index in
            guard let page = document.page(at: index) else { return false }
            return page.annotations.contains { annotation in
                guard EditorViewModel.normalizedType(of: annotation) == "FreeText",
                      annotation.color.cgColor.alpha > 0.5 else { return false }
                let covered = page.selection(for: annotation.bounds.insetBy(dx: 1, dy: 1))?.string ?? ""
                return !covered.trimmed.isEmpty
            }
        }
    }

    static func presentMetadata(in document: PDFDocument) -> [String] {
        let attributes = document.documentAttributes ?? [:]
        return hiddenMetadataKeys.compactMap { key in
            guard let value = attributes[key] else { return nil }
            if let text = value as? String, text.trimmed.isEmpty { return nil }
            return key.rawValue
        }
    }

    /// A copy with every annotation burned in (nothing can be undone or
    /// lifted off) and the hidden metadata removed.
    static func cleanCopy(of document: PDFDocument, title: String) -> PDFDocument {
        let copy = PDFService.flattenedCopy(of: document)
        copy.documentAttributes = [PDFDocumentAttribute.titleAttribute: title]
        return copy
    }
}
