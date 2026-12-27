import AppKit
import ApplicationServices
import Combine
import SwiftUI

@MainActor
final class AppRuntime: ObservableObject {
    static let shared = AppRuntime()

    let model = SessionModel()
    let overlay: OverlayController
    let selection: SelectionService
    private var settingsWindow: NSWindow?
    private var started = false
    private var trustWatcher: Timer?

    private init() {
        let overlay = OverlayController(model: model)
        self.overlay = overlay
        selection = SelectionService(model: model, overlay: overlay)
    }

    func startIfNeeded() {
        guard !started else { return }
        started = true
        selection.start()
        model.prewarmIfNeeded()
        // Opening the app from Finder should show a real window. The menu bar
        // item remains available, while the workbench makes the app discoverable.
        showSettings()
        // Ask after the workbench is visible so the system prompt is not hidden
        // behind a newly activated window.
        if !AXIsProcessTrusted() {
            watchTrustTransition()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                promptAccessibility()
            }
        }
        if CommandLine.arguments.contains("--settings") {
            showSettings()
        }
        if CommandLine.arguments.contains("--preview") {
            let point = NSPoint(x: 520, y: 460)
            model.showBar(
                text: "向量数据库",
                context: "先用向量数据库找出与问题相关的文档，再把这些文档交给模型回答。",
                anchor: point
            )
        }
    }

    private func watchTrustTransition() {
        trustWatcher?.invalidate()
        trustWatcher = Timer.scheduledTimer(withTimeInterval: 0.75, repeats: true) { [weak self] timer in
            guard AXIsProcessTrusted() else { return }
            timer.invalidate()
            Task { @MainActor in
                self?.trustWatcher = nil
                self?.selection.restart()
            }
        }
    }

    func showSettings() {
        NSApp.activate(ignoringOtherApps: true)
        if let settingsWindow {
            settingsWindow.makeKeyAndOrderFront(nil)
            settingsWindow.orderFrontRegardless()
            return
        }
        let host = NSHostingController(rootView: SettingsView(model: model))
        let window = NSWindow(contentViewController: host)
        window.title = "Vellum"
        window.styleMask = [.titled, .closable, .miniaturizable, .fullSizeContentView]
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isMovableByWindowBackground = true
        window.backgroundColor = NSColor(calibratedRed: 0.973, green: 0.957, blue: 0.929, alpha: 1)
        window.setContentSize(NSSize(width: 480, height: 520))
        window.center()
        window.isReleasedWhenClosed = false
        settingsWindow = window
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationWillFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        Task { @MainActor in
            AppRuntime.shared.startIfNeeded()
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        Task { @MainActor in AppRuntime.shared.showSettings() }
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        AntigravityACP.shared.shutdown()
    }
}

@main
struct VellumApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate

    var body: some Scene {
        MenuBarExtra("Vellum", systemImage: "text.quote") {
            MenuContent()
        }
        .menuBarExtraStyle(.menu)
    }
}

struct MenuContent: View {
    @ObservedObject private var model = AppRuntime.shared.model

    var body: some View {
        Text("Vellum")
        Button("读取选区") { AppRuntime.shared.selection.captureNow() }
        Button(model.paused ? "继续划词" : "暂停划词") { model.togglePaused() }
        Button("设置…") { AppRuntime.shared.showSettings() }
        Button(AXIsProcessTrusted() ? "辅助功能已允许" : "打开辅助功能设置…") { openAccessibilitySettings() }
        Divider()
        Button("退出") { NSApp.terminate(nil) }
    }
}

struct SettingsView: View {
    @ObservedObject var model: SessionModel
    @State private var accessibilityTrusted = AXIsProcessTrusted()
    private let accessibilityRefresh = Timer.publish(every: 0.5, on: .main, in: .common).autoconnect()
    private let languages = ["中文", "English", "日本語"]
    private let speeds = [("low", "最快"), ("medium", "均衡"), ("high", "更深")]

    private var readyCommands: [CLICommand] {
        model.installedCommands.filter { $0.id != "custom" && $0.isInstalled }
    }

    private var activeCommand: CLICommand? {
        model.installedCommands.first { $0.id == model.commandID }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                header
                languageRow
                commandSection
                if let activeCommand, !activeCommand.familyTitles.isEmpty {
                    modelSection(activeCommand)
                    speedSection
                }
                testRow
            }
            .padding(.horizontal, 26)
            .padding(.top, 28)
            .padding(.bottom, 24)
            .frame(width: 480, alignment: .topLeading)
        }
        .background(Ink.paper)
        .environment(\.colorScheme, .light)
        .onReceive(accessibilityRefresh) { _ in
            let trusted = AXIsProcessTrusted()
            if trusted != accessibilityTrusted { accessibilityTrusted = trusted }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text("Vellum")
                    .font(.system(size: 32, weight: .semibold, design: .serif))
                    .foregroundStyle(Ink.ink)
                Spacer()
                Text(accessibilityTrusted ? "可用" : "需要权限")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(accessibilityTrusted ? Ink.brass : Ink.warn)
            }
            if !accessibilityTrusted {
                QuietButton(title: "打开辅助功能", prominent: true) { openAccessibilitySettings() }
            }
        }
    }

    private var languageRow: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                sectionTitle("翻译")
                Spacer()
                Chip(title: model.paused ? "继续" : "暂停", selected: model.paused) {
                    model.togglePaused()
                }
            }
            FlowLayout(spacing: 8) {
                ForEach(languages, id: \.self) { language in
                    Chip(title: language, selected: model.targetLanguage == language) {
                        model.setLanguage(language)
                    }
                }
            }
        }
    }

    private var commandSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                sectionTitle("AI 解释")
                Spacer()
                Button("重新查找") { model.refreshCommands() }
                    .buttonStyle(.plain)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Ink.ink)
            }
            if readyCommands.isEmpty {
                Text("还没有找到命令。")
                    .font(.system(size: 14))
                    .foregroundStyle(Ink.ink)
            }
            FlowLayout(spacing: 8) {
                ForEach(readyCommands) { item in
                    Chip(title: item.name, selected: model.commandID == item.id) {
                        model.chooseCommand(item.id)
                    }
                }
                Chip(title: "其他", selected: model.commandID == "custom") {
                    model.chooseCommand("custom")
                }
            }
            if model.commandID == "custom" {
                TextField("命令路径", text: Binding(
                    get: { model.commandPath },
                    set: { model.setCommandPath($0) }
                ))
                .textFieldStyle(.plain)
                .font(.system(size: 14))
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(Color.white.opacity(0.78), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
        }
    }

    private func modelSection(_ command: CLICommand) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionTitle("模型")
            FlowLayout(spacing: 8) {
                ForEach(command.familyTitles, id: \.self) { title in
                    Chip(title: title, selected: command.option(for: model.modelID)?.title == title) {
                        model.applyModel(title: title)
                    }
                }
            }
        }
    }

    private var speedSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionTitle("速度")
            FlowLayout(spacing: 8) {
                ForEach(speeds, id: \.0) { speed in
                    Chip(title: speed.1, selected: currentEffort == speed.0) {
                        model.applySpeed(speed.0)
                    }
                }
            }
        }
    }

    private var currentEffort: String {
        if let command = activeCommand, command.effortInSlug {
            return command.option(for: model.modelID)?.effort ?? model.effort
        }
        return model.effort
    }

    private var testRow: some View {
        HStack(spacing: 12) {
            QuietButton(title: model.isTesting ? "正在试…" : "试一次", prominent: true) {
                model.testConnection()
            }
            .disabled(model.isTesting)
            if !model.isTesting, !model.testState.isEmpty {
                Text(model.testState)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(model.testState == "已连通" ? Ink.brass : Ink.mute)
                    .lineLimit(2)
            }
        }
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(Ink.brass)
    }
}

private struct Chip: View {
    let title: String
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(selected ? Color(red: 0.98, green: 0.96, blue: 0.92) : Ink.ink)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(selected ? Ink.brass : Color.white.opacity(0.78), in: Capsule())
                .overlay(Capsule().stroke(selected ? Color.clear : Ink.line, lineWidth: 1))
        }
        .buttonStyle(.plain)
    }
}

private struct FlowLayout: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 428
        let rows = rows(for: subviews, width: width)
        let height = rows.map(\.height).reduce(0, +) + spacing * CGFloat(max(rows.count - 1, 0))
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let rows = rows(for: subviews, width: bounds.width)
        var y = bounds.minY
        var index = 0
        for row in rows {
            var x = bounds.minX
            for size in row.sizes {
                subviews[index].place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
                x += size.width + spacing
                index += 1
            }
            y += row.height + spacing
        }
    }

    private func rows(for subviews: Subviews, width: CGFloat) -> [(sizes: [CGSize], height: CGFloat)] {
        var rows: [(sizes: [CGSize], height: CGFloat)] = []
        var current: [CGSize] = []
        var rowWidth: CGFloat = 0
        var rowHeight: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            let next = rowWidth == 0 ? size.width : rowWidth + spacing + size.width
            if !current.isEmpty, next > width {
                rows.append((current, rowHeight))
                current = [size]
                rowWidth = size.width
                rowHeight = size.height
            } else {
                current.append(size)
                rowWidth = next
                rowHeight = max(rowHeight, size.height)
            }
        }
        if !current.isEmpty { rows.append((current, rowHeight)) }
        return rows
    }
}
