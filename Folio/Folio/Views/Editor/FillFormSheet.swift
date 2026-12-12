import SwiftUI

/// "Fill it for me": every blank Folio found, with the value it will type.
/// Nothing is written until the user taps Fill.
struct FillFormSheet: View {
    let model: EditorViewModel

    @Environment(MeProfileStore.self) private var me
    @Environment(SignatureStore.self) private var signatures
    @Environment(\.dismiss) private var dismiss

    @State private var items: [EditorViewModel.FillItem] = []
    @State private var isLoading = true
    @State private var showProfile = false
    @State private var showSignaturePad = false

    private var pages: [Int] {
        Array(Set(items.map(\.spot.pageIndex))).sorted()
    }

    private var chosenCount: Int {
        items.filter { item in
            guard item.isOn else { return false }
            if item.spot.field.isMark { return markImage(for: item.spot.field) != nil }
            return !item.value.trimmed.isEmpty
        }.count
    }

    var body: some View {
        NavigationStack {
            Group {
                if isLoading {
                    VStack(spacing: 12) {
                        ProgressView()
                        Text("Reading the form…")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if items.isEmpty {
                    ContentUnavailableView {
                        Label("No blanks found", systemImage: "text.badge.xmark")
                    } description: {
                        Text("Folio looks for labels like Name, Date and Signature. To type anywhere, use Text in the dock.")
                    }
                } else {
                    list
                }
            }
            .navigationTitle("Fill it for me")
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
            }
            .safeAreaInset(edge: .bottom) {
                if !items.isEmpty {
                    Button {
                        fill()
                    } label: {
                        Text(chosenCount == 1 ? "Fill 1 blank" : "Fill \(chosenCount) blanks")
                            .fontWeight(.semibold)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(chosenCount == 0)
                    .padding(16)
                    .background(.bar)
                }
            }
            .sheet(isPresented: $showProfile, onDismiss: refreshValues) {
                NavigationStack { MeProfileView() }
            }
            .sheet(isPresented: $showSignaturePad) {
                SignaturePadView { image, label in
                    _ = try? signatures.add(image: image, label: label)
                }
            }
            .task { await load() }
        }
        .presentationDragIndicator(.visible)
    }

    private var list: some View {
        List {
            if me.profile.isEmpty {
                Section {
                    Button {
                        showProfile = true
                    } label: {
                        Label("Add your details once", systemImage: "person.crop.circle.badge.plus")
                    }
                } footer: {
                    Text("Your name, email, phone and address stay on this phone. Folio types them into forms for you.")
                }
            }
            ForEach(pages, id: \.self) { page in
                Section("Page \(page + 1)") {
                    ForEach(items.indices.filter { items[$0].spot.pageIndex == page }, id: \.self) { index in
                        row($items[index])
                    }
                }
            }
            Section {
                EmptyView()
            } footer: {
                Text("Check each value. Everything Folio adds can be undone, and your original file is kept.")
            }
        }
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
            .accessibilityLabel(item.wrappedValue.isOn ? "Will fill \(item.wrappedValue.spot.label)" : "Skip \(item.wrappedValue.spot.label)")

            VStack(alignment: .leading, spacing: 4) {
                Label(item.wrappedValue.spot.label, systemImage: field.symbol)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                if field.isMark {
                    if let image = markImage(for: field) {
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFit()
                            .frame(height: field == .initials ? 26 : 34, alignment: .leading)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        Button(field == .initials ? "Add your name to make initials" : "Create your signature") {
                            if field == .initials { showProfile = true } else { showSignaturePad = true }
                        }
                        .font(.subheadline.weight(.medium))
                    }
                } else {
                    TextField(field.title, text: item.value)
                        .font(.body)
                        .textInputAutocapitalization(field == .email ? .never : .words)
                        .keyboardType(field == .email ? .emailAddress : (field == .phone ? .phonePad : .default))
                        .onChange(of: item.wrappedValue.value) { _, newValue in
                            if !newValue.trimmed.isEmpty { item.wrappedValue.isOn = true }
                        }
                }
            }
        }
        .padding(.vertical, 2)
    }

    private func markImage(for field: ProfileField) -> UIImage? {
        field == .initials ? me.initialsImage(from: signatures) : me.signatureImage(from: signatures)
    }

    private func load() async {
        let spots = await model.detectFormFields()
        items = EditorViewModel.fillItems(for: spots, profile: me.profile)
        isLoading = false
    }

    /// After the user adds their details, fill in the blanks that were empty.
    private func refreshValues() {
        for index in items.indices where items[index].value.trimmed.isEmpty && !items[index].spot.field.isMark {
            let value = me.profile.value(for: items[index].spot.field)
            items[index].value = value
            if !value.isEmpty, !items[index].spot.isLikelyForSomeoneElse { items[index].isOn = true }
        }
    }

    private func fill() {
        let count = model.applyFill(
            items,
            signature: me.signatureImage(from: signatures),
            initials: me.initialsImage(from: signatures)
        )
        dismiss()
        if count > 0 {
            model.toast = .success(count == 1 ? "1 blank filled. Undo anytime." : "\(count) blanks filled. Undo anytime.")
            Haptics.success()
            Task { await model.refreshBriefCounts() }
        }
    }
}

extension MeProfileStore {
    /// The saved signature to use, or the first one that isn't initials.
    func signatureImage(from store: SignatureStore) -> UIImage? {
        let list = store.signatures
        let chosen = list.first { $0.id == defaultSignatureID }
            ?? list.first { !$0.label.lowercased().contains("initial") }
            ?? list.first
        return chosen.flatMap(store.image(for:))
    }

    /// Saved initials, or initials typed from the profile name.
    func initialsImage(from store: SignatureStore) -> UIImage? {
        let list = store.signatures
        if let chosen = list.first(where: { $0.id == defaultInitialsID })
            ?? list.first(where: { $0.label.lowercased().contains("initial") }) {
            return store.image(for: chosen)
        }
        let initials = profile.initials
        guard !initials.isEmpty else { return nil }
        return SignaturePadView.renderTyped(initials)?.trimmedToOpaqueBounds()
    }
}
