import Foundation

/// Status snapshot exposed to the UI.
public struct BridgeStatus: Sendable, Equatable {
    public enum State: String, Sendable, Equatable {
        case stopped
        case running
    }

    public let state: State
    public let pid: Int32?
    public let port: Int?
    public let startedAt: Date?

    public init(state: State, pid: Int32? = nil, port: Int? = nil, startedAt: Date? = nil) {
        self.state = state
        self.pid = pid
        self.port = port
        self.startedAt = startedAt
    }
}

/// Supervises the `alas_bridge` child process:
/// - spawns `<dataRoot>/venv/bin/python -m alas_bridge` in its own POSIX
///   process group (`setpgid`), CWD = `runtime/`, stdout/stderr appended to
///   `<logsRoot>/bridge.log`;
/// - injects the full bridge ENV contract (`ALAS_BRIDGE_TOKEN` = CSPRNG session
///   token, port/host, OCR backend/model dir, upstream SHA, `PYTHONPATH` =
///   runtime projection + bundle Resources parent);
/// - waits for `GET /api/v1/health` with a bounded timeout;
/// - atomically writes `<dataRoot>/state/runtime.json` `{port, token, pid}` mode 0600;
/// - stops via SIGTERM to the process group → grace → SIGKILL → reap, and
///   removes `runtime.json` (idempotent);
/// - cleans stale bridges before start using `StaleProcessCleaner` (ownership
///   verified against this profile only).
public actor BridgeSupervisor {
    public enum SupervisorError: Error, Equatable, Sendable, LocalizedError {
        case alreadyRunning
        case spawnFailed(String)
        case readinessTimeout(seconds: TimeInterval, logTail: String)
        case exitedEarly(exitCode: Int32, logTail: String)
        case stateIO(String)
        case missingResource(String)
        case cancelled

        public var errorDescription: String? {
            switch self {
            case .alreadyRunning:
                return "Bridge is already running (or a start/stop operation is in flight)"
            case .spawnFailed(let message):
                return "Failed to spawn alas_bridge: \(message)"
            case .readinessTimeout(let seconds, let logTail):
                return "Bridge did not become ready within \(Int(seconds))s. Log tail:\n\(logTail)"
            case .exitedEarly(let exitCode, let logTail):
                return "Bridge exited early with code \(exitCode). Log tail:\n\(logTail)"
            case .stateIO(let message):
                return "Bridge state I/O error: \(message)"
            case .missingResource(let message):
                return "Missing resource: \(message)"
            case .cancelled:
                return "Bridge start cancelled"
            }
        }
    }

    public let paths: AppPaths
    public let gate: OperationGate
    public let readinessTimeout: TimeInterval
    public let readinessPollInterval: TimeInterval
    public let stopGracePeriod: TimeInterval
    public let startTimeout: TimeInterval
    public let cleaner: StaleProcessCleaner
    public let runtimeStore: RuntimeFileStore
    private let runner: any CommandRunning

    private var child: ChildProcessHandle?
    private var currentInfo: RuntimeInfo?
    private var startedAt: Date?
    private var lastCleanup: StaleCleanupReport?

    public init(
        paths: AppPaths,
        gate: OperationGate = OperationGate(),
        runner: any CommandRunning = SystemCommandRunner(),
        cleaner: StaleProcessCleaner = StaleProcessCleaner(),
        runtimeStore: RuntimeFileStore? = nil,
        readinessTimeout: TimeInterval = 20,
        readinessPollInterval: TimeInterval = 0.1,
        stopGracePeriod: TimeInterval = 3,
        startTimeout: TimeInterval = 30
    ) {
        self.paths = paths
        self.gate = gate
        self.runner = runner
        self.cleaner = cleaner
        self.runtimeStore = runtimeStore ?? RuntimeFileStore(paths: paths)
        self.readinessTimeout = readinessTimeout
        self.readinessPollInterval = readinessPollInterval
        self.stopGracePeriod = stopGracePeriod
        self.startTimeout = startTimeout
    }

    // MARK: Start

    /// Launch the bridge and wait until `GET /api/v1/health` reports `ok`.
    /// Rejects a concurrent start with `.alreadyRunning`.
    @discardableResult
    public func start(settings: AppSettings) async throws -> RuntimeInfo {
        if let child, child.terminationStatus == nil {
            throw SupervisorError.alreadyRunning
        }
        if child != nil {
            child = nil
            currentInfo = nil
            startedAt = nil
        }
        do {
            return try await gate.run(.startBridge, timeout: startTimeout) {
                try await self.performStart(settings: settings)
            }
        } catch let error as OperationGate.GateError {
            switch error {
            case .busy:
                throw SupervisorError.alreadyRunning
            case .cancelled:
                throw SupervisorError.cancelled
            case .deadlineExceeded:
                throw SupervisorError.readinessTimeout(seconds: startTimeout, logTail: self.logTailSnapshot())
            }
        }
    }

    private func performStart(settings: AppSettings) async throws -> RuntimeInfo {
        let fileManager = FileManager.default
        do {
            try paths.ensureDirectories()
        } catch {
            throw SupervisorError.stateIO("ensure directories: \(error)")
        }

        guard let resourcesRoot = paths.resourcesRoot else {
            throw SupervisorError.missingResource("application bundle Resources directory")
        }
        guard let bridgeDir = paths.bridgeResourcesDir,
              fileManager.fileExists(atPath: bridgeDir.appendingPathComponent("__main__.py").path) else {
            throw SupervisorError.missingResource("Resources/alas_bridge/__main__.py")
        }
        let pythonExecutable = paths.venvDir.appendingPathComponent("bin/python")
        guard fileManager.isExecutableFile(atPath: pythonExecutable.path) else {
            throw SupervisorError.missingResource("venv python at \(pythonExecutable.path) (run UvManager.ensureEnvironment first)")
        }
        let port = settings.port
        guard (1...65535).contains(port) else {
            throw SupervisorError.spawnFailed("invalid port \(port)")
        }

        // Pre-start stale cleanup: ownership-verified processes only.
        let cleanupReport = await cleaner.clean(paths: paths, expectedPort: port)
        lastCleanup = cleanupReport

        let token = SecureToken.generateHex()
        let upstreamSHA = await resolveUpstreamSHA()

        var environment = ProcessInfo.processInfo.environment
        environment["ALAS_BRIDGE_TOKEN"] = token
        environment["ALAS_BRIDGE_PORT"] = String(port)
        environment["ALAS_BRIDGE_HOST"] = paths.host
        environment["ALAS_OCR_BACKEND"] = settings.ocrBackend.rawValue
        environment["ALAS_OCR_MODEL_DIR"] = paths.modelsDir.path
        environment["PYTHONPATH"] = paths.runtimeDir.path + ":" + resourcesRoot.path
        environment["PYTHONDONTWRITEBYTECODE"] = "1"
        environment["PYTHONUNBUFFERED"] = "1"
        environment["ALAS_PROFILE"] = paths.profile.rawValue
        if let upstreamSHA {
            environment["ALAS_UPSTREAM_SHA"] = upstreamSHA
        }

        let logPath = paths.bridgeLogFile.path
        let request = ProcessGroupSpawner.Request(
            executable: pythonExecutable.path,
            arguments: ["-m", "alas_bridge"],
            environment: environment,
            workingDirectory: paths.runtimeDir.path,
            stdoutPath: logPath,
            stderrPath: logPath
        )
        let pid: pid_t
        do {
            pid = try ProcessGroupSpawner.spawn(request)
        } catch {
            throw SupervisorError.spawnFailed("\(error)")
        }
        let handle = ChildProcessHandle(pid: pid)
        child = handle

        let info = RuntimeInfo(port: port, token: token, pid: pid)
        do {
            try runtimeStore.save(info)
        } catch {
            await terminateChild(handle)
            child = nil
            throw SupervisorError.stateIO("write runtime.json: \(error)")
        }

        // Readiness poll: health endpoint must report status == "ok".
        let deadline = Date().addingTimeInterval(readinessTimeout)
        while true {
            if let exitCode = handle.terminationStatus {
                runtimeStore.remove()
                child = nil
                throw SupervisorError.exitedEarly(exitCode: exitCode, logTail: logTailSnapshot())
            }
            if Task.isCancelled {
                await terminateChild(handle)
                runtimeStore.remove()
                child = nil
                throw SupervisorError.cancelled
            }
            if await probeHealth(port: port, token: token) {
                break
            }
            if Date() >= deadline {
                await terminateChild(handle)
                runtimeStore.remove()
                child = nil
                throw SupervisorError.readinessTimeout(seconds: readinessTimeout, logTail: logTailSnapshot())
            }
            let sleepNanoseconds = UInt64(max(readinessPollInterval, 0.01) * 1_000_000_000)
            try? await Task.sleep(nanoseconds: sleepNanoseconds)
        }

        currentInfo = info
        startedAt = Date()
        return info
    }

    // MARK: Stop

    /// Stop the bridge (SIGTERM process group → grace → SIGKILL → reap) and
    /// remove `runtime.json`. Idempotent: safe to call when already stopped.
    public func stop() async throws {
        do {
            try await gate.run(.stopBridge, timeout: stopGracePeriod + 5) {
                await self.performStop()
            }
        } catch let error as OperationGate.GateError {
            switch error {
            case .busy:
                throw SupervisorError.alreadyRunning
            case .cancelled:
                throw SupervisorError.cancelled
            case .deadlineExceeded:
                throw SupervisorError.stateIO("stop deadline exceeded")
            }
        }
    }

    /// Non-throwing shutdown used on app exit.
    public func shutdown() async {
        _ = try? await stop()
    }

    private func performStop() async {
        if let handle = child {
            await terminateChild(handle)
        }
        child = nil
        currentInfo = nil
        startedAt = nil
        runtimeStore.remove()
    }

    private func terminateChild(_ handle: ChildProcessHandle) async {
        guard handle.terminationStatus == nil else { return }
        handle.signalGroup(SIGTERM)
        let deadline = Date().addingTimeInterval(stopGracePeriod)
        while handle.terminationStatus == nil && Date() < deadline {
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        if handle.terminationStatus == nil {
            handle.signalGroup(SIGKILL)
            _ = await handle.waitForExit(timeout: 3.0)
        }
    }

    // MARK: Status / diagnostics

    public func status() -> BridgeStatus {
        if let handle = child, handle.terminationStatus == nil, let info = currentInfo {
            return BridgeStatus(state: .running, pid: handle.pid, port: info.port, startedAt: startedAt)
        }
        if child != nil {
            // Child exited on its own: clear tracking + stale runtime.json.
            child = nil
            currentInfo = nil
            startedAt = nil
            runtimeStore.remove()
        }
        return BridgeStatus(state: .stopped)
    }

    /// Runtime info (port, token, pid) when a bridge is running under this supervisor.
    public func runtimeInfo() -> RuntimeInfo? {
        guard let handle = child, handle.terminationStatus == nil else { return nil }
        return currentInfo
    }

    public func lastCleanupReport() -> StaleCleanupReport? {
        lastCleanup
    }

    private func resolveUpstreamSHA() async -> String? {
        let state = SyncStateStore(paths: paths).load()
        if let sha = state.lastGoodSHA, !sha.isEmpty {
            return sha
        }
        let git = URL(fileURLWithPath: "/usr/bin/git")
        let invocation = CommandInvocation(
            executable: git,
            arguments: ["-C", paths.upstreamDir.path, "rev-parse", "HEAD"],
            timeout: 5
        )
        guard let output = try? await runner.run(invocation), output.succeeded else {
            return nil
        }
        let sha = output.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        guard sha.count == 40, sha.allSatisfy({ $0.isHexDigit }) else { return nil }
        return sha
    }

    private func probeHealth(port: Int, token: String) async -> Bool {
        guard let url = URL(string: "http://\(paths.host):\(port)/api/v1/health") else {
            return false
        }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 2)
        request.httpMethod = "GET"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else { return false }
            guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
            return (json["status"] as? String) == "ok"
        } catch {
            return false
        }
    }

    nonisolated private func logTailSnapshot(maxBytes: Int = 2000) -> String {
        guard let data = try? Data(contentsOf: paths.bridgeLogFile) else { return "" }
        return String(decoding: data.suffix(maxBytes), as: UTF8.self)
    }
}
