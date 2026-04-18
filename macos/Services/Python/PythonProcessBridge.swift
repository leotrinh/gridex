// PythonProcessBridge.swift
// Gridex
//
// Actor-based thread-safe bridge for spawning a Python subprocess
// that communicates with SAP HANA via hdbcli.

import Foundation

/// Errors that can occur in the Python process bridge.
enum PythonProcessBridgeError: Error, LocalizedError {
    case pythonNotFound
    case hdbcliNotInstalled
    case scriptNotFound(String)
    case processSpawnFailed(String)
    case timeout
    case malformedResponse(String)
    case commandFailed(String)
    case processNotRunning
    case alreadyConnected

    var errorDescription: String? {
        switch self {
        case .pythonNotFound:
            return "Python 3.8+ is required but was not found"
        case .hdbcliNotInstalled:
            return "hdbcli package is not installed. Run: pip install hdbcli"
        case .scriptNotFound(let path):
            return "Python bridge script not found: \(path)"
        case .processSpawnFailed(let reason):
            return "Failed to spawn Python process: \(reason)"
        case .timeout:
            return "Command timed out"
        case .malformedResponse(let raw):
            return "Malformed JSON response from Python process: \(raw)"
        case .commandFailed(let msg):
            return "Python bridge command failed: \(msg)"
        case .processNotRunning:
            return "Python process is not running"
        case .alreadyConnected:
            return "Python process already connected"
        }
    }
}

/// Actor-based thread-safe process bridge for SAP HANA communication.
/// Spawns a long-running Python subprocess that exposes an hdbcli-backed
/// connection via JSON-over-stdin/stdout.
actor PythonProcessBridge {
    private var process: Process?
    private var stdinPipe: Pipe?
    private var stdoutPipe: Pipe?
    private var isConnected = false
    private let pythonPath: String
    private let scriptPath: String

    /// Lock for synchronizing command/response pairs.
    private let commandLock = NSLock()
    private var pendingContinuations: [Int: CheckedContinuation<String, Error>] = []
    private var commandId = 0

    /// Reader work item for async stdout reading.
    private var readerWorkItem: DispatchWorkItem?

    // MARK: - Initialization

    /// Creates a new bridge. Call `connect()` after construction to spawn the subprocess.
    init(pythonPath: String, scriptPath: String) {
        self.pythonPath = pythonPath
        self.scriptPath = scriptPath
    }

    deinit {
        Task { await terminate() }
    }

    // MARK: - Connection Lifecycle

    /// Spawns the Python subprocess and establishes the JSON communication channel.
    func connect() async throws {
        guard !isConnected else { throw PythonProcessBridgeError.alreadyConnected }

        // Verify script exists
        let scriptURL = URL(fileURLWithPath: scriptPath)
        guard FileManager.default.fileExists(atPath: scriptPath) else {
            throw PythonProcessBridgeError.scriptNotFound(scriptPath)
        }

        // Spawn Python process
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: pythonPath)
        proc.arguments = [scriptPath]
        proc.environment = [
            "PYTHONUNBUFFERED": "1",
            "PYTHONDONTWRITEBYTECODE": "1"
        ]

        // Set up pipes
        let stdin = Pipe()
        let stdout = Pipe()
        proc.standardInput = stdin
        proc.standardOutput = stdout
        proc.standardError = Pipe()

        // Handle stdout asynchronously
        let workItem = DispatchWorkItem { [weak self] in
            self?.readStdout(stdout)
        }
        readerWorkItem = workItem
        DispatchQueue.global().notify(executing: workItem)

        do {
            try proc.run()
        } catch {
            throw PythonProcessBridgeError.processSpawnFailed(error.localizedDescription)
        }

        process = proc
        stdinPipe = stdin
        stdoutPipe = stdout
        isConnected = true

        // Wait for the Python process to initialize
        try await waitForReady()
    }

    /// Sends a JSON command to the Python subprocess and returns the JSON response.
    func sendCommand(_ command: String) async throws -> String {
        guard isConnected, let stdin = stdinPipe else {
            throw PythonProcessBridgeError.processNotRunning
        }

        // Append newline to mark end of JSON command
        let data = (command + "\n").data(using: .utf8)!

        return try await withCheckedThrowingContinuation { continuation in
            commandLock.lock()
            let id = commandId
            commandId += 1
            pendingContinuations[id] = continuation
            commandLock.unlock()

            do {
                try stdin.writeFileContents(data)
            } catch {
                commandLock.lock()
                pendingContinuations.removeValue(forKey: id)
                commandLock.unlock()
                continuation.resume(throwing: error)
            }
        }
    }

    /// Gracefully terminates the Python subprocess.
    func terminate() {
        readerWorkItem?.cancel()
        readerWorkItem = nil

        if let proc = process, proc.isRunning {
            proc.terminate()
        }
        process = nil
        stdinPipe = nil
        stdoutPipe = nil
        isConnected = false

        commandLock.lock()
        let continuations = pendingContinuations.values
        pendingContinuations.removeAll()
        commandLock.unlock()

        for continuation in continuations {
            continuation.resume(throwing: PythonProcessBridgeError.processNotRunning)
        }
    }

    // MARK: - Environment Check

    /// Checks if Python 3.8+ and hdbcli are available.
    static func checkPythonAndHanaSQLCC() async throws -> Bool {
        let pythonPath = try findPythonPath()

        // Check Python version
        let versionProcess = Process()
        versionProcess.executableURL = URL(fileURLWithPath: pythonPath)
        versionProcess.arguments = ["--version"]

        let versionPipe = Pipe()
        versionProcess.standardOutput = versionPipe
        versionProcess.standardError = versionPipe

        try versionProcess.run()
        versionProcess.waitUntilExit()

        let versionData = versionPipe.fileHandleForReading.readDataToEndOfFile()
        let versionOutput = String(data: versionData, encoding: .utf8) ?? ""

        // Parse version (expect "Python 3.x.y")
        guard let range = versionOutput.range(of: #"Python (\d+)\.(\d+)"#, options: .regularExpression),
              let major = Int(versionOutput[range].dropFirst(7).prefix(while: { $0.isNumber }).description),
              let minor = Int(versionOutput[range].dropFirst(8).prefix(while: { $0.isNumber }).description),
              major > 3 || (major == 3 && minor >= 8) else {
            return false
        }

        // Check hdbcli
        let pipProcess = Process()
        pipProcess.executableURL = URL(fileURLWithPath: pythonPath)
        pipProcess.arguments = ["-m", "pip", "show", "hdbcli"]

        let pipPipe = Pipe()
        pipProcess.standardOutput = pipPipe
        pipProcess.standardError = Pipe()

        try pipProcess.run()
        pipProcess.waitUntilExit()

        let pipData = pipPipe.fileHandleForReading.readDataToEndOfFile()
        let pipOutput = String(data: pipData, encoding: .utf8) ?? ""

        return pipOutput.contains("Name: hdbcli") || pipOutput.contains("Version:")
    }

    // MARK: - Private

    /// Internal findPythonPath for use by HANAAdapter without async context.
    static func findPythonPathInternal() -> String {
        let paths = [
            "/usr/bin/python3",
            "/usr/local/bin/python3",
            "/opt/homebrew/bin/python3",
            "/opt/local/bin/python3",
            "/usr/bin/env"
        ]

        for path in paths {
            if FileManager.default.fileExists(atPath: path) {
                return path
            }
        }

        // Try using `which` as fallback
        let whichProcess = Process()
        whichProcess.executableURL = URL(fileURLWithPath: "/usr/bin/which")
        whichProcess.arguments = ["python3"]

        let whichPipe = Pipe()
        whichProcess.standardOutput = whichPipe

        try? whichProcess.run()
        whichProcess.waitUntilExit()

        let whichData = whichPipe.fileHandleForReading.readDataToEndOfFile()
        let whichOutput = String(data: whichData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)

        if let path = whichOutput, !path.isEmpty {
            return path
        }

        return "/usr/bin/python3"
    }

    private func findPythonPath() throws -> String {
        let paths = [
            "/usr/bin/python3",
            "/usr/local/bin/python3",
            "/opt/homebrew/bin/python3",
            "/opt/local/bin/python3",
            "/usr/bin/env"
        ]

        for path in paths {
            if FileManager.default.fileExists(atPath: path) {
                return path
            }
        }

        // Try using `which` as fallback
        let whichProcess = Process()
        whichProcess.executableURL = URL(fileURLWithPath: "/usr/bin/which")
        whichProcess.arguments = ["python3"]

        let whichPipe = Pipe()
        whichProcess.standardOutput = whichPipe

        try whichProcess.run()
        whichProcess.waitUntilExit()

        let whichData = whichPipe.fileHandleForReading.readDataToEndOfFile()
        let whichOutput = String(data: whichData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)

        if let path = whichOutput, !path.isEmpty {
            return path
        }

        throw PythonProcessBridgeError.pythonNotFound
    }

    private func waitForReady() async throws {
        // Send a ping command to verify the process is responsive
        let pingCommand = #"{"command":"ping","id":0}"#
        let response = try await sendCommand(pingCommand)

        guard let data = response.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              json["status"] as? String == "ok" else {
            throw PythonProcessBridgeError.commandFailed("Process did not respond to ping")
        }
    }

    private func readStdout(_ pipe: Pipe) {
        let handle = pipe.fileHandleForReading
        var buffer = Data()

        while true {
            let chunk = handle.availableData
            if chunk.isEmpty {
                // EOF — process likely terminated
                break
            }
            buffer.append(chunk)

            // Process complete JSON messages (newline-delimited)
            while let newlineIndex = buffer.firstIndex(of: UInt8(ascii: "\n")) {
                let lineData = Data(buffer[..<newlineIndex])
                buffer = Data(buffer[(buffer.index(after: newlineIndex))...])

                guard !lineData.isEmpty else { continue }

                let line = String(data: lineData, encoding: .utf8) ?? ""
                handleResponse(line)
            }
        }
    }

    private func handleResponse(_ line: String) {
        commandLock.lock()
        // Resume the oldest pending continuation
        guard let id = pendingContinuations.keys.min() else {
            commandLock.unlock()
            return
        }
        let continuation = pendingContinuations.removeValue(forKey: id)
        commandLock.unlock()

        continuation?.resume(returning: line)
    }
}

// MARK: - JSON Command Helpers

extension PythonProcessBridge {
    /// Executes a connect command.
    func connectToDatabase(host: String, port: Int, user: String, password: String, database: String?) async throws -> String {
        var payload: [String: Any] = [
            "command": "connect",
            "host": host,
            "port": port,
            "user": user,
            "password": password
        ]
        if let db = database {
            payload["database"] = db
        }

        let jsonData = try JSONSerialization.data(withJSONObject: payload)
        guard let jsonString = String(data: jsonData, encoding: .utf8) else {
            throw PythonProcessBridgeError.malformedResponse("Failed to encode command")
        }

        return try await sendCommand(jsonString)
    }

    /// Executes a disconnect command.
    func disconnectDatabase() async throws -> String {
        let payload: [String: Any] = ["command": "disconnect"]
        let jsonData = try JSONSerialization.data(withJSONObject: payload)
        guard let jsonString = String(data: jsonData, encoding: .utf8) else {
            throw PythonProcessBridgeError.malformedResponse("Failed to encode command")
        }
        return try await sendCommand(jsonString)
    }

    /// Executes a SQL statement.
    func executeQuery(_ sql: String) async throws -> String {
        let payload: [String: Any] = [
            "command": "execute",
            "sql": sql
        ]
        let jsonData = try JSONSerialization.data(withJSONObject: payload)
        guard let jsonString = String(data: jsonData, encoding: .utf8) else {
            throw PythonProcessBridgeError.malformedResponse("Failed to encode command")
        }
        return try await sendCommand(jsonString)
    }

    /// Gets the cursor description (column metadata).
    func getCursorDescription() async throws -> String {
        let payload: [String: Any] = ["command": "cursor_description"]
        let jsonData = try JSONSerialization.data(withJSONObject: payload)
        guard let jsonString = String(data: jsonData, encoding: .utf8) else {
            throw PythonProcessBridgeError.malformedResponse("Failed to encode command")
        }
        return try await sendCommand(jsonString)
    }
}
