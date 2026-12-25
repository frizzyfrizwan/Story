import PDFKit
import SwiftUI

/// The one way a document leaves Folio: check it, choose what to cover, look
/// at the exact file, then send or save it.
struct ShareReviewSheet: View {
    @State private var model: ShareReviewModel
    /// Called after the file was handed over, once the sheet has closed.
    var onSent: () -> Void = {}

    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(StoreService.self) private var store
    @Environment(AppSettings.self) private var settings
    @Environment(FirstFormOffer.self) private var offer
    @Environment(\.dismiss) private var dismiss
    @State private var showPaywall = false
    @State private var showShare = false
    @State private var showSave = false
    @State private var drawingPage: DrawingTarget?
    @State private var showContacts = false

    struct DrawingTarget: Identifiable {
        let page: Int
        var id: Int { page }
    }

    init(source: ShareSource, onSent: @escaping () -> Void = {}) {
        _model = State(initialValue: ShareReviewModel(source: source))
        self.onSent = onSent
    }

    private var mayRemoveAutomatically: Bool { store.isPro || model.source.isSample }

    var body: some View {
        NavigationStack {
            content
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Close") {
                            model.cancel()
                            dismiss()
                        }
                    }
                }
        }
        .task { model.start() }
        .onDisappear {
            model.cancel()
            model.discardFile()
        }
        .interactiveDismissDisabled(model.stage == .building)
        .sheet(isPresented: $showPaywall, onDismiss: {
            if mayRemoveAutomatically { model.build() }
        }) {
            PaywallView(feature: .smartRedact, waiting: model.chosen.count == 1
                ? String(localized: "1 detail is chosen in this copy")
                : String(localized: "\(model.chosen.count) details are chosen in this copy"))
        }
        .sheet(item: $drawingPage) { target in
            BlackoutEditor(model: model, startPage: target.page)
        }
        .sheet(isPresented: $showShare) {
            if case .ready(let file) = model.stage {
                ShareSheet(items: [file.url]) { completed in handOver(completed) }
            }
        }
        .sheet(isPresented: $showSave) {
            if case .ready(let file) = model.stage {
                DocumentExporter(url: file.url) { completed in handOver(completed) }
            }
        }
        .accessibilityIdentifier("shareReview")
    }

    private var title: String {
        switch model.stage {
        case .ready: return String(localized: "Your copy")
        default: return String(localized: "Share or save a copy")
        }
    }

    @ViewBuilder
    private var content: some View {
        switch model.stage {
        case .checking:
            working(String(localized: "Checking every page…"), detail: String(localized: "Folio reads the file the way the person you send it to could."))
        case .review:
            review
        case .building:
            working(String(localized: "Making the copy…"), detail: String(localized: "Your document stays as it is."))
        case .ready(let file):
            ready(file)
        case .failed(let message):
            ContentUnavailableView {
                Label("No file was made", systemImage: "exclamationmark.triangle")
            } description: {
                Text(message)
            } actions: {
                Button("Try again") { model.retry() }
                    .buttonStyle(.borderedProminent)
            }
        }
    }

    private func working(_ title: String, detail: String) -> some View {
        VStack(spacing: 14) {
            ProgressView(value: model.progress)
                .frame(maxWidth: 220)
            Text(title).font(.headline)
            Text(detail)
                .font(.subheadline)
                .foregroundStyle(FolioTheme.quietInk)
                .multilineTextAlignment(.center)
            Button("Cancel") {
                // While checking there is nothing to go back to.
                let leaves = model.stage == .checking
                model.cancel()
                if leaves { dismiss() }
            }
            .padding(.top, 6)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: Review

    private var review: some View {
        let report = model.report
        return List {
            Section {
                summary(report)
            }

            if !report.highRisk.isEmpty {
                Section {
                    ForEach(report.highRisk) { candidate in
                        candidateRow(candidate)
                    }
                } header: {
                    Text("Anyone you send this to can read")
                } footer: {
                    if !mayRemoveAutomatically {
                        Text("Blacking these out for you is part of Folio Pro. You can draw boxes over anything yourself for free.")
                    } else {
                        Text("Turn on what you want blacked out. Folio covers it in the copy only.")
                    }
                }
            }

            if !report.problemPages.isEmpty {
                Section {
                    ForEach(report.problemPages) { check in
                        Button {
                            drawingPage = DrawingTarget(page: check.pageIndex)
                        } label: {
                            Label {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Page \(check.pageIndex + 1)").foregroundStyle(.primary)
                                    Text(check.problem?.message ?? "")
                                        .font(.footnote)
                                        .foregroundStyle(FolioTheme.quietInk)
                                }
                            } icon: {
                                Image(systemName: "eye.trianglebadge.exclamationmark").foregroundStyle(.orange)
                            }
                        }
                        .accessibilityHint("Shows the page so you can check it and cover anything")
                    }
                } header: {
                    Text("Read these pages yourself")
                } footer: {
                    Text("Folio couldn't read all of these pages, so it can't tell you what's on them.")
                }
            }

            if !report.pagesWithHiddenText.isEmpty {
                Section {
                    Label {
                        Text(hiddenLine(report.pagesWithHiddenText))
                    } icon: {
                        Image(systemName: "eye.slash").foregroundStyle(Color.accentColor)
                    }
                } header: {
                    Text("Text you can't see")
                } footer: {
                    Text("It's under a box or edit, or outside the page. The copy leaves it out by turning those pages into pictures.")
                }
            }

            if !report.contact.isEmpty {
                Section {
                    DisclosureGroup(isExpanded: $showContacts) {
                        ForEach(report.contact) { candidate in
                            candidateRow(candidate)
                        }
                    } label: {
                        Text(contactLine(report.contact))
                    }
                } footer: {
                    Text("Forms usually need these. They're listed in case you'd rather leave some out.")
                }
            }

            Section {
                Button {
                    drawingPage = DrawingTarget(page: model.pageIndices.first ?? 0)
                } label: {
                    Label(model.drawnCount == 0
                          ? String(localized: "Black out something yourself")
                          : String(localized: "\(model.drawnCount) boxes drawn. Change them"),
                          systemImage: "rectangle.dashed")
                }
            } footer: {
                Text("The copy has your edits locked in, and leaves out the author and app details. Your document isn't changed.")
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 8) {
                // Always on screen, whatever the phone's size.
                Text("Folio can miss things. You'll see the exact copy before you send it.")
                    .font(.footnote)
                    .foregroundStyle(FolioTheme.quietInk)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                Button {
                    if model.usesAutomaticRemoval && !mayRemoveAutomatically {
                        showPaywall = true
                    } else {
                        model.build()
                    }
                } label: {
                    HStack(spacing: 8) {
                        Text(buildTitle).fontWeight(.semibold)
                        if model.usesAutomaticRemoval && !mayRemoveAutomatically { ProBadge() }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("makeCopy")
            }
            .padding(16)
            .barSized()
            .background(.bar)
        }
    }

    @ViewBuilder
    private func summary(_ report: SafetyReport) -> some View {
        if !report.highRisk.isEmpty {
            Label {
                VStack(alignment: .leading, spacing: 3) {
                    Text(report.highRisk.count == 1 ? "1 private number found" : "\(report.highRisk.count) private numbers found")
                        .font(.body.weight(.semibold))
                    Text("ID, card or account numbers that could be used by someone else.")
                        .font(.footnote).foregroundStyle(FolioTheme.quietInk)
                }
            } icon: {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            }
        } else {
            Label {
                VStack(alignment: .leading, spacing: 3) {
                    Text(report.problemPages.isEmpty ? "No ID, card or account numbers found" : "No ID, card or account numbers found on the pages Folio could read")
                        .font(.body.weight(.semibold))
                    Text("Folio looks for common patterns and can miss things. Look over the copy before you send it.")
                        .font(.footnote).foregroundStyle(FolioTheme.quietInk)
                }
            } icon: {
                Image(systemName: "doc.text.magnifyingglass").foregroundStyle(FolioTheme.quietInk)
            }
        }
    }

    private func candidateRow(_ candidate: RedactionCandidate) -> some View {
        Toggle(isOn: Binding(
            get: { model.chosen.contains(candidate.id) },
            set: { on in
                if on { model.chosen.insert(candidate.id) } else { model.chosen.remove(candidate.id) }
            }
        )) {
            VStack(alignment: .leading, spacing: 2) {
                Text(candidate.text).lineLimit(2)
                Text("\(candidate.kind.title) · page \(candidate.pageIndex + 1)")
                    .font(.caption)
                    .foregroundStyle(FolioTheme.quietInk)
            }
        }
        .accessibilityLabel("Black out \(candidate.text), \(candidate.kind.title), page \(candidate.pageIndex + 1)")
    }

    private var buildTitle: String {
        let count = model.chosen.count + model.drawnCount
        return count == 0 ? String(localized: "Make the copy") : String(localized: "Black out \(count) and make the copy")
    }

    private func hiddenLine(_ pages: [Int]) -> String {
        let list = pages.map { String($0 + 1) }.formatted(.list(type: .and))
        return pages.count == 1
            ? String(localized: "Page \(list) has text that's in the file but not on view.")
            : String(localized: "Pages \(list) have text that's in the file but not on view.")
    }

    private func contactLine(_ items: [RedactionCandidate]) -> String {
        let kinds = Dictionary(grouping: items, by: \.kind)
        let parts = RedactionCandidate.Kind.allCases.compactMap { kind -> String? in
            guard let found = kinds[kind] else { return nil }
            return kind.count(found.count)
        }
        return String(localized: "Also in this file: \(parts.formatted(.list(type: .and)))")
    }

    // MARK: Ready

    private func ready(_ file: ExportedFile) -> some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text("This is exactly what you'll send.")
                    .font(.subheadline.weight(.semibold))
                Text("\(file.pageCount == 1 ? String(localized: "1 page") : String(localized: "\(file.pageCount) pages")) · \(file.byteCount.fileSizeString)")
                    .font(.footnote)
                    .foregroundStyle(FolioTheme.quietInk)
                if !file.picturePages.isEmpty {
                    Text(pictureLine(file))
                        .font(.footnote)
                        .foregroundStyle(FolioTheme.quietInk)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .fixedSize(horizontal: false, vertical: true)
            .barSized()
            FilePreview(url: file.url)
                .accessibilityLabel("Preview of the copy")
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 10) {
                let sideBySide = !typeSize.isAccessibilitySize
                (sideBySide ? AnyLayout(HStackLayout(spacing: 12)) : AnyLayout(VStackLayout(spacing: 10))) {
                    Button {
                        showShare = true
                    } label: {
                        Label("Share", systemImage: "square.and.arrow.up").frame(maxWidth: .infinity).padding(.vertical, 6)
                    }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("shareCopy")
                    Button {
                        showSave = true
                    } label: {
                        Label("Save to Files", systemImage: "folder").frame(maxWidth: .infinity).padding(.vertical, 6)
                    }
                    .buttonStyle(.bordered)
                }
                Button { model.change() } label: {
                    Text("Change something")
                        .font(.subheadline)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
            }
            .padding(16)
            .barSized()
            .background(.bar)
        }
    }

    private func pictureLine(_ file: ExportedFile) -> String {
        let list = file.picturePages.map { String($0 + 1) }.formatted(.list(type: .and))
        var line = file.picturePages.count == 1
            ? String(localized: "Page \(list) is a picture now, so nothing hidden is left in it.")
            : String(localized: "Pages \(list) are pictures now, so nothing hidden is left in them.")
        if !file.unsearchablePages.isEmpty {
            line += " " + String(localized: "Some of their words can't be searched.")
        }
        return line
    }

    private func handOver(_ completed: Bool) {
        showShare = false
        showSave = false
        guard model.handOver(completed, settings: settings, offer: offer, isPro: store.isPro) else {
            #if DEBUG
            if !completed { TaskLog.note(.copyNotSent) }
            #endif
            return
        }
        #if DEBUG
        TaskLog.note(.copySent)
        #endif
        dismiss()
        onSent()
    }
}

/// Shows a PDF file read-only.
struct FilePreview: UIViewRepresentable {
    let url: URL

    func makeUIView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        view.displaysPageBreaks = true
        view.backgroundColor = .systemGroupedBackground
        view.document = PDFDocument(url: url)
        return view
    }

    func updateUIView(_ view: PDFView, context: Context) {
        if view.document?.documentURL != url { view.document = PDFDocument(url: url) }
    }
}
