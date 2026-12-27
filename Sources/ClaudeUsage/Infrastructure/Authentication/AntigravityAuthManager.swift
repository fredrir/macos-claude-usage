import Foundation

actor AntigravityAuthManager {
    static let shared = AntigravityAuthManager()

    private struct StatusSnapshot: Sendable {
        let isSignedIn: Bool
        let accountLabel: String?
        let checkedAt: Date
    }

    private let locateExecutable: @Sendable () -> URL?
    private let statusCacheTTL: TimeInterval
    private var cachedStatus: StatusSnapshot?
    private var inFlightStatus: Task<StatusSnapshot, Never>?
    private var inFlightSignIn: Task<Void, Error>?

    init(
        locateExecutable: @escaping @Sendable () -> URL? = { AntigravityExecutableLocator.locate() },
        statusCacheTTL: TimeInterval = 3
    ) {
        self.locateExecutable = locateExecutable
        self.statusCacheTTL = statusCacheTTL
    }

    func isSignedIn() async -> Bool {
        await currentStatus().isSignedIn
    }

    func accountLabel() async -> String? {
        await currentStatus().accountLabel
    }

    func startSignIn() async throws {
        if let inFlightSignIn {
            try await inFlightSignIn.value
            return
        }

        guard let executable = locateExecutable() else {
            throw AntigravityUsageError.executableNotFound
        }

        let task = Task {
            let output = try await AntigravityCommandRunner.run(
                executable: executable,
                arguments: ["login"],
                timeout: .seconds(300)
            )
            guard output.exitCode == 0 else {
                let detail = AntigravityCommandRunner.cleanTerminalText(output.stderr)
                let fallback = AntigravityCommandRunner.cleanTerminalText(output.stdout)
                let message = detail.isEmpty ? fallback : detail
                throw AntigravityUsageError.commandFailed(
                    message.isEmpty ? "sign-in exited with status \(output.exitCode)" : message
                )
            }
        }

        inFlightSignIn = task
        defer {
            if inFlightSignIn == task { inFlightSignIn = nil }
        }

        try await task.value
        invalidateCache()

        let verified = await currentStatus()
        guard verified.isSignedIn else {
            throw AntigravityUsageError.authenticationRequired
        }
    }

    func cancelSignIn() {
        inFlightSignIn?.cancel()
        inFlightSignIn = nil
    }

    func signOut() async throws {
        cancelSignIn()
        guard let executable = locateExecutable() else {
            invalidateCache()
            throw AntigravityUsageError.executableNotFound
        }

        let output = try await AntigravityCommandRunner.run(
            executable: executable,
            arguments: ["logout"],
            timeout: .seconds(30)
        )
        invalidateCache()

        guard output.exitCode == 0 else {
            let detail = AntigravityCommandRunner.cleanTerminalText(output.stderr)
            let fallback = AntigravityCommandRunner.cleanTerminalText(output.stdout)
            let message = detail.isEmpty ? fallback : detail
            throw AntigravityUsageError.commandFailed(
                message.isEmpty ? "sign-out exited with status \(output.exitCode)" : message
            )
        }
    }

    static func parseAccountLabel(from output: String) -> String? {
        guard
            let firstLine =
                output
                .split(whereSeparator: \.isNewline)
                .map({ $0.trimmingCharacters(in: .whitespacesAndNewlines) })
                .first(where: { !$0.isEmpty })
        else {
            return nil
        }

        var cleaned = firstLine
        let prefix = "signed in as "
        if cleaned.lowercased().hasPrefix(prefix) {
            cleaned = String(cleaned.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
        }

        if cleaned.hasSuffix(".") {
            cleaned.removeLast()
            cleaned = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        if cleaned.hasSuffix(")"), let openParen = cleaned.range(of: " (", options: .backwards) {
            let candidate = String(cleaned[..<openParen.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !candidate.isEmpty {
                cleaned = candidate
            }
        }

        return cleaned.isEmpty ? nil : cleaned
    }

    private func invalidateCache() {
        cachedStatus = nil
        inFlightStatus?.cancel()
        inFlightStatus = nil
    }

    private func currentStatus() async -> StatusSnapshot {
        if let cachedStatus, Date().timeIntervalSince(cachedStatus.checkedAt) < statusCacheTTL {
            return cachedStatus
        }

        if let inFlightStatus {
            return await inFlightStatus.value
        }

        let locator = locateExecutable
        let task = Task<StatusSnapshot, Never> {
            guard let executable = locator() else {
                return StatusSnapshot(isSignedIn: false, accountLabel: nil, checkedAt: Date())
            }

            guard
                let output = try? await AntigravityCommandRunner.run(
                    executable: executable,
                    arguments: ["login", "--status"],
                    timeout: .seconds(10)
                )
            else {
                return StatusSnapshot(isSignedIn: false, accountLabel: nil, checkedAt: Date())
            }

            guard output.exitCode == 0 else {
                return StatusSnapshot(isSignedIn: false, accountLabel: nil, checkedAt: Date())
            }

            let stdout = String(decoding: output.stdout, as: UTF8.self)
            let label = Self.parseAccountLabel(from: stdout)
            return StatusSnapshot(isSignedIn: true, accountLabel: label, checkedAt: Date())
        }

        inFlightStatus = task
        let snapshot = await task.value
        if inFlightStatus == task {
            inFlightStatus = nil
            cachedStatus = snapshot
        }
        return snapshot
    }
}
