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
    /// A second "Applicant signature" on the same page is another applicant's,
    /// or a second place for you: only the reader knows. Its row, too.
    private let laterRows: Set<UUID>

    init(spots: [FormFieldSpot], me: FormParty? = nil) {
        self.me = me
        var signing: [Int: Set<FormParty>] = [:]
        var unnamed: [Int: Int] = [:]
        var order: [FormParty] = []
        for spot in spots {
            let party = spot.party
            if let party, !order.contains(party) { order.append(party) }
            guard spot.field == .signature else { continue }
            if let party { signing[spot.pageIndex, default: []].insert(party) } else { unnamed[spot.pageIndex, default: 0] += 1 }
        }
        signingParties = signing
        unnamedMarks = unnamed
        present = order
        laterRows = Self.laterRows(in: spots)
    }

    private static func laterRows(in spots: [FormFieldSpot]) -> Set<UUID> {
        let marks = Dictionary(grouping: spots.filter { $0.field == .signature && $0.party != nil }) { "\($0.pageIndex) \($0.party!.rawValue)" }
        let later = marks.values.flatMap { $0.sorted { $0.rect.midY == $1.rect.midY ? $0.rect.minX < $1.rect.minX : $0.rect.midY > $1.rect.midY }.dropFirst() }
        return Set(later.flatMap { mark in
            spots.filter { spot in
                spot.id == mark.id || (
                    spot.pageIndex == mark.pageIndex && !spot.field.isMark
                        && spot.rect.minY < mark.rect.maxY && spot.rect.maxY > mark.rect.minY
                )
            }.map(\.id)
        })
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
        return owner == .mine && laterRows.contains(spot.id) ? .unsure : owner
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
