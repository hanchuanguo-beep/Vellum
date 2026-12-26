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
            return
        }
        let host = NSHostingController(rootView: SettingsView(model: model))
        let window = NSWindow(contentViewController: host)
        window.title = "Vellum"
        window.styleMask = [.titled, .closable, .miniaturizable]
        window.setContentSize(NSSize(width: 560, height: 640))
        window.center()
        window.isReleasedWhenClosed = false
        settingsWindow = window
        window.makeKeyAndOrderFront(nil)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        Task { @MainActor in
            AppRuntime.shared.startIfNeeded()
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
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

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Vellum")
                        .font(.system(size: 28, weight: .semibold, design: .serif))
                    Text("选中文字后，在原地翻译、解释或听读音。")
                        .foregroundStyle(.secondary)
                }
                GroupBox("使用") {
                    VStack(alignment: .leading, spacing: 12) {
                        Picker("翻译成", selection: $model.targetLanguage) {
                            Text("中文").tag("中文")
                            Text("English").tag("English")
                            Text("日本語").tag("日本語")
                        }
                        Toggle("暂停划词", isOn: $model.paused)
                        Text(AXIsProcessTrusted() ? "辅助功能已允许。" : "还不能读取其他应用里选中的文字。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        if !AXIsProcessTrusted() {
                            Button("打开辅助功能设置") { openAccessibilitySettings() }
                        }
                    }
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                GroupBox("DeepSeek") {
                    VStack(alignment: .leading, spacing: 12) {
                        Text(model.keyStatus).font(.callout)
                        TextField("接口地址", text: $model.endpoint)
                        TextField("模型", text: $model.modelID)
                        SecureField("自己的密钥（可留空）", text: $model.typedKey)
                        Text("留空就用保险库里的 DeepSeek。填了新密钥会只保存在这台 Mac 的钥匙串里。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        HStack {
                            Button("保存") { model.saveSettings() }
                            Button("改回保险库") { model.useVaultKey() }
                            Button("测试连接") { model.testConnection() }
                            Spacer()
                        }
                        if !model.testState.isEmpty {
                            Text(model.testState).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                GroupBox("本机命令（可选）") {
                    VStack(alignment: .leading, spacing: 12) {
                        Toggle("用命令而不是 DeepSeek", isOn: $model.useCommand)
                        TextField("命令的完整路径", text: $model.commandPath)
                        Text(Self.commandNote)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text("选中的文字从标准输入交给命令，不会拼进终端语句。这台 Mac 上目前没有 agy、codex、claude、copilot 或 opencode。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(minWidth: 520, minHeight: 560)
    }

    private static var commandNote: String {
        let names = ["agy", "codex", "claude", "copilot", "opencode"]
        let folders = ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin"]
        let found = names.filter { name in
            folders.contains { FileManager.default.isExecutableFile(atPath: "\($0)/\(name)") }
        }
        if found.isEmpty { return "没有发现已安装的命令行助手。" }
        return "已发现：" + found.joined(separator: "、")
    }
}
