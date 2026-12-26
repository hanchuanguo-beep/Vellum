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
            VStack(alignment: .leading, spacing: 18) {
                HStack(alignment: .center) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Vellum")
                            .font(.system(size: 30, weight: .semibold, design: .serif))
                        Text("把选中的内容留在眼前，马上读懂。")
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text(AXIsProcessTrusted() ? "已准备好" : "需要辅助功能")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(AXIsProcessTrusted() ? Color.green : Color.orange)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(.quaternary, in: Capsule())
                }

                SettingsSection(title: "使用偏好", subtitle: "这些选项只保存在本机。") {
                    LabeledContent("翻译成") {
                        Picker("翻译成", selection: $model.targetLanguage) {
                            Text("中文").tag("中文")
                            Text("English").tag("English")
                            Text("日本語").tag("日本語")
                        }
                        .labelsHidden()
                        .frame(width: 140)
                    }
                    Toggle("暂停自动划词", isOn: $model.paused)
                    HStack(spacing: 8) {
                        Image(systemName: AXIsProcessTrusted() ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                            .foregroundStyle(AXIsProcessTrusted() ? Color.green : Color.orange)
                        Text(AXIsProcessTrusted() ? "可以读取其他应用里的选中文字。" : "打开辅助功能后才能读取其他应用里的选中文字。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        if !AXIsProcessTrusted() {
                            Button("打开设置") { openAccessibilitySettings() }
                        }
                    }
                }

                SettingsSection(title: "回答来源", subtitle: "API 和本机 CLI 二选一，切换后立即生效。") {
                    Picker("回答来源", selection: $model.useCommand) {
                        Text("DeepSeek API").tag(false)
                        Text("本机 CLI").tag(true)
                    }
                    .pickerStyle(.segmented)

                    if model.useCommand {
                        LabeledContent("命令") {
                            Picker("命令", selection: $model.commandID) {
                                ForEach(model.installedCommands) { item in
                                    Text(item.isInstalled ? item.name : "\(item.name)（未安装）").tag(item.id)
                                }
                            }
                            .labelsHidden()
                            .frame(width: 240)
                            .onChange(of: model.commandID) { _, newValue in
                                model.chooseCommand(newValue)
                            }
                        }
                        TextField("命令完整路径（自定义时填写）", text: $model.commandPath)
                            .textFieldStyle(.roundedBorder)
                        Text("Vellum 使用一次性无界面调用，不会接入你终端里最近的会话。选中文字作为提示传入，CLI 自己负责登录和计费。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        HStack {
                            Button("保存设置") { model.saveSettings() }
                            Button("重新扫描") { model.refreshCommands() }
                            Button("测试当前命令") { model.testConnection() }
                            Spacer()
                        }
                    } else {
                        Text(model.keyStatus)
                            .font(.callout.weight(.medium))
                        TextField("接口地址", text: $model.endpoint)
                            .textFieldStyle(.roundedBorder)
                        TextField("模型 ID", text: $model.modelID)
                            .textFieldStyle(.roundedBorder)
                        SecureField("自己的密钥（可留空）", text: $model.typedKey)
                            .textFieldStyle(.roundedBorder)
                        Text("留空就使用保险库里的 DeepSeek。新密钥只保存到这台 Mac 的钥匙串。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        HStack {
                            Button("保存") { model.saveSettings() }
                            Button("改回保险库") { model.useVaultKey() }
                            Button("测试连接") { model.testConnection() }
                            Spacer()
                        }
                    }
                    if !model.testState.isEmpty {
                        Text(model.testState)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .padding(26)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Color(NSColor.windowBackgroundColor))
        .frame(minWidth: 560, minHeight: 620)
    }
}

private struct SettingsSection<Content: View>: View {
    let title: String
    let subtitle: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.headline)
                Text(subtitle).font(.caption).foregroundStyle(.secondary)
            }
            content
        }
        .padding(16)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(.quaternary))
    }
}
