import AppKit
import AVFoundation
import Foundation

struct ReplyTurn: Identifiable, Equatable {
    let id = UUID()
    var question: String
    var answer: String
}

enum StreamTarget: Equatable {
    case primary
    case followUp(Int)
}

@MainActor
final class SessionModel: ObservableObject {
    enum Phase: Equatable {
        case idle
        case bar
        case card
        case permission
        case notice
    }

    @Published var phase: Phase = .idle
    @Published var selectedText = ""
    @Published var contextText = ""
    @Published var activeAction: WordAction = .explain
    @Published var answer = ""
    @Published var turns: [ReplyTurn] = []
    @Published var draft = ""
    @Published var isLoading = false
    @Published var errorText: String?
    @Published var notice = ""
    @Published var paused = false
    @Published var anchor = NSPoint(x: 80, y: 80)

    @Published var endpoint = ""
    @Published var modelID = ""
    @Published var effort = "low"
    @Published var targetLanguage = "中文"
    @Published var commandID = "custom"
    @Published var commandPath = ""
    @Published var useCommand = true
    @Published var installedCommands: [CLICommand] = []
    @Published var typedKey = ""
    @Published var keyStatus = ""
    @Published var testState = ""
    @Published var isTesting = false

    var onPresent: (() -> Void)?

    private var sessionID = UUID()
    private var requestID = 0
    private var noticeID = 0
    private var task: Task<Void, Never>?
    private var lastTarget: StreamTarget = .primary
    private let speaker = Speaker()

    init() {
        let defaults = UserDefaults.standard
        endpoint = defaults.string(forKey: "vellum.endpoint") ?? endpoint
        modelID = defaults.string(forKey: "vellum.modelID") ?? modelID
        effort = defaults.string(forKey: "vellum.effort") ?? effort
        if !["low", "medium", "high"].contains(effort) { effort = "low" }
        targetLanguage = defaults.string(forKey: "vellum.targetLanguage") ?? targetLanguage
        commandID = defaults.string(forKey: "vellum.commandID") ?? commandID
        commandPath = defaults.string(forKey: "vellum.commandPath") ?? ""
        if commandID == "custom", let inferred = CLIRegistry.inferredID(for: commandPath) {
            commandID = inferred
        }
        if modelID.lowercased().hasPrefix("deepseek") {
            modelID = ""
        }
        let hasSavedCommandChoice = defaults.object(forKey: "vellum.useCommand") != nil
        useCommand = true
        paused = defaults.bool(forKey: "vellum.paused")
        refreshCommands()
        if (!hasSavedCommandChoice || commandID == "custom" && commandPath.isEmpty),
           let preferred = ["agy", "codex"].compactMap({ id in
               installedCommands.first(where: { $0.id == id && $0.isInstalled })
           }).first,
           let path = preferred.path {
            useCommand = true
            commandID = preferred.id
            commandPath = path
            modelID = preferred.fastModel ?? ""
        }
        let modelChosen = defaults.bool(forKey: "vellum.modelChosen")
        if let selected = installedCommands.first(where: { $0.id == commandID && $0.isInstalled }) {
            let missing = modelID.isEmpty || selected.option(for: modelID) == nil
            if (missing || !modelChosen), let fast = selected.fastModel, !fast.isEmpty {
                modelID = fast
                let parsed = selected.option(for: fast)?.effort ?? ""
                effort = parsed.isEmpty ? "low" : parsed
            } else if selected.effortInSlug, let parsed = selected.option(for: modelID)?.effort, !parsed.isEmpty {
                effort = parsed
            }
        }
        refreshKeyStatus()
    }

    func showBar(text: String, context: String?, anchor point: NSPoint) {
        guard let clean = TextPolicy.acceptable(text) else { return }
        if clean == selectedText, (phase == .bar || phase == .card) {
            if phase == .bar {
                anchor = point
                onPresent?()
            }
            return
        }
        stop()
        AntigravityACP.shared.endConversation(sessionID)
        sessionID = UUID()
        selectedText = clean
        contextText = context?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        answer = ""
        turns = []
        draft = ""
        errorText = nil
        anchor = point
        phase = .bar
        onPresent?()
        // Keep the HTTP/2 socket warm without sending any user text so clicking Translate is instant.
        Task { await FastTranslator.shared.prewarm() }
    }

    func showPermission(at point: NSPoint) {
        anchor = point
        phase = .permission
        onPresent?()
    }

    func showNotice(_ text: String, at point: NSPoint) {
        notice = text
        anchor = point
        phase = .notice
        noticeID += 1
        let token = noticeID
        onPresent?()
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(1600))
            if self.noticeID == token, self.phase == .notice {
                self.dismiss()
            }
        }
    }

    func dismiss() {
        noticeID += 1
        stop()
        AntigravityACP.shared.endConversation(sessionID)
        phase = .idle
        onPresent?()
    }

    func choose(_ action: WordAction) {
        guard TextPolicy.acceptable(selectedText) != nil else { return }
        if action == .speak {
            speaker.speak(selectedText)
            return
        }
        stop()
        AntigravityACP.shared.endConversation(sessionID)
        sessionID = UUID()
        answer = ""
        turns = []
        draft = ""
        errorText = nil
        activeAction = action
        phase = .card
        onPresent?()
        if action == .translate {
            fastTranslate()
        } else {
            stream(action: action, into: .primary)
        }
    }

    func ask() {
        let question = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty, !isLoading, TextPolicy.acceptable(selectedText) != nil else { return }
        draft = ""
        turns.append(ReplyTurn(question: question, answer: ""))
        phase = .card
        onPresent?()
        stream(action: .explain, into: .followUp(turns.count - 1))
    }

    func retry() {
        errorText = nil
        phase = .card
        onPresent?()
        switch lastTarget {
        case .primary:
            answer = ""
            if activeAction == .translate {
                fastTranslate()
            } else {
                stream(action: activeAction == .speak ? .explain : activeAction, into: .primary)
            }
        case .followUp(let index):
            guard turns.indices.contains(index) else { return }
            var turn = turns[index]
            turn.answer = ""
            turns[index] = turn
            stream(action: .explain, into: .followUp(index))
        }
    }

    func stop() {
        requestID += 1
        task?.cancel()
        task = nil
        isLoading = false
    }

    func saveSettings() {
        let typed = typedKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if !typed.isEmpty {
            KeychainStore.save(typed)
            typedKey = ""
        }
        persist()
        refreshKeyStatus()
        testState = "已保存"
    }

    func setLanguage(_ value: String) {
        targetLanguage = value
        persist()
    }

    func setUseCommand(_ value: Bool) {
        useCommand = true
        testState = ""
        persist()
    }

    func setPaused(_ value: Bool) {
        paused = value
        UserDefaults.standard.set(value, forKey: "vellum.paused")
        if value { dismiss() }
    }

    func refreshCommands() {
        installedCommands = CLIRegistry.installed()
        if commandID != "custom", installedCommands.first(where: { $0.id == commandID })?.isInstalled != true {
            commandID = "custom"
        }
    }

    func chooseCommand(_ id: String) {
        commandID = id
        if id == "custom" {
            // The typed path stays until the user replaces it.
        } else if let item = installedCommands.first(where: { $0.id == id }), let path = item.path {
            commandPath = path
        } else {
            commandPath = ""
        }
        if let item = installedCommands.first(where: { $0.id == id }),
           let fast = item.fastModel, !fast.isEmpty {
            modelID = fast
            let parsed = item.option(for: fast)?.effort ?? ""
            effort = parsed.isEmpty ? "low" : parsed
        } else {
            modelID = ""
            effort = "low"
        }
        testState = ""
        persist()
        prewarmIfNeeded()
    }

    func prewarmIfNeeded() {
        Task { await FastTranslator.shared.prewarm() }
        guard useCommand, commandID == "agy" else { return }
        let explicit = commandPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let definition = CLIRegistry.definitions.first(where: { $0.id == "agy" }),
              let path = CLIRegistry.executable(for: definition, explicitPath: explicit.isEmpty ? nil : explicit) else { return }
        AntigravityACP.shared.prewarm(executablePath: path, model: modelID)
    }

    func applyModel(title: String) {
        guard let item = selectedCommand,
              let slug = item.slug(title: title, effort: effort) else { return }
        modelID = slug
        if item.effortInSlug, let parsed = item.option(for: slug)?.effort, !parsed.isEmpty {
            effort = parsed
        }
        UserDefaults.standard.set(true, forKey: "vellum.modelChosen")
        testState = ""
        persist()
        prewarmIfNeeded()
    }

    func applySpeed(_ value: String) {
        guard ["low", "medium", "high"].contains(value) else { return }
        effort = value
        if let item = selectedCommand, item.effortInSlug,
           let title = item.option(for: modelID)?.title,
           let slug = item.slug(title: title, effort: value) {
            modelID = slug
        }
        UserDefaults.standard.set(true, forKey: "vellum.modelChosen")
        testState = ""
        persist()
        prewarmIfNeeded()
    }

    func chooseFastestModel() {
        guard let item = installedCommands.first(where: { $0.id == commandID }),
              let fast = item.fastModel, !fast.isEmpty else { return }
        modelID = fast
        let parsed = item.option(for: fast)?.effort ?? ""
        effort = parsed.isEmpty ? "low" : parsed
        persist()
        testState = ""
        prewarmIfNeeded()
    }

    func setModel(_ value: String) {
        modelID = value
        persist()
    }

    func setCommandPath(_ value: String) {
        commandPath = value
        persist()
    }

    var selectedCommand: CLICommand? {
        installedCommands.first(where: { $0.id == commandID })
    }

    var selectedModelOptions: [ModelOption] {
        selectedCommand?.modelOptions ?? []
    }

    func useVaultKey() {
        KeychainStore.clear()
        typedKey = ""
        refreshKeyStatus()
        testState = "改回保险库密钥"
    }

    func refreshKeyStatus() {
        if KeychainStore.load() != nil {
            keyStatus = "使用你在这里保存的密钥"
        } else if VaultSecrets.deepSeekKey() != nil {
            keyStatus = "保险库里有密钥"
        } else {
            keyStatus = "还没有密钥"
        }
    }

    func testConnection() {
        guard !isTesting else { return }
        isTesting = true
        testState = "正在试"
        let settings = currentSettings(maxTokens: 32)
        Task { @MainActor in
            defer { self.isTesting = false }
            do {
                var text = ""
                let messages = [ChatMessage(role: "user", content: "Reply with exactly OK.")]
                for try await piece in ChatClient.stream(messages, settings: settings) {
                    text += piece
                    if text.count > 80 { break }
                }
                let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
                self.testState = clean.isEmpty ? "没有返回内容" : "已连通"
            } catch {
                self.testState = (error as? LocalizedError)?.errorDescription ?? "没有连通"
            }
        }
    }

    func togglePaused() {
        paused.toggle()
        UserDefaults.standard.set(paused, forKey: "vellum.paused")
        if paused { dismiss() }
    }

    private func fastTranslate() {
        requestID += 1
        let request = requestID
        let session = sessionID
        let sourceText = selectedText
        let target = targetLanguage
        lastTarget = .primary
        activeAction = .translate
        isLoading = true
        errorText = nil
        task?.cancel()
        task = Task { @MainActor in
            do {
                let translated = try await FastTranslator.shared.translate(sourceText, preferredTarget: target)
                guard !Task.isCancelled, self.requestID == request, self.sessionID == session else { return }
                self.answer = translated
                self.isLoading = false
            } catch is CancellationError {
                return
            } catch {
                guard self.requestID == request, self.sessionID == session else { return }
                self.isLoading = false
                self.errorText = (error as? LocalizedError)?.errorDescription
                    ?? (error as NSError).localizedDescription
            }
        }
    }

    private func stream(action: WordAction, into target: StreamTarget) {
        requestID += 1
        let request = requestID
        let session = sessionID
        lastTarget = target
        if case .primary = target {
            lastActionHolder(action)
        }
        isLoading = true
        errorText = nil
        let settings = currentSettings(maxTokens: action == .translate ? 240 : 360)
        let messages = buildMessages(action: action, target: target, settings: settings)
        task?.cancel()
        task = Task { @MainActor in
            var count = 0
            do {
                for try await piece in ChatClient.stream(messages, settings: settings, conversationID: session) {
                    if Task.isCancelled || self.requestID != request || self.sessionID != session { return }
                    count += piece.count
                    self.append(piece, to: target)
                    if count > 4000 { break }
                }
                guard self.requestID == request, self.sessionID == session else { return }
                self.isLoading = false
                if self.visibleText(target).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    self.errorText = "没有返回可显示的内容。"
                }
            } catch is CancellationError {
                return
            } catch {
                guard self.requestID == request, self.sessionID == session else { return }
                self.isLoading = false
                self.errorText = (error as? LocalizedError)?.errorDescription
                    ?? (error as NSError).localizedDescription
            }
        }
    }

    private func lastActionHolder(_ action: WordAction) {
        if action != .speak { activeAction = action }
    }

    private func append(_ piece: String, to target: StreamTarget) {
        switch target {
        case .primary:
            answer += piece
        case .followUp(let index):
            guard turns.indices.contains(index) else { return }
            var turn = turns[index]
            turn.answer += piece
            turns[index] = turn
        }
    }

    private func visibleText(_ target: StreamTarget) -> String {
        switch target {
        case .primary:
            return answer
        case .followUp(let index):
            return turns.indices.contains(index) ? turns[index].answer : ""
        }
    }

    private func buildMessages(action: WordAction, target: StreamTarget, settings: ChatSettings) -> [ChatMessage] {
        // When continuing an existing warm Antigravity ACP conversation, only send the new
        // follow-up question so the live session keeps its KV cache without replaying history.
        if case .followUp(let index) = target,
           turns.indices.contains(index),
           settings.useCommand,
           let agyPath = resolvedAgyPath(settings: settings),
           AntigravityACP.shared.hasSession(for: sessionID, executablePath: agyPath) {
            return [ChatMessage(role: "user", content: TextPolicy.followUpDirective(turns[index].question))]
        }

        var list = [
            ChatMessage(role: "system", content: TextPolicy.systemPrompt(action: action, language: targetLanguage)),
            ChatMessage(role: "user", content: TextPolicy.userPrompt(action: action, selection: selectedText, context: action == .translate ? nil : contextText))
        ]
        if !answer.isEmpty {
            let prefix = activeAction == .translate ? "快速译文：\n" : ""
            list.append(ChatMessage(role: "assistant", content: prefix + answer))
        }
        for turn in turns {
            list.append(ChatMessage(role: "user", content: turn.question))
            if !turn.answer.isEmpty {
                list.append(ChatMessage(role: "assistant", content: turn.answer))
            }
        }
        return list
    }

    private func resolvedAgyPath(settings: ChatSettings) -> String? {
        let explicit = settings.commandPath.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveID = settings.commandID == "custom" && !explicit.isEmpty
            ? (CLIRegistry.inferredID(for: explicit) ?? settings.commandID)
            : settings.commandID
        guard effectiveID == "agy",
              let definition = CLIRegistry.definitions.first(where: { $0.id == "agy" }) else { return nil }
        return CLIRegistry.executable(for: definition, explicitPath: explicit.isEmpty ? nil : explicit)
    }

    private func persist() {
        let defaults = UserDefaults.standard
        defaults.set(endpoint, forKey: "vellum.endpoint")
        defaults.set(modelID, forKey: "vellum.modelID")
        defaults.set(effort, forKey: "vellum.effort")
        defaults.set(targetLanguage, forKey: "vellum.targetLanguage")
        defaults.set(commandID, forKey: "vellum.commandID")
        defaults.set(commandPath, forKey: "vellum.commandPath")
        defaults.set(useCommand, forKey: "vellum.useCommand")
        defaults.set(paused, forKey: "vellum.paused")
    }

    private func currentSettings(maxTokens: Int) -> ChatSettings {
        ChatSettings(
            endpoint: endpoint,
            modelID: modelID,
            apiKey: KeychainStore.load() ?? VaultSecrets.deepSeekKey() ?? "",
            useCommand: useCommand,
            commandID: commandID,
            commandPath: commandPath,
            effort: effort,
            maxTokens: maxTokens
        )
    }
}

@MainActor
final class Speaker {
    private let synthesizer = AVSpeechSynthesizer()

    func speak(_ text: String) {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        synthesizer.stopSpeaking(at: .immediate)
        let utterance = AVSpeechUtterance(string: clean)
        let language = TextPolicy.speechLanguage(for: clean)
        utterance.voice = voice(language: language)
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate * 0.94
        synthesizer.speak(utterance)
    }

    private func voice(language: String) -> AVSpeechSynthesisVoice? {
        let preferred: String
        if language.hasPrefix("zh") { preferred = "Tingting" }
        else if language.hasPrefix("ja") { preferred = "Kyoko" }
        else { preferred = "Samantha" }
        let voices = AVSpeechSynthesisVoice.speechVoices()
        if let match = voices.first(where: { $0.language.hasPrefix(language) && $0.name.contains(preferred) && $0.quality == .premium }) {
            return match
        }
        if let match = voices.first(where: { $0.language.hasPrefix(language) && $0.name.contains(preferred) }) {
            return match
        }
        return voices.first { $0.language.hasPrefix(language) } ?? AVSpeechSynthesisVoice(language: language)
    }
}
