import AppKit
import ApplicationServices
import Foundation

@MainActor
final class SelectionService {
    private let model: SessionModel
    private let overlay: OverlayController
    private var globalMouse: Any?
    private var localMouse: Any?
    private var globalKey: Any?
    private var localKey: Any?
    private var generation = 0
    private var downPoint = NSPoint.zero
    private var lastForeignPID: pid_t = 0
    private var insideOwnWindow = false
    private var didOfferPermission = false

    /// Apps where dragging a mouse box selects files/icons rather than text.
    /// Hotkey capture still works, and AX reads text fields (e.g. Finder rename).
    private static let skipAutoCopyBundleIDs: Set<String> = [
        "com.apple.finder",
        "com.apple.dock"
    ]

    init(model: SessionModel, overlay: OverlayController) {
        self.model = model
        self.overlay = overlay
    }

    func start() {
        guard globalMouse == nil else { return }
        globalMouse = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp, .rightMouseDown]) { [weak self] event in
            let type = event.type
            let clickCount = event.clickCount
            let flags = event.modifierFlags
            let point = NSEvent.mouseLocation
            let front = NSWorkspace.shared.frontmostApplication?.processIdentifier ?? 0
            Task { @MainActor in
                self?.rememberForeign(front)
                self?.handle(type: type, clickCount: clickCount, flags: flags, point: point, isLocal: false)
            }
        }
        localMouse = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp, .rightMouseDown]) { [weak self] event in
            let type = event.type
            let clickCount = event.clickCount
            let flags = event.modifierFlags
            let point = NSEvent.mouseLocation
            let front = NSWorkspace.shared.frontmostApplication?.processIdentifier ?? 0
            Task { @MainActor in
                self?.rememberForeign(front)
                self?.handle(type: type, clickCount: clickCount, flags: flags, point: point, isLocal: true)
            }
            return event
        }
        globalKey = NSEvent.addGlobalMonitorForEvents(matching: [.keyDown, .keyUp]) { [weak self] event in
            let type = event.type
            let keyCode = event.keyCode
            let flags = event.modifierFlags
            let characters = event.charactersIgnoringModifiers
            let front = NSWorkspace.shared.frontmostApplication?.processIdentifier ?? 0
            Task { @MainActor in
                self?.handleKey(type: type, keyCode: keyCode, flags: flags, characters: characters, frontPID: front)
            }
        }
        localKey = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { [weak self] event in
            let type = event.type
            let keyCode = event.keyCode
            let flags = event.modifierFlags
            let characters = event.charactersIgnoringModifiers
            let front = NSWorkspace.shared.frontmostApplication?.processIdentifier ?? 0
            Task { @MainActor in
                self?.handleKey(type: type, keyCode: keyCode, flags: flags, characters: characters, frontPID: front)
            }
            return event
        }
    }

    func restart() {
        if let m = globalMouse { NSEvent.removeMonitor(m) }
        if let m = localMouse { NSEvent.removeMonitor(m) }
        if let m = globalKey { NSEvent.removeMonitor(m) }
        if let m = localKey { NSEvent.removeMonitor(m) }
        globalMouse = nil
        localMouse = nil
        globalKey = nil
        localKey = nil
        start()
    }

    func captureNow() {
        guard !model.paused else { return }
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier ?? 0
        rememberForeign(front)
        let source = front != 0 && front != getpid() ? front : lastForeignPID
        generation += 1
        resolve(.hotkey, point: NSEvent.mouseLocation, downPoint: nil, sourcePID: source, fallbackPID: lastForeignPID, token: generation)
    }

    private func rememberForeign(_ pid: pid_t) {
        if pid != 0, pid != getpid() {
            lastForeignPID = pid
        }
    }

    private func isPointInOwnWindow(_ point: NSPoint) -> Bool {
        if overlay.contains(point) { return true }
        return NSApp.windows.contains { $0.isVisible && $0.frame.contains(point) }
    }

    private func handle(type: NSEvent.EventType, clickCount: Int, flags: NSEvent.ModifierFlags, point: NSPoint, isLocal: Bool) {
        if type == .rightMouseDown {
            if !overlay.contains(point), model.phase == .bar {
                model.dismiss()
            }
            return
        }
        if type == .leftMouseDown {
            downPoint = point
            if isLocal || isPointInOwnWindow(point) {
                insideOwnWindow = true
                // Clicking inside Settings while only the toolbar is open can dismiss the toolbar.
                if !overlay.contains(point), model.phase == .bar || model.phase == .permission || model.phase == .notice {
                    model.dismiss()
                }
                return
            }
            insideOwnWindow = false
            generation += 1
            // Keep the answer card open while the reader clicks elsewhere.
            // Only the compact toolbar and transient notices should dismiss
            // automatically. The card has an explicit close button and Escape.
            if model.phase == .bar || model.phase == .permission || model.phase == .notice {
                model.dismiss()
            }
            return
        }
        guard type == .leftMouseUp else { return }
        if insideOwnWindow || isLocal {
            insideOwnWindow = false
            return
        }
        guard !model.paused else { return }
        // Use the active app at mouseUp, not mouseDown: clicking & dragging in a previously
        // unfocused window activates it between mouseDown and mouseUp.
        let upPID = NSWorkspace.shared.frontmostApplication?.processIdentifier ?? 0
        guard upPID != getpid() else { return }
        rememberForeign(upPID)

        let dragged = hypot(point.x - downPoint.x, point.y - downPoint.y) > 6
        if clickCount >= 2 {
            schedule(.doubleClick, delay: 0.10, sourcePID: upPID, upPoint: point, downPoint: downPoint)
        } else if dragged || flags.contains(.shift) {
            schedule(.drag, delay: 0.08, sourcePID: upPID, upPoint: point, downPoint: downPoint)
        }
    }

    private func handleKey(type: NSEvent.EventType, keyCode: UInt16, flags: NSEvent.ModifierFlags, characters: String?, frontPID: pid_t) {
        let previous = lastForeignPID
        rememberForeign(frontPID)
        let isHotkeyL = (keyCode == 37 || characters?.lowercased() == "l")
        if type == .keyDown,
           flags.contains(.command), flags.contains(.shift),
           !flags.contains(.option), !flags.contains(.control),
           isHotkeyL {
            guard !model.paused else { return }
            let source = frontPID != 0 && frontPID != getpid() ? frontPID : previous
            generation += 1
            resolve(.hotkey, point: NSEvent.mouseLocation, downPoint: nil, sourcePID: source, fallbackPID: previous, token: generation)
            return
        }
        if type == .keyDown, keyCode == 53 {
            if overlay.isKey || model.phase == .bar || model.phase == .notice || model.phase == .permission {
                model.dismiss()
            }
            return
        }
        guard type == .keyUp, !overlay.isKey else { return }
        guard frontPID != getpid() else { return }
        let arrows: Set<UInt16> = [123, 124, 125, 126]
        let shiftKeys: Set<UInt16> = [56, 60]
        let shiftSelection = flags.contains(.shift) && arrows.contains(keyCode)
        let releasedShift = shiftKeys.contains(keyCode)
        guard shiftSelection || releasedShift else { return }
        guard !model.paused else { return }
        schedule(.keyboard, delay: 0.08, sourcePID: frontPID, upPoint: NSEvent.mouseLocation, downPoint: nil)
    }

    private func schedule(_ gesture: SelectionGesture, delay: TimeInterval, sourcePID: pid_t, upPoint: NSPoint, downPoint: NSPoint?) {
        generation += 1
        let token = generation
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, self.generation == token else { return }
            let effectivePID = sourcePID != 0 ? sourcePID : (NSWorkspace.shared.frontmostApplication?.processIdentifier ?? 0)
            self.resolve(gesture, point: upPoint, downPoint: downPoint, sourcePID: effectivePID, token: token)
        }
    }

    private func resolve(_ gesture: SelectionGesture, point: NSPoint, downPoint: NSPoint?, sourcePID: pid_t, fallbackPID: pid_t = 0, token: Int) {
        guard generation == token else { return }
        if sourcePID == getpid() { return }

        // Read first. The trust flag stays false while the system prompt is on screen,
        // even after the Accessibility switch is already on.
        // The hotkey can move focus before this runs, so try the app that was in front
        // a moment earlier when the current one has no selection.
        let interactionPoint: NSPoint? = (gesture == .drag || gesture == .doubleClick) ? point : nil
        var reading = SelectionReader.read(from: sourcePID, at: interactionPoint, downPoint: downPoint)
        if case .word = reading {
        } else if fallbackPID != 0, fallbackPID != sourcePID, fallbackPID != getpid() {
            let earlier = SelectionReader.read(from: fallbackPID, at: nil, downPoint: nil)
            if case .word = earlier { reading = earlier }
        }

        switch reading {
        case .ours, .secure, .ignored:
            return
        case .word(let text, let context, let anchor):
            // Add a small upward offset when falling back to raw mouse location so the
            // toolbar sits cleanly above the selected line rather than overlapping it.
            let targetAnchor = anchor ?? NSPoint(x: point.x, y: point.y + 10)
            model.showBar(text: text, context: context, anchor: targetAnchor)
        case .none(let rangeLength):
            let trusted = AXIsProcessTrusted()
            let currentFront = NSWorkspace.shared.frontmostApplication
            let frontPID = currentFront?.processIdentifier ?? 0
            let unchanged = sourcePID == 0 || sourcePID == frontPID
            if gesture != .hotkey,
               let bundleID = currentFront?.bundleIdentifier?.lowercased(),
               Self.skipAutoCopyBundleIDs.contains(bundleID) {
                return
            }
            guard TextPolicy.shouldCopyFallback(
                gesture: gesture,
                axText: nil,
                rangeLength: rangeLength,
                secure: false,
                sourceUnchanged: unchanged,
                trusted: trusted
            ) else {
                if !trusted {
                    offerPermission(at: point, gesture: gesture)
                } else if gesture == .hotkey {
                    model.showNotice("没有读到选中的文字", at: point)
                }
                return
            }
            beginCopy(token: token, point: point, sourcePID: sourcePID, gesture: gesture)
        }
    }

    private func offerPermission(at point: NSPoint, gesture: SelectionGesture) {
        guard gesture != .keyboard else { return }
        guard !didOfferPermission else { return }
        didOfferPermission = true
        model.showPermission(at: point)
    }

    private func beginCopy(token: Int, point: NSPoint, sourcePID: pid_t, gesture: SelectionGesture) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            // When triggered from Cmd+Shift+L or Shift+Click, briefly wait for Shift
            // to release so target apps (Chrome, Electron, VS Code) never receive Cmd+Shift+C.
            if gesture == .hotkey || CGEventSource.flagsState(.hidSystemState).contains(.maskShift) {
                let deadline = Date().addingTimeInterval(0.28)
                while Date() < deadline {
                    guard self.generation == token else { return }
                    let flags = CGEventSource.flagsState(.hidSystemState)
                    if !flags.contains(.maskShift) && !flags.contains(.maskAlternate) && !flags.contains(.maskControl) {
                        break
                    }
                    try? await Task.sleep(for: .milliseconds(20))
                }
            }
            guard self.generation == token else { return }
            let front = NSWorkspace.shared.frontmostApplication?.processIdentifier ?? 0
            guard front != getpid(), (sourcePID == 0 || sourcePID == front) else { return }

            let pasteboard = NSPasteboard.general
            let before = pasteboard.changeCount
            let archive = PasteboardArchive.capture(pasteboard)
            guard self.postCopy() else { return }

            // Poll quickly so fast apps return in ~30ms while busy Electron apps still
            // have up to 300ms to populate the clipboard.
            var changed = false
            let pollDeadline = Date().addingTimeInterval(0.30)
            while Date() < pollDeadline {
                try? await Task.sleep(for: .milliseconds(20))
                if pasteboard.changeCount != before {
                    changed = true
                    break
                }
            }
            if changed {
                // Brief settle for apps that write multiple pasteboard representations.
                try? await Task.sleep(for: .milliseconds(15))
            }
            let after = pasteboard.changeCount
            let copied = pasteboard.string(forType: .string)
            if TextPolicy.shouldRestoreClipboard(changeBefore: before, changeAfter: after), pasteboard.changeCount == after {
                archive.restore(pasteboard)
            }
            guard self.generation == token else { return }
            guard let text = TextPolicy.interpretCopy(changeBefore: before, changeAfter: after, copied: copied) else {
                if gesture == .hotkey {
                    self.model.showNotice("没有读到选中的文字", at: point)
                }
                return
            }
            self.model.showBar(text: text, context: nil, anchor: NSPoint(x: point.x, y: point.y + 10))
        }
    }

    private func postCopy() -> Bool {
        // Use .privateState so synthetic Cmd+C is not polluted by physically held modifiers.
        guard let source = CGEventSource(stateID: .privateState),
              let down = CGEvent(keyboardEventSource: source, virtualKey: 8, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: 8, keyDown: false) else { return false }
        down.flags = .maskCommand
        up.flags = .maskCommand
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
        return true
    }
}

func promptAccessibility() {
    let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
    _ = AXIsProcessTrustedWithOptions(options)
}

func openAccessibilitySettings() {
    let candidates = [
        "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_Accessibility",
        "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
    ]
    for raw in candidates {
        if let url = URL(string: raw), NSWorkspace.shared.open(url) { return }
    }
}
