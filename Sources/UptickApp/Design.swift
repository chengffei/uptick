import SwiftUI

// Uptick's look, after Apple's Liquid Glass guidance:
// - Glass is for what floats over the content: the sidebar, the toolbar and the notice bar.
//   Rows and cards are content and use a standard material, never glass.
// - Glass needs something behind it: the Updates page has a soft light at the top, in the
//   green of the icon. The other pages stay plain.
// - One tinted button per page: Update All.
// macOS 14 and 15 have no Liquid Glass and get the standard materials and buttons.

extension Color {
    /// The arrow in the icon, dark enough for white text on top.
    static let uptickGreen = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(srgbRed: 0.19, green: 0.62, blue: 0.31, alpha: 1)
            : NSColor(srgbRed: 0.14, green: 0.54, blue: 0.24, alpha: 1)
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

    /// Content fades out softly under the toolbar instead of meeting a line.
    @ViewBuilder
    func softTopEdge() -> some View {
        if #available(macOS 26, *) {
            modifier(SoftTopEdge())
        } else {
            self  // the toolbar keeps its own background, or rows would show through the buttons
        }
    }
}

/// The toolbar's own background ends in a hard line over the soft light, so it is hidden here.
/// Once the page scrolls, rows blur out under the buttons instead of showing through them.
@available(macOS 26, *)
private struct SoftTopEdge: ViewModifier {
    @State private var scrolled = false

    func body(content: Content) -> some View {
        content
            .toolbarBackground(.hidden, for: .windowToolbar)
            .onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y + $0.contentInsets.top > 4 } action: { scrolled = $1 }
            .overlay(alignment: .top) {
                Rectangle()
                    .fill(.regularMaterial)
                    .mask(LinearGradient(stops: [.init(color: .black, location: 0.6), .init(color: .clear, location: 1)],
                                         startPoint: .top, endPoint: .bottom))
                    .frame(height: 76)
                    .ignoresSafeArea()
                    .opacity(scrolled ? 1 : 0)
                    .animation(.easeOut(duration: 0.15), value: scrolled)
                    .allowsHitTesting(false)
            }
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
