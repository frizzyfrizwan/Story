import SwiftUI

/// "What does this want from me?" One line at the top of a document, with
/// the next step as a button. It opens to show what's due and where to sign.
struct BriefCard: View {
    let brief: DocumentBrief
    var onFill: () -> Void
    var onGoToPage: (Int) -> Void
    var onAddToCalendar: (DocumentBrief.DueItem) -> Void
    var onDismiss: () -> Void

    @State private var isExpanded = false
    @Environment(\.dynamicTypeSize) private var typeSize
    private var isLarge: Bool { typeSize.isAccessibilitySize }

    /// "5 blanks · sign on page 3"
    private var shortLine: String {
        var parts: [String] = []
        if brief.blankCount > 0 {
            parts.append(brief.blankCount == 1 ? String(localized: "1 blank") : String(localized: "\(brief.blankCount) blanks"))
        }
        if let signLine = brief.signLine { parts.append(signLine.lowercasedFirst) }
        if let due = brief.dueItems.first {
            parts.append(String(localized: "due \(due.date.formatted(date: .abbreviated, time: .omitted))"))
        }
        return parts.joined(separator: " · ")
    }

    /// A small pill, with a full 44-point area to tap.
    private var fillButton: some View {
        Button(action: onFill) {
            Text("Fill")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
                .frame(maxWidth: isLarge ? .infinity : nil)
                .background(Capsule().fill(Color.accentColor))
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Fill it for me")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                if !isLarge {
                    Image(systemName: brief.usedOnDeviceModel ? "sparkles" : "doc.text.magnifyingglass")
                        .foregroundStyle(Color.accentColor)
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(brief.headline)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(isLarge ? 2 : 1)
                    if !isExpanded, !shortLine.isEmpty {
                        Text(shortLine)
                            .font(.caption)
                            .foregroundStyle(FolioTheme.quietInk)
                            .lineLimit(isLarge ? 2 : 1)
                    }
                }
                Spacer(minLength: 4)
                if !isExpanded, brief.blankCount > 0, !isLarge { fillButton }
                Button {
                    withAnimation(.unlessReduced(.snappy(duration: 0.2))) { isExpanded.toggle() }
                } label: {
                    Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                        .font(.footnote.weight(.semibold))
                        .frame(width: 32, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(FolioTheme.quietInk)
                .accessibilityLabel(isExpanded ? "Show less" : "Show more")
                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                        .font(.footnote.weight(.semibold))
                        .frame(width: 32, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(FolioTheme.quietInk)
                .accessibilityLabel("Hide summary")
            }

            // The button gets its own row when the text is large.
            if !isExpanded, brief.blankCount > 0, isLarge { fillButton }

            if isExpanded {
                if !brief.summary.isEmpty {
                    Text(brief.summary)
                        .font(.footnote)
                        .foregroundStyle(FolioTheme.quietInk)
                        .fixedSize(horizontal: false, vertical: true)
                }
                ForEach(brief.dueItems) { item in
                    row(
                        symbol: "calendar",
                        text: "\(item.title) · \(item.date.formatted(date: .abbreviated, time: .omitted))",
                        action: String(localized: "Add to Calendar")
                    ) { onAddToCalendar(item) }
                }
                if let signLine = brief.signLine, let first = brief.signPages.first {
                    row(symbol: "signature", text: signLine, action: String(localized: "Go")) { onGoToPage(first) }
                }
                if brief.blankCount > 0 {
                    row(
                        symbol: "text.badge.checkmark",
                        text: brief.blankCount == 1 ? String(localized: "1 blank to fill") : String(localized: "\(brief.blankCount) blanks to fill"),
                        action: String(localized: "Fill it for me"),
                        prominent: true,
                        perform: onFill
                    )
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, isExpanded || isLarge ? 10 : 2)
        .barSized()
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
                .foregroundStyle(FolioTheme.quietInk)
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
