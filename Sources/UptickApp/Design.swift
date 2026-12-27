import SwiftUI

// Uptick is a utility you open, act in and close: one small upright window, one thought at a time.
// - The apps' own icons are the only decoration. No cards, badges or drawn symbols beside them.
// - The window itself is glass over the desktop; the buttons at its foot are Liquid Glass on
//   macOS 26 and later, standard ones before that.
// - Green means there is something to do. When there is not, nothing asks for a click.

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
            .foregroundStyle(isAlone ? Color.white : .uptickGreenText)
            .padding(.horizontal, isAlone ? 30 : 13)
            .padding(.vertical, isAlone ? 9 : 5)
            .background(Color.uptickGreen.opacity(isAlone ? 1 : 0.15), in: .capsule)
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
