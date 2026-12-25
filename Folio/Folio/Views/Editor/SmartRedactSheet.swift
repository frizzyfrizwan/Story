import SwiftUI

/// Finds private text across the document and blacks it out for good.
/// ID, card and account numbers start chosen; contact details don't.
struct SmartRedactSheet: View {
    let model: EditorViewModel

    @State private var candidates: [RedactionCandidate] = []
    @State private var problems: [PageCheck] = []
    @State private var failed = false
    @State private var isScanning = true
    @State private var customTerm = ""
    @State private var customTerms: [String] = []
    @State private var confirm = false

    private var selectedCount: Int { candidates.filter(\.isSelected).count }

    private var kinds: [RedactionCandidate.Kind] {
        RedactionCandidate.Kind.allCases.filter { kind in candidates.contains { $0.kind == kind } }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack {
                        TextField("A name or word to redact", text: $customTerm)
                            .textInputAutocapitalization(.never)
                            .onSubmit(addTerm)
                        Button("Add", action: addTerm)
                            .disabled(customTerm.trimmed.isEmpty)
                    }
                    if !customTerms.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(customTerms, id: \.self) { term in
                                    HStack(spacing: 4) {
                                        Text(term)
                                        Button {
                                            customTerms.removeAll { $0 == term }
                                        } label: {
                                            Image(systemName: "xmark.circle.fill")
                                        }
                                        .buttonStyle(.plain)
                                    }
                                    .font(.footnote)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                                    .background(FolioTheme.subtle, in: Capsule())
                                }
                            }
                        }
                    }
                } header: {
                    Text("Search for more")
                } footer: {
                    Text("Folio looks for email addresses, phone numbers, street addresses, card, account and ID numbers. It can miss things, so look over the pages too.")
                }

                if isScanning {
                    Section {
                        HStack(spacing: 12) {
                            ProgressView()
                            Text("Scanning document…")
                                .foregroundStyle(FolioTheme.quietInk)
                        }
                    }
                } else if failed {
                    Section {
                        ContentUnavailableView(
                            "The document couldn't be checked",
                            systemImage: "exclamationmark.triangle",
                            description: Text("Close this and try again.")
                        )
                    }
                } else if candidates.isEmpty {
                    problemSection
                    Section {
                        ContentUnavailableView(
                            "No matches found",
                            systemImage: "doc.text.magnifyingglass",
                            description: Text("Folio can miss things. Add a word above, or draw boxes over anything when you share.")
                        )
                    }
                } else {
                    problemSection
                    ForEach(kinds) { kind in
                        Section {
                            ForEach(indices(for: kind), id: \.self) { index in
                                Toggle(isOn: $candidates[index].isSelected) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(candidates[index].text)
                                            .lineLimit(1)
                                        Text("Page \(candidates[index].pageIndex + 1)")
                                            .font(.caption)
                                            .foregroundStyle(FolioTheme.quietInk)
                                    }
                                }
                            }
                        } header: {
                            Label(kind.title, systemImage: kind.symbol)
                        }
                    }
                }
            }
            .navigationTitle("Black out private text")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { model.activeSheet = nil }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if !candidates.isEmpty {
                        Button(selectedCount == candidates.count ? "None" : "All") {
                            let selectAll = selectedCount != candidates.count
                            for index in candidates.indices { candidates[index].isSelected = selectAll }
                        }
                    }
                }
            }
            .safeAreaInset(edge: .bottom) {
                Button {
                    confirm = true
                } label: {
                    Text(selectedCount == 0 ? String(localized: "Black out") : String(localized: "Black out \(selectedCount)"))
                        .fontWeight(.semibold)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent)
                .disabled(selectedCount == 0 || isScanning)
                .padding(16)
                .barSized()
                .background(.bar)
            }
            .task(id: customTerms) { await scan() }
            .confirmationDialog(
                selectedCount == 1 ? String(localized: "Black out 1 item?") : String(localized: "Black out \(selectedCount) items?"),
                isPresented: $confirm,
                titleVisibility: .visible
            ) {
                Button("Black out for good", role: .destructive) { apply() }
            } message: {
                Text("Those pages become pictures with the words removed, then Folio reads them again so the rest can still be searched. If any page can't be done, nothing changes. You can undo until you close the document, and your original file is kept.")
            }
        }
        .presentationDragIndicator(.visible)
    }

    @ViewBuilder
    private var problemSection: some View {
        if !problems.isEmpty {
            Section {
                ForEach(problems) { check in
                    Label {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Page \(check.pageIndex + 1)")
                            Text(check.problem?.message ?? "").font(.caption).foregroundStyle(FolioTheme.quietInk)
                        }
                    } icon: {
                        Image(systemName: "eye.trianglebadge.exclamationmark").foregroundStyle(.orange)
                    }
                }
            } header: {
                Text("Check these pages yourself")
            }
        }
    }

    private func indices(for kind: RedactionCandidate.Kind) -> [Int] {
        candidates.indices.filter { candidates[$0].kind == kind }
    }

    private func addTerm() {
        let term = customTerm.trimmed
        guard !term.isEmpty, !customTerms.contains(where: { $0.caseInsensitiveCompare(term) == .orderedSame }) else { return }
        customTerms.append(term)
        customTerm = ""
    }

    private func scan() async {
        isScanning = true
        let previous = Dictionary(candidates.map { ("\($0.pageIndex)|\($0.text)", $0.isSelected) }, uniquingKeysWith: { first, _ in first })
        guard let report = await model.findPrivateText(terms: customTerms) else {
            failed = true
            isScanning = false
            return
        }
        failed = false
        problems = report.problemPages
        candidates = report.candidates.map { candidate in
            var copy = candidate
            if let chosen = previous["\(candidate.pageIndex)|\(candidate.text)"] { copy.isSelected = chosen }
            return copy
        }
        isScanning = false
    }

    private func apply() {
        let items = candidates
        model.activeSheet = nil
        Task { await model.applyRedactions(items) }
    }
}
