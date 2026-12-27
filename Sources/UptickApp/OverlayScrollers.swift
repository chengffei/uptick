import AppKit
import ObjectiveC

/// Thin scrollers that show only while scrolling, whatever the system's "Show scroll bars" setting.
/// With a mouse attached every list otherwise gets the wide scroller with a track, which looks
/// heavy in a small window. A Table takes its style from `NSScroller.preferredScrollerStyle`; a
/// SwiftUI List also sets it on the scroll view itself, so both answers are fixed to `.overlay`.
/// That covers changes of the system setting while Uptick runs, too.
enum OverlayScrollers {
    static func install() {
        exchange(object_getClass(NSScroller.self)!,  // metaclass: it is a class property
                 #selector(getter: NSScroller.preferredScrollerStyle), #selector(NSScroller.uptick_preferredScrollerStyle))
        exchange(NSScrollView.self,
                 #selector(setter: NSScrollView.scrollerStyle), #selector(NSScrollView.uptick_setScrollerStyle(_:)))
    }

    private static func exchange(_ cls: AnyClass, _ original: Selector, _ replacement: Selector) {
        guard let a = class_getInstanceMethod(cls, original), let b = class_getInstanceMethod(cls, replacement) else { return }
        method_exchangeImplementations(a, b)
    }
}

extension NSScroller {
    @objc class func uptick_preferredScrollerStyle() -> NSScroller.Style { .overlay }
}

extension NSScrollView {
    /// After the exchange this name leads to AppKit's own setter.
    @objc func uptick_setScrollerStyle(_ style: NSScroller.Style) { uptick_setScrollerStyle(.overlay) }
}
