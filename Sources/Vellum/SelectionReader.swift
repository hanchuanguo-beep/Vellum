import AppKit
import ApplicationServices
import Foundation

enum ReadResult {
    case ours
    case secure
    case word(text: String, context: String?, anchor: NSPoint?)
    case none(rangeLength: Int?)
}

enum SelectionReader {
    static func read(from pid: pid_t = 0) -> ReadResult {
        let system = focusedElement().map(interpret)
        if case .word? = system { return system! }
        if pid > 0, pid != getpid(), let element = focusedElement(in: pid) {
            let owned = interpret(element)
            if case .word = owned { return owned }
            if case .secure = owned { return owned }
        }
        if case .ours? = system { return .ours }
        if case .secure? = system { return .secure }
        return system ?? .none(rangeLength: 0)
    }

    private static func interpret(_ element: AXUIElement) -> ReadResult {
        var owner: pid_t = 0
        AXUIElementGetPid(element, &owner)
        if owner == getpid() { return .ours }
        if isSecure(element) { return .secure }

        if let selected = copyString(element, kAXSelectedTextAttribute as String),
           let clean = TextPolicy.acceptable(selected) {
            return .word(text: clean, context: nearby(element, selection: clean), anchor: anchor(element))
        }

        if let range = copyRange(element, kAXSelectedTextRangeAttribute as String) {
            if range.length > 0,
               let selected = stringForRange(element, range),
               let clean = TextPolicy.acceptable(selected) {
                return .word(text: clean, context: nearby(element, selection: clean), anchor: anchor(element))
            }
            return .none(rangeLength: range.length)
        }
        return .none(rangeLength: nil)
    }

    private static func focusedElement() -> AXUIElement? {
        let system = AXUIElementCreateSystemWide()
        return element(system, kAXFocusedUIElementAttribute as String)
    }

    private static func focusedElement(in pid: pid_t) -> AXUIElement? {
        let app = AXUIElementCreateApplication(pid)
        return element(app, kAXFocusedUIElementAttribute as String)
    }

    private static func element(_ root: AXUIElement, _ attribute: String) -> AXUIElement? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(root, attribute as CFString, &value) == .success,
              let value else { return nil }
        guard CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    private static func isSecure(_ element: AXUIElement) -> Bool {
        copyString(element, kAXSubroleAttribute as String) == (kAXSecureTextFieldSubrole as String)
    }

    private static func copyString(_ element: AXUIElement, _ attribute: String) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        return value as? String
    }

    private static func copyRange(_ element: AXUIElement, _ attribute: String) -> CFRange? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success,
              let value,
              CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var range = CFRange()
        guard AXValueGetValue(value as! AXValue, .cfRange, &range) else { return nil }
        return range
    }

    private static func stringForRange(_ element: AXUIElement, _ range: CFRange) -> String? {
        var wide = range
        guard let token = AXValueCreate(.cfRange, &wide) else { return nil }
        var value: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(element, kAXStringForRangeParameterizedAttribute as CFString, token, &value) == .success else { return nil }
        return value as? String
    }

    private static func nearby(_ element: AXUIElement, selection: String) -> String? {
        guard let range = copyRange(element, kAXSelectedTextRangeAttribute as String), range.length > 0 else { return nil }
        for pad in [160, 80, 40] {
            let start = max(0, range.location - pad)
            let length = range.length + (range.location - start) + pad
            if let raw = stringForRange(element, CFRange(location: start, length: length)),
               let context = TextPolicy.contextWindow(raw, selection: selection) {
                return context
            }
        }
        return nil
    }

    private static func anchor(_ element: AXUIElement) -> NSPoint? {
        guard let range = copyRange(element, kAXSelectedTextRangeAttribute as String),
              range.length > 0,
              let rect = bounds(element, range) else { return nil }
        let appKit = appKitRect(fromAX: rect)
        guard appKit.width > 0, appKit.height > 0, appKit.height < 600, appKit.width < 2000 else { return nil }
        let point = NSPoint(x: appKit.midX, y: appKit.maxY)
        let near = NSScreen.screens.contains { $0.frame.insetBy(dx: -40, dy: -40).contains(point) }
        return near ? point : nil
    }

    private static func bounds(_ element: AXUIElement, _ range: CFRange) -> CGRect? {
        var wide = range
        guard let token = AXValueCreate(.cfRange, &wide) else { return nil }
        var value: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(element, kAXBoundsForRangeParameterizedAttribute as CFString, token, &value) == .success,
              let value,
              CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var rect = CGRect.zero
        guard AXValueGetValue(value as! AXValue, .cgRect, &rect) else { return nil }
        return rect
    }

    static func appKitRect(fromAX rect: CGRect) -> NSRect {
        let primaryHeight = NSScreen.screens.first { $0.frame.origin == .zero }?.frame.height
            ?? NSScreen.screens.first?.frame.height
            ?? 0
        return NSRect(
            x: rect.origin.x,
            y: primaryHeight - rect.origin.y - rect.height,
            width: rect.width,
            height: rect.height
        )
    }
}
