import Crypto
import Foundation
import Fluent
import SQLKit
import Vapor

private struct OneDriveTokenResponse: Decodable {
    let accessToken: String
    let refreshToken: String?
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


private func decryptOneDriveSecret(_ value: String) throws -> String {
    guard let combined = Data(base64Encoded: value),
          let box = try? AES.GCM.SealedBox(combined: combined),
          let clear = try? AES.GCM.open(box, using: oneDriveEncryptionKey()),
          let result = String(data: clear, encoding: .utf8)
    else { throw Abort(.unauthorized, reason: "Stored OneDrive credentials cannot be decrypted. Reconnect the account.") }
    return result
}

private struct OneDriveFilePage: Content {
    struct Item: Content {
        let id: String
        let name: String
        let size: Int64?
        let webUrl: String?
        let folder: [String: String]?
        let file: [String: String]?
    }
    let value: [Item]
    let nextLink: String?
    enum CodingKeys: String, CodingKey { case value; case nextLink = "@odata.nextLink" }
}

private struct OneDriveUploadInput: Content {
    let name: String
    let contentBase64: String
}

private struct OneDriveFolderInput: Content { let name: String }

private struct OneDriveBackupInput: Content {
    let contentBase64: String
    let expectedSHA256: String?
}

private struct OneDriveBackupResponse: Content {
    let id: String
    let name: String
    let sha256: String
    let bytes: Int
}

private func oneDriveTokenEndpoint() throws -> String {
    let authority = Environment.get("ONEDRIVE_AUTHORITY") ?? "https://login.microsoftonline.com/common"
    guard let url = URL(string: authority), url.scheme == "https",
          url.host == "login.microsoftonline.com", url.path.hasSuffix("/common") ||
          url.path.split(separator: "/").count == 1
    else { throw Abort(.serviceUnavailable, reason: "Invalid OneDrive authority.") }
    return authority + "/oauth2/v2.0/token"
}

private func oneDriveAccessToken(for userID: UUID, on request: Request) async throws -> String {
    try await request.db.transaction { database in
        guard let sql = database as? SQLDatabase else {
            throw Abort(.internalServerError, reason: "OneDrive token rotation requires PostgreSQL.")
        }
        _ = try await sql.raw("SELECT id FROM onedrive_connections WHERE user_id = \(bind: userID) FOR UPDATE").all()
        guard let connection = try await OneDriveConnection.query(on: database)
            .filter(\.$userID == userID).filter(\.$revokedAt == nil).first()
        else { throw Abort(.notFound, reason: "No active OneDrive connection exists.") }

        if let expiry = connection.tokenExpiresAt, expiry > Date().addingTimeInterval(120),
           let encrypted = connection.encryptedAccessToken {
            return try decryptOneDriveSecret(encrypted)
        }

        let refreshToken = try decryptOneDriveSecret(connection.encryptedRefreshToken)
        let clientID = try oneDriveSetting("ONEDRIVE_CLIENT_ID")
        let clientSecret = try oneDriveSetting("ONEDRIVE_CLIENT_SECRET")
        var form = URLComponents()
        form.queryItems = [
            URLQueryItem(name: "client_id", value: clientID),
            URLQueryItem(name: "client_secret", value: clientSecret),
            URLQueryItem(name: "grant_type", value: "refresh_token"),
            URLQueryItem(name: "refresh_token", value: refreshToken),
            URLQueryItem(name: "scope", value: Environment.get("ONEDRIVE_SCOPES") ?? "openid profile offline_access User.Read Files.ReadWrite")
        ]
        guard let body = form.percentEncodedQuery else { throw Abort(.internalServerError) }
        let response = try await request.client.post(URI(string: try oneDriveTokenEndpoint())) { outbound in
            outbound.headers.add(name: "Content-Type", value: "application/x-www-form-urlencoded")
            outbound.headers.add(name: "Accept", value: "application/json")
            outbound.body = .init(string: body)
        }
        guard response.status == .ok else {
            request.logger.warning("OneDrive refresh failed with HTTP \(response.status.code).")
            throw Abort(.unauthorized, reason: "OneDrive authorization expired. Reconnect your Microsoft account.")
        }
        let tokens = try response.content.decode(OneDriveTokenResponse.self)
        guard !tokens.accessToken.isEmpty, tokens.expiresIn > 0, tokens.expiresIn <= 86400 else {
            throw Abort(.badGateway, reason: "Microsoft returned an invalid refreshed token.")
        }
        connection.encryptedAccessToken = try encryptOneDriveSecret(tokens.accessToken)
        if let rotated = tokens.refreshToken, !rotated.isEmpty {
            connection.encryptedRefreshToken = try encryptOneDriveSecret(rotated)
        }
        connection.tokenExpiresAt = Date().addingTimeInterval(TimeInterval(tokens.expiresIn))
        if let scopes = tokens.scope, !scopes.isEmpty { connection.grantedScopes = scopes }
        try await connection.save(on: database)
        return tokens.accessToken
    }
}

private func oneDriveGraphRequest(
    _ request: Request,
    userID: UUID,
    method: HTTPMethod,
    path: String,
    body: ByteBuffer? = nil,
    contentType: String? = nil
) async throws -> ClientResponse {
    let base = Environment.get("ONEDRIVE_GRAPH_BASE_URL") ?? "https://graph.microsoft.com/v1.0"
    guard base == "https://graph.microsoft.com/v1.0",
          path.hasPrefix("/me/"), !path.contains(".."), !path.contains("\\")
    else { throw Abort(.badRequest, reason: "Invalid Microsoft Graph path.") }
    let token = try await oneDriveAccessToken(for: userID, on: request)
    var headers = HTTPHeaders()
    headers.add(name: .authorization, value: "Bearer \(token)")
    headers.add(name: "Accept", value: "application/json")
    if let contentType { headers.add(name: "Content-Type", value: contentType) }
    let outbound = ClientRequest(
        method: method,
        url: URI(string: base + path),
        headers: headers,
        body: body
    )
    return try await request.client.send(outbound)
}

func isValidOneDriveName(_ name: String) -> Bool {
    !name.isEmpty && name.utf8.count <= 180 && name != "." && name != ".."
        && name.range(of: #"^[A-Za-z0-9][A-Za-z0-9._ -]*$"#, options: .regularExpression) != nil
}

func isValidOneDriveBackupIdentifier(_ name: String) -> Bool {
    name.range(
        of: #"^authplatform-[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\\.json$"#,
        options: .regularExpression
    ) != nil
}

private func oneDriveSafeName(_ name: String) throws -> String {
    guard isValidOneDriveName(name) else {
        throw Abort(.badRequest, reason: "Use a simple file or folder name with letters, numbers, spaces, dots, underscores, or hyphens.")
    }
    return name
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
            URLQueryItem(name: "scope", value: Environment.get("ONEDRIVE_SCOPES") ?? "openid profile offline_access User.Read Files.ReadWrite"),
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
            URLQueryItem(name: "scope", value: Environment.get("ONEDRIVE_SCOPES") ?? "openid profile offline_access User.Read Files.ReadWrite")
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
        guard !tokens.accessToken.isEmpty,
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

        guard let refreshToken = tokens.refreshToken, !refreshToken.isEmpty else { throw Abort(.badGateway, reason: "Microsoft did not return a refresh token. Ensure offline_access is granted.") }
        let encryptedRefreshToken = try encryptOneDriveSecret(refreshToken)
        let encryptedAccessToken = try encryptOneDriveSecret(tokens.accessToken)
        let scopes = (tokens.scope ?? "User.Read Files.ReadWrite offline_access")
        try await request.db.transaction { database in
            let existing = try await OneDriveConnection.query(on: database)
                .filter(\.$userID == transaction.userID).first()
            let connection = existing ?? OneDriveConnection()
            connection.userID = transaction.userID
            connection.providerSubject = profile.id
            connection.encryptedRefreshToken = encryptedRefreshToken
            connection.encryptedAccessToken = encryptedAccessToken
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

    app.get("v1", "integrations", "onedrive", "files") { request async throws -> OneDriveFilePage in
        let user = try await authenticatedUser(for: request)
        guard let userID = user.id else { throw Abort(.internalServerError) }
        let response = try await oneDriveGraphRequest(request, userID: userID, method: .GET, path: "/me/drive/root/children")
        guard response.status == .ok else { throw Abort(.badGateway, reason: "Microsoft Graph file listing failed.") }
        return try response.content.decode(OneDriveFilePage.self)
    }

    app.post("v1", "integrations", "onedrive", "upload") { request async throws -> OneDriveBackupResponse in
        let user = try await authenticatedUser(for: request)
        guard let userID = user.id else { throw Abort(.internalServerError) }
        let input = try request.content.decode(OneDriveUploadInput.self)
        let name = try oneDriveSafeName(input.name)
        guard let bytes = Data(base64Encoded: input.contentBase64), bytes.count <= 4 * 1024 * 1024 else {
            throw Abort(.payloadTooLarge, reason: "Upload must be valid Base64 and no larger than 4 MiB.")
        }
        var buffer = ByteBufferAllocator().buffer(capacity: bytes.count)
        buffer.writeBytes(bytes)
        let encodedName = name.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? name
        let response = try await oneDriveGraphRequest(request, userID: userID, method: .PUT, path: "/me/drive/root:/\(encodedName):/content", body: buffer, contentType: "application/octet-stream")
        guard response.status == .created || response.status == .ok else { throw Abort(.badGateway, reason: "Microsoft Graph upload failed.") }
        let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        return OneDriveBackupResponse(id: name, name: name, sha256: digest, bytes: bytes.count)
    }

    app.post("v1", "integrations", "onedrive", "folders") { request async throws -> HTTPStatus in
        let user = try await authenticatedUser(for: request)
        guard let userID = user.id else { throw Abort(.internalServerError) }
        let input = try request.content.decode(OneDriveFolderInput.self)
        let name = try oneDriveSafeName(input.name)
        let json = try JSONSerialization.data(withJSONObject: ["name": name, "folder": [String: Any](), "@microsoft.graph.conflictBehavior": "fail"])
        var body = ByteBufferAllocator().buffer(capacity: json.count)
        body.writeBytes(json)
        let response = try await oneDriveGraphRequest(request, userID: userID, method: .POST, path: "/me/drive/root/children", body: body, contentType: "application/json")
        guard response.status == .created else { throw Abort(.badGateway, reason: "Microsoft Graph folder creation failed.") }
        return .created
    }

    app.get("v1", "integrations", "onedrive", "files", ":itemID", "content") { request async throws -> Response in
        let user = try await authenticatedUser(for: request)
        guard let userID = user.id, let itemID = request.parameters.get("itemID"),
              itemID.range(of: #"^[A-Za-z0-9_-]{8,256}$"#, options: .regularExpression) != nil
        else { throw Abort(.badRequest, reason: "Invalid OneDrive item identifier.") }
        let graph = try await oneDriveGraphRequest(request, userID: userID, method: .GET, path: "/me/drive/items/\(itemID)/content")
        guard graph.status == .ok, let body = graph.body else { throw Abort(.notFound, reason: "OneDrive file content was not found.") }
        let response = Response(status: .ok)
        response.body = .init(buffer: body)
        if let type = graph.headers.first(name: .contentType) {
            response.headers.replaceOrAdd(name: .contentType, value: type)
        }
        return response
    }

    app.post("v1", "integrations", "onedrive", "backups") { request async throws -> OneDriveBackupResponse in
        let user = try await authenticatedUser(for: request)
        guard let userID = user.id else { throw Abort(.internalServerError) }
        let input = try request.content.decode(OneDriveBackupInput.self)
        guard let bytes = Data(base64Encoded: input.contentBase64), bytes.count <= 5 * 1024 * 1024 else {
            throw Abort(.payloadTooLarge, reason: "Backup must be valid Base64 and no larger than 5 MiB.")
        }
        let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        if let expected = input.expectedSHA256, expected.lowercased() != digest {
            throw Abort(.unprocessableEntity, reason: "Backup checksum does not match the supplied content.")
        }
        let name = "authplatform-\(UUID().uuidString.lowercased()).json"
        var buffer = ByteBufferAllocator().buffer(capacity: bytes.count)
        buffer.writeBytes(bytes)
        let response = try await oneDriveGraphRequest(request, userID: userID, method: .PUT, path: "/me/drive/root:/AuthPlatformBackups/\(name):/content", body: buffer, contentType: "application/json")
        guard response.status == .created || response.status == .ok else {
            throw Abort(.badGateway, reason: "Backup upload failed. Create the AuthPlatformBackups folder in OneDrive first.")
        }
        return OneDriveBackupResponse(id: name, name: name, sha256: digest, bytes: bytes.count)
    }

    app.get("v1", "integrations", "onedrive", "backups", ":name") { request async throws -> Response in
        let user = try await authenticatedUser(for: request)
        guard let userID = user.id, let name = request.parameters.get("name"),
              name.range(of: #"^authplatform-[a-f0-9-]{36}\\.json$"#, options: .regularExpression) != nil
        else { throw Abort(.badRequest, reason: "Invalid backup identifier.") }
        let encoded = name.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? name
        let graph = try await oneDriveGraphRequest(request, userID: userID, method: .GET, path: "/me/drive/root:/AuthPlatformBackups/\(encoded):/content")
        guard graph.status == .ok, var body = graph.body else { throw Abort(.notFound, reason: "Backup not found.") }
        let bytes = body.readData(length: body.readableBytes) ?? Data()
        let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        guard let expected = request.query[String.self, at: "sha256"],
              expected.range(of: #"^[a-f0-9]{64}$"#, options: .regularExpression) != nil,
              expected == digest else {
            throw Abort(.unprocessableEntity, reason: "A matching 64-character SHA-256 checksum is required; restore was not returned.")
        }
        let response = Response(status: .ok)
        response.headers.replaceOrAdd(name: .contentType, value: "application/json")
        response.headers.replaceOrAdd(name: "X-Content-SHA256", value: digest)
        response.body = .init(data: bytes)
        return response
    }

}
