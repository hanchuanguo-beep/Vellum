import Foundation

/// Keeps one Antigravity CLI process alive and talks to it over ACP JSON-RPC.
/// Each Vellum request still gets a fresh ACP session, so selected-text
/// conversations never leak into one another.
final class AntigravityACP: @unchecked Sendable {
    typealias JSON = [String: Any]
    private struct ResultBox: @unchecked Sendable {
        let value: JSON
    }

    static let shared = AntigravityACP()

    private let lock = NSLock()
    private var process: Process?
    private var input: FileHandle?
    private var output: FileHandle?
    private var readBuffer = Data()
    private var nextID = 1
    private var pending: [Int: CheckedContinuation<ResultBox, Error>] = [:]
    private var promptID: Int?
    private var promptStream: AsyncThrowingStream<String, Error>.Continuation?
    private var executablePath = ""

    private init() {}

    func prompt(_ text: String, executablePath path: String, model: String) async throws -> AsyncThrowingStream<String, Error> {
        try await ensureProcess(path: path)
        let session = try await newSession(model: model)
        let stream = AsyncThrowingStream<String, Error> { continuation in
            let id = self.reserveID()
            self.lock.lock()
            self.promptID = id
            self.promptStream = continuation
            self.lock.unlock()
            continuation.onTermination = { [weak self] _ in
                self?.cancelPrompt()
            }
            do {
                try self.send([
                    "jsonrpc": "2.0",
                    "id": id,
                    "method": "session/prompt",
                    "params": [
                        "sessionId": session,
                        "prompt": [["type": "text", "text": text]]
                    ]
                ])
            } catch {
                continuation.finish(throwing: error)
            }
        }
        return stream
    }

    private func ensureProcess(path: String) async throws {
        let alive = withLock { self.process?.isRunning == true && self.executablePath == path }
        if alive { return }

        stopProcess()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = ["acp", "--sandbox", "--process-per-session"]
        process.currentDirectoryURL = FileManager.default.temporaryDirectory
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = [
            "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin",
            NSHomeDirectory() + "/.local/bin",
            NSHomeDirectory() + "/.npm-global/bin",
            NSHomeDirectory() + "/.cargo/bin",
            NSHomeDirectory() + "/.gemini/bin"
        ].joined(separator: ":")
        process.environment = environment
        let input = Pipe()
        let output = Pipe()
        let errors = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = errors
        try process.run()
        errors.fileHandleForReading.readabilityHandler = { handle in
            _ = handle.availableData
        }

        withLock {
            self.process = process
            self.input = input.fileHandleForWriting
            self.output = output.fileHandleForReading
            self.executablePath = path
            self.nextID = 1
            self.readBuffer.removeAll(keepingCapacity: true)
        }

        output.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else { return }
            self?.receive(data)
        }

        _ = try await request(
            method: "initialize",
            params: [
                "protocolVersion": 1,
                "clientCapabilities": [:],
                "clientInfo": ["name": "Vellum", "version": "0.3"]
            ]
        )
    }

    private func newSession(model: String) async throws -> String {
        let result = try await request(
            method: "session/new",
            params: [
                "cwd": FileManager.default.temporaryDirectory.path,
                "mcpServers": []
            ]
        )
        guard let session = result["sessionId"] as? String, !session.isEmpty else {
            throw ChatFailure.command("Antigravity 没有建立会话。")
        }
        let parts = CLIRegistry.splitModel(model)
        _ = try await request(
            method: "session/set_config_option",
            params: ["sessionId": session, "configId": "model", "value": parts.base]
        )
        _ = try await request(
            method: "session/set_config_option",
            params: ["sessionId": session, "configId": "thought_level", "value": parts.thought]
        )
        return session
    }

    private func request(method: String, params: JSON) async throws -> JSON {
        let id = reserveID()
        let box: ResultBox = try await withCheckedThrowingContinuation { continuation in
            lock.lock()
            pending[id] = continuation
            lock.unlock()
            let timer = Task {
                try? await Task.sleep(for: .seconds(25))
                let waiter: CheckedContinuation<ResultBox, Error>? = self.withLock {
                    self.pending.removeValue(forKey: id)
                }
                waiter?.resume(throwing: ChatFailure.command("命令没有在时间内回答。"))
            }
            do {
                try send(["jsonrpc": "2.0", "id": id, "method": method, "params": params])
            } catch {
                timer.cancel()
                let waiter: CheckedContinuation<ResultBox, Error>? = self.withLock {
                    self.pending.removeValue(forKey: id)
                }
                waiter?.resume(throwing: error)
            }
        }
        return box.value
    }

    private func reserveID() -> Int {
        withLock {
            let id = nextID
            nextID += 1
            return id
        }
    }

    private func withLock<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    private func send(_ object: JSON) throws {
        let data = try JSONSerialization.data(withJSONObject: object) + Data([10])
        lock.lock()
        let input = self.input
        lock.unlock()
        guard let input else { throw ChatFailure.command("Antigravity CLI 已停止。") }
        try input.write(contentsOf: data)
    }

    private func receive(_ data: Data) {
        lock.lock()
        readBuffer.append(data)
        var lines: [Data] = []
        while let newline = readBuffer.firstIndex(of: 10) {
            lines.append(readBuffer.subdata(in: 0..<newline))
            readBuffer.removeSubrange(0...newline)
        }
        lock.unlock()
        for line in lines {
            guard let object = try? JSONSerialization.jsonObject(with: line) as? JSON else { continue }
            handle(object)
        }
    }

    private func handle(_ object: JSON) {
        if let id = object["id"] as? Int {
            lock.lock()
            if id == promptID {
                let stream = promptStream
                promptID = nil
                promptStream = nil
                lock.unlock()
                if let error = object["error"] as? JSON {
                    stream?.finish(throwing: ChatFailure.command(error["message"] as? String ?? "Antigravity 请求失败。"))
                } else {
                    stream?.finish()
                }
                return
            }
            let waiter = pending.removeValue(forKey: id)
            lock.unlock()
            if let waiter {
                let failure = (object["error"] as? JSON)?["message"] as? String
                let box = ResultBox(value: (object["result"] as? JSON) ?? [:])
                // Resume off the pipe callback. Resuming inline blocks the next reply.
                DispatchQueue.global(qos: .userInitiated).async {
                    if let failure {
                        waiter.resume(throwing: ChatFailure.command(failure.isEmpty ? "Antigravity 请求失败。" : failure))
                    } else {
                        waiter.resume(returning: box)
                    }
                }
            }
        }

        guard object["method"] as? String == "session/update",
              let params = object["params"] as? JSON,
              let update = params["update"] as? JSON,
              update["sessionUpdate"] as? String == "agent_message_chunk",
              let content = update["content"] as? JSON,
              let text = content["text"] as? String,
              !text.isEmpty else { return }
        lock.lock()
        let stream = promptStream
        lock.unlock()
        stream?.yield(text)
    }

    private func cancelPrompt() {
        lock.lock()
        let session = promptStream != nil
        let stream = promptStream
        promptID = nil
        promptStream = nil
        lock.unlock()
        if session { stream?.finish() }
    }

    private func stopProcess() {
        lock.lock()
        let process = self.process
        let output = self.output
        self.process = nil
        self.input = nil
        self.output = nil
        self.promptID = nil
        self.promptStream?.finish()
        self.promptStream = nil
        lock.unlock()
        output?.readabilityHandler = nil
        if process?.isRunning == true { process?.terminate() }
    }
}
