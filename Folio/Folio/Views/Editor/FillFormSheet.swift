import PDFKit
import SwiftUI

/// "Fill it for me": every blank Folio found, with the value it will type,
/// shown as a list or on the page itself. Nothing is written until the person
/// taps the button at the bottom, and other people's lines stay empty.
struct FillFormSheet: View {
    let model: EditorViewModel

    @Environment(MeProfileStore.self) private var me
    @Environment(SignatureStore.self) private var signatures
    @Environment(StoreService.self) private var store
    @Environment(FirstFormOffer.self) private var offer
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize

    @State private var items: [EditorViewModel.FillItem] = []
    @State private var unreadPages: [Int] = []
    @State private var isLoading = true
    @State private var showProfile = false
    @State private var showSignaturePad = false
    @State private var showPaywall = false
    @State private var confirmMarks = false
    @State private var confirmMove = false
    @State private var movesOfferHere = false
    @State private var onPage = false
    @State private var showAnswers = true
    @State private var editing: UUID?
    @State private var applied = false

    private var spots: [FormFieldSpot] { items.map(\.spot) }

    /// On the practice form, made-up details stand in until the person adds
    /// their own. They are never saved.
    private var usesSampleDetails: Bool { model.record.isSampleDocument && me.profile.isEmpty }
    private var profile: MeProfile {
        usesSampleDetails ? SampleForm.profile(model.record.name.containsChinese ? .chinese : .english) : me.profile
    }
    private var roles: FormRoles { FormRoles(spots: spots, me: model.formParty) }

    private var shown: [Int] {
        switch model.fillFocus {
        case .everything: return Array(items.indices)
        case .marks(let field, let pages):
            return items.indices.filter { items[$0].spot.field == field && (pages.isEmpty || pages.contains(items[$0].spot.pageIndex)) }
        }
    }

    private var pages: [Int] { Array(Set(shown.map { items[$0].spot.pageIndex })).sorted() }

    private var chosen: [EditorViewModel.FillItem] {
        shown.map { items[$0] }.filter { item in
            guard item.isOn else { return false }
            if item.spot.field.isMark { return markImage(for: item.spot.field) != nil }
            return !item.value.trimmed.isEmpty
        }
    }

    private var chosenMarks: [EditorViewModel.FillItem] { chosen.filter(\.spot.field.isMark) }

    private enum Cost: Equatable {
        /// Pro, or the practice form, which is free from start to finish.
        case included
        /// The free first form.
        case firstForm
        /// The free form was started on another document.
        case firstFormElsewhere(DocumentRecord)
        case pro
    }

    private var cost: Cost {
        if store.isPro || model.record.isSampleDocument { return .included }
        switch offer.access(to: model.record) {
        case .open, .mine: return .firstForm
        case .startedElsewhere(let other): return .firstFormElsewhere(other)
        case .usedUp: return .pro
        }
    }

    var body: some View {
        NavigationStack {
            Group {
                if isLoading {
                    VStack(spacing: 12) {
                        ProgressView()
                        Text("Reading the form…")
                            .font(.subheadline)
                            .foregroundStyle(FolioTheme.quietInk)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if shown.isEmpty {
                    nothingToFill
                } else if onPage {
                    FillPagePreview(model: model, items: $items, indices: shown, showAnswers: showAnswers, markImage: markImage, editing: $editing)
                } else {
                    list
                }
            }
            .navigationTitle(model.fillFocus == .everything ? "Fill it for me" : "Check where to sign")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        showProfile = true
                    } label: {
                        Image(systemName: "person.crop.circle")
                    }
                    .accessibilityLabel("My details")
                }
                if !shown.isEmpty {
                    ToolbarItem(placement: .principal) {
                        Picker("View", selection: $onPage) {
                            Text("List").tag(false)
                            Text("On the page").tag(true)
                        }
                        .pickerStyle(.segmented)
                        .frame(maxWidth: 240)
                    }
                }
            }
            .safeAreaInset(edge: .bottom) {
                if !shown.isEmpty { bottomBar }
            }
            .sheet(isPresented: $showProfile, onDismiss: refreshValues) {
                NavigationStack { MeProfileView() }
            }
            .sheet(isPresented: $showSignaturePad) {
                SignaturePadView { image, label in
                    _ = try? signatures.add(image: image, label: label)
                }
            }
            .sheet(isPresented: $showPaywall, onDismiss: {
                // Back to the answers they had checked, and on with the tap
                // that led here. Signing is asked about first.
                guard store.isPro else { return }
                #if DEBUG
                TaskLog.note(.carriedOn)
                #endif
                add()
            }) {
                PaywallView(feature: .fillForMe, waiting: chosen.count == 1
                    ? String(localized: "1 answer is ready for this form")
                    : String(localized: "\(chosen.count) answers are ready for this form"))
            }
            .sheet(item: Binding(get: { editing.map(EditTarget.init) }, set: { editing = $0?.id })) { target in
                if let index = items.firstIndex(where: { $0.id == target.id }) {
                    FillItemEditor(item: $items[index], markImage: markImage(for: items[index].spot.field))
                }
            }
            .task { await load() }
            .onDisappear {
                if !applied { model.dropHeldSteps() }
            }
        }
        .presentationDragIndicator(.visible)
    }

    private struct EditTarget: Identifiable { let id: UUID }

    private var marksQuestion: String {
        chosenMarks.count == 1 ? String(localized: "Sign here?") : String(localized: "Sign in \(chosenMarks.count) places?")
    }

    private var bottomBar: some View {
        VStack(spacing: 6) {
            if onPage {
                Toggle("Show the answers", isOn: $showAnswers)
                    .font(.subheadline)
            }
            if let offerLine {
                Text(offerLine)
                    .font(.footnote.weight(.medium))
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("fillOffer")
            }
            Button {
                add()
            } label: {
                HStack(spacing: 8) {
                    Text(chosen.count == 1 ? "Add 1 answer" : "Add \(chosen.count) answers").fontWeight(.semibold)
                    if cost == .pro { ProBadge() }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
            }
            .buttonStyle(.borderedProminent)
            .disabled(chosen.isEmpty)
            .accessibilityIdentifier("fillApply")
            // Asked at the button that was tapped. Attached to the whole screen,
            // iOS 26 shows the question at the far end of it.
            .confirmationDialog(marksQuestion, isPresented: $confirmMarks, titleVisibility: .visible) {
                Button(chosenMarks.count == 1 ? "Sign" : "Sign in \(chosenMarks.count) places") { fill() }
            } message: {
                Text(chosenMarks.map { String(localized: "\($0.spot.label), page \($0.spot.pageIndex + 1)") }.joined(separator: "\n"))
            }
            .confirmationDialog("Use your free form here?", isPresented: $confirmMove, titleVisibility: .visible) {
                Button("Use it here") {
                    movesOfferHere = true
                    Task {
                        // One question at a time: let this one close first.
                        try? await Task.sleep(for: .milliseconds(400))
                        add()
                    }
                }
                Button("See Folio Pro") {
                    Task {
                        try? await Task.sleep(for: .milliseconds(400))
                        showPaywall = true
                    }
                }
            } message: {
                if case .firstFormElsewhere(let other) = cost {
                    Text("You started it on “\(other.name)”. The answers there stay, and you can still change and share it.")
                }
            }
            Text(statusLine)
                .font(.caption)
                .foregroundStyle(FolioTheme.quietInk)
                .multilineTextAlignment(.center)
        }
        .padding(16)
        .barSized()
        .background(.bar)
    }

    /// Said before anything is filled in, next to the button.
    private var offerLine: String? {
        switch cost {
        case .included: return nil
        case .pro:
            let started = offer.started
            guard offer.isHeldTwice else { return nil }
            return String(localized: "Your free form was started on “\(started[0].name)” and “\(started[1].name)”. Restore the original of one, or delete it, to use it here.")
        case .firstForm:
            return offer.access(to: model.record) == .open
                ? String(localized: "Your first form is free. No trial or payment details.")
                : String(localized: "This is your free form. Change and share it as often as you like.")
        case .firstFormElsewhere(let other):
            return String(localized: "Your free form was started on “\(other.name)”.")
        }
    }

    private var nothingToFill: some View {
        ContentUnavailableView {
            Label(model.record.hasOriginalBackup ? String(localized: "No more blanks found") : String(localized: "No blanks found"), systemImage: "text.badge.xmark")
        } description: {
            Text(unreadPages.isEmpty
                 ? "Folio looks for labels like Name, Date and Signature. You can always fill the page in by hand."
                 : "Some pages couldn't be read. You can always fill them in by hand.")
        } actions: {
            Button("Type on the page") {
                dismiss()
                model.mode = .text
            }
            .buttonStyle(.borderedProminent)
            .accessibilityIdentifier("fillByHand")
            Button("Place a signature") { model.activeSheet = .signaturePicker }
        }
    }

    private var statusLine: String {
        let mine = shown.filter { items[$0].owner == .mine }
        let empty = mine.filter { index in
            let item = items[index]
            return !chosen.contains { $0.id == item.id }
        }.count
        let others = shown.filter { items[$0].owner == .someoneElse }.count
        let unsure = shown.filter { items[$0].owner == .unsure && !items[$0].isOn }.count
        var parts: [String] = []
        if empty > 0 { parts.append(empty == 1 ? String(localized: "1 of yours stays blank") : String(localized: "\(empty) of yours stay blank")) }
        if unsure > 0 { parts.append(String(localized: "\(unsure) unclear")) }
        if others > 0 { parts.append(String(localized: "\(others) for someone else")) }
        return parts.isEmpty ? String(localized: "You can undo this.") : parts.joined(separator: " · ")
    }

    // MARK: List

    private var partyPicker: some View {
        Picker("Filling in as", selection: Binding(
            get: { model.formParty },
            set: { party in
                model.formParty = party
                regroup()
            }
        )) {
            Text(roles.needsChoice ? String(localized: "Choose…") : String(localized: "Worked out by Folio")).tag(FormParty?.none)
            ForEach(roles.choices) { party in
                Text(party.title).tag(Optional(party))
            }
        }
    }

    private var list: some View {
        List {
            if roles.needsChoice || roles.choices.count > 1 {
                Section {
                    if typeSize.isAccessibilitySize {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Filling in as").accessibilityHidden(true)
                            partyPicker.labelsHidden()
                        }
                        .barSized()
                    } else {
                        partyPicker
                    }
                } footer: {
                    Text(roles.needsChoice
                         ? "This form has lines for more than one person. Say which you are, and Folio keeps to your lines."
                         : "Folio keeps your details and signature off other people's lines.")
                }
            }
            if usesSampleDetails {
                Section {
                    Label("This practice form uses made-up details. Add your own in My details whenever you like.", systemImage: "theatermasks")
                        .font(.footnote)
                }
            } else if me.profile.isEmpty {
                Section {
                    Button {
                        showProfile = true
                    } label: {
                        Label("Add your details once", systemImage: "person.crop.circle.badge.plus")
                    }
                } footer: {
                    Text("Your name, email, phone and address stay on this device. Folio types them into forms for you.")
                }
            }
            if !unreadPages.isEmpty {
                Section {
                    Label(unreadLine, systemImage: "eye.trianglebadge.exclamationmark")
                        .font(.footnote)
                }
            }
            ForEach(pages, id: \.self) { page in
                Section("Page \(page + 1)") {
                    ForEach(shown.filter { items[$0].spot.pageIndex == page }, id: \.self) { index in
                        row($items[index])
                    }
                }
            }
            Section {
                EmptyView()
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Check each answer. Everything Folio adds can be undone, and your original file is kept.")
                    if cost == .firstForm, offer.isUnused {
                        Text("Your free form is used once you save or share a finished copy. After that you can still change it and send it again.")
                    }
                }
            }
        }
    }

    private var unreadLine: String {
        let list = unreadPages.map { String($0 + 1) }.formatted(.list(type: .and))
        return unreadPages.count == 1
            ? String(localized: "Page \(list) couldn't be read, so its blanks aren't listed.")
            : String(localized: "Pages \(list) couldn't be read, so their blanks aren't listed.")
    }

    @ViewBuilder
    private func row(_ item: Binding<EditorViewModel.FillItem>) -> some View {
        let field = item.wrappedValue.spot.field
        HStack(spacing: 12) {
            Button {
                item.wrappedValue.isOn.toggle()
                Haptics.selection()
            } label: {
                Image(systemName: item.wrappedValue.isOn ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(item.wrappedValue.isOn ? Color.accentColor : Color.secondary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(item.wrappedValue.isOn ? "Will fill \(item.wrappedValue.spot.label)" : "Leave \(item.wrappedValue.spot.label) blank")

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Label(item.wrappedValue.spot.label, systemImage: field.symbol)
                        .lineLimit(1)
                    if let note = ownerNote(item.wrappedValue) {
                        Text(note)
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(FolioTheme.subtle, in: Capsule())
                    }
                }
                .font(.caption)
                .foregroundStyle(FolioTheme.quietInk)
                if field.isMark {
                    if let image = markImage(for: field) {
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFit()
                            .frame(height: field == .initials ? 26 : 34, alignment: .leading)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .accessibilityLabel(field == .initials ? "Your initials" : "Your signature")
                    } else {
                        Button(field == .initials ? "Add your name to make initials" : "Create your signature") {
                            if field == .initials { showProfile = true } else { showSignaturePad = true }
                        }
                        .font(.subheadline.weight(.medium))
                    }
                } else {
                    // At the largest text sizes an answer takes the lines it
                    // needs, so all of it can be checked.
                    TextField(field.title, text: item.value, axis: typeSize.isAccessibilitySize ? .vertical : .horizontal)
                        .font(.body)
                        .textInputAutocapitalization(field == .email ? .never : .words)
                        .keyboardType(field == .email ? .emailAddress : (field == .phone ? .phonePad : .default))
                        .onChange(of: item.wrappedValue.value) { old, newValue in
                            if newValue.contains("\n") { item.wrappedValue.value = newValue.replacingOccurrences(of: "\n", with: "") }
                            if old.trimmed.isEmpty, !newValue.trimmed.isEmpty { item.wrappedValue.isOn = true }
                        }
                }
            }
        }
        .padding(.vertical, 2)
    }

    private func ownerNote(_ item: EditorViewModel.FillItem) -> String? {
        switch item.owner {
        case .mine: return nil
        case .unsure: return String(localized: "Whose line?")
        case .someoneElse: return item.spot.party.map { String(localized: "For \($0.title.lowercased())") } ?? String(localized: "Someone else's")
        }
    }

    func markImage(for field: ProfileField) -> UIImage? {
        let mine = field == .initials ? me.initialsImage(from: signatures) : me.signatureImage(from: signatures)
        guard mine == nil, model.record.isSampleDocument else { return mine }
        let sample = SampleForm.profile(model.record.name.containsChinese ? .chinese : .english)
        let text = field == .initials ? sample.initials : sample.fullName
        return SignaturePadView.renderTyped(text)?.trimmedToOpaqueBounds()
    }

    // MARK: Actions

    private func load() async {
        let scan = await model.scanForm()
        unreadPages = scan.unreadPages
        items = EditorViewModel.fillItems(for: scan.spots, profile: profile, me: model.formParty)
        isLoading = false
        #if DEBUG
        TaskLog.note(scan.spots.isEmpty ? .failed(.noBlanks) : .blanksFound(scan.spots.count))
        if !scan.unreadPages.isEmpty { TaskLog.note(.failed(.unreadPages)) }
        #endif
    }

    /// Who's who changed: work out every line's owner again, keeping typing.
    private func regroup() {
        let fresh = EditorViewModel.fillItems(for: spots, profile: profile, me: model.formParty)
        items = zip(items, fresh).map { old, new in
            var item = new
            if !old.value.trimmed.isEmpty, old.value != new.value { item.value = old.value }
            // What they switched on or off themselves stays, on the lines
            // that are still for the same person.
            if old.owner == new.owner { item.isOn = old.isOn }
            return item
        }
    }

    /// After the person adds their details, fill in the blanks that were empty.
    private func refreshValues() {
        let fresh = EditorViewModel.fillItems(for: spots, profile: profile, me: model.formParty)
        for index in items.indices where items[index].value.trimmed.isEmpty && !items[index].spot.field.isMark {
            items[index].value = fresh[index].value
            items[index].isOn = fresh[index].isOn
        }
    }

    /// What the button does. The offer is looked up again here, because
    /// another window can have started a form in the meantime.
    private func add() {
        switch cost {
        case .pro:
            showPaywall = true
            return
        case .firstFormElsewhere where !movesOfferHere:
            confirmMove = true
            return
        case .included, .firstForm, .firstFormElsewhere:
            break
        }
        // Nobody signs by accident, not even in one place.
        if chosenMarks.isEmpty { fill() } else { confirmMarks = true }
    }

    private func fill() {
        let count = model.applyFill(
            chosen,
            signature: markImage(for: .signature),
            initials: markImage(for: .initials),
            asFreeForm: cost != .included
        )
        guard count > 0 else { return }
        applied = true
        #if DEBUG
        TaskLog.note(.answersAdded(count))
        #endif
        let summary = model.fillSummary
        dismiss()
        var message = count == 1 ? String(localized: "1 answer added") : String(localized: "\(count) answers added")
        if let left = summary?.stillBlank.count, left > 0 {
            message += " · " + (left == 1 ? String(localized: "1 still blank") : String(localized: "\(left) still blank"))
        }
        model.toast = .success(message)
        Haptics.success()
        Task { await model.refreshBriefCounts() }
        model.resumeHeldSteps()
    }
}

/// The answers drawn where they will go, page by page. Tap one to change it.
struct FillPagePreview: View {
    let model: EditorViewModel
    @Binding var items: [EditorViewModel.FillItem]
    let indices: [Int]
    let showAnswers: Bool
    let markImage: (ProfileField) -> UIImage?
    @Binding var editing: UUID?

    @State private var images: [Int: UIImage] = [:]

    private var pages: [Int] { Array(Set(indices.map { items[$0].spot.pageIndex })).sorted() }

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 18) {
                ForEach(pages, id: \.self) { page in
                    pageView(page)
                }
            }
            .padding(16)
        }
        .background(FolioTheme.canvas)
    }

    private func pageView(_ page: Int) -> some View {
        let size = model.document.page(at: page)?.displaySize ?? PDFService.letterSize
        return VStack(alignment: .leading, spacing: 6) {
            Text("Page \(page + 1)").font(.footnote.weight(.semibold)).foregroundStyle(FolioTheme.quietInk)
            GeometryReader { proxy in
                let scale = proxy.size.width / max(size.width, 1)
                ZStack(alignment: .topLeading) {
                    if let image = images[page] {
                        Image(uiImage: image).resizable()
                    } else {
                        Color.white.overlay(ProgressView())
                    }
                    ForEach(indices.filter { items[$0].spot.pageIndex == page }, id: \.self) { index in
                        overlay(index, scale: scale, pageSize: size)
                    }
                }
            }
            .aspectRatio(size.width / max(size.height, 1), contentMode: .fit)
            .background(Color.white)
            .shadow(color: .black.opacity(0.12), radius: 6, y: 2)
            .task { await render(page) }
        }
    }

    @ViewBuilder
    private func overlay(_ index: Int, scale: CGFloat, pageSize: CGSize) -> some View {
        let item = items[index]
        let rect = item.spot.rect
        // Small blanks get a taller box, growing up from the line.
        let extra = max(0, 14 - rect.height * scale)
        let frame = CGRect(x: rect.minX * scale, y: (pageSize.height - rect.maxY) * scale - extra, width: max(rect.width * scale, 6), height: rect.height * scale + extra)
        let color: Color = item.isOn ? .accentColor : (item.owner == .mine ? .orange : .gray)
        Button {
            editing = item.id
        } label: {
            RoundedRectangle(cornerRadius: 3)
                .strokeBorder(color, style: StrokeStyle(lineWidth: 1.2, dash: item.isOn ? [] : [3, 2]))
                .background(color.opacity(0.08), in: RoundedRectangle(cornerRadius: 3))
                .frame(width: frame.width, height: frame.height)
                .overlay(alignment: .topLeading) {
                    if showAnswers, item.isOn {
                        if item.spot.field.isMark, let image = markImage(item.spot.field) {
                            // Exactly where adding puts it, not an impression of it.
                            let mark = FormFiller.markRect(for: image, in: rect, isInitials: item.spot.field == .initials, pageBounds: CGRect(origin: .zero, size: pageSize))
                            Image(uiImage: image).resizable()
                                .frame(width: mark.width * scale, height: mark.height * scale)
                                .offset(x: (mark.minX - rect.minX) * scale, y: (rect.maxY - mark.maxY) * scale + extra)
                        } else {
                            let font = FormFiller.font(for: item.value, in: rect)
                            Text(item.value)
                                .font(Font(font.withSize(font.pointSize * scale)))
                                .foregroundStyle(Color(uiColor: FormFiller.inkColor))
                                .lineLimit(1)
                                .fixedSize()
                                .offset(x: FormFiller.inset(in: rect) * scale, y: (rect.maxY - FormFiller.baseline(in: rect) - font.ascender) * scale + extra)
                        }
                    }
                }
                // Easier to tap than it is wide, without drawing over the next blank.
                .contentShape(Rectangle().inset(by: -5))
        }
        .buttonStyle(.plain)
        .offset(x: frame.minX, y: frame.minY)
        .accessibilityLabel(accessibilityText(item))
        .accessibilityHint("Double-tap to change it")
    }

    private func accessibilityText(_ item: EditorViewModel.FillItem) -> String {
        if item.isOn {
            return item.spot.field.isMark
                ? String(localized: "\(item.spot.label), will be signed")
                : String(localized: "\(item.spot.label), will be filled with \(item.value)")
        }
        return String(localized: "\(item.spot.label), stays blank")
    }

    private func render(_ index: Int) async {
        guard images[index] == nil, let page = model.document.page(at: index) else { return }
        let image = await Task.detached(priority: .userInitiated) { PDFService.render(page: page, scale: 1.5) }.value
        images[index] = image
    }
}

/// Change one answer, or leave its blank empty.
struct FillItemEditor: View {
    @Binding var item: EditorViewModel.FillItem
    let markImage: UIImage?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle("Fill this in", isOn: $item.isOn)
                    if item.spot.field.isMark {
                        if let markImage {
                            Image(uiImage: markImage).resizable().scaledToFit().frame(height: 40)
                        }
                    } else {
                        TextField(item.spot.field.title, text: $item.value)
                    }
                } header: {
                    Text("\(item.spot.label) · page \(item.spot.pageIndex + 1)")
                } footer: {
                    switch item.owner {
                    case .mine: EmptyView()
                    case .unsure: Text("Folio can't tell whose line this is. Only fill it if it's yours.")
                    case .someoneElse: Text("This looks like someone else's line.")
                    }
                }
            }
            .navigationTitle("Answer")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium])
    }
}

extension MeProfileStore {
    /// The saved signature to use, or the first one that isn't initials.
    func signatureImage(from store: SignatureStore) -> UIImage? {
        let list = store.signatures
        let chosen = list.first { $0.id == defaultSignatureID }
            ?? list.first { !$0.isForInitials }
            ?? list.first
        return chosen.flatMap(store.image(for:))
    }

    /// Saved initials, or initials typed from the profile name.
    func initialsImage(from store: SignatureStore) -> UIImage? {
        let list = store.signatures
        if let chosen = list.first(where: { $0.id == defaultInitialsID })
            ?? list.first(where: \.isForInitials) {
            return store.image(for: chosen)
        }
        let initials = profile.initials
        guard !initials.isEmpty else { return nil }
        return SignaturePadView.renderTyped(initials)?.trimmedToOpaqueBounds()
    }
}
