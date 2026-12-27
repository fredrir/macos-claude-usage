import Foundation

public struct TokenGateway: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public var name: String
    public var baseURL: URL
    public var window: TokenWindow
    public var placements: Set<GaugePlacement>

    public init(
        id: UUID = UUID(),
        name: String,
        baseURL: URL,
        window: TokenWindow = .day,
        placements: Set<GaugePlacement> = [.menu]
    ) {
        self.id = id
        self.name = name
        self.baseURL = baseURL
        self.window = window
        self.placements = placements
    }

    public static func baseURL(from text: String) -> URL? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let absolute = trimmed.contains("://") ? trimmed : "https://" + trimmed

        guard var components = URLComponents(string: absolute),
            ["http", "https"].contains(components.scheme?.lowercased()),
            let host = components.host, !host.isEmpty
        else { return nil }

        var path = components.path.split(separator: "/")
        if path.last == "v1" { path.removeLast() }
        components.path = path.map { "/" + $0 }.joined()
        components.query = nil
        components.fragment = nil
        return components.url
    }
}
