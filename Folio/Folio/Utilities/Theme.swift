import SwiftUI

/// Folio's visual language: warm paper, one accent, generous radii.
enum FolioTheme {
    static let cornerRadius: CGFloat = 20
    static let cardRadius: CGFloat = 16
    static let dockRadius: CGFloat = 28

    static var canvas: Color { Color(uiColor: .systemGroupedBackground) }
    static var paper: Color { Color(uiColor: .secondarySystemGroupedBackground) }
    static var surface: Color { Color(uiColor: .systemBackground) }
    static var subtle: Color { Color(uiColor: .tertiarySystemFill) }
    static var ink: Color { Color.primary }
    static var pro: Color { Color(red: 0.98, green: 0.62, blue: 0.14) }
    /// Quieter than body text and still easy to read. The system's secondary
    /// grey is too faint for small print that people need.
    static var quietInk: Color { Color.primary.opacity(0.66) }
    /// The Pro accent dark enough to read as text or a thin symbol.
    static var proInk: Color {
        Color(uiColor: UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor(red: 1.0, green: 0.72, blue: 0.35, alpha: 1)
                : UIColor(red: 0.64, green: 0.34, blue: 0.0, alpha: 1)
        })
    }
}

/// A floating, blurred surface used for the dock, toolbars and overlays.
struct FloatingSurface: ViewModifier {
    var radius: CGFloat = FolioTheme.dockRadius

    func body(content: Content) -> some View {
        content
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.06), lineWidth: 1)
            )
            .shadow(color: .black.opacity(0.12), radius: 18, y: 8)
    }
}

extension View {
    func floatingSurface(radius: CGFloat = FolioTheme.dockRadius) -> some View {
        modifier(FloatingSurface(radius: radius))
    }
}

extension View {
    /// For bars that stay on screen. Their text stops growing at a size that
    /// leaves room for what they are about.
    func barSized() -> some View {
        dynamicTypeSize(...DynamicTypeSize.accessibility1)
    }
}

/// A capsule "Pro" badge.
struct ProBadge: View {
    var body: some View {
        Text("PRO")
            .font(.caption2.weight(.heavy))
            .foregroundStyle(.white)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(FolioTheme.pro, in: Capsule())
            .accessibilityLabel("Pro feature")
    }
}

/// Toast overlay shown at the top of the editor and library.
struct ToastView: View {
    let toast: Toast

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .foregroundStyle(tint)
            Text(toast.message)
                .font(.subheadline.weight(.medium))
                .lineLimit(2)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .floatingSurface(radius: 16)
        .padding(.horizontal, 20)
        .transition(.panel(from: .top))
    }

    private var symbol: String {
        switch toast.style {
        case .info: return "info.circle.fill"
        case .success: return "checkmark.circle.fill"
        case .error: return "exclamationmark.triangle.fill"
        }
    }

    private var tint: Color {
        switch toast.style {
        case .info: return .accentColor
        case .success: return .green
        case .error: return .orange
        }
    }
}

struct ToastModifier: ViewModifier {
    @Binding var toast: Toast?

    func body(content: Content) -> some View {
        content.overlay(alignment: .top) {
            if let toast {
                ToastView(toast: toast)
                    .padding(.top, 8)
                    .task(id: toast.id) {
                        try? await Task.sleep(for: .seconds(2.6))
                        if self.toast?.id == toast.id {
                            withAnimation(.easeInOut(duration: 0.25)) { self.toast = nil }
                        }
                    }
            }
        }
        .animation(.spring(duration: 0.35), value: toast)
    }
}

extension View {
    func toast(_ toast: Binding<Toast?>) -> some View {
        modifier(ToastModifier(toast: toast))
    }
}

/// Full-screen progress overlay for long operations (OCR, redaction).
struct BusyOverlay: View {
    let message: String
    let progress: Double?

    var body: some View {
        ZStack {
            Color.black.opacity(0.25).ignoresSafeArea()
            VStack(spacing: 14) {
                if let progress {
                    ProgressView(value: progress)
                        .progressViewStyle(.linear)
                        .frame(width: 180)
                } else {
                    ProgressView()
                        .controlSize(.large)
                }
                Text(message)
                    .font(.subheadline.weight(.medium))
                    .multilineTextAlignment(.center)
            }
            .padding(24)
            .floatingSurface(radius: 20)
        }
        .transition(.opacity)
    }
}

/// Public pages App Review and users can reach.
enum FolioLinks {
    static let privacy = URL(string: "https://frizzyfrizwan.github.io/Story/folio/privacy.html")!
    static let support = URL(string: "https://frizzyfrizwan.github.io/Story/folio/")!
    /// Apple's standard licensed application end user license agreement.
    static let terms = URL(string: "https://www.apple.com/legal/internet-services/itunes/dev/stdeula/")!
}

// MARK: - Reduce Motion

extension AnyTransition {
    /// Slides in, or only fades when the person has asked for less motion.
    static func panel(from edge: Edge) -> AnyTransition {
        UIAccessibility.isReduceMotionEnabled ? .opacity : .move(edge: edge).combined(with: .opacity)
    }
}

extension Optional where Wrapped == Animation {
    /// No animation at all when the person has asked for less motion.
    static func unlessReduced(_ animation: Animation) -> Animation? {
        UIAccessibility.isReduceMotionEnabled ? nil : animation
    }
}
