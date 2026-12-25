import Foundation

/// Product switches that are decided by the owner, not the person using Folio.
enum FeatureOptions {
    /// One real form, filled in and finished without Pro. To take the offer
    /// back, set this to false and ship: documents, answers and exports are
    /// untouched, only new automatic filling asks for Pro again.
    static let firstRealFormFreeByDefault = true

    /// Debug builds can force it either way with `-first-form-free` or
    /// `-first-form-paid`.
    static var firstRealFormFree: Bool {
        #if DEBUG
        if CommandLine.arguments.contains("-first-form-free") { return true }
        if CommandLine.arguments.contains("-first-form-paid") { return false }
        #endif
        return firstRealFormFreeByDefault
    }
}

/// The first real form is free, from filling it in to sending it.
///
/// Which document is using the offer is read from the library: it is the one
/// holding answers that were added without Pro (`freeFillPages`). Undoing
/// them, restoring the original or deleting the document gives the offer
/// back by itself. The offer is used up only when a copy with those answers
/// has really been saved or shared, and that is the one thing noted here.
///
/// Everything stays on this device. Deleting Folio clears it, and a new
/// device starts fresh unless it is set up from a backup.
@MainActor @Observable
final class FirstFormOffer {
    enum Access: Equatable {
        /// Nothing used yet: this document can be the free one.
        case open
        /// This document is the free one, finished or not.
        case mine
        /// Another document holds the free answers. The person can use the
        /// offer here instead; the other one keeps what it has.
        case startedElsewhere(DocumentRecord)
        /// The offer is used up, or switched off.
        case usedUp
    }

    private(set) var finishedID: UUID?
    let isOn: Bool

    private let library: LibraryStore
    private let defaults: UserDefaults
    private static let finishedKey = "fill.firstFormFinished"
    private static let finishedPagesKey = "fill.firstFormFinishedPages"
    /// Versions up to 1.0.1 noted a document here as soon as it was filled.
    static let oldKey = "fill.firstFreeFormUsed"

    init(library: LibraryStore, isOn: Bool = FeatureOptions.firstRealFormFree, defaults: UserDefaults = .standard) {
        self.library = library
        self.isOn = isOn
        self.defaults = defaults
        finishedID = defaults.string(forKey: Self.finishedKey).flatMap(UUID.init)
        moveOldNote()
    }

    /// The old note never knew whether a copy had been saved, so that form
    /// carries on as the unfinished free one.
    private func moveOldNote() {
        guard let old = defaults.string(forKey: Self.oldKey) else { return }
        defaults.removeObject(forKey: Self.oldKey)
        guard finishedID == nil, let record = UUID(uuidString: old).flatMap(library.document) else { return }
        library.setFreeFillPages(Array(0..<record.pageCount), for: record.id)
    }

    /// The unfinished forms that hold free answers, one entry for a form and
    /// its duplicates.
    var started: [DocumentRecord] {
        var seen = Set<UUID>()
        return library.documents.filter { $0.holdsFreeAnswers && seen.insert($0.freeFormID).inserted }
    }

    /// Whether to tell people about the offer before they pick a form.
    var isUnused: Bool { isOn && finishedID == nil && started.count < 2 }

    /// Two forms hold the offer and neither is finished. The way out is said
    /// next to the button, or a third form would just ask for money.
    var isHeldTwice: Bool { isOn && finishedID == nil && started.count > 1 }

    func access(to record: DocumentRecord) -> Access {
        guard isOn else { return .usedUp }
        if let finishedID {
            // Pages added after it was finished would be another form.
            let grew = record.pageCount > defaults.integer(forKey: Self.finishedPagesKey)
            return finishedID == record.freeFormID && !grew ? .mine : .usedUp
        }
        if record.holdsFreeAnswers || library.document(id: record.id)?.holdsFreeAnswers == true { return .mine }
        let others = started
        switch others.count {
        case 0: return .open
        case 1: return .startedElsewhere(others[0])
        // Two forms already hold free answers. Finishing, undoing or
        // deleting one frees it up; otherwise more would just be free.
        default: return .usedUp
        }
    }

    /// Call when a copy has really been saved or sent. A copy without free
    /// answers in it, or one made by a Pro owner, doesn't count.
    func noteFinished(_ documentID: UUID?, hasFreeAnswers: Bool, isPro: Bool) {
        guard hasFreeAnswers, !isPro, finishedID == nil, let documentID else { return }
        // A duplicate and the form it was made from are one form.
        let form = library.document(id: documentID)?.freeFormID ?? documentID
        finishedID = form
        defaults.set(form.uuidString, forKey: Self.finishedKey)
        defaults.set(library.document(id: documentID)?.pageCount ?? 0, forKey: Self.finishedPagesKey)
    }
}
