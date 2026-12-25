import Foundation

/// Decides whose line each blank is. A signature in the wrong place can't be
/// shrugged off, so anything unclear is left for the person to choose.
struct FormRoles {
    enum Owner: Equatable { case mine, unsure, someoneElse }

    /// Who the person said they are, if they were asked.
    let me: FormParty?

    private let signingParties: [Int: Set<FormParty>]
    private let present: [FormParty]
    private var owners: [UUID: Owner] = [:]

    init(spots: [FormFieldSpot], me: FormParty? = nil) {
        self.me = me
        // Lines that are signed already still say who else signs, and blanks
        // that are filled in how the form is laid out. So whose a blank is
        // doesn't depend on what has been done so far.
        let settled = spots.first?.settled ?? []
        let signed = settled.filter(\.field.isMark)
        var signing: [Int: Set<FormParty>] = [:]
        var order: [FormParty] = []
        for spot in signed + spots {
            guard let party = spot.party else { continue }
            if !order.contains(party) { order.append(party) }
            if spot.field == .signature { signing[spot.pageIndex, default: []].insert(party) }
        }
        signingParties = signing
        present = order

        let isSigned = Set(signed.map(\.id))
        let strangers = Set((signed + spots).compactMap(\.unknownSigner))
        for page in Dictionary(grouping: settled + spots, by: \.pageIndex).values {
            decide(page, isSigned: isSigned, strangers: strangers)
        }
    }

    /// People this form has lines for that the reader could be.
    var choices: [FormParty] { present.filter(\.canBeYou) }

    /// The form has sides, and it isn't clear which one the reader is on.
    var needsChoice: Bool {
        guard me == nil else { return false }
        return present.contains { $0.standing == .either } || signingParties.values.contains { hasRivals($0) }
    }

    func owner(of spot: FormFieldSpot) -> Owner { owners[spot.id] ?? owner(named: spot.party) }

    // MARK: By name

    /// Two people of the "usually you" kind signing one page are two people.
    private func hasRivals(_ parties: Set<FormParty>) -> Bool {
        parties.filter { $0.standing == .you }.count > 1
    }

    private func isRival(_ party: FormParty) -> Bool {
        signingParties.values.contains { $0.contains(party) && hasRivals($0) }
    }

    private func owner(named party: FormParty?) -> Owner {
        guard let party else { return .mine }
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

    // MARK: By place

    private mutating func decide(_ page: [FormFieldSpot], isSigned: Set<UUID>, strangers: Set<String>) {
        for spot in page {
            var owner = owner(named: spot.party)
            // The person said who they are, and this line says someone else.
            if owner == .mine, me != nil, spot.field.isMark, let party = spot.party, party != me { owner = .unsure }
            // "Contractor signature", and then "Contractor name" as well: a
            // person Folio has no word for, but a person all the same.
            if owner == .mine, spot.unknownSigner != nil || spot.namedParty == nil && spot.names(anyOf: strangers) { owner = .unsure }
            owners[spot.id] = owner
        }
        let lines = page.filter { $0.field == .signature }

        // A line without a name belongs to somebody else as soon as there is
        // another one that is or could be yours, or another one without a name.
        let bare = lines.filter { $0.party == nil && $0.unknownSigner == nil }
        if bare.count > 1 || lines.contains(where: { $0.party != nil && owners[$0.id] != .someoneElse }) {
            lower(bare)
        }

        // Two "Applicant signature" lines on one page can be two people's, or
        // two places for you. Only the reader knows, so just the first one
        // starts as yours. Once one is signed, the others may well be someone
        // else's, whichever was signed first. Initials repeat down a page for
        // one person, so for those it takes two next to each other.
        for group in Dictionary(grouping: lines, by: \.party).values { keepOne(of: group, isSigned: isSigned) }
        for row in Self.rows(page.filter { $0.field == .initials }) {
            for group in Dictionary(grouping: row, by: \.party).values { keepOne(of: group, isSigned: isSigned) }
        }

        // The name, date, initials and so on that go with a signature are for
        // whoever signs there.
        let blocks = SignatureBlocks(lines: lines, blanks: page.filter { $0.field != .signature })
        let owned = owners
        for blank in blocks.blanks {
            let found = blocks.signers(of: blank)
            let signers = found.lines.filter { line in
                // A blank with a name of its own only shares its own person's
                // block. A new heading in between starts something else.
                if let party = blank.namedParty { return line.party == party }
                return found.isBeside || blank.section == nil || blank.section == line.section || blank.section == line.party
            }
            let answers = Set(signers.map { owned[$0.id] ?? .unsure })
            let owner: Owner = answers.count > 1 ? .unsure : answers.first ?? .mine
            owners[blank.id] = Self.stricter(owned[blank.id] ?? .mine, owner)
        }

        // When the top line is still open and another one like it is signed,
        // what stands above may be about that other person too.
        guard let top = Self.rows(lines).first?.first, !isSigned.contains(top.id), owners[top.id] == .unsure,
              lines.contains(where: { isSigned.contains($0.id) && $0.party == top.party }) else { return }
        lower(blocks.blanks.filter { $0.rect.minY >= top.rect.maxY && ($0.party == nil || $0.party == top.party) })
    }

    private mutating func keepOne(of group: [FormFieldSpot], isSigned: Set<UUID>) {
        guard group.count > 1 else { return }
        let lines = Self.rows(group).flatMap { $0 }
        lower(lines.contains { isSigned.contains($0.id) } ? lines : Array(lines.dropFirst()))
    }

    private mutating func lower(_ spots: [FormFieldSpot]) {
        for spot in spots where owners[spot.id] == .mine { owners[spot.id] = .unsure }
    }

    private static func stricter(_ a: Owner, _ b: Owner) -> Owner {
        if a == .someoneElse || b == .someoneElse { return .someoneElse }
        return a == .unsure || b == .unsure ? .unsure : .mine
    }

    /// Top to bottom, and from left to right in each row.
    static func rows(_ spots: [FormFieldSpot]) -> [[FormFieldSpot]] {
        var rows: [[FormFieldSpot]] = []
        for spot in spots.sorted(by: { $0.rect.midY > $1.rect.midY }) {
            if let first = rows.last?.first, first.sharesRow(with: spot) { rows[rows.count - 1].append(spot) } else { rows.append([spot]) }
        }
        return rows.map { $0.sorted { $0.rect.minX < $1.rect.minX } }
    }
}

/// Which signature the other blanks of a page go with. Forms put a person's
/// name and date beside their signature, under it or over it, and the people
/// under each other or side by side.
private struct SignatureBlocks {
    let blanks: [FormFieldSpot]
    private let rows: [[FormFieldSpot]]

    init(lines: [FormFieldSpot], blanks: [FormFieldSpot]) {
        rows = FormRoles.rows(lines)
        self.blanks = blanks
    }

    /// One line, two when it could be either, and none for the form itself.
    func signers(of blank: FormFieldSpot) -> (lines: [FormFieldSpot], isBeside: Bool) {
        guard let top = rows.first, let bottom = rows.last else { return ([], false) }
        // The same question, asked of each person.
        let alike = blanks.filter { $0.id != blank.id && $0.isSameQuestion(as: blank) }

        if let row = rows.first(where: { $0[0].sharesRow(with: blank) }) {
            let before = row.last { $0.rect.minX < blank.rect.minX }, after = row.first { $0.rect.minX >= blank.rect.minX }
            let beside = alike.filter { $0.sharesRow(with: blank) }
            let ends = beside.contains { $0.rect.minX > row[row.count - 1].rect.minX }
            let starts = beside.contains { $0.rect.minX < row[0].rect.minX }
            return (Self.choose(before, after, goesBefore: ends && !starts, goesAfter: starts && !ends), true)
        }

        let over = alike.filter { $0.rect.midY > top[0].rect.midY && !$0.sharesRow(with: top[0]) }
        let under = alike.filter { $0.rect.midY < bottom[0].rect.midY && !$0.sharesRow(with: bottom[0]) }
        guard let above = rows.last(where: { $0[0].rect.midY > blank.rect.midY }) else {
            // Over the first signature is the form itself, unless each person
            // is asked for this before they sign: side by side, or in turn.
            let isSideBySide = top.count > 1 && alike.contains { $0.sharesRow(with: blank) }
            let isLast = !over.contains { $0.rect.midY < blank.rect.midY }
            let isInTurn = isLast && under.isEmpty && alike.contains { other in
                guard let next = rows.first(where: { $0[0].rect.midY < other.rect.midY }), next[0].id != top[0].id else { return false }
                return Self.isSameStep(blank.rect.midY - top[0].rect.midY, other.rect.midY - next[0].rect.midY)
            }
            return (isSideBySide || isInTurn ? [Self.column(of: blank, in: top)] : [], false)
        }
        let before = Self.column(of: blank, in: above)
        guard let below = rows.first(where: { $0[0].rect.midY < blank.rect.midY }) else { return ([before], false) }
        let after = Self.column(of: blank, in: below)
        // Asked after the last signature too, it follows each of them. Asked
        // before the first one, it may also be a question of the form itself,
        // so it has to be as far from its signature as this one is.
        let first = over.map(\.rect.midY).min(), last = under.map(\.rect.midY).max()
        let fitsAfter = first.map { Self.isSameStep($0 - top[0].rect.midY, blank.rect.midY - after.rect.midY) } ?? false
        let fitsBefore = last.map { first == nil || Self.isSameStep(bottom[0].rect.midY - $0, before.rect.midY - blank.rect.midY) } ?? false
        return (Self.choose(before, after, goesBefore: fitsBefore && !fitsAfter, goesAfter: fitsAfter && !fitsBefore), false)
    }

    private static func isSameStep(_ a: CGFloat, _ b: CGFloat) -> Bool { abs(a - b) < 6 }

    private static func choose(_ before: FormFieldSpot?, _ after: FormFieldSpot?, goesBefore: Bool, goesAfter: Bool) -> [FormFieldSpot] {
        guard let before, let after else { return [before ?? after].compactMap { $0 } }
        return goesBefore ? [before] : goesAfter ? [after] : [before, after]
    }

    private static func column(of blank: FormFieldSpot, in row: [FormFieldSpot]) -> FormFieldSpot {
        row.min { abs($0.rect.midX - blank.rect.midX) < abs($1.rect.midX - blank.rect.midX) } ?? row[0]
    }
}

private extension FormFieldSpot {
    func sharesRow(with other: FormFieldSpot) -> Bool {
        min(rect.maxY, other.rect.maxY) - max(rect.minY, other.rect.minY) > min(rect.height, other.rect.height) * 0.4
    }

    func isSameQuestion(as other: FormFieldSpot) -> Bool {
        field == other.field && datePart == other.datePart && label.lowercased() == other.label.lowercased()
    }

    /// The person a line to sign names in a word Folio doesn't know.
    var unknownSigner: String? {
        guard field.isMark, namedParty == nil else { return nil }
        return FormParty.unknownSigner(in: ownWords ?? FormDetector.ownWords(in: label), context: context, isFormField: widget != nil)
    }

    func names(anyOf words: Set<String>) -> Bool {
        guard !words.isEmpty else { return false }
        let own = label.lowercased()
        return words.contains { word in
            own.range(of: word.containsChinese ? word : "(?<![a-z])\(NSRegularExpression.escapedPattern(for: word))(?![a-z])", options: .regularExpression) != nil
        }
    }
}
