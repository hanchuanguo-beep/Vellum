import Foundation

/// A small, explicit registry for headless AI CLIs. The app never runs a shell
/// command, so selected text is passed as one argument or through stdin.
struct ModelOption: Equatable, Sendable, Hashable {
    let slug: String
    let title: String
    let effort: String
}

struct CLICommand: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let executable: String
    let summary: String
    let argumentMode: ArgumentMode
    let outputMode: OutputMode
    let fastModel: String?
    let effortInSlug: Bool
    let modelOptions: [ModelOption]
    var path: String?

    func option(for slug: String) -> ModelOption? {
        modelOptions.first { $0.slug == slug }
    }

    func slug(title: String, effort: String) -> String? {
        if effortInSlug {
            return modelOptions.first { $0.title == title && $0.effort == effort }?.slug
                ?? modelOptions.first { $0.title == title && $0.effort == "low" }?.slug
                ?? modelOptions.first { $0.title == title }?.slug
        }
        return modelOptions.first { $0.title == title }?.slug
    }

    var familyTitles: [String] {
        var titles: [String] = []
        if let fastModel, let fastTitle = option(for: fastModel)?.title {
            titles.append(fastTitle)
        }
        for option in modelOptions where !titles.contains(option.title) {
            titles.append(option.title)
        }
        return titles
    }

    enum ArgumentMode: String, Sendable {
        case promptArgument
        case standardInput
    }

    enum OutputMode: String, Sendable {
        case plain
        case jsonLines
    }

    var isInstalled: Bool { path != nil }
}

enum CLIRegistry {
    private static let searchFolders = [
        "/opt/homebrew/bin",
        "/usr/local/bin",
        "/usr/bin",
        "/bin",
        NSHomeDirectory() + "/.local/bin",
        NSHomeDirectory() + "/.npm-global/bin",
        NSHomeDirectory() + "/.cargo/bin",
        NSHomeDirectory() + "/.gemini/bin"
    ]

    static let definitions: [CLICommand] = [
        CLICommand(id: "custom", name: "其他", executable: "", summary: "", argumentMode: .standardInput, outputMode: .plain, fastModel: nil, effortInSlug: false, modelOptions: []),
        CLICommand(id: "agy", name: "Antigravity", executable: "agy", summary: "", argumentMode: .promptArgument, outputMode: .jsonLines, fastModel: "gemini-4-hydrogen-low", effortInSlug: true, modelOptions: agyModels),
        CLICommand(id: "codex", name: "Codex", executable: "codex", summary: "", argumentMode: .promptArgument, outputMode: .jsonLines, fastModel: "gpt-6-luna", effortInSlug: false, modelOptions: codexModels),
        CLICommand(id: "claude", name: "Claude", executable: "claude", summary: "", argumentMode: .promptArgument, outputMode: .plain, fastModel: nil, effortInSlug: false, modelOptions: []),
        CLICommand(id: "copilot", name: "Copilot", executable: "copilot", summary: "", argumentMode: .promptArgument, outputMode: .plain, fastModel: nil, effortInSlug: false, modelOptions: []),
        CLICommand(id: "opencode", name: "OpenCode", executable: "opencode", summary: "", argumentMode: .promptArgument, outputMode: .jsonLines, fastModel: nil, effortInSlug: false, modelOptions: [])
    ]

    /// Names come from `agy models` on this machine. Low is the fast effort.
    private static let agyModels: [ModelOption] = [
        ("Hydrogen", "gemini-4-hydrogen"),
        ("Neon", "gemini-4-neon"),
        ("Helium", "gemini-helium"),
        ("Carbon", "gemini-4-carbon"),
        ("Sonnet", "claude-sonnet-5-5"),
        ("Opus", "claude-opus-5-5")
    ].flatMap { title, prefix in
        ["low", "medium", "high"].map { effort in
            ModelOption(slug: "\(prefix)-\(effort)", title: title, effort: effort)
        }
    }

    /// Visible Codex models from `codex debug models`. Hidden catalog entries stay out.
    private static let codexModels: [ModelOption] = [
        ("gpt-6.3-astra", "GPT-6.3 Astra"),
        ("gpt-6.2-sol", "GPT-6.2 Sol"),
        ("gpt-6.2-astra", "GPT-6.2 Astra"),
        ("gpt-6.1-terra", "GPT-6.1 Terra"),
        ("gpt-6.1-sol", "GPT-6.1 Sol"),
        ("gpt-6-astra", "GPT-6 Astra"),
        ("gpt-6-sol", "GPT-6 Sol"),
        ("gpt-6-luna", "GPT-6 Luna"),
        ("gpt-5.6-sol", "GPT-5.6 Sol"),
        ("gpt-5.6-terra", "GPT-5.6 Terra"),
        ("gpt-5.6-luna", "GPT-5.6 Luna")
    ].map { ModelOption(slug: $0.0, title: $0.1, effort: "") }

    static func installed() -> [CLICommand] {
        definitions.map { item in
            var copy = item
            copy.path = item.id == "custom" ? nil : resolve(executable: item.executable)
            return copy
        }
    }

    static func resolve(executable: String) -> String? {
        let raw = executable.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return nil }
        if raw.hasPrefix("/"), FileManager.default.isExecutableFile(atPath: raw) { return raw }
        if raw == "codex" {
            let bundled = [
                "/Applications/ChatGPT.app/Contents/Resources/codex-cli/bin/codex",
                "/Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex"
            ]
            if let path = bundled.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) { return path }
        }
        for folder in searchFolders {
            let candidate = folder + "/" + raw
            if FileManager.default.isExecutableFile(atPath: candidate) { return candidate }
        }
        let path = ProcessInfo.processInfo.environment["PATH"] ?? ""
        for folder in path.split(separator: ":").map(String.init) {
            let candidate = folder + "/" + raw
            if FileManager.default.isExecutableFile(atPath: candidate) { return candidate }
        }
        return nil
    }

    static func command(id: String, prompt: String, path: String? = nil, modelID: String = "", effort: String = "low") -> (path: String, arguments: [String], stdin: String)? {
        guard let definition = definitions.first(where: { $0.id == id }) else { return nil }
        if id == "custom" {
            guard let path, FileManager.default.isExecutableFile(atPath: path) else { return nil }
            return (path, [], prompt)
        }
        guard let executable = executable(for: definition, explicitPath: path) else { return nil }
        let requested = modelID.trimmingCharacters(in: .whitespacesAndNewlines)
        let model = requested.isEmpty ? (definition.fastModel ?? "") : requested
        let arguments: [String]
        switch id {
        case "agy":
            let chosen = model.isEmpty ? "gemini-4-hydrogen-low" : model
            let level = splitModel(chosen).thought
            arguments = ["--sandbox", "--effort", level, "--output-format", "json", "--print-timeout", "30s", "--disable-slash-commands", "--model", chosen, "--print=\(prompt)"]
        case "codex":
            let level = normalizedEffort(effort.isEmpty ? "low" : effort)
            arguments = ["exec", "--json", "--ephemeral", "--sandbox", "read-only", "--skip-git-repo-check", "--config", "approval_policy=\"never\"", "--effort", level, "--service-tier", "fast"] + (model.isEmpty ? [] : ["--model", model]) + [prompt]
        case "claude":
            arguments = ["-p"] + (model.isEmpty ? [] : ["--model", model]) + [prompt]
        case "copilot":
            arguments = ["-p"] + (model.isEmpty ? [] : ["--model", model]) + [prompt]
        case "opencode":
            arguments = ["run", "--format", "json"] + (model.isEmpty ? [] : ["--model", model]) + [prompt]
        default:
            arguments = []
        }
        return (executable, arguments, definition.argumentMode == .standardInput ? prompt : "")
    }

    static func splitModel(_ model: String) -> (base: String, thought: String) {
        let trimmed = model.trimmingCharacters(in: .whitespacesAndNewlines)
        let pairs = [("-xhigh", "xhigh"), ("-high", "high"), ("-medium", "medium"), ("-low", "low")]
        for (suffix, thought) in pairs where trimmed.hasSuffix(suffix) {
            let base = String(trimmed.dropLast(suffix.count))
            if !base.isEmpty { return (base, thought) }
        }
        return (trimmed.isEmpty ? "gemini-4-hydrogen" : trimmed, "low")
    }

    private static func normalizedEffort(_ effort: String) -> String {
        ["low", "medium", "high"].contains(effort) ? effort : "low"
    }

    static func inferredID(for path: String) -> String? {
        let name = URL(fileURLWithPath: path).lastPathComponent.lowercased()
        return definitions.first(where: { $0.id != "custom" && $0.executable.lowercased() == name })?.id
    }

    /// A saved path is only used when it is that tool's own program.
    /// Otherwise a previous Antigravity path would be launched with another tool's flags.
    static func executable(for definition: CLICommand, explicitPath: String?) -> String? {
        if definition.id == "custom" {
            guard let explicitPath, FileManager.default.isExecutableFile(atPath: explicitPath) else { return nil }
            return explicitPath
        }
        if let explicitPath, FileManager.default.isExecutableFile(atPath: explicitPath) {
            let name = URL(fileURLWithPath: explicitPath).lastPathComponent
            if name == definition.executable { return explicitPath }
        }
        return resolve(executable: definition.executable)
    }

    static func text(from raw: String, mode: CLICommand.OutputMode) -> String {
        guard mode == .jsonLines else { return raw.trimmingCharacters(in: .whitespacesAndNewlines) }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let response = responseText(in: trimmed) { return response }
        var pieces: [String] = []
        var sawJSON = false
        for line in trimmed.split(whereSeparator: \.isNewline) {
            let s = String(line)
            if let data = s.data(using: .utf8),
               (try? JSONSerialization.jsonObject(with: data)) is [String: Any] {
                sawJSON = true
            }
            guard let response = responseText(in: s) else { continue }
            pieces.append(response)
        }
        if !pieces.isEmpty { return pieces.joined(separator: "\n") }
        return sawJSON ? "" : trimmed
    }

    static func errorMessage(from raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        var found: [String] = []
        for line in trimmed.split(whereSeparator: \.isNewline) {
            guard let data = String(line).data(using: .utf8),
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
            let type = object["type"] as? String ?? ""
            if type == "error", let message = object["message"] as? String, !message.isEmpty {
                found.append(message)
            } else if let error = object["error"] as? [String: Any],
                      let message = error["message"] as? String, !message.isEmpty {
                found.append(message)
            }
        }
        return found.last
    }

    private static func responseText(in raw: String) -> String? {
        guard let data = raw.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let type = object["type"] as? String ?? ""
        if type == "error" || type == "turn.failed" || type == "thread.started" || type == "turn.started" || type == "turn.completed" {
            return nil
        }
        if object["error"] != nil && object["response"] == nil && object["item"] == nil {
            return nil
        }
        if let response = object["response"] as? String {
            let text = response.trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { return text }
        }
        var pieces: [String] = []
        collectText(object, into: &pieces)
        let text = pieces.joined().trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    private static func collectText(_ value: Any, into pieces: inout [String]) {
        if let string = value as? String, !string.isEmpty {
            pieces.append(string)
            return
        }
        if let object = value as? [String: Any] {
            if let item = object["item"] { collectText(item, into: &pieces) }
            for key in ["text", "content", "output", "response", "message"] {
                if let nested = object[key] { collectText(nested, into: &pieces) }
            }
            if let delta = object["delta"] { collectText(delta, into: &pieces) }
            return
        }
        if let array = value as? [Any] {
            for item in array { collectText(item, into: &pieces) }
        }
    }
}
