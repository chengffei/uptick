import SwiftUI

// Uptick's look, after Apple's Liquid Glass guidance:
// - Glass is for what floats over the content: the sidebar, the toolbar and the notice bar.
//   Rows and cards are content and use a standard material, never glass.
// - Glass needs something behind it: the Updates page has a soft light at the top, in the
//   green of the icon. The other pages stay plain.
// - Green marks the next step: Check Again, Update All or an update's own button. One solid button at a time.
// macOS 14 and 15 have no Liquid Glass and get the standard materials and buttons.

extension Color {
    /// The arrow in the icon, dark enough for white text on top.
    static let uptickGreen = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(srgbRed: 0.19, green: 0.62, blue: 0.31, alpha: 1)
            : NSColor(srgbRed: 0.14, green: 0.54, blue: 0.24, alpha: 1)
    })
}

extension Color {
    /// The same green as text, lighter in dark mode so it stays readable.
    static let uptickGreenText = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(srgbRed: 0.36, green: 0.82, blue: 0.49, alpha: 1)
            : NSColor(srgbRed: 0.10, green: 0.46, blue: 0.19, alpha: 1)
    })
}

extension View {
    /// A group of rows in the content layer.
    func card() -> some View {
        background(.thinMaterial, in: .rect(cornerRadius: 16, style: .continuous))
    }

    /// A bar that floats over the page.
    @ViewBuilder
    func floatingGlass() -> some View {
        if #available(macOS 26, *) {
            glassEffect(.regular, in: .rect(cornerRadius: 18, style: .continuous))
        } else {
            background(.regularMaterial, in: .rect(cornerRadius: 14, style: .continuous))
        }
    }

    /// The page's one tinted button.
    @ViewBuilder
    func prominentButton() -> some View {
        if #available(macOS 26, *) {
            buttonStyle(.glassProminent).tint(.uptickGreen)
        } else {
            buttonStyle(.borderedProminent).tint(.uptickGreen)
        }
    }

    @ViewBuilder
    func plainGlassButton() -> some View {
        if #available(macOS 26, *) { buttonStyle(.glass) } else { buttonStyle(.bordered) }
    }

    /// No toolbar background over the soft light, where nothing scrolls under it.
    @ViewBuilder
    func clearToolbar() -> some View {
        if #available(macOS 26, *) { toolbarBackground(.hidden, for: .windowToolbar) } else { self }
    }

    /// Keeps a header in place above a scrolling page.
    @ViewBuilder
    func pinnedHeader(@ViewBuilder _ header: () -> some View) -> some View {
        if #available(macOS 26, *) {
            modifier(PinnedHeader(header: header()))
        } else {
            safeAreaInset(edge: .top, spacing: 0) { header().background(.bar) }
        }
    }
}

/// The button of an update: green text on a light green capsule, or solid green when it is the only one.
struct UpdateButtonStyle: ButtonStyle {
    let filled: Bool
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .fontWeight(.medium)
            .lineLimit(1)
            .foregroundStyle(filled ? Color.white : .uptickGreenText)
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
            .background(Color.uptickGreen.opacity(filled ? 1 : 0.15), in: .capsule)
            .contentShape(.capsule)
            .opacity(isEnabled ? (configuration.isPressed ? 0.7 : 1) : 0.4)
    }
}

/// The toolbar's own background ends in a hard line over the soft light, so it is hidden here.
/// Once the page scrolls, rows blur out under the header instead of showing through it.
@available(macOS 26, *)
private struct PinnedHeader<Header: View>: ViewModifier {
    let header: Header
    @State private var scrolled = false

    func body(content: Content) -> some View {
        content
            .onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y + $0.contentInsets.top > 4 } action: { scrolled = $1 }
            .safeAreaInset(edge: .top, spacing: 0) {
                header.background {
                    Rectangle()
                        .fill(.regularMaterial)
                        .mask(LinearGradient(stops: [.init(color: .black, location: 0.8), .init(color: .clear, location: 1)],
                                             startPoint: .top, endPoint: .bottom))
                        .padding(.bottom, -14)
                        .ignoresSafeArea()
                        .opacity(scrolled ? 1 : 0)
                        .animation(.easeOut(duration: 0.15), value: scrolled)
                        .allowsHitTesting(false)
                }
            }
            .clearToolbar()
    }
}

/// Soft light at the top of the Updates page, for the glass above it to pick up.
struct Ambient: View {
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        GeometryReader { space in
            HStack(spacing: 0) {
                Ellipse().fill(Color.teal)
                Ellipse().fill(Color.green)
                Ellipse().fill(Color.mint)
            }
            .frame(width: space.size.width, height: 240)
            .blur(radius: 80)
            .opacity(scheme == .dark ? 0.22 : 0.2)
            .offset(y: -110)
        }
        .clipped()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
