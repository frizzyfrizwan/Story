import SwiftUI

/// "What does this want from me?" A few lines at the top of a document:
/// what it is, what's due, where to sign, what can be filled.
struct BriefCard: View {
    let brief: DocumentBrief
    var onFill: () -> Void
    var onGoToPage: (Int) -> Void
    var onAddToCalendar: (DocumentBrief.DueItem) -> Void
    var onDismiss: () -> Void

    @State private var isExpanded = true

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: brief.usedOnDeviceModel ? "sparkles" : "doc.text.magnifyingglass")
                    .foregroundStyle(Color.accentColor)
                Text(brief.headline)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                Spacer(minLength: 4)
                Button {
                    withAnimation(.snappy(duration: 0.2)) { isExpanded.toggle() }
                } label: {
                    Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                        .font(.footnote.weight(.semibold))
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .accessibilityLabel(isExpanded ? "Collapse summary" : "Expand summary")
                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                        .font(.footnote.weight(.semibold))
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .accessibilityLabel("Hide summary")
            }

            if isExpanded {
                if !brief.summary.isEmpty {
                    Text(brief.summary)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                ForEach(brief.dueItems) { item in
                    row(
                        symbol: "calendar",
                        text: "\(item.title) · \(item.date.formatted(date: .abbreviated, time: .omitted))",
                        action: "Add to Calendar"
                    ) { onAddToCalendar(item) }
                }
                if let signLine = brief.signLine, let first = brief.signPages.first {
                    row(symbol: "signature", text: signLine, action: "Go") { onGoToPage(first) }
                }
                if brief.blankCount > 0 {
                    row(
                        symbol: "text.badge.checkmark",
                        text: brief.blankCount == 1 ? "1 blank to fill" : "\(brief.blankCount) blanks to fill",
                        action: "Fill it for me",
                        prominent: true,
                        perform: onFill
                    )
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .floatingSurface(radius: 18)
        .padding(.horizontal, 12)
        .padding(.top, 6)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("brief")
    }

    private func row(
        symbol: String,
        text: String,
        action: String,
        prominent: Bool = false,
        perform: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .frame(width: 18)
            Text(text)
                .font(.footnote)
                .lineLimit(2)
            Spacer(minLength: 6)
            if prominent {
                Button(action, action: perform)
                    .font(.footnote.weight(.semibold))
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
            } else {
                Button(action, action: perform)
                    .font(.footnote.weight(.semibold))
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }
        }
    }
}
