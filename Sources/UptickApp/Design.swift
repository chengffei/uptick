import SwiftUI

// Uptick is a utility you open, act in and close: one small upright window, one thought at a time.
// - The apps' own icons are the only decoration. No cards, badges or drawn symbols beside them.
// - The window itself is glass over the desktop; the buttons at its foot are Liquid Glass on
//   macOS 26 and later, standard ones before that.
// - Green means there is something to do. When there is not, nothing asks for a click.

/// One hue, the pale blue-green of celadon glaze. Fills are light with dark text of the same hue,
/// never white on a saturated green.
extension Color {
    /// Behind a button's text.
    static let uptickGreen = adaptive(light: 0xB3DDCE, dark: 0x2F6154)
    /// Tint for Liquid Glass, which makes a color stronger than it is: paler and grayer than the fill.
    static let uptickGreenGlass = adaptive(light: 0xC3DDD4, dark: 0x33594F)
    /// Text on that, and on the window.
    static let uptickGreenText = adaptive(light: 0x1C5C4A, dark: 0xB2E3D3)
    /// Thin shapes that need to stand out from the window: the progress bar.
    static let uptickGreenLine = adaptive(light: 0x6FB8A0, dark: 0x7CC4AD)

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

    /// The page's one tinted button. Its label sets `uptickGreenText`: the style would pick black or white.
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

/// The button of an update: a light green capsule in a list, large and solid when it is the only one.
struct UpdateButtonStyle: ButtonStyle {
    let isAlone: Bool
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(isAlone ? .title3.weight(.semibold) : .body.weight(.medium))
            .lineLimit(1)
            .foregroundStyle(Color.uptickGreenText)
            .padding(.horizontal, isAlone ? 30 : 13)
            .padding(.vertical, isAlone ? 9 : 5)
            .background(Color.uptickGreen.opacity(isAlone ? 1 : 0.5), in: .capsule)
            .contentShape(.capsule)
            .opacity(isEnabled ? (configuration.isPressed ? 0.7 : 1) : 0.4)
    }
}

/// The desktop, blurred, behind the whole window.
struct WindowGlass: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .popover
        view.blendingMode = .behindWindow
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}
