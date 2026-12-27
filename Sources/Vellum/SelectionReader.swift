import AppKit
import ApplicationServices
import Foundation

enum ReadResult {
    case ours
    case secure
    case ignored
    case word(text: String, context: String?, anchor: NSPoint?)
    case none(rangeLength: Int?)
}

@MainActor
enum SelectionReader {
    private static var manualAXEnabledPIDs: Set<pid_t> = []

    /// Roles that represent window chrome or interactive controls where dragging
    /// or double-clicking is not a text selection gesture.
    private static let nonTextChromeRoles: Set<String> = [
        kAXScrollBarRole as String,
        kAXValueIndicatorRole as String,
        kAXSplitterRole as String,
        kAXSplitGroupRole as String,
        kAXButtonRole as String,
        kAXPopUpButtonRole as String,
        kAXCheckBoxRole as String,
        kAXRadioButtonRole as String,
        kAXSliderRole as String,
        kAXToolbarRole as String,
        kAXTabGroupRole as String,
        "AXTab",
        kAXMenuBarRole as String,
        kAXMenuRole as String,
        kAXMenuItemRole as String,
        kAXGrowAreaRole as String,
        "AXDockItem",
        kAXDisclosureTriangleRole as String,
        kAXColorWellRole as String,
        kAXIncrementorRole as String,
        kAXRulerMarkerRole as String,
        "AXTitleBar"
    ]

    private static let editableTextRoles: Set<String> = [
        kAXTextAreaRole as String,
        kAXTextFieldRole as String,
        kAXComboBoxRole as String
    ]

    static func read(from pid: pid_t = 0, at point: NSPoint? = nil, downPoint: NSPoint? = nil) -> ReadResult {
        if pid > 0, pid != getpid() {
            enableManualAccessibilityIfSupported(pid: pid)
        }

        let sysFocused = focusedElement()
        let appFocused = (pid > 0 && pid != getpid()) ? focusedElement(in: pid) : nil

        // 1. Check focused elements first (native apps, editors, accessible web views).
        var focusedResult: ReadResult?
        if let el = sysFocused {
            let res = interpret(el, interactionPoint: point)
            if case .word = res { return res }
            focusedResult = res
        }
        if let el = appFocused {
            let res = interpret(el, interactionPoint: point)
            if case .word = res { return res }
            if case .secure = res { return res }
            if focusedResult == nil { focusedResult = res }
        }

        // 2. Hit-test element under the mouse pointer (catches static text / AXWebArea
        //    even when keyboard focus stayed in a chat composer or another control).
        var hitIsChrome = false
        if let point {
            if let hit = elementAt(point: point, pid: pid) {
                var owner: pid_t = 0
                AXUIElementGetPid(hit, &owner)
                if owner == getpid() { return .ours }
                if isSecure(hit) { return .secure }
                if isChromeControl(hit, point: point) {
                    hitIsChrome = true
                }
                if let found = searchAncestorsForWord(startingAt: hit) {
                    return found
                }
            }
            if let downPoint, !hitIsChrome, let downHit = elementAt(point: downPoint, pid: pid) {
                var owner: pid_t = 0
                AXUIElementGetPid(downHit, &owner)
                if owner == getpid() { return .ours }
                if isChromeControl(downHit, point: downPoint) {
                    hitIsChrome = true
                }
            }
        }

        if case .ours? = focusedResult { return .ours }
        if case .secure? = focusedResult { return .secure }
        if hitIsChrome { return .ignored }

        // Only treat rangeLength == 0 as confirmed empty if focusedResult confirmed it
        // (i.e. an editable text field that actually contains the mouse interaction point).
        // When no focused element exists (common in Electron/Chromium/WebView apps),
        // return rangeLength: nil so safe Cmd+C copy fallback can run.
        if case .none(let len)? = focusedResult {
            return .none(rangeLength: len)
        }
        return .none(rangeLength: nil)
    }

    private static func enableManualAccessibilityIfSupported(pid: pid_t) {
        guard !manualAXEnabledPIDs.contains(pid) else { return }
        manualAXEnabledPIDs.insert(pid)
        let app = AXUIElementCreateApplication(pid)
        var namesRef: CFArray?
        guard AXUIElementCopyAttributeNames(app, &namesRef) == .success,
              let names = namesRef as? [String],
              names.contains("AXManualAccessibility") else { return }
        var current: CFTypeRef?
        if AXUIElementCopyAttributeValue(app, "AXManualAccessibility" as CFString, &current) == .success,
           let flag = current as? Bool, flag {
            return
        }
        _ = AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue)
    }

    private static func searchAncestorsForWord(startingAt start: AXUIElement) -> ReadResult? {
        var current: AXUIElement? = start
        for _ in 0..<8 {
            guard let el = current else { break }
            if let word = extractWord(from: el) {
                return word
            }
            let role = copyString(el, kAXRoleAttribute as String) ?? ""
            if role == (kAXWindowRole as String) || role == (kAXApplicationRole as String) {
                break
            }
            current = element(el, kAXParentAttribute as String)
        }
        return nil
    }

    private static func interpret(_ element: AXUIElement, interactionPoint: NSPoint?) -> ReadResult {
        var owner: pid_t = 0
        AXUIElementGetPid(element, &owner)
        if owner == getpid() { return .ours }
        if isSecure(element) { return .secure }

        if let word = extractWord(from: element) {
            return word
        }

        if let range = copyRange(element, kAXSelectedTextRangeAttribute as String) {
            if range.length > 0 {
                return .none(rangeLength: range.length)
            }
            // Only confirm empty selection when the focused element is an editable text
            // control AND the interaction actually happened inside it (or via keyboard).
            // Otherwise (e.g. cursor in a chat input box while user drags static message
            // text above it, or AXWebArea reporting 0 CFRange), leave rangeLength nil.
            let role = copyString(element, kAXRoleAttribute as String) ?? ""
            if editableTextRoles.contains(role) {
                if let point = interactionPoint {
                    if let rect = appKitFrame(of: element), rect.insetBy(dx: -4, dy: -4).contains(point) {
                        return .none(rangeLength: 0)
                    }
                    return .none(rangeLength: nil)
                }
                return .none(rangeLength: 0)
            }
            return .none(rangeLength: nil)
        }
        return .none(rangeLength: nil)
    }

    private static func extractWord(from element: AXUIElement) -> ReadResult? {
        var owner: pid_t = 0
        AXUIElementGetPid(element, &owner)
        if owner == getpid() { return .ours }
        if isSecure(element) { return .secure }

        if let selected = copyString(element, kAXSelectedTextAttribute as String),
           let clean = TextPolicy.acceptable(selected) {
            return .word(
                text: clean,
                context: nearby(element, selection: clean),
                anchor: anchor(element) ?? markerAnchor(element)
            )
        }

        if let range = copyRange(element, kAXSelectedTextRangeAttribute as String),
           range.length > 0,
           let selected = stringForRange(element, range),
           let clean = TextPolicy.acceptable(selected) {
            return .word(
                text: clean,
                context: nearby(element, selection: clean),
                anchor: anchor(element)
            )
        }

        // WebKit (Safari, WKWebView, Mail, Notes, Feishu) and Chromium/Electron AXWebArea
        // expose selections through AXSelectedTextMarkerRange.
        if let markerRange = copyAttribute(element, "AXSelectedTextMarkerRange"),
           let selected = stringForTextMarkerRange(element, markerRange),
           let clean = TextPolicy.acceptable(selected) {
            return .word(
                text: clean,
                context: nil,
                anchor: boundsForTextMarkerRange(element, markerRange)
            )
        }

        return nil
    }

    private static func isChromeControl(_ element: AXUIElement, point: NSPoint) -> Bool {
        let role = copyString(element, kAXRoleAttribute as String) ?? ""
        if nonTextChromeRoles.contains(role) { return true }
        if let subrole = copyString(element, kAXSubroleAttribute as String),
           subrole == (kAXCloseButtonSubrole as String)
            || subrole == (kAXMinimizeButtonSubrole as String)
            || subrole == (kAXZoomButtonSubrole as String)
            || subrole == (kAXFullScreenButtonSubrole as String) {
            return true
        }
        // Dragging a window title bar hits AXWindow near the top edge.
        if role == (kAXWindowRole as String), let frame = appKitFrame(of: element) {
            if point.y >= frame.maxY - 34 {
                return true
            }
        }
        return false
    }

    private static func elementAt(point: NSPoint, pid: pid_t) -> AXUIElement? {
        let axPt = axPoint(fromAppKit: point)
        if pid > 0, pid != getpid() {
            let app = AXUIElementCreateApplication(pid)
            var hit: AXUIElement?
            if AXUIElementCopyElementAtPosition(app, Float(axPt.x), Float(axPt.y), &hit) == .success, let hit {
                return hit
            }
        }
        let system = AXUIElementCreateSystemWide()
        var hit: AXUIElement?
        if AXUIElementCopyElementAtPosition(system, Float(axPt.x), Float(axPt.y), &hit) == .success, let hit {
            return hit
        }
        return nil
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
        guard let value = copyAttribute(root, attribute),
              CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    private static func copyAttribute(_ element: AXUIElement, _ attribute: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        return value
    }

    private static func isSecure(_ element: AXUIElement) -> Bool {
        copyString(element, kAXSubroleAttribute as String) == (kAXSecureTextFieldSubrole as String)
    }

    private static func copyString(_ element: AXUIElement, _ attribute: String) -> String? {
        copyAttribute(element, attribute) as? String
    }

    private static func copyRange(_ element: AXUIElement, _ attribute: String) -> CFRange? {
        guard let value = copyAttribute(element, attribute),
              CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var range = CFRange()
        guard AXValueGetValue(value as! AXValue, .cfRange, &range) else { return nil }
        return range
    }

    private static func appKitFrame(of element: AXUIElement) -> NSRect? {
        guard let posVal = copyAttribute(element, kAXPositionAttribute as String),
              let sizeVal = copyAttribute(element, kAXSizeAttribute as String),
              CFGetTypeID(posVal) == AXValueGetTypeID(),
              CFGetTypeID(sizeVal) == AXValueGetTypeID() else { return nil }
        var origin = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(posVal as! AXValue, .cgPoint, &origin),
              AXValueGetValue(sizeVal as! AXValue, .cgSize, &size),
              size.width > 0, size.height > 0 else { return nil }
        return appKitRect(fromAX: CGRect(origin: origin, size: size))
    }

    private static func stringForRange(_ element: AXUIElement, _ range: CFRange) -> String? {
        var wide = range
        guard let token = AXValueCreate(.cfRange, &wide) else { return nil }
        var value: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(element, kAXStringForRangeParameterizedAttribute as CFString, token, &value) == .success else { return nil }
        return value as? String
    }

    private static func stringForTextMarkerRange(_ element: AXUIElement, _ markerRange: CFTypeRef) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(element, "AXStringForTextMarkerRange" as CFString, markerRange, &value) == .success else { return nil }
        return value as? String
    }

    private static func markerAnchor(_ element: AXUIElement) -> NSPoint? {
        guard let markerRange = copyAttribute(element, "AXSelectedTextMarkerRange") else { return nil }
        return boundsForTextMarkerRange(element, markerRange)
    }

    private static func boundsForTextMarkerRange(_ element: AXUIElement, _ markerRange: CFTypeRef) -> NSPoint? {
        var value: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(element, "AXBoundsForTextMarkerRange" as CFString, markerRange, &value) == .success,
              let value,
              CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var rect = CGRect.zero
        guard AXValueGetValue(value as! AXValue, .cgRect, &rect) else { return nil }
        return validAnchor(fromAXRect: rect)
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
        return validAnchor(fromAXRect: rect)
    }

    private static func validAnchor(fromAXRect rect: CGRect) -> NSPoint? {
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

    static func axPoint(fromAppKit point: NSPoint) -> CGPoint {
        let primaryHeight = NSScreen.screens.first { $0.frame.origin == .zero }?.frame.height
            ?? NSScreen.screens.first?.frame.height
            ?? 0
        return CGPoint(x: point.x, y: primaryHeight - point.y)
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
