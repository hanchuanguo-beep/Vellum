import Foundation

struct ChatMessage: Equatable {
    var role: String
    var content: String
}

enum ChatFailure: Error, Sendable {
    case missingKey
    case badURL
    case status(Int, String)
    case empty
    case command(String)
}

struct ChatSettings: Equatable {
    var endpoint: String
    var modelID: String
    var apiKey: String
    var useCommand: Bool
    var commandID: String
    var commandPath: String
    var effort: String
    var maxTokens: Int
}

enum ChatClient {
    static func stream(
        _ messages: [ChatMessage],
        settings: ChatSettings,
        conversationID: UUID? = nil
    ) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    if settings.useCommand {
                        try await streamCommand(messages, settings: settings, conversationID: conversationID, continuation: continuation)
                    } else {
                        try await streamAPI(messages, settings: settings, continuation: continuation)
                    }
                    continuation.finish()
                } catch is CancellationError {
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private static func streamAPI(
        _ messages: [ChatMessage],
        settings: ChatSettings,
        continuation: AsyncThrowingStream<String, Error>.Continuation
    ) async throws {
        let key = settings.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { throw ChatFailure.missingKey }
        guard let url = TextPolicy.completionsURL(from: settings.endpoint) else { throw ChatFailure.badURL }
        let model = settings.modelID.trimmingCharacters(in: .whitespacesAndNewlines)
        let body: [String: Any] = [
            "model": model.isEmpty ? "default" : model,
            "messages": messages.map { ["role": $0.role, "content": $0.content] },
            "stream": true,
            "thinking": ["type": "disabled"],
            "temperature": 0.2,
            "max_tokens": settings.maxTokens
        ]
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 45
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (bytes, response) = try await URLSession.shared.bytes(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if !(200...299).contains(status) {
            var data = Data()
            for try await byte in bytes {
                data.append(byte)
                if data.count >= 2000 { break }
            }
            throw ChatFailure.status(status, message(from: data) ?? "请求没有成功。")
        }

        var yielded = false
        for try await line in bytes.lines {
            try Task.checkCancellation()
            let payload: String
            if line.hasPrefix("data:") {
                payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
            } else if line.hasPrefix("{") {
                payload = line
            } else {
                continue
            }
            if payload == "[DONE]" { break }
            guard let data = payload.data(using: .utf8) else { continue }
            if let piece = textPiece(from: data) {
                yielded = true
                continuation.yield(piece)
            } else if let failure = errorMessage(from: data) {
                throw ChatFailure.status(status, failure)
            }
        }
        if !yielded { throw ChatFailure.empty }
    }

    private static func streamCommand(
        _ messages: [ChatMessage],
        settings: ChatSettings,
        conversationID: UUID?,
        continuation: AsyncThrowingStream<String, Error>.Continuation
    ) async throws {
        let prompt: String
        if messages.count == 1, messages[0].role == "user" {
            prompt = messages[0].content
        } else {
            prompt = messages.map { "\($0.role):\n\($0.content)" }.joined(separator: "\n\n")
        }
        let explicitPath = settings.commandPath.trimmingCharacters(in: .whitespacesAndNewlines)
        let path = explicitPath.isEmpty ? nil : explicitPath
        let commandID = settings.commandID == "custom" && !explicitPath.isEmpty
            ? (CLIRegistry.inferredID(for: explicitPath) ?? settings.commandID)
            : settings.commandID
        guard let invocation = CLIRegistry.command(id: commandID, prompt: prompt, path: path, modelID: settings.modelID, effort: settings.effort) else {
            if !explicitPath.isEmpty && !FileManager.default.isExecutableFile(atPath: explicitPath) {
                throw ChatFailure.command("找不到这个命令。")
            }
            throw ChatFailure.command("没有找到可用的命令行工具。请先在设置里安装或选择正确的命令。")
        }
        let runner = CommandRunner()
        if commandID == "agy" {
            let stream = try await AntigravityACP.shared.prompt(
                prompt,
                executablePath: invocation.path,
                model: settings.modelID,
                conversationID: conversationID
            )
            for try await piece in stream {
                continuation.yield(piece)
            }
            return
        }
        let work = Task.detached(priority: .userInitiated) {
            try runner.run(path: invocation.path, arguments: invocation.arguments, stdin: invocation.stdin)
        }
        let text = try await withTaskCancellationHandler(operation: {
            try await work.value
        }, onCancel: {
            runner.cancel()
        })
        let mode = CLIRegistry.definitions.first(where: { $0.id == commandID })?.outputMode ?? .plain
        let trimmed = CLIRegistry.text(from: text, mode: mode)
        guard !trimmed.isEmpty else { throw ChatFailure.empty }
        continuation.yield(trimmed)
    }

    static func message(from data: Data) -> String? { errorMessage(from: data) }

    private static func errorMessage(from data: Data) -> String? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        if let error = object["error"] as? [String: Any], let message = error["message"] as? String, !message.isEmpty {
            return message
        }
        return nil
    }

    private static func textPiece(from data: Data) -> String? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = object["choices"] as? [[String: Any]],
              let first = choices.first else { return nil }
        if let delta = first["delta"] as? [String: Any], let content = delta["content"] as? String, !content.isEmpty {
            return content
        }
        if let message = first["message"] as? [String: Any], let content = message["content"] as? String, !content.isEmpty {
            return content
        }
        return nil
    }
}

private final class OutputBox: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()

    func append(_ chunk: Data) {
        lock.lock()
        data.append(chunk)
        lock.unlock()
    }

    func string() -> String {
        lock.lock()
        defer { lock.unlock() }
        return String(data: data, encoding: .utf8) ?? ""
    }
}

private final class CommandRunner: @unchecked Sendable {
    private let lock = NSLock()
    private var process: Process?

    func cancel() {
        lock.lock()
        let running = process
        lock.unlock()
        if running?.isRunning == true { running?.terminate() }
    }

    func run(path: String, arguments: [String], stdin: String) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.currentDirectoryURL = FileManager.default.temporaryDirectory
        var environment = ProcessInfo.processInfo.environment
        let knownPath = [
            "/opt/homebrew/bin",
            "/usr/local/bin",
            "/usr/bin",
            "/bin",
            NSHomeDirectory() + "/.local/bin",
            NSHomeDirectory() + "/.npm-global/bin",
            NSHomeDirectory() + "/.cargo/bin",
            NSHomeDirectory() + "/.gemini/bin"
        ].joined(separator: ":")
        environment["PATH"] = knownPath + ":" + (environment["PATH"] ?? "")
        process.environment = environment
        let input = Pipe()
        let output = Pipe()
        let errors = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = errors
        try process.run()
        lock.lock()
        self.process = process
        lock.unlock()
        defer {
            lock.lock()
            self.process = nil
            lock.unlock()
        }
        if !stdin.isEmpty { input.fileHandleForWriting.write(Data(stdin.utf8)) }
        try? input.fileHandleForWriting.close()

        let box = OutputBox()
        let errorBox = OutputBox()
        let group = DispatchGroup()
        group.enter()
        output.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            if chunk.isEmpty {
                handle.readabilityHandler = nil
                group.leave()
            } else {
                box.append(chunk)
            }
        }
        group.enter()
        errors.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            if chunk.isEmpty {
                handle.readabilityHandler = nil
                group.leave()
            } else {
                errorBox.append(chunk)
            }
        }
        let deadline = Date().addingTimeInterval(120)
        while process.isRunning, Date() < deadline {
            Thread.sleep(forTimeInterval: 0.05)
        }
        if process.isRunning {
            process.terminate()
            let killAfter = Date().addingTimeInterval(2)
            while process.isRunning, Date() < killAfter {
                Thread.sleep(forTimeInterval: 0.05)
            }
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        }
        _ = group.wait(timeout: .now() + 2)
        let text = box.string()
        if process.terminationStatus != 0 {
            if let jsonError = CLIRegistry.errorMessage(from: text) {
                let brief = jsonError.count > 280 ? String(jsonError.prefix(280)) : jsonError
                throw ChatFailure.command(brief)
            }
            let detail = errorBox.string().trimmingCharacters(in: .whitespacesAndNewlines)
            let fallback = text.trimmingCharacters(in: .whitespacesAndNewlines)
            let raw = detail.isEmpty ? fallback : detail
            let brief = raw.count > 280 ? String(raw.prefix(280)) : raw
            throw ChatFailure.command(brief.isEmpty ? "命令没有完成。" : brief)
        }
        return text
    }
}

extension ChatFailure: LocalizedError {
    var errorDescription: String? {
        switch self {
        case .missingKey:
            return "还没有接上回答的命令。"
        case .badURL:
            return "接口地址不对。"
        case .status(let code, let message):
            if code == 401 { return "密钥被拒绝了。" }
            if code == 402 || code == 429 { return "请求太频繁，或额度不够。" }
            return message.isEmpty ? "请求没有成功。" : message
        case .empty:
            return "没有返回可显示的内容。"
        case .command(let message):
            return message
        }
    }
}
