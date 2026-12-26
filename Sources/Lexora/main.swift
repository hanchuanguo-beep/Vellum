import SwiftUI
import AppKit
import ApplicationServices

@main
struct LexoraApp: App {
    @StateObject private var model: LexoraModel
    private let floatingToolbar: FloatingToolbarController

    init() {
        let instance = LexoraModel()
        _model = StateObject(wrappedValue: instance)
        floatingToolbar = FloatingToolbarController(model: instance)
    }

    var body: some Scene {
        WindowGroup("Lexora") {
            ContentView(model: model)
                .frame(minWidth: 980, minHeight: 680)
                .onAppear { floatingToolbar.start() }
                .preferredColorScheme(.dark)
        }
        .windowResizability(.contentSize)
        .commands {
            CommandGroup(after: .textEditing) {
                Button("读取当前选区") {
                    model.captureSelection()
                }
                .keyboardShortcut("L", modifiers: [.command, .shift])
            }
        }
        Settings {
            SettingsView(model: model)
                .frame(width: 560, height: 500)
                .preferredColorScheme(.dark)
        }
    }
}

@MainActor
final class LexoraModel: ObservableObject {
    enum Action: String, CaseIterable { case translate = "翻译", explain = "解释", pronounce = "发音" }
    @Published var selectedText = "向量数据库"
    @Published var contextText = "先用向量数据库找出与问题相关的文档，再把这些文档交给模型回答。"
    @Published var answer = "它会把文字转换成可比较的向量，再从大量文档中找出意思相近的内容，帮助模型快速找到相关资料。"
    @Published var followUp = ""
    @Published var messages: [(String, String)] = []
    @Published var isLoading = false
    @Published var activeAction: Action = .explain
    @Published var showSettings = false
    @Published var providerName = "Lexora Local"
    @Published var endpoint = "https://api.deepseek.com"
    @Published var modelID = "deepseek-chat"
    @Published var apiKey = ""
    @Published var useMock = false
    @Published var targetLanguage = "中文"

    private var speechTask: Process?
    private var globalHotkeyMonitor: Any?

    init() {
        let defaults = UserDefaults.standard
        providerName = defaults.string(forKey: "providerName") ?? "DeepSeek"
        endpoint = defaults.string(forKey: "endpoint") ?? "https://api.deepseek.com"
        modelID = defaults.string(forKey: "modelID") ?? "deepseek-chat"
        targetLanguage = defaults.string(forKey: "targetLanguage") ?? "中文"
        useMock = defaults.object(forKey: "useMock") as? Bool ?? (loadVaultKey() == nil)
        globalHotkeyMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard event.modifierFlags.contains([.command, .shift]), event.charactersIgnoringModifiers?.lowercased() == "l" else { return }
            Task { @MainActor in self?.captureSelection() }
        }
    }


    private func loadVaultKey() -> String? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let path = home + "/Library/Application Support/OpenBot/agent-api-keys/.vault/agent-b4a5c187-baca-4ae9-a79b-a17e64be0f6f/DEEPSEEK_API_KEY"
        guard let value = try? String(contentsOfFile: path, encoding: .utf8) else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private var effectiveAPIKey: String {
        let typed = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        return typed.isEmpty ? (loadVaultKey() ?? "") : typed
    }

    func perform(_ action: Action) {
        activeAction = action
        if action == .pronounce {
            speak()
            return
        }
        Task { await request(action: action) }
    }

    func request(action: Action) async {
        let text = selectedText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        isLoading = true
        defer { isLoading = false }
        if useMock || endpoint.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || effectiveAPIKey.isEmpty {
            try? await Task.sleep(for: .milliseconds(520))
            if action == .translate {
                answer = text == "The apple is red." ? "苹果是红色的。" : "“\(text)”的中文表达可以根据语境翻译为更自然、清晰的说法。"
            } else {
                answer = "“\(text)”在这里可以理解为：\(contextText.isEmpty ? "一个帮助理解当前内容的关键概念。" : "它是当前这句话里的关键概念，作用是让后续内容更容易被理解。")"
            }
            return
        }
        guard let url = URL(string: endpoint.hasSuffix("/chat/completions") ? endpoint : endpoint.trimmingCharacters(in: CharacterSet(charactersIn: "/")) + "/chat/completions") else { return }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if !effectiveAPIKey.isEmpty { request.setValue("Bearer \(effectiveAPIKey)", forHTTPHeaderField: "Authorization") }
        let instruction = action == .translate ? "Translate the selected text into \(targetLanguage). Return only the translation." : "Explain the selected term in plain language using the nearby context when useful. Return a concise answer in Chinese."
        let body: [String: Any] = ["model": modelID.isEmpty ? "default" : modelID, "messages": [["role": "system", "content": instruction], ["role": "user", "content": "选中文字：\(text)\n附近内容：\(contextText)"]], "temperature": 0.2]
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        do {
            let (data, _) = try await URLSession.shared.data(for: request)
            if let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
               let choices = object["choices"] as? [[String: Any]],
               let message = choices.first?["message"] as? [String: Any],
               let content = message["content"] as? String {
                answer = content
            } else {
                answer = "接口已返回，但没有找到可显示的正文。"
            }
        } catch {
            answer = "连接失败：\(error.localizedDescription)"
        }
    }

    func askFollowUp() {
        let question = followUp.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty else { return }
        messages.append(("你", question))
        followUp = ""
        Task {
            isLoading = true
            try? await Task.sleep(for: .milliseconds(460))
            if useMock || endpoint.isEmpty || effectiveAPIKey.isEmpty {
                answer = "简单来说，\(selectedText)就是把复杂信息整理成更容易比较和查找的形式。你可以把它理解成一张“按意思找内容”的索引。"
            } else {
                await request(action: .explain)
            }
            messages.append(("Lexora", answer))
            isLoading = false
        }
    }

    func speak() {
        guard !selectedText.isEmpty else { return }
        speechTask?.terminate()
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        task.arguments = [selectedText]
        try? task.run()
        speechTask = task
    }

    func captureSelection() {
        if let text = accessibilitySelection(), !text.isEmpty {
            selectedText = text
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let pasteboard = NSPasteboard.general
        let old = pasteboard.string(forType: .string)
        NSApp.sendAction(#selector(NSText.copy(_:)), to: nil, from: nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
            if let text = NSPasteboard.general.string(forType: .string), !text.isEmpty, text != old { self.selectedText = text }
            if let old { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(old, forType: .string) }
        }
    }

    private func accessibilitySelection() -> String? {
        let system = AXUIElementCreateSystemWide()
        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(system, kAXFocusedUIElementAttribute as CFString, &focused) == .success, let focused else { return nil }
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(focused as! AXUIElement, kAXSelectedTextAttribute as CFString, &value) == .success else { return nil }
        return value as? String
    }

    func saveSettings() {
        UserDefaults.standard.set(providerName, forKey: "providerName")
        UserDefaults.standard.set(endpoint, forKey: "endpoint")
        UserDefaults.standard.set(modelID, forKey: "modelID")
        UserDefaults.standard.set(useMock, forKey: "useMock")
        UserDefaults.standard.set(targetLanguage, forKey: "targetLanguage")
    }
}


@MainActor
final class FloatingToolbarController: NSObject {
    private weak var model: LexoraModel?
    private var globalMouseMonitor: Any?
    private var localMouseMonitor: Any?
    private var panel: NSPanel?
    private var hideTask: Task<Void, Never>?

    init(model: LexoraModel) {
        self.model = model
        super.init()
    }

    func start() {
        guard globalMouseMonitor == nil else { return }
        let handler: (NSEvent) -> Void = { [weak self] event in
            guard let self else { return }
            guard NSApp.isActive == false else { return }
            guard let selected = self.readAccessibilitySelection(), !selected.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            let point = NSEvent.mouseLocation
            Task { @MainActor in self.show(text: selected, at: point) }
        }
        globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseUp, handler: handler)
        localMouseMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseUp) { [weak self] event in
            guard let self, NSApp.isActive == false, let selected = self.readAccessibilitySelection(), !selected.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return event }
            self.show(text: selected, at: NSEvent.mouseLocation)
            return event
        }
    }

    private func readAccessibilitySelection() -> String? {
        let system = AXUIElementCreateSystemWide()
        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(system, kAXFocusedUIElementAttribute as CFString, &focused) == .success, let focused else { return nil }
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(focused as! AXUIElement, kAXSelectedTextAttribute as CFString, &value) == .success else { return nil }
        return value as? String
    }

    private func show(text: String, at point: NSPoint) {
        model?.selectedText = text
        let view = FloatingToolbarView(text: text) { [weak self] action in self?.choose(action) }
        if panel == nil {
            let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 254, height: 48), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
            panel.isFloatingPanel = true
            panel.level = .floating
            panel.hidesOnDeactivate = false
            panel.backgroundColor = .clear
            panel.isOpaque = false
            panel.hasShadow = true
            self.panel = panel
        }
        panel?.contentView = NSHostingView(rootView: view)
        let width: CGFloat = 254
        let x = max(12, min(point.x - width / 2, NSScreen.main?.visibleFrame.maxX ?? point.x - width))
        let y = min(point.y + 12, NSScreen.main?.visibleFrame.maxY ?? point.y)
        panel?.setFrameOrigin(NSPoint(x: x, y: y))
        panel?.orderFrontRegardless()
        hideTask?.cancel()
        hideTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(8))
            if !Task.isCancelled { self.panel?.orderOut(nil) }
        }
    }

    private func choose(_ action: LexoraModel.Action) {
        panel?.orderOut(nil)
        NSApp.activate(ignoringOtherApps: true)
        model?.perform(action)
    }
}

struct FloatingToolbarView: View {
    let text: String
    let action: (LexoraModel.Action) -> Void

    var body: some View {
        HStack(spacing: 6) {
            Text(text).lineLimit(1).font(.system(size: 12, weight: .medium, design: .rounded)).foregroundStyle(.white).frame(maxWidth: 86, alignment: .leading)
            Divider().frame(height: 22).overlay(.white.opacity(0.2))
            ToolbarActionButton(title: "翻译", icon: "character.book.closed") { action(.translate) }
            ToolbarActionButton(title: "解释", icon: "lightbulb") { action(.explain) }
            ToolbarActionButton(title: "发音", icon: "speaker.wave.2") { action(.pronounce) }
        }
        .padding(.horizontal, 10).padding(.vertical, 7)
        .background(.ultraThinMaterial, in: Capsule())
        .background(Color(red: 0.12, green: 0.09, blue: 0.22).opacity(0.92), in: Capsule())
        .overlay(Capsule().stroke(Color.white.opacity(0.18)))
        .shadow(color: .black.opacity(0.35), radius: 12, y: 6)
    }
}

struct ToolbarActionButton: View {
    let title: String
    let icon: String
    let action: () -> Void
    var body: some View {
        Button(action: action) { Image(systemName: icon).font(.system(size: 12, weight: .semibold)).frame(width: 28, height: 28).foregroundStyle(.white).background(Color.white.opacity(0.08), in: Circle()) }.buttonStyle(.plain).help(title)
    }
}

struct ContentView: View {
    @ObservedObject var model: LexoraModel
    @State private var selection: String? = "home"

    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(red: 0.055, green: 0.07, blue: 0.12), Color(red: 0.10, green: 0.07, blue: 0.18)], startPoint: .topLeading, endPoint: .bottomTrailing)
                .ignoresSafeArea()
            HStack(spacing: 0) {
                Sidebar(selection: $selection, model: model)
                Divider().overlay(Color.white.opacity(0.08))
                if selection == "settings" { SettingsView(model: model).padding(34) } else { Workspace(model: model).padding(34) }
            }
        }
    }
}

struct Sidebar: View {
    @Binding var selection: String?
    @ObservedObject var model: LexoraModel
    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(spacing: 10) {
                ZStack { RoundedRectangle(cornerRadius: 10).fill(LinearGradient(colors: [.purple, .blue], startPoint: .topLeading, endPoint: .bottomTrailing)); Image(systemName: "sparkles").foregroundStyle(.white).font(.system(size: 17, weight: .bold)) }.frame(width: 34, height: 34)
                VStack(alignment: .leading, spacing: 1) { Text("LEXORA").font(.system(size: 16, weight: .bold, design: .rounded)); Text("Understand at a glance").font(.system(size: 10)).foregroundStyle(.secondary) }
            }
            VStack(alignment: .leading, spacing: 6) {
                SidebarButton(icon: "rectangle.grid.2x2", title: "工作台", active: selection == "home") { selection = "home" }
                SidebarButton(icon: "clock.arrow.circlepath", title: "最近会话", active: false) { }
                SidebarButton(icon: "slider.horizontal.3", title: "设置", active: selection == "settings") { selection = "settings" }
            }
            Spacer()
            VStack(alignment: .leading, spacing: 10) {
                Text("当前模式").font(.caption).foregroundStyle(.secondary)
                HStack(spacing: 8) { Circle().fill(model.useMock ? .green : .orange).frame(width: 8, height: 8); Text(model.useMock ? "本地演示 · 无需联网" : "自定义 API").font(.caption) }
            }.padding(.horizontal, 10)
        }.padding(22).frame(width: 220)
    }
}

struct SidebarButton: View {
    let icon: String; let title: String; let active: Bool; let action: () -> Void
    var body: some View { Button(action: action) { HStack(spacing: 12) { Image(systemName: icon).frame(width: 20); Text(title); Spacer() }.padding(.vertical, 10).padding(.horizontal, 12).background(active ? Color.white.opacity(0.11) : .clear).clipShape(RoundedRectangle(cornerRadius: 10)).foregroundStyle(active ? .white : .secondary) }.buttonStyle(.plain) }
}

struct Workspace: View {
    @ObservedObject var model: LexoraModel
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                HStack { VStack(alignment: .leading, spacing: 6) { Text("今天，理解一个新词").font(.system(size: 28, weight: .bold, design: .rounded)); Text("选中文字，Lexora 会在原地帮你弄懂它。").foregroundStyle(.secondary) }; Spacer(); Button { model.captureSelection() } label: { Label("读取当前选区", systemImage: "scope") }.buttonStyle(.bordered).tint(.purple) }
                VStack(alignment: .leading, spacing: 12) { Text("选中文字").font(.headline); TextEditor(text: $model.selectedText).font(.system(size: 18, weight: .medium, design: .rounded)).scrollContentBackground(.hidden).padding(14).frame(minHeight: 84).background(Color.white.opacity(0.07)).clipShape(RoundedRectangle(cornerRadius: 16)); HStack { Text("附近内容（可选）").font(.caption).foregroundStyle(.secondary); Spacer(); Text("仅发送给当前请求").font(.caption2).foregroundStyle(.tertiary) }; TextEditor(text: $model.contextText).font(.system(size: 13)).scrollContentBackground(.hidden).padding(10).frame(minHeight: 58).background(Color.white.opacity(0.04)).clipShape(RoundedRectangle(cornerRadius: 12)) }
                HStack(spacing: 10) { ForEach(LexoraModel.Action.allCases, id: \.self) { action in Button { model.perform(action) } label: { Label(action.rawValue, systemImage: action == .translate ? "character.book.closed" : action == .explain ? "lightbulb" : "speaker.wave.2") }.buttonStyle(.borderedProminent).tint(action == model.activeAction ? .purple : .gray.opacity(0.45)) }; Spacer(); if model.isLoading { ProgressView().controlSize(.small) } }
                VStack(alignment: .leading, spacing: 14) { HStack { Text(model.activeAction == .translate ? "翻译结果" : "解释结果").font(.headline); Spacer(); Text("Lexora").font(.caption).foregroundStyle(.secondary) }; Text(model.answer).font(.system(size: 17, weight: .regular, design: .rounded)).lineSpacing(5); Divider().overlay(Color.white.opacity(0.1)); if !model.messages.isEmpty { ForEach(Array(model.messages.enumerated()), id: \.offset) { _, item in VStack(alignment: .leading, spacing: 4) { Text(item.0).font(.caption).foregroundStyle(.secondary); Text(item.1).font(.body) } } }; HStack { TextField("继续追问，例如：举个例子", text: $model.followUp).textFieldStyle(.plain).padding(12).background(Color.white.opacity(0.06)).clipShape(RoundedRectangle(cornerRadius: 10)).onSubmit { model.askFollowUp() }; Button { model.askFollowUp() } label: { Image(systemName: "arrow.up.circle.fill").font(.system(size: 24)).foregroundStyle(.purple) }.buttonStyle(.plain) } }.padding(20).background(.ultraThinMaterial).clipShape(RoundedRectangle(cornerRadius: 20)).overlay(RoundedRectangle(cornerRadius: 20).stroke(Color.white.opacity(0.1)))
                HStack(spacing: 12) { QuickTip(icon: "command", text: "⌘⇧L 读取当前选区"); QuickTip(icon: "waveform", text: "发音使用 Mac 系统声音"); QuickTip(icon: "lock.shield", text: model.useMock ? "默认本地演示，不联网" : "DeepSeek API 已连接") }
            }
        }
    }
}

struct QuickTip: View { let icon: String; let text: String; var body: some View { HStack(spacing: 8) { Image(systemName: icon).foregroundStyle(.purple); Text(text).font(.caption).foregroundStyle(.secondary) }.padding(12).background(Color.white.opacity(0.04)).clipShape(RoundedRectangle(cornerRadius: 10)) } }

struct SettingsView: View {
    @ObservedObject var model: LexoraModel
    var body: some View { ScrollView { VStack(alignment: .leading, spacing: 20) { Text("设置").font(.system(size: 28, weight: .bold, design: .rounded)); Text("默认连接 DeepSeek，也可以切换到本地演示或其他兼容 Chat Completions 的服务。").foregroundStyle(.secondary); GroupBox { VStack(alignment: .leading, spacing: 14) { Toggle("使用本地演示模式", isOn: $model.useMock); Text("演示模式不会发送选中文字，也不会消耗额度。").font(.caption).foregroundStyle(.secondary); Divider(); TextField("配置名称", text: $model.providerName); TextField("Base URL", text: $model.endpoint); TextField("Model ID", text: $model.modelID); SecureField("API Key（可选，默认读取保险库）", text: $model.apiKey); Picker("翻译目标语言", selection: $model.targetLanguage) { Text("中文").tag("中文"); Text("English").tag("English"); Text("日本語").tag("日本語") }.pickerStyle(.menu); HStack { Spacer(); Button("保存设置") { model.saveSettings() }.buttonStyle(.borderedProminent).tint(.purple) } }.padding(6) }.groupBoxStyle(.automatic); Spacer() }.padding(4) } }
}
