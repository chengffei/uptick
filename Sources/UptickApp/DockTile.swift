import AppKit

/// Shows update progress as a bar along the bottom of the Dock icon, as Finder does for
/// copies, and the number of pending updates as the badge, as the App Store does.
@MainActor
final class DockTile {
    private let view = ProgressTileView()
    private var shownPercent: Int?
    private var shownBadge: String?

    func show(progress: Double?, pending: Int) {
        let badge = pending > 0 ? "\(pending)" : nil
        if badge != shownBadge {
            shownBadge = badge
            NSApp.dockTile.badgeLabel = badge
        }
        // Download ticks come many times a second; redraw only when the bar visibly moves.
        let percent = progress.map { Int(($0 * 100).rounded()) }
        guard percent != shownPercent else { return }
        shownPercent = percent
        if let percent {
            view.fraction = Double(percent) / 100
            if NSApp.dockTile.contentView !== view { NSApp.dockTile.contentView = view }
        } else {
            NSApp.dockTile.contentView = nil
        }
        NSApp.dockTile.display()
    }
}

final class ProgressTileView: NSView {
    var fraction: Double = 0

    override func draw(_ dirtyRect: NSRect) {
        NSApp.applicationIconImage?.draw(in: bounds)
        // Inside the rounded square, between its bottom edge and the arrow.
        let width = bounds.width * 0.58, height = max(bounds.height * 0.06, 6)
        let track = NSRect(x: bounds.midX - width / 2, y: bounds.height * 0.135, width: width, height: height)
        let radius = height / 2
        // The icon is dark, so the empty track is a light tint, not a dark one.
        NSColor.white.withAlphaComponent(0.22).setFill()
        NSBezierPath(roundedRect: track, xRadius: radius, yRadius: radius).fill()
        let inner = track.insetBy(dx: 1.5, dy: 1.5)
        let filled = NSRect(x: inner.minX, y: inner.minY,
                            width: max(inner.width * fraction, inner.height), height: inner.height)
        // The icon's own arrow green.
        NSColor(red: 0x8F / 255, green: 0xE8 / 255, blue: 0x63 / 255, alpha: 1).setFill()
        NSBezierPath(roundedRect: filled, xRadius: inner.height / 2, yRadius: inner.height / 2).fill()
    }
}
