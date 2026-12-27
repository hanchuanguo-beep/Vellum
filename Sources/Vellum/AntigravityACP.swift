import Foundation

/// Keeps one Antigravity CLI process alive and talks to it over ACP JSON-RPC.
/// Keeps one pre-configured standby session ready in the background so Explain starts
/// without waiting for `session/new`, and reuses the active ACP session across follow-up
/// turns within the same card so prompt caching stays warm.
final class AntigravityACP: @unchecked Sendable {
    typealias JSON = [String: Any]
    private struct ResultBox: @unchecked Sendable {
        let value: JSON
    }
    private struct BoundSession {
        var id: String
        var model: String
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
    private var activeSessionID: String?
    private var promptStream: AsyncThrowingStream<String, Error>.Continuation?
    private var executablePath = ""
    private var initTask: Task<Void, Error>?
    private var initPath = ""
    private var standbySession: BoundSession?
    private var standbyPreparing = false
    private var boundSessions: [UUID: BoundSession] = [:]
    private var boundOrder: [UUID] = []
    private let maxBoundSessions = 4

    private init() {}

    /// Warms the persistent ACP process and prepares one pre-configured standby session
    /// in the background so the user's first AI explanation avoids session setup latency.
    func prewarm(executablePath path: String, model: String = "gemini-4-hydrogen-low") {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, FileManager.default.isExecutableFile(atPath: trimmed) else { return }
        let effectiveModel = model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "gemini-4-hydrogen-low" : model

        // Fast path: if a standby session already exists with a different model, reconfigure it in ~11 ms.
        let existingToReconfigure: String? = withLock {
            guard process?.isRunning == true, executablePath == trimmed, let existing = standbySession else {
                return nil
            }
            return existing.model == effectiveModel ? "" : existing.id
        }
        if let existingID = existingToReconfigure {
            if existingID.isEmpty { return }
            Task.detached(priority: .utility) { [weak self] in
                guard let self else { return }
                if (try? await self.configureSession(existingID, model: effectiveModel)) != nil {
                    self.withLock {
                        if self.standbySession?.id == existingID {
                            self.standbySession = BoundSession(id: existingID, model: effectiveModel)
                        }
                    }
                }
            }
            return
        }

        let shouldPrepare = withLock { () -> Bool in
            if standbyPreparing { return false }
            standbyPreparing = true
            return true
        }
        guard shouldPrepare else { return }

        Task.detached(priority: .utility) { [weak self] in
            guard let self else { return }
            defer { self.withLock { self.standbyPreparing = false } }
            do {
                try await self.ensureProcess(path: trimmed)
                let sessionID = try await self.createConfiguredSession(model: effectiveModel)
                self.withLock {
                    if self.executablePath == trimmed, self.standbySession == nil {
                        self.standbySession = BoundSession(id: sessionID, model: effectiveModel)
                    }
                }
            } catch {
                // Silent best-effort warmup; real requests will retry and surface errors.
            }
        }
    }

    func hasSession(for conversationID: UUID, executablePath path: String) -> Bool {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        return withLock {
            process?.isRunning == true
                && executablePath == trimmed
                && boundSessions[conversationID] != nil
        }
    }

    func endConversation(_ conversationID: UUID) {
        let removed: BoundSession? = withLock {
            boundOrder.removeAll { $0 == conversationID }
            return boundSessions.removeValue(forKey: conversationID)
        }
        if let removed {
            try? send([
                "jsonrpc": "2.0",
                "method": "session/cancel",
                "params": ["sessionId": removed.id]
            ])
        }
    }

    func shutdown() {
        stopProcess()
    }

    func prompt(
        _ text: String,
        executablePath path: String,
        model: String,
        conversationID: UUID? = nil
    ) async throws -> AsyncThrowingStream<String, Error> {
        try await ensureProcess(path: path)
        let session = try await acquireSession(path: path, model: model, conversationID: conversationID)
        let stream = AsyncThrowingStream<String, Error> { continuation in
            let id = self.reserveID()
            self.lock.lock()
            let previousStream = self.promptStream
            let previousSession = self.activeSessionID
            self.promptID = id
            self.activeSessionID = session
            self.promptStream = continuation
            self.lock.unlock()
            previousStream?.finish()
            if let previousSession, previousSession != session {
                try? self.send([
                    "jsonrpc": "2.0",
                    "method": "session/cancel",
                    "params": ["sessionId": previousSession]
                ])
            }
            continuation.onTermination = { [weak self] _ in
                self?.cancelPrompt(expectedID: id)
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
                self.withLock {
                    if self.promptID == id {
                        self.promptID = nil
                        self.activeSessionID = nil
                        self.promptStream = nil
                    }
                }
                continuation.finish(throwing: error)
            }
        }
        return stream
    }

    private func acquireSession(path: String, model: String, conversationID: UUID?) async throws -> String {
        let effectiveModel = model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "gemini-4-hydrogen-low" : model

        // 1. Reuse existing ACP session for follow-up turns within the same card (warm KV cache!).
        if let conversationID, let existing = withLock({ boundSessions[conversationID] }) {
            if existing.model != effectiveModel {
                try await configureSession(existing.id, model: effectiveModel)
                withLock {
                    boundSessions[conversationID] = BoundSession(id: existing.id, model: effectiveModel)
                }
            }
            return existing.id
        }

        // 2. Claim the pre-warmed standby session in 0 ms when available.
        let takenStandby: BoundSession? = withLock {
            let s = standbySession
            standbySession = nil
            return s
        }
        let sessionID: String
        if let takenStandby {
            if takenStandby.model != effectiveModel {
                try await configureSession(takenStandby.id, model: effectiveModel)
            }
            sessionID = takenStandby.id
        } else {
            sessionID = try await createConfiguredSession(model: effectiveModel)
        }

        if let conversationID {
            withLock {
                boundSessions[conversationID] = BoundSession(id: sessionID, model: effectiveModel)
                boundOrder.removeAll { $0 == conversationID }
                boundOrder.append(conversationID)
                while boundOrder.count > maxBoundSessions {
                    let evicted = boundOrder.removeFirst()
                    boundSessions.removeValue(forKey: evicted)
                }
            }
        }

        // Replenish the next standby session in the background so subsequent selections are also 0 ms.
        prewarm(executablePath: path, model: effectiveModel)
        return sessionID
    }

    private func ensureProcess(path: String) async throws {
        let task: Task<Void, Error> = withLock {
            if self.process?.isRunning == true, self.executablePath == path, let existing = self.initTask {
                return existing
            }
            if let existing = self.initTask, self.initPath == path {
                return existing
            }
            let created = Task { [weak self] in
                guard let self else { throw ChatFailure.command("Antigravity CLI 已停止。") }
                try await self.launchAndInitialize(path: path)
            }
            self.initTask = created
            self.initPath = path
            return created
        }
        do {
            try await task.value
        } catch {
            withLock {
                if self.initPath == path {
                    self.initTask = nil
                    self.initPath = ""
                }
            }
            throw error
        }
    }

    private func launchAndInitialize(path: String) async throws {
        stopProcess(clearInitTask: false)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        // Keep sessions in-process and skip default user skills/customizations so each
        // isolated session avoids extra worker startup and workspace overhead.
        process.arguments = [
            "acp",
            "--sandbox",
            "--disable-telemetry",
            "--include-default-customizations=false"
        ]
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
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil }
        }

        withLock {
            self.process = process
            self.input = input.fileHandleForWriting
            self.output = output.fileHandleForReading
            self.executablePath = path
            self.nextID = 1
            self.standbySession = nil
            self.boundSessions.removeAll()
            self.boundOrder.removeAll()
            self.readBuffer.removeAll(keepingCapacity: true)
        }

        output.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
                self?.handleEOF(for: process)
                return
            }
            self?.receive(data)
        }

        _ = try await request(
            method: "initialize",
            params: [
                "protocolVersion": 1,
                "clientCapabilities": [:],
                "clientInfo": ["name": "Vellum", "version": "0.6"]
            ]
        )
    }

    private func createConfiguredSession(model: String) async throws -> String {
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
        try await configureSession(session, model: model)
        return session
    }

    private func configureSession(_ session: String, model: String) async throws {
        let parts = CLIRegistry.splitModel(model)
        _ = try await request(
            method: "session/set_config_option",
            params: ["sessionId": session, "configId": "model", "value": parts.base]
        )
        _ = try await request(
            method: "session/set_config_option",
            params: ["sessionId": session, "configId": "thought_level", "value": parts.thought]
        )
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
                activeSessionID = nil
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
            return
        }

        guard object["method"] as? String == "session/update",
              let params = object["params"] as? JSON,
              let update = params["update"] as? JSON,
              update["sessionUpdate"] as? String == "agent_message_chunk",
              let content = update["content"] as? JSON,
              let text = content["text"] as? String,
              !text.isEmpty else { return }

        let sessionID = params["sessionId"] as? String
        lock.lock()
        let matchesSession = (activeSessionID == nil || sessionID == nil || sessionID == activeSessionID)
        let stream = matchesSession ? promptStream : nil
        lock.unlock()
        stream?.yield(text)
    }

    private func cancelPrompt(expectedID: Int) {
        lock.lock()
        guard promptID == expectedID else {
            lock.unlock()
            return
        }
        let session = activeSessionID
        let stream = promptStream
        promptID = nil
        activeSessionID = nil
        promptStream = nil
        lock.unlock()
        if let session {
            try? send([
                "jsonrpc": "2.0",
                "method": "session/cancel",
                "params": ["sessionId": session]
            ])
        }
        stream?.finish()
    }

    private func handleEOF(for endedProcess: Process) {
        lock.lock()
        guard self.process === endedProcess else {
            lock.unlock()
            return
        }
        let waiters = Array(pending.values)
        pending.removeAll()
        let stream = promptStream
        self.process = nil
        self.input = nil
        self.output = nil
        self.promptID = nil
        self.activeSessionID = nil
        self.promptStream = nil
        self.initTask = nil
        self.initPath = ""
        self.standbySession = nil
        self.boundSessions.removeAll()
        self.boundOrder.removeAll()
        lock.unlock()

        let failure = ChatFailure.command("Antigravity CLI 意外退出了。")
        for waiter in waiters {
            DispatchQueue.global(qos: .userInitiated).async {
                waiter.resume(throwing: failure)
            }
        }
        stream?.finish(throwing: failure)
    }

    private func stopProcess(clearInitTask: Bool = true) {
        lock.lock()
        let process = self.process
        let output = self.output
        let waiters = Array(pending.values)
        pending.removeAll()
        let stream = self.promptStream
        self.process = nil
        self.input = nil
        self.output = nil
        self.promptID = nil
        self.activeSessionID = nil
        self.promptStream = nil
        self.standbySession = nil
        self.boundSessions.removeAll()
        self.boundOrder.removeAll()
        if clearInitTask {
            self.initTask = nil
            self.initPath = ""
        }
        lock.unlock()
        output?.readabilityHandler = nil
        let failure = ChatFailure.command("Antigravity CLI 已停止。")
        for waiter in waiters {
            DispatchQueue.global(qos: .userInitiated).async {
                waiter.resume(throwing: failure)
            }
        }
        stream?.finish()
        if process?.isRunning == true { process?.terminate() }
    }
}
