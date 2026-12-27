import Foundation
import Security

nonisolated enum KeychainError: LocalizedError, Sendable {
    case notFound
    case unexpectedData
    case osStatus(OSStatus)

    var errorDescription: String? {
        switch self {
        case .notFound:
            return "Not signed in"
        case .unexpectedData:
            return "Stored sign-in could not be read"
        case .osStatus(let status):
            let message = SecCopyErrorMessageString(status, nil) as String? ?? "OSStatus \(status)"
            return "Keychain error: \(message)"
        }
    }
}

public enum KeychainAccount: String, Sendable, CaseIterable {
    case claude
    case codex
}

public struct AuthCredentials: Codable, Sendable, Equatable {
    public var accessToken: String
    public var refreshToken: String?
    public var expiresAt: Date?
    public var scopes: [String]?
    public var accountId: String?
    public var email: String?

    public init(
        accessToken: String,
        refreshToken: String? = nil,
        expiresAt: Date? = nil,
        scopes: [String]? = nil,
        accountId: String? = nil,
        email: String? = nil
    ) {
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.expiresAt = expiresAt
        self.scopes = scopes
        self.accountId = accountId
        self.email = email
    }

    public func isExpiring(within window: TimeInterval = 120, relativeTo now: Date = Date()) -> Bool {
        guard let expiresAt else { return false }
        return expiresAt.timeIntervalSince(now) <= window
    }

    public var isExpired: Bool {
        guard let expiresAt else { return false }
        return expiresAt <= Date()
    }

    public var isUsable: Bool {
        !isExpired || refreshToken != nil
    }
}

public enum KeychainStore: Sendable {
    public static let service = "ClaudeUsage-credentials"

    public static func save(_ credentials: AuthCredentials, for account: KeychainAccount) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try write(try encoder.encode(credentials), account: account.rawValue)
    }

    public static func load(for account: KeychainAccount) throws -> AuthCredentials {
        let data = try read(account: account.rawValue)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let credentials = try? decoder.decode(AuthCredentials.self, from: data) else {
            throw KeychainError.unexpectedData
        }
        return credentials
    }

    public static func delete(for account: KeychainAccount) throws {
        try delete(account: account.rawValue)
    }

    fileprivate static func delete(account: String) throws {
        let status = SecItemDelete(query(for: account) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw KeychainError.osStatus(status)
        }
    }

    fileprivate static func write(_ data: Data, account: String) throws {
        let query = query(for: account)
        let updateStatus = SecItemUpdate(
            query as CFDictionary,
            [kSecValueData as String: data] as CFDictionary
        )

        guard updateStatus == errSecItemNotFound else {
            guard updateStatus == errSecSuccess else { throw KeychainError.osStatus(updateStatus) }
            return
        }

        var attributes = query
        attributes[kSecValueData as String] = data
        let addStatus = SecItemAdd(attributes as CFDictionary, nil)
        guard addStatus == errSecSuccess else { throw KeychainError.osStatus(addStatus) }
    }

    fileprivate static func read(account: String) throws -> Data {
        var query = query(for: account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status != errSecItemNotFound else { throw KeychainError.notFound }
        guard status == errSecSuccess else { throw KeychainError.osStatus(status) }
        guard let data = result as? Data else { throw KeychainError.unexpectedData }
        return data
    }

    private static func query(for account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }
}

protocol GatewayKeyStoring: Sendable {
    func key(for gateway: UUID) throws -> String
    func save(_ key: String, for gateway: UUID) throws
    func delete(for gateway: UUID) throws
}

struct GatewayKeychain: GatewayKeyStoring {
    func key(for gateway: UUID) throws -> String {
        guard let key = String(data: try KeychainStore.read(account: account(for: gateway)), encoding: .utf8) else {
            throw KeychainError.unexpectedData
        }
        return key
    }

    func save(_ key: String, for gateway: UUID) throws {
        try KeychainStore.write(Data(key.utf8), account: account(for: gateway))
    }

    func delete(for gateway: UUID) throws {
        try KeychainStore.delete(account: account(for: gateway))
    }

    private func account(for gateway: UUID) -> String { "gateway-\(gateway.uuidString)" }
}
