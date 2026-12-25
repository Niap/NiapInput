import Foundation

public enum TranslationStyle: String, CaseIterable, Sendable {
    case natural = "natural"
    case casual = "casual"
    case professional = "professional"
    case concise = "concise"

    public var displayNameZh: String {
        switch self {
        case .natural: return "自然地道"
        case .casual: return "日常口语"
        case .professional: return "专业正式"
        case .concise: return "简洁精炼"
        }
    }

    public var displayNameEn: String {
        switch self {
        case .natural: return "Natural"
        case .casual: return "Casual"
        case .professional: return "Professional"
        case .concise: return "Concise"
        }
    }

    /// Official Tencent Hy-MT3 prompt templates (no system prompt required).
    public func buildHyMT3Prompt(sourceChinese: String) -> String {
        switch self {
        case .natural:
            return "将以下文本翻译为英语，注意只需要输出翻译后的结果，不要额外解释：\n\n\(sourceChinese)"
        case .casual:
            return "请将以下文本翻译为英语。\n注意翻译的风格要严格符合【日常自然的美式英语口语，不要额外解释，只输出译文】\n\n\(sourceChinese)"
        case .professional:
            return "请将以下文本翻译为英语。\n注意翻译的风格要严格符合【专业、礼貌、地道的职场商务英语，不要额外解释，只输出译文】\n\n\(sourceChinese)"
        case .concise:
            return "请将以下文本翻译为英语。\n注意翻译的风格要严格符合【简洁、直接、精炼的地道英语，不要额外解释，只输出译文】\n\n\(sourceChinese)"
        }
    }
}

public protocol TranslationServiceProtocol: AnyObject {
    func cachedTranslation(for chinese: String, style: TranslationStyle) -> String?
    func translate(chinese: String, style: TranslationStyle) async throws -> String
    func isServerHealthy() async -> Bool
}

public enum TranslationError: Error, LocalizedError {
    case emptyInput
    case serverUnavailable
    case invalidResponse
    case httpStatus(Int, String)

    public var errorDescription: String? {
        switch self {
        case .emptyInput: return "Empty input"
        case .serverUnavailable: return "Translation engine is starting..."
        case .invalidResponse: return "Invalid translation response"
        case .httpStatus(let code, let body): return "HTTP \(code): \(body)"
        }
    }
}

/// Simple thread-safe LRU cache for instant repeated phrase lookup.
public final class TranslationCache {
    private let capacity: Int
    private let lock = NSLock()
    private var dict: [String: String] = [:]
    private var order: [String] = []

    public init(capacity: Int = 512) {
        self.capacity = max(16, capacity)
    }

    private func makeKey(_ text: String, _ style: TranslationStyle) -> String {
        "\(style.rawValue)::\(text)"
    }

    public func get(_ text: String, style: TranslationStyle) -> String? {
        let key = makeKey(text, style)
        lock.lock()
        defer { lock.unlock() }
        guard let val = dict[key] else { return nil }
        if let idx = order.firstIndex(of: key) {
            order.remove(at: idx)
            order.append(key)
        }
        return val
    }

    public func set(_ value: String, for text: String, style: TranslationStyle) {
        let key = makeKey(text, style)
        lock.lock()
        defer { lock.unlock() }
        if dict[key] != nil, let idx = order.firstIndex(of: key) {
            order.remove(at: idx)
        } else if order.count >= capacity, let oldest = order.first {
            order.removeFirst()
            dict.removeValue(forKey: oldest)
        }
        dict[key] = value
        order.append(key)
    }

    public func clear() {
        lock.lock()
        defer { lock.unlock() }
        dict.removeAll()
        order.removeAll()
    }
}

/// Manages the bundled local llama-server daemon running Hy-MT3 1.8B on Apple Silicon Metal.
public final class LocalLlamaServerManager {
    public static let defaultPort: Int = 18923

    public let host: String
    public let port: Int
    public let binaryPath: String
    public let modelPath: String
    public let extraLibraryPath: String?

    private var process: Process?
    private let lock = NSLock()
    private var startupTask: Task<Bool, Never>?
    private var cachedReadyState: Bool = false

    public var isReadySync: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cachedReadyState
    }

    public var isStartingSync: Bool {
        lock.lock()
        defer { lock.unlock() }
        return startupTask != nil
    }

    public var baseURL: URL {
        URL(string: "http://\(host):\(port)")!
    }

    public init(
        host: String = "127.0.0.1",
        port: Int = LocalLlamaServerManager.defaultPort,
        binaryPath: String,
        modelPath: String,
        extraLibraryPath: String? = nil
    ) {
        self.host = host
        self.port = port
        self.binaryPath = binaryPath
        self.modelPath = modelPath
        self.extraLibraryPath = extraLibraryPath
    }

    public static func discoverDefault(bundle: Bundle = .main) -> LocalLlamaServerManager {
        let fm = FileManager.default
        let resourceRoot = bundle.resourceURL

        // 1. Prefer bundled llama-server inside NiapInput.app/Contents/Resources/runtime/
        let bundledBin = resourceRoot?.appendingPathComponent("runtime/llama-server").path
        let bundledLib = resourceRoot?.appendingPathComponent("runtime/lib").path
        let binaryPath: String
        let extraLib: String?
        if let b = bundledBin, fm.isExecutableFile(atPath: b) {
            binaryPath = b
            extraLib = (bundledLib != nil && fm.fileExists(atPath: bundledLib!)) ? bundledLib : nil
        } else if fm.isExecutableFile(atPath: "/opt/homebrew/bin/llama-server") {
            binaryPath = "/opt/homebrew/bin/llama-server"
            extraLib = nil
        } else {
            binaryPath = "/usr/local/bin/llama-server"
            extraLib = nil
        }

        // 2. Prefer bundled Hy-MT3 model inside NiapInput.app/Contents/Resources/models/
        let modelCandidates: [String] = [
            resourceRoot?.appendingPathComponent("models/Hy-MT3-1.8B-Q4_K_M.gguf").path,
            fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/NiapInput/models/Hy-MT3-1.8B-Q4_K_M.gguf").path,
            fm.homeDirectoryForCurrentUser.appendingPathComponent("Code/project/NiapInput/models/Hy-MT3-1.8B-Q4_K_M.gguf").path,
        ].compactMap { $0 }

        let modelPath = modelCandidates.first(where: { fm.fileExists(atPath: $0) }) ?? modelCandidates.first!

        return LocalLlamaServerManager(
            binaryPath: binaryPath,
            modelPath: modelPath,
            extraLibraryPath: extraLib
        )
    }

    public func isHealthy() async -> Bool {
        let url = baseURL.appendingPathComponent("health")
        var req = URLRequest(url: url)
        req.timeoutInterval = 1.0
        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            guard let http = resp as? HTTPURLResponse, http.statusCode == 200 else {
                setReadyState(false)
                return false
            }
            let ok = (String(data: data, encoding: .utf8)?.contains("ok") ?? true)
            setReadyState(ok)
            return ok
        } catch {
            setReadyState(false)
            return false
        }
    }

    private func setReadyState(_ ready: Bool) {
        lock.lock()
        cachedReadyState = ready
        lock.unlock()
    }

    /// Coalesces concurrent start requests so we never spawn duplicate llama-server processes.
    public func startIfNeeded() async -> Bool {
        if await isHealthy() {
            return true
        }

        let taskToAwait: Task<Bool, Never> = {
            lock.lock()
            defer { lock.unlock() }
            if let existing = startupTask {
                return existing
            }
            let newTask = Task<Bool, Never> { [weak self] in
                guard let self else { return false }
                let ok = await self.performStartLockedFlow()
                self.clearStartupTask()
                return ok
            }
            startupTask = newTask
            return newTask
        }()

        return await taskToAwait.value
    }

    private func clearStartupTask() {
        lock.lock()
        startupTask = nil
        lock.unlock()
    }

    /// Fire-and-forget health check + auto-revive (safe to call on every activateServer).
    public func ensureRunningInBackground() {
        Task.detached(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            _ = await self.startIfNeeded()
        }
    }

    private func performStartLockedFlow() async -> Bool {
        if await isHealthy() {
            NiapLogger.shared.log("Reusing existing healthy llama-server on \(host):\(port)")
            return true
        }

        let fm = FileManager.default
        guard fm.isExecutableFile(atPath: binaryPath) else {
            NiapLogger.shared.log("llama-server binary missing at \(binaryPath)", level: "ERROR")
            return false
        }
        guard fm.fileExists(atPath: modelPath) else {
            NiapLogger.shared.log("Hy-MT3 model missing at \(modelPath)", level: "ERROR")
            return false
        }

        if !spawnProcessIfNeeded() {
            return false
        }

        return await waitUntilHealthy(timeoutSeconds: 25)
    }

    private func spawnProcessIfNeeded() -> Bool {
        let fm = FileManager.default
        lock.lock()
        defer { lock.unlock() }

        if let existing = process, existing.isRunning {
            return true
        }

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: binaryPath)
        proc.arguments = [
            "-m", modelPath,
            "--host", host,
            "--port", "\(port)",
            "-ngl", "99",
            "-c", "2048",
            "-np", "2",
            "--jinja",
            "--no-webui",
            "--log-disable"
        ]

        var env = ProcessInfo.processInfo.environment
        if let extraLib = extraLibraryPath {
            let existingDyld = env["DYLD_LIBRARY_PATH"] ?? ""
            env["DYLD_LIBRARY_PATH"] = existingDyld.isEmpty ? extraLib : "\(extraLib):\(existingDyld)"
        }
        proc.environment = env

        let logDir = fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/NiapInput", isDirectory: true)
        try? fm.createDirectory(at: logDir, withIntermediateDirectories: true)
        let stderrLog = logDir.appendingPathComponent("llama-server.log")
        fm.createFile(atPath: stderrLog.path, contents: nil)
        if let fh = try? FileHandle(forWritingTo: stderrLog) {
            proc.standardOutput = fh
            proc.standardError = fh
        }

        proc.terminationHandler = { [weak self] p in
            self?.setReadyState(false)
            NiapLogger.shared.log("llama-server terminated with status \(p.terminationStatus)", level: "WARN")
        }

        do {
            try proc.run()
            self.process = proc
            NiapLogger.shared.log("Launched llama-server pid=\(proc.processIdentifier) model=\(modelPath)")
            return true
        } catch {
            NiapLogger.shared.log("Failed to launch llama-server: \(error)", level: "ERROR")
            return false
        }
    }

    private func waitUntilHealthy(timeoutSeconds: Double) async -> Bool {
        let deadline = Date().addingTimeInterval(timeoutSeconds)
        while Date() < deadline {
            if await isHealthy() {
                NiapLogger.shared.log("llama-server is ready on \(host):\(port)")
                return true
            }
            try? await Task.sleep(nanoseconds: 250_000_000)
        }
        NiapLogger.shared.log("Timed out waiting for llama-server health", level: "ERROR")
        return false
    }

    public func stop() {
        lock.lock()
        let proc = process
        process = nil
        lock.unlock()
        if let proc, proc.isRunning {
            proc.terminate()
            NiapLogger.shared.log("Stopped owned llama-server pid=\(proc.processIdentifier)")
        }
    }

    public func restart() async -> Bool {
        stop()
        try? await Task.sleep(nanoseconds: 300_000_000)
        return await startIfNeeded()
    }
}

/// Async HTTP client talking to local llama-server with Hy-MT3 1.8B.
public final class HyMTTranslationClient: TranslationServiceProtocol {
    public let serverManager: LocalLlamaServerManager
    public let cache: TranslationCache
    private let session: URLSession

    public init(serverManager: LocalLlamaServerManager, cache: TranslationCache = TranslationCache()) {
        self.serverManager = serverManager
        self.cache = cache
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 20
        config.waitsForConnectivity = false
        self.session = URLSession(configuration: config)
    }

    public func cachedTranslation(for chinese: String, style: TranslationStyle) -> String? {
        let trimmed = chinese.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return cache.get(trimmed, style: style)
    }

    public func isServerHealthy() async -> Bool {
        await serverManager.isHealthy()
    }

    public func translate(chinese: String, style: TranslationStyle) async throws -> String {
        let trimmed = chinese.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw TranslationError.emptyInput }

        if let cached = cache.get(trimmed, style: style) {
            return cached
        }

        // If input has no CJK characters at all, pass it straight through cleanly.
        if !Self.containsCJK(trimmed) {
            cache.set(trimmed, for: trimmed, style: style)
            return trimmed
        }

        let prompt = style.buildHyMT3Prompt(sourceChinese: trimmed)
        let url = serverManager.baseURL.appendingPathComponent("v1/chat/completions")
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")

        let payload: [String: Any] = [
            "model": "hy-mt3-1.8b",
            "messages": [
                ["role": "user", "content": prompt]
            ],
            "temperature": 0.35,
            "top_p": 0.6,
            "top_k": 20,
            "repeat_penalty": 1.05,
            "max_tokens": 256,
            "stream": false
        ]
        req.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: req)
        } catch let err as URLError where err.code == .cancelled {
            throw CancellationError()
        } catch {
            // Auto-revive: if llama-server is warming up or crashed (e.g. after sleep), start/wait and retry once!
            NiapLogger.shared.log("Translation request failed, attempting auto-start/revive...", level: "WARN")
            let revived = await serverManager.startIfNeeded()
            guard revived else {
                throw TranslationError.serverUnavailable
            }
            do {
                (data, response) = try await session.data(for: req)
            } catch let err as URLError where err.code == .cancelled {
                throw CancellationError()
            } catch {
                throw TranslationError.serverUnavailable
            }
        }

        guard let http = response as? HTTPURLResponse else {
            throw TranslationError.invalidResponse
        }
        guard http.statusCode == 200 else {
            let body = String(data: data, encoding: .utf8) ?? ""
            throw TranslationError.httpStatus(http.statusCode, body)
        }

        guard
            let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
            let choices = json["choices"] as? [[String: Any]],
            let message = choices.first?["message"] as? [String: Any],
            let rawContent = message["content"] as? String
        else {
            throw TranslationError.invalidResponse
        }

        let cleaned = Self.cleanTranslationOutput(rawContent, source: trimmed)
        cache.set(cleaned, for: trimmed, style: style)
        return cleaned
    }

    public static func containsCJK(_ s: String) -> Bool {
        for scalar in s.unicodeScalars {
            let v = scalar.value
            if (0x4E00...0x9FFF).contains(v)
                || (0x3400...0x4DBF).contains(v)
                || (0x3000...0x303F).contains(v)
                || (0xFF00...0xFFEF).contains(v) {
                return true
            }
        }
        return false
    }

    public static func cleanTranslationOutput(_ raw: String, source: String) -> String {
        var text = raw

        // Strip any <think>...</think> block if present
        if let start = text.range(of: "<think>"), let end = text.range(of: "</think>") {
            if start.lowerBound <= end.upperBound {
                text.removeSubrange(start.lowerBound..<end.upperBound)
            }
        }

        text = text.trimmingCharacters(in: .whitespacesAndNewlines)

        // If source didn't have surrounding quotes but model wrapped result in quotes, unwrap cleanly
        let sourceHasQuotes = source.hasPrefix("\"") || source.hasPrefix("“") || source.hasPrefix("「")
        if !sourceHasQuotes, text.count >= 2, text.hasPrefix("\""), text.hasSuffix("\"") {
            text = String(text.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
        }

        return text
    }
}
