import SwiftUI

// Uptick is a utility you open, act in and close: one small upright window, one thought at a time.
// - The apps' own icons are the only decoration. No cards, badges or drawn symbols beside them.
// - The window itself is glass over the desktop; the buttons at its foot are Liquid Glass on
//   macOS 26 and later, standard ones before that.
// - Green means there is something to do. When there is not, nothing asks for a click.

/// Color is kept for one thing at a time, as in the App Store: buttons in a list are neutral with
/// green text, and only the window's main button is filled, in a light mint with dark text.
extension Color {
    /// Fill of the main button, light in dark mode too.
    static let uptickGreen = adaptive(light: 0xBDEBD8, dark: 0xA6E3CB)
    /// The same fill as a tint for Liquid Glass, which makes colors stronger: paler to begin with.
    static let uptickGreenGlass = adaptive(light: 0xD0EBE0, dark: 0xB9DFD0)
    /// Text on that fill.
    static let uptickOnGreen = adaptive(light: 0x0F5A42, dark: 0x0B3D2D)
    /// Green text and thin shapes on the window itself.
    static let uptickGreenText = adaptive(light: 0x14704F, dark: 0x93E0C3)

    private static func adaptive(light: Int, dark: Int) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let hex = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: CGFloat(hex >> 16) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255,
                           blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
        })
    }
}

extension View {
    /// A bar that floats over the page.
    @ViewBuilder
    func floatingGlass() -> some View {
        if #available(macOS 26, *) {
            glassEffect(.regular, in: .rect(cornerRadius: 18, style: .continuous))
        } else {
            background(.regularMaterial, in: .rect(cornerRadius: 14, style: .continuous))
        }
    }

    /// The page's one tinted button. Its label sets `uptickOnGreen`: the style would pick black or white.
    @ViewBuilder
    func prominentButton() -> some View {
        if #available(macOS 26, *) {
            buttonStyle(.glassProminent).tint(.uptickGreenGlass)
        } else {
            buttonStyle(.borderedProminent).tint(.uptickGreen)
        }
    }

    @ViewBuilder
    func plainGlassButton() -> some View {
        if #available(macOS 26, *) { buttonStyle(.glass) } else { buttonStyle(.bordered) }
    }

    /// Rows fade at the top and bottom of a list instead of being cut off.
    func softEdges() -> some View {
        mask {
            VStack(spacing: 0) {
                LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom).frame(height: 10)
                Color.black
                LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: 18)
            }
        }
    }
}

/// The button of an update: a neutral capsule in a list, large and filled when it is the only one.
struct UpdateButtonStyle: ButtonStyle {
    let isAlone: Bool
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(isAlone ? .title3.weight(.semibold) : .body.weight(.medium))
            .lineLimit(1)
            .foregroundStyle(isAlone ? Color.uptickOnGreen : .uptickGreenText)
            .padding(.horizontal, isAlone ? 30 : 13)
            .padding(.vertical, isAlone ? 9 : 5)
            .background(isAlone ? AnyShapeStyle(Color.uptickGreen) : AnyShapeStyle(.quaternary.opacity(0.7)), in: .capsule)
            .contentShape(.capsule)
            .opacity(isEnabled ? (configuration.isPressed ? 0.7 : 1) : 0.4)
    }
}

/// The desktop, blurred, behind the whole window, under enough of the standard window color that
/// a dark window stays dark over a white page.
struct WindowGlass: View {
    var body: some View {
        Blur().overlay(Color(nsColor: .windowBackgroundColor).opacity(0.75))
    }

    private struct Blur: NSViewRepresentable {
        func makeNSView(context: Context) -> NSVisualEffectView {
            let view = NSVisualEffectView()
            view.material = .popover
            view.blendingMode = .behindWindow
            return view
        }

        func updateNSView(_ view: NSVisualEffectView, context: Context) {}
    }
}
