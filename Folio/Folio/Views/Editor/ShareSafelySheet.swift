import SwiftUI

/// Checks a document before it leaves the phone, offers to fix what it
/// finds, then shares a clean copy.
struct ShareSafelySheet: View {
    let model: EditorViewModel

    @Environment(StoreService.self) private var store
    @Environment(\.dismiss) private var dismiss

    @State private var report: ShareRiskReport?
    @State private var fixSensitive = true
    @State private var fixPatches = true
    @State private var isWorking = false
    @State private var showPaywall = false

    private var needsPro: Bool {
        fixSensitive && !(report?.sensitive.isEmpty ?? true) && !store.isPro
    }

    var body: some View {
        NavigationStack {
            Group {
                if let report {
                    content(report)
                } else {
                    VStack(spacing: 12) {
                        ProgressView()
                        Text("Checking what's in this file…")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .navigationTitle("Share safely")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .disabled(isWorking)
                }
            }
            .safeAreaInset(edge: .bottom) {
                if let report {
                    VStack(spacing: 8) {
                        Button {
                            Task { await share(report) }
                        } label: {
                            HStack(spacing: 8) {
                                if isWorking { ProgressView().tint(.white) }
                                Text(primaryTitle(report)).fontWeight(.semibold)
                                if needsPro { ProBadge() }
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(isWorking)
                        if !report.isClean {
                            Button("Share without fixing") {
                                Task { await shareWithoutFixing() }
                            }
                            .font(.subheadline)
                            .disabled(isWorking)
                        }
                    }
                    .padding(16)
                    .background(.bar)
                }
            }
            .sheet(isPresented: $showPaywall) {
                PaywallView(feature: .smartRedact)
            }
            .task { await scan() }
            .interactiveDismissDisabled(isWorking)
        }
        .presentationDragIndicator(.visible)
    }

    @ViewBuilder
    private func content(_ report: ShareRiskReport) -> some View {
        List {
            if report.isClean {
                Section {
                    Label {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Nothing sensitive found")
                                .font(.body.weight(.semibold))
                            Text("No ID, card or account numbers, and no hidden text under your edits.")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    } icon: {
                        Image(systemName: "checkmark.shield.fill")
                            .foregroundStyle(.green)
                    }
                }
            }

            if !report.sensitive.isEmpty {
                Section {
                    ForEach(report.sensitiveGroups, id: \.kind) { group in
                        Label {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(group.kind.title)
                                Text(describe(group.items))
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(2)
                            }
                        } icon: {
                            Image(systemName: group.kind.symbol)
                                .foregroundStyle(.orange)
                        }
                    }
                    Toggle(isOn: $fixSensitive) {
                        HStack(spacing: 6) {
                            Text("Black these out first")
                            if !store.isPro { ProBadge() }
                        }
                    }
                } header: {
                    Text("Anyone you send this to can read")
                } footer: {
                    Text("Blacking out removes the text from the file for good, not just from view.")
                }
            }

            if !report.patchedPages.isEmpty {
                Section {
                    Toggle(isOn: $fixPatches) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Remove the hidden original text")
                            Text(patchedLine(report.patchedPages))
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    }
                } header: {
                    Text("Under your retyped lines")
                }
            }

            Section("Folio also") {
                Label("Locks your edits so they can't be undone or lifted off", systemImage: "lock.doc")
                Label("Removes hidden details like the author and the app used", systemImage: "eye.slash")
            }
            .font(.subheadline)
        }
    }

    private func describe(_ items: [RedactionCandidate]) -> String {
        let examples = Array(Set(items.map(\.text))).prefix(2).joined(separator: ", ")
        let pages = Array(Set(items.map { $0.pageIndex + 1 })).sorted().map(String.init)
        let where_ = pages.count == 1 ? "page \(pages[0])" : "pages \(pages.joined(separator: ", "))"
        return "\(examples) · \(where_)"
    }

    private func patchedLine(_ pages: [Int]) -> String {
        let list = pages.map { String($0 + 1) }.joined(separator: ", ")
        return pages.count == 1
            ? "Page \(list) still contains the words you typed over."
            : "Pages \(list) still contain the words you typed over."
    }

    private func primaryTitle(_ report: ShareRiskReport) -> String {
        let fixing = (fixSensitive && !report.sensitive.isEmpty) || (fixPatches && !report.patchedPages.isEmpty)
        return fixing ? "Fix and share" : "Share"
    }

    private func scan() async {
        await model.saveNow()
        let document = model.document
        report = await Task.detached(priority: .userInitiated) { ShareSafety.scan(document) }.value
    }

    private func share(_ report: ShareRiskReport) async {
        if needsPro {
            showPaywall = true
            return
        }
        isWorking = true
        if fixSensitive, !report.sensitive.isEmpty {
            await model.applyRedactions(report.sensitive)
        }
        if fixPatches, !report.patchedPages.isEmpty {
            await model.burnInPatches(pages: report.patchedPages)
        }
        isWorking = false
        dismiss()
        try? await Task.sleep(for: .milliseconds(450))
        await model.shareCleanCopy()
    }

    private func shareWithoutFixing() async {
        dismiss()
        try? await Task.sleep(for: .milliseconds(450))
        await model.shareCleanCopy()
    }
}
