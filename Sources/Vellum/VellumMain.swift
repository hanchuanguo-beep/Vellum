import AppKit
import ApplicationServices
import SwiftUI

@MainActor
final class AppRuntime: ObservableObject {
    static let shared = AppRuntime()

    let model = SessionModel()
    let overlay: OverlayController
    let selection: SelectionService
    private var settingsWindow: NSWindow?
    private var started = false

    private init() {
        let overlay = OverlayController(model: model)
        self.overlay = overlay
        selection = SelectionService(model: model, overlay: overlay)
    }

    func startIfNeeded() {
        guard !started else { return }
        started = true
        selection.start()
        // Opening the app from Finder should show a real window. The menu bar
        // item remains available, while the workbench makes the app discoverable.
        showSettings()
        // Ask after the workbench is visible so the system prompt is not hidden
        // behind a newly activated window.
        if !AXIsProcessTrusted() {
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
        window.setContentSize(NSSize(width: 460, height: 560))
        window.center()
        window.isReleasedWhenClosed = false
        settingsWindow = window
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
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

    private var readyCommands: [CLICommand] {
        model.installedCommands.filter { $0.id != "custom" && $0.isInstalled }
    }

    private var missingCommandNames: String {
        model.installedCommands
            .filter { $0.id != "custom" && !$0.isInstalled }
            .map(\.name)
            .joined(separator: "、")
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Vellum")
                        .font(.system(size: 28, weight: .semibold, design: .serif))
                        .foregroundStyle(Ink.ink)
                    Text(AXIsProcessTrusted()
                         ? "选中文字后，旁边会出现翻译、解释和发音。"
                         : "还不能读取其他应用里的文字。")
                        .font(.system(size: 13))
                        .foregroundStyle(Ink.mute)
                        .fixedSize(horizontal: false, vertical: true)
                    if !AXIsProcessTrusted() {
                        QuietButton(title: "打开辅助功能", prominent: true) { openAccessibilitySettings() }
                    }
                }

                VStack(alignment: .leading, spacing: 8) {
                    Text("翻译成")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Ink.brass)
                    HStack(spacing: 8) {
                        ForEach(["中文", "English", "日本語"], id: \.self) { language in
                            choiceChip(language, selected: model.targetLanguage == language) {
                                model.setLanguage(language)
                            }
                        }
                        Spacer(minLength: 0)
                        Button(model.paused ? "继续划词" : "暂停划词") {
                            model.setPaused(!model.paused)
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Ink.ink)
                    }
                }

                VStack(alignment: .leading, spacing: 10) {
                    Text("谁来回答")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Ink.brass)
                    HStack(spacing: 8) {
                        choiceChip("DeepSeek", selected: !model.useCommand) { model.setUseCommand(false) }
                        choiceChip("本机命令", selected: model.useCommand) { model.setUseCommand(true) }
                    }
                    if model.useCommand {
                        commandList
                    } else {
                        apiFields
                    }
                }
            }
            .padding(.horizontal, 24)
            .padding(.top, 36)
            .padding(.bottom, 24)
            .frame(width: 460, alignment: .topLeading)
        }
        .background(Ink.paper)
        .environment(\.colorScheme, .light)
    }

    private var commandList: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(readyCommands) { item in
                commandRow(item)
            }
            if !missingCommandNames.isEmpty {
                Text(missingCommandNames + " 没有安装")
                    .font(.system(size: 12))
                    .foregroundStyle(Ink.mute)
            }
            if model.commandID == "custom" {
                TextField("命令的完整路径", text: $model.commandPath)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(Color.white.opacity(0.72), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .onSubmit { model.chooseCommand("custom") }
            } else {
                Button("使用其他命令") { model.chooseCommand("custom") }
                    .buttonStyle(.plain)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Ink.ink)
            }
            Text("每次只问这一句，不接着终端里的上一轮。命令自己负责登录。")
                .font(.system(size: 12))
                .foregroundStyle(Ink.mute)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                QuietButton(title: model.isTesting ? "正在问…" : "试一次", prominent: true) {
                    model.testConnection()
                }
                .disabled(model.isTesting)
                Button("重新查找") { model.refreshCommands() }
                    .buttonStyle(.plain)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Ink.ink)
                Spacer(minLength: 0)
            }
            if !model.testState.isEmpty {
                Text(model.testState)
                    .font(.system(size: 13))
                    .foregroundStyle(model.testState == "已连通" ? Ink.brass : (model.testState.hasPrefix("正在") ? Ink.mute : Ink.warn))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var apiFields: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(model.keyStatus)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(Ink.ink)
            paperField("接口地址", text: $model.endpoint)
            paperField("模型", text: $model.modelID)
            SecureField("自己的密钥，留空就用保险库", text: $model.typedKey)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(Color.white.opacity(0.72), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            Text("新密钥只留在这台 Mac 的钥匙串里。")
                .font(.system(size: 12))
                .foregroundStyle(Ink.mute)
            HStack(spacing: 8) {
                QuietButton(title: "保存", prominent: true) { model.saveSettings() }
                Button("改回保险库") { model.useVaultKey() }
                    .buttonStyle(.plain)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Ink.ink)
                QuietButton(title: model.isTesting ? "正在试…" : "试一次", prominent: false) {
                    model.testConnection()
                }
                .disabled(model.isTesting)
            }
            if !model.testState.isEmpty {
                Text(model.testState)
                    .font(.system(size: 13))
                    .foregroundStyle(model.testState == "已连通" || model.testState == "已保存" ? Ink.brass : (model.testState.hasPrefix("正在") ? Ink.mute : Ink.warn))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func commandRow(_ item: CLICommand) -> some View {
        let usable = item.isInstalled || item.id == "custom"
        let selected = model.commandID == item.id && usable
        return Button {
            guard usable else { return }
            model.chooseCommand(item.id)
        } label: {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.name)
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(usable ? Ink.ink : Ink.mute)
                    Text(rowDetail(item))
                        .font(.system(size: 11))
                        .foregroundStyle(Ink.mute)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer(minLength: 8)
                Text(selected ? "使用中" : (usable ? "可选" : "没有"))
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(selected ? Ink.brass : Ink.mute)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Color.white.opacity(selected ? 0.62 : 0.28), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(selected ? Ink.brass : Ink.line, lineWidth: selected ? 1.5 : 1)
            )
        }
        .buttonStyle(.plain)
        .disabled(!usable)
    }

    private func rowDetail(_ item: CLICommand) -> String {
        if item.id == "custom" { return "把提示交给你自己的程序" }
        if item.isInstalled, let path = item.path { return path }
        return "这台电脑上没有"
    }

    private func choiceChip(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(selected ? Color(red: 0.98, green: 0.96, blue: 0.92) : Ink.ink)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(selected ? Ink.brass : Color.black.opacity(0.045), in: Capsule())
        }
        .buttonStyle(.plain)
    }

    private func paperField(_ placeholder: String, text: Binding<String>) -> some View {
        TextField(placeholder, text: text)
            .textFieldStyle(.plain)
            .font(.system(size: 13))
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(Color.white.opacity(0.72), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}
