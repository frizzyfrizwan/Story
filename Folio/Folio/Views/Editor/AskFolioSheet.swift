import SwiftUI

/// Say what you want done; Folio shows the steps, then does them.
struct AskFolioSheet: View {
    let model: EditorViewModel

    @Environment(MeProfileStore.self) private var me
    @Environment(SignatureStore.self) private var signatures
    @Environment(\.dismiss) private var dismiss

    @State private var request = ""
    @State private var plan: [FolioCommand]?
    @State private var isPlanning = false
    @FocusState private var isFocused: Bool

    /// Kept in English on purpose: tapping one runs it, and the command
    /// reader only understands English so far. Translating these would show
    /// examples that don't work.
    static let suggestions = [
        "Fill in this form",
        "Sign wherever it asks",
        "Black out my account number",
        "Delete the last page",
        "Rotate page 1 left",
        "Check it and share it",
    ]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: "sparkles")
                            .font(.title3)
                            .foregroundStyle(Color.accentColor)
                            .padding(.top, 10)
                        TextField("Tell Folio what to do", text: $request, axis: .vertical)
                            .font(.title3)
                            .lineLimit(1...4)
                            .focused($isFocused)
                            .accessibilityIdentifier("askField")
                            .submitLabel(.go)
                            .onSubmit { Task { await makePlan() } }
                            .padding(12)
                            .background(FolioTheme.paper, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .onChange(of: request) { _, _ in plan = nil }
                    }

                    if isPlanning {
                        HStack(spacing: 10) {
                            ProgressView()
                            Text("Working out the steps…")
                                .foregroundStyle(FolioTheme.quietInk)
                        }
                    } else if let plan, !plan.isEmpty {
                        steps(plan)
                    } else {
                        if plan != nil {
                            Text("Folio didn't catch that. Try saying it like one of these:")
                                .font(.subheadline)
                                .foregroundStyle(FolioTheme.quietInk)
                        }
                        examples
                    }
                }
                .padding(20)
            }
            .navigationTitle("Ask Folio")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
            .safeAreaInset(edge: .bottom) {
                Button {
                    if let plan, !plan.isEmpty {
                        run(plan)
                    } else {
                        Task { await makePlan() }
                    }
                } label: {
                    Text((plan?.isEmpty == false) ? "Do it" : "Next")
                        .fontWeight(.semibold)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent)
                .disabled(request.trimmed.isEmpty || isPlanning)
                .padding(16)
                .barSized()
                .background(.bar)
            }
            .onAppear { isFocused = true }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private var examples: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(OnDeviceAI.isAvailable ? "Say it any way you like, for example" : "For example")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(FolioTheme.quietInk)
            ForEach(Self.suggestions, id: \.self) { example in
                Button {
                    request = example
                    Task { await makePlan() }
                } label: {
                    Text(example)
                        .font(.subheadline)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(FolioTheme.subtle, in: Capsule())
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func steps(_ plan: [FolioCommand]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Folio will")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(FolioTheme.quietInk)
            ForEach(Array(plan.enumerated()), id: \.offset) { index, command in
                HStack(spacing: 12) {
                    Text("\(index + 1)")
                        .font(.footnote.weight(.bold).monospacedDigit())
                        .foregroundStyle(.white)
                        .frame(width: 24, height: 24)
                        .background(Color.accentColor, in: Circle())
                    Image(systemName: command.symbol)
                        .foregroundStyle(Color.accentColor)
                        .frame(width: 22)
                    Text(command.title)
                        .font(.body)
                }
            }
            Text("You can undo every step.")
                .font(.footnote)
                .foregroundStyle(FolioTheme.quietInk)
                .padding(.top, 4)
        }
    }

    private func makePlan() async {
        let text = request.trimmed
        guard !text.isEmpty else { return }
        isFocused = false
        isPlanning = true
        plan = await CommandInterpreter.plan(text, pageCount: model.pageCount, currentPage: model.currentPageIndex)
        isPlanning = false
    }

    private func run(_ commands: [FolioCommand]) {
        let context = EditorViewModel.CommandContext(
            profile: me.profile,
            signature: me.signatureImage(from: signatures),
            initials: me.initialsImage(from: signatures)
        )
        dismiss()
        Task {
            try? await Task.sleep(for: .milliseconds(450))
            let log = await model.run(commands, context: context)
            if !log.isEmpty {
                model.toast = .success(log.joined(separator: " · "))
                Haptics.success()
            }
        }
    }
}
