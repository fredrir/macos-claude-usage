import Foundation
import UsageCore
import os

enum AntigravityUsageError: LocalizedError, Sendable {
    case executableNotFound
    case authenticationRequired
    case offline(String)
    case timedOut
    case commandFailed(String)
    case undecodable(String)

    var errorDescription: String? {
        switch self {
        case .executableNotFound:
            return "Antigravity CLI not found — install agy from antigravity.google."
        case .authenticationRequired:
            return "Antigravity sign-in required — sign in from Settings or run `agy login`."
        case .offline(let detail):
            return detail
        case .timedOut:
            return "Antigravity did not return usage in time."
        case .commandFailed(let message):
            return "Antigravity could not return usage: \(message)"
        case .undecodable(let detail):
            return "Could not read Antigravity usage: \(detail)"
        }
    }
}

struct AntigravityUsageFetchResult: Sendable {
    let response: AntigravityUsageResponseDTO
    let raw: Data
    var credits: CreditBalance? = nil
}

protocol AntigravityUsageFetching: Sendable {
    func fetch() async throws -> AntigravityUsageFetchResult
}

struct AntigravityCommandOutput: Sendable {
    let exitCode: Int32
    let stdout: Data
    let stderr: Data
}

enum AntigravityCommandRunner {
    private static let maximumOutputBytes = 1_048_576

    static func run(
        executable: URL,
        arguments: [String],
        timeout: Duration
    ) async throws -> AntigravityCommandOutput {
        try await withThrowingTaskGroup(of: AntigravityCommandOutput.self) { group in
            group.addTask {
                try await execute(executable: executable, arguments: arguments)
            }
            group.addTask {
                try await Task.sleep(for: timeout)
                throw AntigravityUsageError.timedOut
            }

            do {
                guard let output = try await group.next() else {
                    throw AntigravityUsageError.commandFailed("process closed unexpectedly")
                }
                group.cancelAll()
                return output
            } catch {
                group.cancelAll()
                throw error
            }
        }
    }

    static func cleanTerminalText(_ data: Data) -> String {
        let raw = String(decoding: data, as: UTF8.self)
        let stripped = raw.replacingOccurrences(
            of: #"\u{001B}\[[0-9;?]*[ -/]*[@-~]"#,
            with: "",
            options: .regularExpression
        )

        let lines = stripped.split(whereSeparator: \.isNewline).compactMap { line -> String? in
            let segments = line.split(separator: "\r", omittingEmptySubsequences: true)
            let visible = (segments.last ?? line).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !visible.isEmpty else { return nil }
            if visible.hasSuffix("Fetching usage...") { return nil }
            return visible
        }

        return lines.joined(separator: " ")
    }

    private static func execute(
        executable: URL,
        arguments: [String]
    ) async throws -> AntigravityCommandOutput {
        let handle = ProcessHandle()

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let process = Process()
                let stdoutPipe = Pipe()
                let stderrPipe = Pipe()

                process.executableURL = executable
                process.arguments = arguments
                process.standardInput = FileHandle.nullDevice
                process.standardOutput = stdoutPipe
                process.standardError = stderrPipe

                let group = DispatchGroup()
                group.enter()
                process.terminationHandler = { _ in
                    group.leave()
                }

                do {
                    guard try handle.start(process) else {
                        process.terminationHandler = nil
                        group.leave()
                        try? stdoutPipe.fileHandleForReading.close()
                        try? stderrPipe.fileHandleForReading.close()
                        continuation.resume(throwing: CancellationError())
                        return
                    }
                } catch {
                    process.terminationHandler = nil
                    group.leave()
                    try? stdoutPipe.fileHandleForReading.close()
                    try? stderrPipe.fileHandleForReading.close()
                    continuation.resume(throwing: AntigravityUsageError.commandFailed(error.localizedDescription))
                    return
                }

                let stdoutBox = OSAllocatedUnfairLock(initialState: Data())
                let stderrBox = OSAllocatedUnfairLock(initialState: Data())
                let stdoutReader = stdoutPipe.fileHandleForReading
                let stderrReader = stderrPipe.fileHandleForReading
                let queue = DispatchQueue.global(qos: .utility)

                group.enter()
                queue.async {
                    let data = drain(stdoutReader, maxBytes: maximumOutputBytes)
                    stdoutBox.withLock { $0 = data }
                    group.leave()
                }

                group.enter()
                queue.async {
                    let data = drain(stderrReader, maxBytes: maximumOutputBytes)
                    stderrBox.withLock { $0 = data }
                    group.leave()
                }

                group.notify(queue: queue) {
                    let wasCancelled = handle.finish()
                    if wasCancelled {
                        continuation.resume(throwing: CancellationError())
                        return
                    }
                    let output = AntigravityCommandOutput(
                        exitCode: process.terminationStatus,
                        stdout: stdoutBox.withLock { $0 },
                        stderr: stderrBox.withLock { $0 }
                    )
                    continuation.resume(returning: output)
                }
            }
        } onCancel: {
            handle.cancel()
        }
    }

    private static func drain(_ handle: FileHandle, maxBytes: Int) -> Data {
        defer { try? handle.close() }
        var data = Data()
        while let chunk = try? handle.read(upToCount: 16_384), !chunk.isEmpty {
            if data.count < maxBytes {
                data.append(chunk.prefix(maxBytes - data.count))
            }
        }
        return data
    }

    private final class ProcessHandle: @unchecked Sendable {
        private struct State {
            var process: Process?
            var isCancelled = false
        }

        private let state = OSAllocatedUnfairLock(initialState: State())

        func start(_ process: Process) throws -> Bool {
            try state.withLock { state in
                guard !state.isCancelled else { return false }
                try process.run()
                state.process = process
                return true
            }
        }

        func cancel() {
            let running: Process? = state.withLock { state in
                state.isCancelled = true
                let process = state.process
                state.process = nil
                return process
            }
            if let running, running.isRunning {
                running.terminate()
            }
        }

        func finish() -> Bool {
            state.withLock { state in
                state.process = nil
                return state.isCancelled
            }
        }
    }
}

struct AntigravityUsageClient: AntigravityUsageFetching {
    private let locateExecutable: @Sendable () -> URL?
    private let timeout: Duration

    init(
        locateExecutable: @escaping @Sendable () -> URL? = { AntigravityExecutableLocator.locate() },
        timeout: Duration = .seconds(20)
    ) {
        self.locateExecutable = locateExecutable
        self.timeout = timeout
    }

    func fetch() async throws -> AntigravityUsageFetchResult {
        if let fixture = ProcessInfo.processInfo.environment["ANTIGRAVITY_USAGE_FIXTURE"] {
            let raw = try Data(contentsOf: URL(fileURLWithPath: fixture))
            let response = try Self.decode(raw)
            return AntigravityUsageFetchResult(response: response, raw: raw)
        }

        guard let executable = locateExecutable() else {
            throw AntigravityUsageError.executableNotFound
        }

        async let usageOutput = AntigravityCommandRunner.run(
            executable: executable,
            arguments: ["usage", "--json"],
            timeout: timeout
        )
        async let creditsBalance = fetchCredits(executable: executable)

        let output = try await usageOutput
        let response = try Self.parseUsageOutput(output)
        let credits = await creditsBalance
        try Task.checkCancellation()

        return AntigravityUsageFetchResult(response: response, raw: output.stdout, credits: credits)
    }

    static func decode(_ data: Data) throws -> AntigravityUsageResponseDTO {
        do {
            return try JSONDecoder().decode(AntigravityUsageResponseDTO.self, from: data)
        } catch let error as DecodingError {
            throw AntigravityUsageError.undecodable(decodingDetail(error))
        } catch {
            throw AntigravityUsageError.undecodable(error.localizedDescription)
        }
    }

    private func fetchCredits(executable: URL) async -> CreditBalance? {
        guard
            let output = try? await AntigravityCommandRunner.run(
                executable: executable,
                arguments: [
                    "-p", "/credits",
                    "--output-format", "json",
                    "--settings", #"{"disableSlashCommands":false}"#,
                ],
                timeout: timeout
            ),
            output.exitCode == 0,
            let decoded = try? JSONDecoder().decode(AntigravityCreditsResponseDTO.self, from: output.stdout)
        else {
            return nil
        }
        return decoded.creditBalance
    }

    private static func parseUsageOutput(_ output: AntigravityCommandOutput) throws -> AntigravityUsageResponseDTO {
        let decoded = try? decode(output.stdout)
        let decodedError = decoded?.error?.trimmingCharacters(in: .whitespacesAndNewlines)
        let errorMessage =
            (decodedError?.isEmpty == false ? decodedError : nil)
            ?? AntigravityCommandRunner.cleanTerminalText(output.stderr)

        if let decoded,
            let status = decoded.status?.uppercased(),
            status != "SUCCESS"
        {
            throw classifyFailure(errorMessage.isEmpty ? "status \(status)" : errorMessage)
        }

        guard output.exitCode == 0 else {
            throw classifyFailure(errorMessage.isEmpty ? "exit status \(output.exitCode)" : errorMessage)
        }

        if let decoded {
            return decoded
        }
        return try decode(output.stdout)
    }

    private static func classifyFailure(_ message: String) -> AntigravityUsageError {
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalized = trimmed.lowercased()

        if !normalized.contains("api key"),
            [
                "authentication required",
                "unauthenticated",
                "not signed in",
                "not logged in",
                "sign in",
                "log in",
                "agy login",
                "unauthorized",
                "credential",
                "token expired",
            ].contains(where: normalized.contains)
        {
            return .authenticationRequired
        }

        if [
            "no such host",
            "network is unreachable",
            "connection refused",
            "connection reset",
            "dial tcp",
            "dns",
            "offline",
            "i/o timeout",
            "tls handshake timeout",
        ].contains(where: normalized.contains) {
            return .offline(trimmed)
        }

        return .commandFailed(trimmed.isEmpty ? "unknown CLI error" : trimmed)
    }

    private static func decodingDetail(_ error: DecodingError) -> String {
        switch error {
        case .typeMismatch(let type, let context):
            return "\(path(context)) is not \(type) \(context.debugDescription)"
        case .valueNotFound(let type, let context):
            return "\(path(context)) missing \(type)"
        case .keyNotFound(let key, let context):
            return "\(path(context)) has no key '\(key.stringValue)'"
        case .dataCorrupted(let context):
            return "\(path(context)) corrupted \(context.debugDescription)"
        @unknown default:
            return error.localizedDescription
        }
    }

    private static func path(_ context: DecodingError.Context) -> String {
        let joined = context.codingPath.map(\.stringValue).joined(separator: ".")
        return joined.isEmpty ? "<root>" : joined
    }
}

enum AntigravityExecutableLocator {
    static func locate(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        isExecutable: (String) -> Bool = FileManager.default.isExecutableFile(atPath:)
    ) -> URL? {
        var candidates: [URL] = []

        for key in ["CLAUDE_USAGE_AGY_PATH", "ANTIGRAVITY_CLI_PATH"] {
            if let override = environment[key], !override.isEmpty {
                candidates.append(URL(fileURLWithPath: override))
            }
        }

        candidates += [
            homeDirectory.appendingPathComponent(".local/bin/agy"),
            URL(fileURLWithPath: "/opt/homebrew/bin/agy"),
            URL(fileURLWithPath: "/usr/local/bin/agy"),
            URL(fileURLWithPath: "/Applications/Antigravity.app/Contents/Resources/agy"),
            homeDirectory.appendingPathComponent("Applications/Antigravity.app/Contents/Resources/agy"),
        ]

        if let path = environment["PATH"] {
            candidates += path.split(separator: ":").map {
                URL(fileURLWithPath: String($0), isDirectory: true).appendingPathComponent("agy")
            }
        }

        var seen = Set<String>()
        return candidates.first { candidate in
            seen.insert(candidate.path).inserted && isExecutable(candidate.path)
        }
    }
}
