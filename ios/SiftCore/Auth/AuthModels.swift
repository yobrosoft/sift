import Foundation

public struct AuthTokenResponse: Codable, Equatable, Sendable {
    public var accessToken: String
    public var tokenType: String
    public var expiresIn: Int
    public var refreshToken: String
    public var userId: String?

    public init(
        accessToken: String,
        tokenType: String = "Bearer",
        expiresIn: Int,
        refreshToken: String,
        userId: String? = nil
    ) {
        self.accessToken = accessToken
        self.tokenType = tokenType
        self.expiresIn = expiresIn
        self.refreshToken = refreshToken
        self.userId = userId
    }

    enum CodingKeys: String, CodingKey {
        case accessToken = "access_token"
        case tokenType = "token_type"
        case expiresIn = "expires_in"
        case refreshToken = "refresh_token"
        case userId = "user_id"
    }
}

public struct AuthSession: Equatable, Sendable {
    public var accessToken: String
    public var expiresAt: Date
    public var userId: String?

    public init(accessToken: String, expiresAt: Date, userId: String? = nil) {
        self.accessToken = accessToken
        self.expiresAt = expiresAt
        self.userId = userId
    }
}

struct AppleAuthRequest: Encodable, Sendable {
    var identityToken: String

    enum CodingKeys: String, CodingKey {
        case identityToken = "identity_token"
    }
}

struct RefreshAuthRequest: Encodable, Sendable {
    var refreshToken: String

    enum CodingKeys: String, CodingKey {
        case refreshToken = "refresh_token"
    }
}

public protocol AccessTokenProviding: Sendable {
    func currentAccessToken() async throws -> String
    func refreshIfNeeded(failedAccessToken: String?) async throws -> String
}
