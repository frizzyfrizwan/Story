import Foundation

/// Decides whose line each blank is. A signature in the wrong place can't be
/// shrugged off, so anything unclear is left for the person to choose.
struct FormRoles {
    enum Owner: Equatable { case mine, unsure, someoneElse }

    /// Who the person said they are, if they were asked.
    var me: FormParty?

    private let signingParties: [Int: Set<FormParty>]
    private let unnamedMarks: [Int: Int]
    private let present: [FormParty]
    private let unclear: Set<UUID>

    init(spots: [FormFieldSpot], me: FormParty? = nil) {
        self.me = me
        // Lines that are signed already still say who else signs.
        let signed = spots.first?.signedMarks ?? []
        var signing: [Int: Set<FormParty>] = [:]
        var unnamed: [Int: Int] = [:]
        var order: [FormParty] = []
        for spot in signed + spots {
            let party = spot.party
            if let party, !order.contains(party) { order.append(party) }
            guard spot.field == .signature else { continue }
            if let party { signing[spot.pageIndex, default: []].insert(party) } else { unnamed[spot.pageIndex, default: 0] += 1 }
        }
        signingParties = signing
        unnamedMarks = unnamed
        present = order
        unclear = Self.unclear(in: spots, signed: signed)
    }

    /// Two "Applicant signature" lines on one page, or two with no name, can
    /// be two people's, or two places for you. Only the reader knows, so just
    /// the first one starts as yours. Once one is signed, the others may well
    /// be someone else's, whichever was signed first. A name, a date or any
    /// other blank that is there once per person follows the same rule.
    private static func unclear(in open: [FormFieldSpot], signed: [FormFieldSpot]) -> Set<UUID> {
        func isBefore(_ a: FormFieldSpot, _ b: FormFieldSpot) -> Bool {
            a.rect.midY == b.rect.midY ? a.rect.minX < b.rect.minX : a.rect.midY > b.rect.midY
        }
        func shareRow(_ a: FormFieldSpot, _ b: FormFieldSpot) -> Bool {
            a.rect.minY < b.rect.maxY && a.rect.maxY > b.rect.minY
        }
        let isSigned = Set(signed.map(\.id))
        var unclear = Set<UUID>()
        let marks = Dictionary(grouping: (open + signed).filter { $0.field == .signature }) { "\($0.pageIndex) \($0.party?.rawValue ?? "")" }
        for group in marks.values where group.count > 1 && group.contains(where: { !isSigned.contains($0.id) }) {
            let lines = group.sorted(by: isBefore)
            let party = lines[0].party
            let someoneSigned = lines.contains { isSigned.contains($0.id) }
            let first = party == nil || someoneSigned ? nil : lines[0]
            let others = lines.filter { $0.id != first?.id }
            unclear.formUnion(others.map(\.id))

            let blanks = open.filter { $0.pageIndex == lines[0].pageIndex && !$0.field.isMark }
            unclear.formUnion(blanks.filter { blank in others.contains { shareRow(blank, $0) } }.map(\.id))
            // Above the line you signed is the rest of your own form.
            let shared = blanks.filter { blank in
                (blank.party == nil || blank.party == party) && !(isSigned.contains(lines[0].id) && blank.rect.minY >= lines[0].rect.maxY)
            }
            for same in Dictionary(grouping: shared, by: { "\($0.field) \($0.datePart.map { "\($0)" } ?? "")" }).values {
                if someoneSigned {
                    unclear.formUnion(same.map(\.id))
                } else if same.count > 1 {
                    let mine = first.map { first in same.sorted(by: isBefore).prefix(1) + same.filter { shareRow($0, first) } } ?? []
                    unclear.formUnion(same.filter { blank in !mine.contains { $0.id == blank.id } }.map(\.id))
                }
            }
        }
        return unclear
    }

    /// People this form has lines for that the reader could be.
    var choices: [FormParty] { present.filter(\.canBeYou) }

    /// The form has sides, and it isn't clear which one the reader is on.
    var needsChoice: Bool {
        guard me == nil else { return false }
        return present.contains { $0.standing == .either } || signingParties.values.contains { hasRivals($0) }
    }

    /// Two people of the "usually you" kind signing one page are two people.
    private func hasRivals(_ parties: Set<FormParty>) -> Bool {
        parties.filter { $0.standing == .you }.count > 1
    }

    private func isRival(_ party: FormParty) -> Bool {
        signingParties.values.contains { $0.contains(party) && hasRivals($0) }
    }

    func owner(of spot: FormFieldSpot) -> Owner {
        let owner = namedOwner(of: spot)
        return owner == .mine && unclear.contains(spot.id) ? .unsure : owner
    }

    private func namedOwner(of spot: FormFieldSpot) -> Owner {
        guard let party = spot.party else {
            // Two bare "Signature" lines on one page belong to two people.
            return spot.field.isMark && (unnamedMarks[spot.pageIndex] ?? 0) > 1 ? .unsure : .mine
        }
        if let me {
            if party == me { return .mine }
            let samePerson = party.standing == .you && me.standing == .you && !isRival(party) && !isRival(me)
            return samePerson ? .mine : .someoneElse
        }
        switch party.standing {
        case .you: return isRival(party) ? .unsure : .mine
        case .either: return .unsure
        case .someoneElse: return .someoneElse
        }
    }
}
