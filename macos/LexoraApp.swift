import SwiftUI
import AppKit
import AVFoundation

@main
struct LexoraApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var selectedText = ""
    @State private var showSettings = false

    var body: some Scene {
        WindowGroup("Lexora") {
            MainView(selectedText: $selectedText, showSettings: $showSettings)
                .frame(minWidth: 820, minHeight: 560)
        }
        .commands {
            CommandGroup(after: .appInfo) {
                Button("About Lexora") { NSApp.orderFrontStandardAboutPanel(nil) }
            }
            CommandMenu("Lexora") {
                Button("Explain Selection") { NotificationCenter.default.post(name: .lexoraExplain, object: nil) }
                    .keyboardShortcut("e", modifiers: [.command, .shift])
                Button("Translate Selection") { NotificationCenter.default.post(name: .lexoraTranslate, object: nil) }
                    .keyboardShortcut("t", modifiers: [.command, .shift])
                Button("Read Aloud") { NotificationCenter.default.post(name: .lexoraSpeak, object: nil) }
                    .keyboardShortcut("r", modifiers: [.command, .shift])
                Divider()
                Button("Settings…") { showSettings = true }
                    .keyboardShortcut(",", modifiers: [.command])
            }
        }
        Settings {
            SettingsView()
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem?
    private var selectionMonitor: SelectionMonitor?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem?.button?.title = "Lexora"
        let menu = NSMenu()
        menu.addItem(withTitle: "Open Lexora", action: #selector(openApp), keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit Lexora", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        statusItem?.menu = menu
        selectionMonitor = SelectionMonitor()
        selectionMonitor?.start()
    }

    @objc private func openApp() {
        NSApp.activate(ignoringOtherApps: true)
        for window in NSApp.windows where window.canBecomeKey { window.makeKeyAndOrderFront(nil); break }
    }
}

final class SelectionMonitor {
    private var global: Any?
    private var local: Any?

    func start() {
        let handler: (NSEvent) -> Void = { event in
            guard event.type == .leftMouseUp else { return }
            // This is a lightweight hook. The full AX selection reader can be added here.
            NotificationCenter.default.post(name: .lexoraSelectionChanged, object: nil)
        }
        global = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseUp], handler: handler)
        local = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseUp]) { event in handler(event); return event }
    }

    deinit {
        if let global { NSEvent.removeMonitor(global) }
        if let local { NSEvent.removeMonitor(local) }
    }
}

struct MainView: View {
    @Binding var selectedText: String
    @Binding var showSettings: Bool
    @State private var mode: ActionMode = .explain
    @State private var query = ""
    @State private var answer = "Select text anywhere, then choose an action."
    @State private var isWorking = false
    private let speechSynthesizer = AVSpeechSynthesizer()

    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(red: 0.05, green: 0.07, blue: 0.11), Color(red: 0.11, green: 0.15, blue: 0.23)], startPoint: .topLeading, endPoint: .bottomTrailing)
                .ignoresSafeArea()
            VStack(alignment: .leading, spacing: 0) {
                header
                HStack(spacing: 20) {
                    selectionCard
                    resultCard
                }
                .padding(24)
            }
        }
        .preferredColorScheme(.dark)
        .onReceive(NotificationCenter.default.publisher(for: .lexoraTranslate)) { _ in run(.translate) }
        .onReceive(NotificationCenter.default.publisher(for: .lexoraExplain)) { _ in run(.explain) }
        .onReceive(NotificationCenter.default.publisher(for: .lexoraSpeak)) { _ in run(.speak) }
        .sheet(isPresented: $showSettings) { SettingsView() }
    }

    private var header: some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text("Lexora").font(.system(size: 30, weight: .bold, design: .rounded))
                Text("Understand what you read, right where you read it.").foregroundStyle(.secondary)
            }
            Spacer()
            Button { showSettings = true } label: { Image(systemName: "slider.horizontal.3").font(.title3) }
                .buttonStyle(.bordered)
        }
        .padding(.horizontal, 28).padding(.top, 24)
    }

    private var selectionCard: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("SELECTION").font(.caption.weight(.semibold)).foregroundStyle(.cyan)
            Text(selectedText.isEmpty ? "No selection yet" : selectedText)
                .font(.system(size: 24, weight: .medium, design: .rounded))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(18)
                .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 16))
            HStack(spacing: 10) {
                actionButton("Explain", system: "sparkles", mode: .explain)
                actionButton("Translate", system: "globe", mode: .translate)
                actionButton("Speak", system: "speaker.wave.2", mode: .speak)
            }
            Text("Tip  ⌘⇧E explain   ⌘⇧T translate   ⌘⇧R read aloud")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(22)
        .frame(maxWidth: 360, maxHeight: .infinity, alignment: .topLeading)
        .background(.black.opacity(0.22), in: RoundedRectangle(cornerRadius: 22))
    }

    private var resultCard: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack { Text(mode.title).font(.title2.weight(.semibold)); Spacer(); if isWorking { ProgressView().controlSize(.small) } }
            ScrollView { Text(answer).frame(maxWidth: .infinity, alignment: .leading).font(.system(size: 17, design: .rounded)).textSelection(.enabled) }
            Divider().opacity(0.3)
            HStack {
                TextField("Ask a follow-up", text: $query)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { run(.followUp) }
                Button("Ask") { run(.followUp) }.buttonStyle(.borderedProminent)
            }
        }
        .padding(22)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(.black.opacity(0.16), in: RoundedRectangle(cornerRadius: 22))
    }

    private func actionButton(_ title: String, system: String, mode target: ActionMode) -> some View {
        Button { run(target) } label: { Label(title, systemImage: system).frame(maxWidth: .infinity) }
            .buttonStyle(.borderedProminent)
            .tint(mode == target ? .cyan : .gray)
    }

    private func run(_ target: ActionMode) {
        mode = target
        guard target != .speak else {
            let utterance = AVSpeechUtterance(string: selectedText.isEmpty ? "Lexora" : selectedText)
            utterance.voice = AVSpeechSynthesisVoice(language: "en-US")
            speechSynthesizer.stopSpeaking(at: .immediate)
            speechSynthesizer.speak(utterance)
            answer = "Reading aloud on your Mac."
            return
        }
        isWorking = true
        let text = selectedText.isEmpty ? "the selected text" : selectedText
        let prompt = target == .translate ? "Translation for \"\(text)\"\n\nConnect a model in Settings to get live results." : (target == .followUp ? "Follow-up: \(query)\n\nLexora keeps this question with the current selection." : "Plain-language explanation for \"\(text)\"\n\nConnect a model in Settings to get live results.")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { answer = prompt; isWorking = false; query = "" }
    }
}

enum ActionMode { case explain, translate, speak, followUp; var title: String { switch self { case .explain: "Explanation"; case .translate: "Translation"; case .speak: "Read Aloud"; case .followUp: "Follow-up" } } }

struct SettingsView: View {
    @AppStorage("lexoraProvider") private var provider = "Local demo"
    @AppStorage("lexoraBaseURL") private var baseURL = ""
    @AppStorage("lexoraModel") private var model = ""
    var body: some View {
        Form {
            Section("Provider") {
                Picker("Mode", selection: $provider) { Text("Local demo").tag("Local demo"); Text("OpenAI-compatible API").tag("OpenAI-compatible API") }
                TextField("Base URL", text: $baseURL).textContentType(.URL)
                TextField("Model ID", text: $model)
                SecureField("API key", text: .constant(""))
            }
            Section("Privacy") { Text("Lexora only sends text after you press an action. Selection and conversation stay in memory by default.").font(.callout).foregroundStyle(.secondary) }
        }
        .padding(24).frame(width: 460, height: 300)
    }
}

extension Notification.Name {
    static let lexoraSelectionChanged = Notification.Name("lexoraSelectionChanged")
    static let lexoraExplain = Notification.Name("lexoraExplain")
    static let lexoraTranslate = Notification.Name("lexoraTranslate")
    static let lexoraSpeak = Notification.Name("lexoraSpeak")
}
