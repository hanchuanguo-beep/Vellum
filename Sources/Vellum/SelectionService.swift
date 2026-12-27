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
    private var downPID: pid_t = 0
    private var lastForeignPID: pid_t = 0
    private var insidePanel = false
    private var didOfferPermission = false

    init(model: SessionModel, overlay: OverlayController) {
        self.model = model
        self.overlay = overlay
    }

    func start() {
        guard globalMouse == nil else { return }
        globalMouse = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp, .rightMouseDown]) { [weak self] event in
            let type = event.type
            let clickCount = event.clickCount
            let point = NSEvent.mouseLocation
            let front = NSWorkspace.shared.frontmostApplication?.processIdentifier ?? 0
            Task { @MainActor in
                self?.rememberForeign(front)
                self?.handle(type: type, clickCount: clickCount, point: point)
            }
        }
        localMouse = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp, .rightMouseDown]) { [weak self] event in
            let type = event.type
            let clickCount = event.clickCount
            let point = NSEvent.mouseLocation
            let front = NSWorkspace.shared.frontmostApplication?.processIdentifier ?? 0
            Task { @MainActor in
                self?.rememberForeign(front)
                self?.handle(type: type, clickCount: clickCount, point: point)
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

    func captureNow() {
        guard !model.paused else { return }
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier ?? 0
        rememberForeign(front)
        let source = front != 0 && front != getpid() ? front : lastForeignPID
        generation += 1
        resolve(.hotkey, point: NSEvent.mouseLocation, sourcePID: source, token: generation)
    }

    private func rememberForeign(_ pid: pid_t) {
        if pid != 0, pid != getpid() {
            lastForeignPID = pid
        }
    }

    private func handle(type: NSEvent.EventType, clickCount: Int, point: NSPoint) {
        if type == .rightMouseDown {
            if !overlay.contains(point), model.phase == .bar {
                model.dismiss()
            }
            return
        }
        if type == .leftMouseDown {
            downPoint = point
            downPID = NSWorkspace.shared.frontmostApplication?.processIdentifier ?? 0
            if overlay.contains(point) {
                insidePanel = true
                return
            }
            insidePanel = false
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
        if insidePanel {
            insidePanel = false
            return
        }
        guard !model.paused else { return }
        let dragged = hypot(point.x - downPoint.x, point.y - downPoint.y) > 6
        if clickCount >= 2 {
            schedule(.doubleClick, delay: 0.09)
        } else if dragged {
            schedule(.drag, delay: 0.06)
        }
    }

    private func handleKey(type: NSEvent.EventType, keyCode: UInt16, flags: NSEvent.ModifierFlags, characters: String?, frontPID: pid_t) {
        let previous = lastForeignPID
        rememberForeign(frontPID)
        if type == .keyDown,
           flags.contains(.command), flags.contains(.shift),
           characters?.lowercased() == "l" {
            guard !model.paused else { return }
            let source = frontPID != 0 && frontPID != getpid() ? frontPID : previous
            generation += 1
            resolve(.hotkey, point: NSEvent.mouseLocation, sourcePID: source, fallbackPID: previous, token: generation)
            return
        }
        if type == .keyDown, keyCode == 53 {
            if overlay.isKey || model.phase == .bar || model.phase == .notice || model.phase == .permission {
                model.dismiss()
            }
            return
        }
        guard type == .keyUp, !overlay.isKey else { return }
        let arrows: Set<UInt16> = [123, 124, 125, 126]
        let shiftKeys: Set<UInt16> = [56, 60]
        let shiftSelection = flags.contains(.shift) && arrows.contains(keyCode)
        let releasedShift = shiftKeys.contains(keyCode)
        guard shiftSelection || releasedShift else { return }
        guard !model.paused else { return }
        schedule(.keyboard, delay: 0.08)
    }

    private func schedule(_ gesture: SelectionGesture, delay: TimeInterval) {
        generation += 1
        let token = generation
        let point = NSEvent.mouseLocation
        let sourcePID = downPID == 0 ? (NSWorkspace.shared.frontmostApplication?.processIdentifier ?? 0) : downPID
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, self.generation == token else { return }
            self.resolve(gesture, point: point, sourcePID: sourcePID, token: token)
        }
    }

    private func resolve(_ gesture: SelectionGesture, point: NSPoint, sourcePID: pid_t, fallbackPID: pid_t = 0, token: Int) {
        guard generation == token else { return }
        // Read first. The trust flag stays false while the system prompt is on screen,
        // even after the Accessibility switch is already on.
        // The hotkey can move focus before this runs, so try the app that was in front
        // a moment earlier when the current one has no selection.
        var reading = SelectionReader.read(from: sourcePID)
        if case .word = reading {
        } else if fallbackPID != 0, fallbackPID != sourcePID, fallbackPID != getpid() {
            let earlier = SelectionReader.read(from: fallbackPID)
            if case .word = earlier { reading = earlier }
        }
        switch reading {
        case .ours, .secure:
            return
        case .word(let text, let context, let anchor):
            model.showBar(text: text, context: context, anchor: anchor ?? point)
        case .none(let rangeLength):
            let trusted = AXIsProcessTrusted()
            let unchanged = sourcePID == 0 || sourcePID == (NSWorkspace.shared.frontmostApplication?.processIdentifier ?? sourcePID)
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
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier ?? 0
        guard sourcePID == 0 || sourcePID == front else { return }
        let pasteboard = NSPasteboard.general
        let before = pasteboard.changeCount
        let archive = PasteboardArchive.capture(pasteboard)
        guard postCopy() else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.16) { [weak self] in
            guard let self else { return }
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
            self.model.showBar(text: text, context: nil, anchor: point)
        }
    }

    private func postCopy() -> Bool {
        guard let source = CGEventSource(stateID: .combinedSessionState),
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
