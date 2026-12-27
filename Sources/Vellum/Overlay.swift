import AppKit
import SwiftUI

enum OverlayMetrics {
    static func size(for phase: SessionModel.Phase) -> NSSize {
        switch phase {
        case .idle: return NSSize(width: 1, height: 1)
        case .bar: return NSSize(width: 348, height: 52)
        case .card: return NSSize(width: 420, height: 332)
        case .permission: return NSSize(width: 340, height: 176)
        case .notice: return NSSize(width: 280, height: 64)
        }
    }
}

enum Ink {
    static let paper = Color(red: 0.973, green: 0.957, blue: 0.929)
    static let ink = Color(red: 0.114, green: 0.098, blue: 0.078)
    static let mute = Color(red: 0.435, green: 0.392, blue: 0.333)
    static let brass = Color(red: 0.545, green: 0.396, blue: 0.204)
    static let line = Color(red: 0.855, green: 0.816, blue: 0.745)
    static let warn = Color(red: 0.545, green: 0.227, blue: 0.157)
}

final class ClickThroughHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

final class KeyPanel: NSPanel {
    var shouldActivateOnClick = false
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .leftMouseDown {
            // When clicking the lower input area of the answer card, activate the app
            // so Chinese/Japanese IME and standard editing shortcuts work reliably.
            if shouldActivateOnClick, event.locationInWindow.y < 64 {
                NSApp.activate(ignoringOtherApps: true)
            }
            if !isKeyWindow {
                makeKey()
            }
        }
        super.sendEvent(event)
    }
}

@MainActor
final class OverlayController {
    let model: SessionModel
    private var panel: KeyPanel?
    private var host: ClickThroughHostingView<OverlayRoot>?
    private var lastPhase: SessionModel.Phase = .idle

    init(model: SessionModel) {
        self.model = model
        model.onPresent = { [weak self] in self?.sync() }
    }

    var isKey: Bool { panel?.isKeyWindow == true }

    func contains(_ point: NSPoint) -> Bool {
        guard let panel, panel.isVisible else { return false }
        return panel.frame.contains(point)
    }

    private func sync() {
        if model.phase == .idle {
            lastPhase = .idle
            panel?.orderOut(nil)
            return
        }
        let panel = ensurePanel()
        if host == nil {
            let host = ClickThroughHostingView(rootView: OverlayRoot(model: model))
            host.translatesAutoresizingMaskIntoConstraints = false
            panel.contentView = host
            self.host = host
        }
        let phaseChanged = lastPhase != model.phase
        let isCard = model.phase == .card
        panel.shouldActivateOnClick = isCard
        panel.isMovable = isCard
        panel.isMovableByWindowBackground = isCard
        let size = OverlayMetrics.size(for: model.phase)
        panel.setContentSize(size)
        if phaseChanged || !isCard {
            place(panel, size: size, anchor: model.anchor)
        }
        lastPhase = model.phase
        panel.orderFrontRegardless()
    }

    private func ensurePanel() -> KeyPanel {
        if let panel { return panel }
        let panel = KeyPanel(
            contentRect: NSRect(x: 0, y: 0, width: 348, height: 52),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isFloatingPanel = true
        panel.level = .popUpMenu
        panel.hidesOnDeactivate = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isMovable = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.isExcludedFromWindowsMenu = true
        self.panel = panel
        return panel
    }

    private func place(_ panel: NSPanel, size: NSSize, anchor: NSPoint) {
        let screen = NSScreen.screens.first { $0.frame.contains(anchor) } ?? NSScreen.main
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
        var x = anchor.x - size.width / 2
        var y = anchor.y + 10
        if y + size.height > visible.maxY - 6 {
            y = anchor.y - size.height - 18
        }
        x = min(max(x, visible.minX + 8), visible.maxX - size.width - 8)
        y = min(max(y, visible.minY + 8), visible.maxY - size.height - 8)
        panel.setFrameOrigin(NSPoint(x: x, y: y))
    }
}

struct OverlayRoot: View {
    @ObservedObject var model: SessionModel

    var body: some View {
        Group {
            switch model.phase {
            case .idle:
                Color.clear
            case .bar:
                BarView(model: model)
            case .card:
                CardView(model: model)
            case .permission:
                PermissionCard()
            case .notice:
                NoticeCard(text: model.notice)
            }
        }
        .environment(\.colorScheme, .light)
    }
}

struct BarView: View {
    @ObservedObject var model: SessionModel

    var body: some View {
        HStack(spacing: 8) {
            Text(model.selectedText)
                .font(.system(size: 13, design: .serif))
                .italic()
                .foregroundStyle(Ink.ink.opacity(0.86))
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: 132, alignment: .leading)
            Rectangle().fill(Ink.line).frame(width: 1, height: 16)
            QuietButton(title: "翻译") { model.choose(.translate) }
            QuietButton(title: "解释") { model.choose(.explain) }
            QuietButton(title: "发音") { model.choose(.speak) }
        }
        .padding(.leading, 14)
        .padding(.trailing, 8)
        .frame(width: 348, height: 52)
        .paperCard(radius: 16)
    }
}

struct CardView: View {
    @ObservedObject var model: SessionModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text(model.activeAction == .translate ? "翻译" : "解释")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Ink.brass)
                Spacer()
                if model.isLoading {
                    QuietButton(title: "停止") { model.stop() }
                } else {
                    if model.errorText != nil {
                        QuietButton(title: "重试") { model.retry() }
                    }
                    if model.activeAction == .translate {
                        QuietButton(title: "解释") { model.choose(.explain) }
                    } else {
                        QuietButton(title: "翻译") { model.choose(.translate) }
                    }
                }
                QuietButton(title: "发音") { model.choose(.speak) }
                QuietButton(title: "关闭") { model.dismiss() }
            }
            Text(model.selectedText)
                .font(.system(size: 15, weight: .medium, design: .serif))
                .foregroundStyle(Ink.mute)
                .lineLimit(1)
                .truncationMode(.tail)
                .padding(.top, 8)
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        if model.answer.isEmpty && model.isLoading && model.turns.isEmpty {
                            Text(model.activeAction == .translate ? "正在翻译…" : "正在解释…")
                                .font(.system(size: 16, design: .serif))
                                .foregroundStyle(Ink.mute)
                        } else {
                            Text(model.answer)
                                .font(.system(size: 16, design: .serif))
                                .foregroundStyle(Ink.ink)
                                .lineSpacing(5)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .textSelection(.enabled)
                        }
                        ForEach(model.turns) { turn in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(turn.question)
                                    .font(.system(size: 13, weight: .medium))
                                    .foregroundStyle(Ink.mute)
                                Text(turn.answer.isEmpty && model.isLoading ? "正在思考…" : turn.answer)
                                    .font(.system(size: 16, design: .serif))
                                    .foregroundStyle(Ink.ink)
                                    .lineSpacing(4)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .textSelection(.enabled)
                            }
                        }
                        if let error = model.errorText {
                            Text(error)
                                .font(.system(size: 13))
                                .foregroundStyle(Ink.warn)
                        }
                        Color.clear.frame(height: 1).id("card-bottom")
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 10)
                }
                .frame(height: 184)
                .onChange(of: model.turns.count) { _ in
                    withAnimation(.easeOut(duration: 0.18)) {
                        proxy.scrollTo("card-bottom", anchor: .bottom)
                    }
                }
                .onChange(of: model.turns.last?.answer ?? "") { _ in
                    proxy.scrollTo("card-bottom", anchor: .bottom)
                }
            }
            Rectangle().fill(Ink.line).frame(height: 1).padding(.bottom, 10)
            HStack(spacing: 8) {
                TextField("接着问这句", text: $model.draft)
                    .textFieldStyle(.plain)
                    .font(.system(size: 14))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(Color.white.opacity(0.7), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .onSubmit { model.ask() }
                Button { model.ask() } label: {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(Color(red: 0.98, green: 0.96, blue: 0.92))
                        .frame(width: 28, height: 28)
                        .background(Ink.brass, in: Circle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(16)
        .frame(width: 420, height: 332, alignment: .topLeading)
        .paperCard(radius: 18)
    }
}

struct PermissionCard: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("允许读取选中的文字")
                .font(.system(size: 16, weight: .semibold, design: .serif))
                .foregroundStyle(Ink.ink)
            Text("在系统设置的辅助功能里打开 Vellum，选中文字后这里才会出现。")
                .font(.system(size: 13))
                .foregroundStyle(Ink.mute)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                QuietButton(title: "打开系统设置", prominent: true) { openAccessibilitySettings() }
                QuietButton(title: "关闭") { AppRuntime.shared.model.dismiss() }
            }
        }
        .padding(16)
        .frame(width: 340, height: 176, alignment: .topLeading)
        .paperCard(radius: 16)
    }
}

struct NoticeCard: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.system(size: 13, design: .serif))
            .foregroundStyle(Ink.ink)
            .frame(width: 280, height: 64)
            .paperCard(radius: 14)
    }
}

struct QuietButton: View {
    let title: String
    var prominent = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(prominent ? Color(red: 0.98, green: 0.96, blue: 0.92) : Ink.ink)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(prominent ? Ink.brass : Color.black.opacity(0.045), in: Capsule())
        }
        .buttonStyle(.plain)
    }
}

private struct PaperCard: ViewModifier {
    let radius: CGFloat
    func body(content: Content) -> some View {
        content
            .background(Ink.paper, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).stroke(Ink.line, lineWidth: 1))
    }
}

extension View {
    func paperCard(radius: CGFloat) -> some View { modifier(PaperCard(radius: radius)) }
}
