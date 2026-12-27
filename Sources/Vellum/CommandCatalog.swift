import Foundation

/// A small, explicit registry for headless AI CLIs. The app never runs a shell
/// command, so selected text is passed as one argument or through stdin.
struct CLICommand: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let executable: String
    let summary: String
    let argumentMode: ArgumentMode
    let outputMode: OutputMode
    var path: String?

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
        CLICommand(id: "custom", name: "自定义命令", executable: "", summary: "把完整提示通过标准输入交给你的程序", argumentMode: .standardInput, outputMode: .plain),
        CLICommand(id: "agy", name: "Antigravity", executable: "agy", summary: "Google 账号的无界面调用", argumentMode: .promptArgument, outputMode: .jsonLines),
        CLICommand(id: "codex", name: "Codex CLI", executable: "codex", summary: "Codex 的一次性任务模式", argumentMode: .promptArgument, outputMode: .jsonLines),
        CLICommand(id: "claude", name: "Claude Code", executable: "claude", summary: "Claude Code 的打印模式", argumentMode: .promptArgument, outputMode: .plain),
        CLICommand(id: "copilot", name: "GitHub Copilot", executable: "copilot", summary: "Copilot 的提示模式", argumentMode: .promptArgument, outputMode: .plain),
        CLICommand(id: "opencode", name: "OpenCode", executable: "opencode", summary: "OpenCode 的一次性运行模式", argumentMode: .promptArgument, outputMode: .jsonLines)
    ]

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

    static func command(id: String, prompt: String, path: String? = nil) -> (path: String, arguments: [String], stdin: String)? {
        guard let definition = definitions.first(where: { $0.id == id }) else { return nil }
        if id == "custom" {
            guard let path, FileManager.default.isExecutableFile(atPath: path) else { return nil }
            return (path, [], prompt)
        }
        guard let executable = executable(for: definition, explicitPath: path) else { return nil }
        let arguments: [String]
        switch id {
        case "agy":
            // Explanations are short reading tasks. Disable extended reasoning
            // and use the fast Neon model to avoid paying a long thinking delay.
            arguments = ["--sandbox", "--effort", "low", "--model", "gemini-4-neon-low", "--output-format", "json", "--disable-slash-commands", "--print=\(prompt)"]
        case "codex":
            arguments = ["exec", "--json", "--ephemeral", "--sandbox", "read-only", "--skip-git-repo-check", "--config", "approval_policy=\"never\"", prompt]
        case "claude":
            arguments = ["-p", prompt]
        case "copilot":
            arguments = ["-p", prompt]
        case "opencode":
            arguments = ["run", "--format", "json", prompt]
        default:
            arguments = []
        }
        return (executable, arguments, definition.argumentMode == .standardInput ? prompt : "")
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
        for line in trimmed.split(whereSeparator: \.isNewline) {
            guard let response = responseText(in: String(line)) else { continue }
            pieces.append(response)
        }
        if !pieces.isEmpty { return pieces.joined(separator: "\n") }
        return trimmed
    }

    private static func responseText(in raw: String) -> String? {
        guard let data = raw.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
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
