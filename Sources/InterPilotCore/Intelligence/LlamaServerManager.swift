import Darwin
import Foundation

// File-scoped PID tracking used by signal/atexit handlers and orphan sweeping so parallel instances
// never kill each other's active llama-server and shutdown leaves zero orphans.
private let gManagedPIDLock = NSLock()
private var gActiveManagedPIDs = Set<pid_t>()
private var gInstalledExitHooks = false

private func registerManagedLlamaPID(_ pid: pid_t) {
    guard pid > 0 else { return }
    gManagedPIDLock.lock()
    gActiveManagedPIDs.insert(pid)
    gManagedPIDLock.unlock()
}

private func unregisterManagedLlamaPID(_ pid: pid_t) {
    guard pid > 0 else { return }
    gManagedPIDLock.lock()
    gActiveManagedPIDs.remove(pid)
    gManagedPIDLock.unlock()
}

private func terminateManagedLlamaAtExit() {
    gManagedPIDLock.lock()
    let pids = Array(gActiveManagedPIDs)
    gActiveManagedPIDs.removeAll()
    gManagedPIDLock.unlock()
    for pid in pids where pid > 0 {
        kill(pid, SIGTERM)
    }
}

private func handleTerminationSignal(_ sig: Int32) {
    terminateManagedLlamaAtExit()
    Darwin._exit(0)
}

public enum LlamaServerError: Error, LocalizedError {
    case binaryNotFound
    case modelNotFound(String)
    case ephemeralPortFailed
    case launchFailed(String)
    case healthTimeout(String)

    public var errorDescription: String? {
        switch self {
        case .binaryNotFound: return "Bundled llama-server binary not found in Contents/Resources/Models/."
        case .modelNotFound(let name): return "Bundled LLM model missing: \(name)."
        case .ephemeralPortFailed: return "Failed to bind a local ephemeral port on 127.0.0.1."
        case .launchFailed(let msg): return "Failed to launch llama-server: \(msg)."
        case .healthTimeout(let log): return "llama-server did not become healthy in time.\n\(log)"
        }
    }
}

public actor LlamaServerManager {
    private var process: Process?
    private var ownedPID: pid_t = 0
    private var stdoutPipe: Pipe?
    private var stderrPipe: Pipe?
    private var recentLogs: String = ""
    private var startupTask: Task<URL, Error>?
    public private(set) var boundPort: UInt16?
    public private(set) var isWarm: Bool = false

    public var baseURL: URL? {
        guard let boundPort else { return nil }
        return URL(string: "http://127.0.0.1:\(boundPort)")
    }

    public init() {
        Self.installExitHooksIfNeeded()
    }

    public func startIfNeeded(
        binaryURL: URL? = ModelPaths.resolveLlamaServerBinary(),
        modelURL: URL? = ModelPaths.resolveQwenModel(),
        contextSize: Int = 4096
    ) async throws -> URL {
        if let proc = process, proc.isRunning, isWarm, let url = baseURL {
            return url
        }

        if let existingTask = startupTask {
            return try await existingTask.value
        }

        let task = Task.detached(priority: .userInitiated) { [self] in
            try await self.launchAndWarm(
                binaryURL: binaryURL,
                modelURL: modelURL,
                contextSize: contextSize
            )
        }
        startupTask = task
        do {
            let url = try await task.value
            startupTask = nil
            return url
        } catch {
            startupTask = nil
            throw error
        }
    }

    private func launchAndWarm(
        binaryURL: URL?,
        modelURL: URL?,
        contextSize: Int
    ) async throws -> URL {
        stopProcessOnly()

        guard let binaryURL, FileManager.default.isExecutableFile(atPath: binaryURL.path) else {
            throw LlamaServerError.binaryNotFound
        }
        guard let modelURL, FileManager.default.fileExists(atPath: modelURL.path) else {
            throw LlamaServerError.modelNotFound(ModelPaths.qwenModelFilename)
        }

        // Sweep any orphaned llama-server instances from earlier abnormal exits so Metal memory stays bounded.
        Self.sweepOrphanProcesses(matchingPath: binaryURL.path)

        let port = try Self.allocateEphemeralLoopbackPort()
        let proc = Process()
        proc.executableURL = binaryURL
        // Verified llama.cpp b13566 flags: `-fa on` explicitly required!
        proc.arguments = [
            "--model", modelURL.path,
            "--host", "127.0.0.1",
            "--port", String(port),
            "-ngl", "99",
            "-fa", "on",
            "-c", String(contextSize),
            "-np", "1",
            "--cache-reuse", "64",
            "--no-webui"
        ]

        var env = ProcessInfo.processInfo.environment
        let libDir = binaryURL.deletingLastPathComponent().path
        env["DYLD_LIBRARY_PATH"] = libDir
        proc.environment = env

        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe

        recentLogs = ""
        errPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty, let chunk = String(data: data, encoding: .utf8) else { return }
            Task { await self?.appendLog(chunk) }
        }
        outPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty, let chunk = String(data: data, encoding: .utf8) else { return }
            Task { await self?.appendLog(chunk) }
        }

        do {
            try proc.run()
        } catch {
            throw LlamaServerError.launchFailed(error.localizedDescription)
        }

        process = proc
        ownedPID = proc.processIdentifier
        stdoutPipe = outPipe
        stderrPipe = errPipe
        boundPort = port
        registerManagedLlamaPID(ownedPID)
        isWarm = false

        let healthURL = URL(string: "http://127.0.0.1:\(port)/health")!
        try await waitForHealthy(url: healthURL, process: proc, timeoutSeconds: 45)

        let serverBaseURL = URL(string: "http://127.0.0.1:\(port)")!
        await warmSystemPromptKVCache(baseURL: serverBaseURL)
        isWarm = true
        return serverBaseURL
    }

    public func stop() {
        startupTask?.cancel()
        startupTask = nil
        stopProcessOnly()
    }

    private func stopProcessOnly() {
        stdoutPipe?.fileHandleForReading.readabilityHandler = nil
        stderrPipe?.fileHandleForReading.readabilityHandler = nil
        stdoutPipe = nil
        stderrPipe = nil

        if let proc = process {
            if proc.isRunning {
                proc.terminate()
                let deadline = Date().addingTimeInterval(2.0)
                while proc.isRunning && Date() < deadline {
                    Thread.sleep(forTimeInterval: 0.05)
                }
                if proc.isRunning {
                    kill(proc.processIdentifier, SIGKILL)
                }
            }
        }
        if ownedPID > 0 {
            unregisterManagedLlamaPID(ownedPID)
            ownedPID = 0
        }
        process = nil
        boundPort = nil
        isWarm = false
        recentLogs.removeAll(keepingCapacity: false)
    }

    /// Clears in-memory server logs and evicts stale conversation tokens from KV slot 0
    /// while leaving the static system prompt warm for instant next-question TTFT.
    public func clearSessionKVCache() async {
        recentLogs.removeAll(keepingCapacity: false)
        guard let proc = process, proc.isRunning, let url = baseURL else { return }

        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }

        var eraseReq = URLRequest(url: url.appendingPathComponent("slots/0"))
        var components = URLComponents(url: eraseReq.url!, resolvingAgainstBaseURL: false)
        components?.queryItems = [URLQueryItem(name: "action", value: "erase")]
        if let finalURL = components?.url {
            eraseReq.url = finalURL
        }
        eraseReq.httpMethod = "POST"
        eraseReq.timeoutInterval = 1.5
        _ = try? await session.data(for: eraseReq)

        await warmSystemPromptKVCache(baseURL: url)
    }

    private func appendLog(_ chunk: String) {
        recentLogs.append(chunk)
        if recentLogs.count > 4_000 {
            recentLogs.removeFirst(recentLogs.count - 4_000)
        }
    }

    private func waitForHealthy(url: URL, process: Process, timeoutSeconds: TimeInterval) async throws {
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let deadline = Date().addingTimeInterval(timeoutSeconds)

        while Date() < deadline {
            if !process.isRunning {
                throw LlamaServerError.launchFailed("llama-server exited early with status \(process.terminationStatus).\n\(recentLogs)")
            }
            var req = URLRequest(url: url)
            req.timeoutInterval = 1.0
            if let (_, response) = try? await session.data(for: req),
               let http = response as? HTTPURLResponse,
               http.statusCode == 200 {
                return
            }
            try await Task.sleep(nanoseconds: 150_000_000)
        }

        throw LlamaServerError.healthTimeout(recentLogs)
    }

    /// Pre-evaluates the static system prompt into KV slot 0 so the first real interview question hits warm cache.
    private func warmSystemPromptKVCache(baseURL: URL) async {
        let url = baseURL.appendingPathComponent("v1/chat/completions")
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.timeoutInterval = 15.0

        let payload: [String: Any] = [
            "messages": [
                ["role": "system", "content": PromptBuilder.systemPrompt],
                ["role": "user", "content": "Ready."]
            ],
            "max_tokens": 1,
            "temperature": 0.0,
            "stream": false,
            "cache_prompt": true,
            "id_slot": 0
        ]
        guard let body = try? JSONSerialization.data(withJSONObject: payload) else { return }
        req.httpBody = body

        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        _ = try? await session.data(for: req)
    }

    private static func allocateEphemeralLoopbackPort() throws -> UInt16 {
        let sock = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard sock >= 0 else { throw LlamaServerError.ephemeralPortFailed }
        defer { Darwin.close(sock) }

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")

        let bindResult = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.bind(sock, sockPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindResult == 0 else { throw LlamaServerError.ephemeralPortFailed }

        var assigned = sockaddr_in()
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        let nameResult = withUnsafeMutablePointer(to: &assigned) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.getsockname(sock, sockPtr, &len)
            }
        }
        guard nameResult == 0 else { throw LlamaServerError.ephemeralPortFailed }
        return UInt16(bigEndian: assigned.sin_port)
    }

    private static func sweepOrphanProcesses(matchingPath path: String) {
        let escaped = NSRegularExpression.escapedPattern(for: path)
        let pgrep = Process()
        pgrep.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
        pgrep.arguments = ["-f", escaped]
        let outPipe = Pipe()
        pgrep.standardOutput = outPipe
        pgrep.standardError = Pipe()
        do {
            try pgrep.run()
        } catch {
            return
        }
        pgrep.waitUntilExit()
        let data = outPipe.fileHandleForReading.readDataToEndOfFile()
        guard let output = String(data: data, encoding: .utf8), !output.isEmpty else { return }

        gManagedPIDLock.lock()
        let active = gActiveManagedPIDs
        gManagedPIDLock.unlock()

        var killedAny = false
        for line in output.split(whereSeparator: \.isNewline) {
            if let pid = pid_t(line.trimmingCharacters(in: .whitespaces)),
               pid > 0,
               !active.contains(pid) {
                kill(pid, SIGTERM)
                killedAny = true
            }
        }
        if killedAny {
            Thread.sleep(forTimeInterval: 0.15)
        }
    }

    private static func installExitHooksIfNeeded() {
        guard !gInstalledExitHooks else { return }
        gInstalledExitHooks = true
        atexit(terminateManagedLlamaAtExit)
        signal(SIGTERM, handleTerminationSignal)
        signal(SIGINT, handleTerminationSignal)
    }
}
