import Crypto
import Foundation
import Fluent
import SQLKit
import Vapor

private struct OneDriveTokenResponse: Decodable {
    let accessToken: String
    let refreshToken: String
    let expiresIn: Int
    let scope: String?

    enum CodingKeys: String, CodingKey {
        case accessToken = "access_token"
        case refreshToken = "refresh_token"
        case expiresIn = "expires_in"
        case scope
    }
}

private struct OneDriveProfile: Decodable {
    let id: String
    let userPrincipalName: String?

    enum CodingKeys: String, CodingKey {
        case id
        case userPrincipalName
    }
}

private struct OneDriveStatusResponse: Content {
    let connected: Bool
    let account: String?
    let scopes: [String]
    let expiresAt: Date?
}

private struct OneDriveOAuthStartResponse: Content {
    let authorizationURL: String
}

private struct OneDriveCallbackResponse: Content {
    let message: String
}

private struct OneDriveOAuthTransactionSnapshot {
    let userID: UUID
    let verifier: String
}

private func oneDriveSetting(_ key: String) throws -> String {
    guard let value = Environment.get(key), !value.isEmpty else {
        throw Abort(.serviceUnavailable, reason: "\(key) is not configured.")
    }
    return value
}

private func oneDriveEncryptionKey() throws -> SymmetricKey {
    let encoded = try oneDriveSetting("ONEDRIVE_TOKEN_ENCRYPTION_KEY")
    guard let bytes = Data(base64Encoded: encoded), bytes.count == 32 else {
        throw Abort(.serviceUnavailable, reason: "ONEDRIVE_TOKEN_ENCRYPTION_KEY must be base64 for exactly 32 random bytes.")
    }
    return SymmetricKey(data: bytes)
}

private func encryptOneDriveSecret(_ value: String) throws -> String {
    let box = try AES.GCM.seal(Data(value.utf8), using: oneDriveEncryptionKey())
    guard let combined = box.combined else { throw Abort(.internalServerError) }
    return combined.base64EncodedString()
}

private func oneDriveFormComponent(_ value: String) -> String {
    var components = URLComponents()
    components.queryItems = [URLQueryItem(name: "v", value: value)]
    return String((components.percentEncodedQuery ?? "v=").dropFirst(2))
}

func oneDriveRoutes(_ app: Application) throws {
    app.get("v1", "integrations", "onedrive", "connect") { request async throws -> OneDriveOAuthStartResponse in
        guard Environment.get("ONEDRIVE_ENABLED")?.lowercased() == "true" else {
            throw Abort(.serviceUnavailable, reason: "OneDrive integration is disabled.")
        }
        let user = try await authenticatedUser(for: request)
        guard let userID = user.id else { throw Abort(.internalServerError) }
        let clientID = try oneDriveSetting("ONEDRIVE_CLIENT_ID")
        let redirectURI = try oneDriveSetting("ONEDRIVE_REDIRECT_URI")
        _ = try oneDriveSetting("ONEDRIVE_CLIENT_SECRET")
        _ = try oneDriveEncryptionKey()

        let state = secureToken()
        let verifier = secureToken()
        let challenge = Data(SHA256.hash(data: Data(verifier.utf8)))
            .base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        let transaction = OneDriveOAuthTransaction()
        transaction.userID = userID
        transaction.stateHash = tokenDigest(state)
        transaction.codeVerifier = verifier
        transaction.expiresAt = Date().addingTimeInterval(10 * 60)
        try await transaction.save(on: request.db)

        var components = URLComponents(string: "https://login.microsoftonline.com/common/oauth2/v2.0/authorize")
        components?.queryItems = [
            URLQueryItem(name: "client_id", value: clientID),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
            URLQueryItem(name: "response_mode", value: "query"),
            URLQueryItem(name: "scope", value: "openid profile offline_access User.Read Files.ReadWrite"),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "code_challenge", value: challenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "prompt", value: "select_account")
        ]
        guard let url = components?.url?.absoluteString else { throw Abort(.internalServerError) }
        return OneDriveOAuthStartResponse(authorizationURL: url)
    }

    app.get("v1", "integrations", "onedrive", "callback") { request async throws -> OneDriveCallbackResponse in
        guard Environment.get("ONEDRIVE_ENABLED")?.lowercased() == "true" else {
            throw Abort(.serviceUnavailable, reason: "OneDrive integration is disabled.")
        }
        let code = try request.query.get(String.self, at: "code")
        let state = try request.query.get(String.self, at: "state")
        guard code.count <= 8192, state.count <= 512 else {
            throw Abort(.badRequest, reason: "Invalid OAuth callback parameters.")
        }
        let digest = tokenDigest(state)
        let transaction = try await request.db.transaction { database -> OneDriveOAuthTransactionSnapshot? in
            guard let sql = database as? SQLDatabase else {
                throw Abort(.internalServerError, reason: "OneDrive OAuth requires PostgreSQL.")
            }
            _ = try await sql.raw("SELECT id FROM onedrive_oauth_transactions WHERE state_hash = \(bind: digest) FOR UPDATE").all()
            guard let stored = try await OneDriveOAuthTransaction.query(on: database)
                .filter(\.$stateHash == digest).first(),
                  stored.consumedAt == nil,
                  stored.expiresAt > Date()
            else { return nil }
            stored.consumedAt = Date()
            try await stored.save(on: database)
            return OneDriveOAuthTransactionSnapshot(userID: stored.userID, verifier: stored.codeVerifier)
        }
        guard let transaction else {
            throw Abort(.unauthorized, reason: "OneDrive OAuth state is invalid, expired, or already used.")
        }

        let clientID = try oneDriveSetting("ONEDRIVE_CLIENT_ID")
        let clientSecret = try oneDriveSetting("ONEDRIVE_CLIENT_SECRET")
        let redirectURI = try oneDriveSetting("ONEDRIVE_REDIRECT_URI")
        let authority = Environment.get("ONEDRIVE_AUTHORITY") ?? "https://login.microsoftonline.com/common"
        guard let authorityURL = URL(string: authority),
              authorityURL.scheme == "https",
              authorityURL.host == "login.microsoftonline.com"
        else { throw Abort(.serviceUnavailable, reason: "ONEDRIVE_AUTHORITY must be a Microsoft HTTPS authority.") }

        var form = URLComponents()
        form.queryItems = [
            URLQueryItem(name: "client_id", value: clientID),
            URLQueryItem(name: "client_secret", value: clientSecret),
            URLQueryItem(name: "grant_type", value: "authorization_code"),
            URLQueryItem(name: "code", value: code),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
            URLQueryItem(name: "code_verifier", value: transaction.verifier),
            URLQueryItem(name: "scope", value: "openid profile offline_access User.Read Files.ReadWrite")
        ]
        guard let body = form.percentEncodedQuery else { throw Abort(.internalServerError) }
        let tokenURL = authority + "/oauth2/v2.0/token"
        let tokenResponse = try await request.client.post(URI(string: tokenURL)) { outbound in
            outbound.headers.add(name: "Content-Type", value: "application/x-www-form-urlencoded")
            outbound.headers.add(name: "Accept", value: "application/json")
            outbound.body = .init(string: body)
        }
        guard tokenResponse.status == .ok else {
            request.logger.warning("OneDrive authorization-code exchange failed with HTTP \(tokenResponse.status.code).")
            throw Abort(.unauthorized, reason: "Microsoft rejected the OneDrive authorization code. Start the connection again.")
        }
        let tokens = try tokenResponse.content.decode(OneDriveTokenResponse.self)
        guard !tokens.accessToken.isEmpty, !tokens.refreshToken.isEmpty,
              tokens.expiresIn > 0, tokens.expiresIn <= 86400
        else { throw Abort(.badGateway, reason: "Microsoft returned an invalid token response.") }

        let graphBase = Environment.get("ONEDRIVE_GRAPH_BASE_URL") ?? "https://graph.microsoft.com/v1.0"
        guard graphBase == "https://graph.microsoft.com/v1.0" else {
            throw Abort(.serviceUnavailable, reason: "ONEDRIVE_GRAPH_BASE_URL must be the Microsoft Graph v1.0 endpoint.")
        }
        let profileResponse = try await request.client.get(URI(string: graphBase + "/me")) { outbound in
            outbound.headers.add(name: .authorization, value: "Bearer \(tokens.accessToken)")
        }
        guard profileResponse.status == .ok else {
            throw Abort(.badGateway, reason: "Microsoft Graph could not verify the connected account.")
        }
        let profile = try profileResponse.content.decode(OneDriveProfile.self)
        guard !profile.id.isEmpty else { throw Abort(.badGateway, reason: "Microsoft Graph returned an invalid account profile.") }

        let encryptedRefreshToken = try encryptOneDriveSecret(tokens.refreshToken)
        let scopes = (tokens.scope ?? "User.Read Files.ReadWrite offline_access")
        try await request.db.transaction { database in
            let existing = try await OneDriveConnection.query(on: database)
                .filter(\.$userID == transaction.userID).first()
            let connection = existing ?? OneDriveConnection()
            connection.userID = transaction.userID
            connection.providerSubject = profile.id
            connection.encryptedRefreshToken = encryptedRefreshToken
            connection.grantedScopes = scopes
            connection.tokenExpiresAt = Date().addingTimeInterval(TimeInterval(tokens.expiresIn))
            connection.revokedAt = nil
            try await connection.save(on: database)
        }
        let event = AuditEvent()
        event.actorUserID = transaction.userID
        event.eventType = "storage.onedrive.connected"
        event.occurredAt = Date()
        try await event.save(on: request.db)
        return OneDriveCallbackResponse(message: "OneDrive account connected. You may return to AuthPlatform.")
    }

    app.get("v1", "integrations", "onedrive", "status") { request async throws -> OneDriveStatusResponse in
        let user = try await authenticatedUser(for: request)
        guard let userID = user.id else { throw Abort(.internalServerError) }
        guard let connection = try await OneDriveConnection.query(on: request.db)
            .filter(\.$userID == userID).filter(\.$revokedAt == nil).first()
        else {
            return OneDriveStatusResponse(connected: false, account: nil, scopes: [], expiresAt: nil)
        }
        return OneDriveStatusResponse(
            connected: true,
            account: connection.providerSubject,
            scopes: connection.grantedScopes.split(separator: " ").map(String.init),
            expiresAt: connection.tokenExpiresAt
        )
    }

    app.post("v1", "integrations", "onedrive", "disconnect") { request async throws -> HTTPStatus in
        let user = try await authenticatedUser(for: request)
        guard let userID = user.id else { throw Abort(.internalServerError) }
        if let connection = try await OneDriveConnection.query(on: request.db)
            .filter(\.$userID == userID).filter(\.$revokedAt == nil).first() {
            connection.revokedAt = Date()
            connection.encryptedRefreshToken = "revoked"
            try await connection.save(on: request.db)
            let event = AuditEvent()
            event.actorUserID = userID
            event.eventType = "storage.onedrive.disconnected"
            event.occurredAt = Date()
            try await event.save(on: request.db)
        }
        return .noContent
    }
}
