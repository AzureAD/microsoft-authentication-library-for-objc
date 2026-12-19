import Crypto
import Foundation
import Vapor
import Fluent
import SQLKit
import WebAuthn

private struct CredentialsRequest: Content {
    let email: String
    let password: String
}

private struct RefreshRequest: Content {
    let refreshToken: String
}

private struct EmailRequest: Content {
    let email: String
}

private struct TokenRequest: Content {
    let token: String
}

private struct PasswordResetRequest: Content {
    let token: String
    let newPassword: String
}

private struct RegistrationResponse: Content {
    let userID: UUID
    let emailVerificationRequired: Bool
}

private struct MessageResponse: Content {
    let message: String
}

private struct AuthCapabilitiesResponse: Content {
    let protocols: [String]
    let methods: [String]
    let clients: [String]
    let workosClientID: String?
    let workosRedirectURI: String?
    let microsoftSpaClientID: String?
}

private struct PasskeyRegistrationOptionsResponse: Content {
    let challengeID: UUID
    let publicKey: PublicKeyCredentialCreationOptions
}

private struct PasskeyRegistrationFinishRequest: Content {
    let challengeID: UUID
    let credential: RegistrationCredential
}

private struct PasskeyAuthenticationOptionsResponse: Content {
    let challengeID: UUID
    let publicKey: PublicKeyCredentialRequestOptions
}

private struct PasskeyAuthenticationOptionsRequest: Content {
    let email: String
}

private struct PasskeyAuthenticationFinishRequest: Content {
    let challengeID: UUID
    let credential: AuthenticationCredential
}


private struct EncryptedVaultItemWriteRequest: Content {
    let clientItemID: UUID
    let ciphertext: String
    let nonce: String
    let authenticationTag: String
    let formatVersion: Int
    let expectedVersion: Int?
}

private struct EncryptedVaultItemResponse: Content {
    let clientItemID: UUID
    let ciphertext: String
    let nonce: String
    let authenticationTag: String
    let formatVersion: Int
    let version: Int
    let createdAt: Date?
    let updatedAt: Date?
    let deletedAt: Date?
    let isDeleted: Bool

    init(_ item: EncryptedVaultItem) {
        clientItemID = item.clientItemID
        ciphertext = item.ciphertext
        nonce = item.nonce
        authenticationTag = item.authenticationTag
        formatVersion = item.formatVersion
        version = item.version
        createdAt = item.createdAt
        updatedAt = item.updatedAt
        deletedAt = item.deletedAt
        isDeleted = item.deletedAt != nil
    }
}

private struct EncryptedVaultItemPage: Content {
    let items: [EncryptedVaultItemResponse]
    let nextOffset: Int?
    let snapshot: String
}

private struct DeviceBindingChallengeResponse: Content {
    let challengeID: UUID
    let challenge: String
}

private struct DeviceBindingVerifyRequest: Content {
    let challengeID: UUID
    let challenge: String
    let deviceID: String
    let deviceName: String
    let publicKey: String
    let signature: String
}

private struct DeviceBindingResponse: Content {
    let id: UUID
    let deviceID: String
    let deviceName: String
    let keyAlgorithm: String
    let createdAt: Date?
    let lastUsedAt: Date?
}

private struct ResendEmailPayload: Content {
    let from: String
    let to: [String]
    let subject: String
    let html: String
}

private struct MicrosoftMSALChallengeResponse: Content {
    let state: String
    let nonce: String
    let clientID: String
    let authority: String
    let redirectURI: String
}

private struct MicrosoftMSALExchangeRequest: Content {
    let state: String
    let idToken: String
}

private struct AuthResponse: Content {
    let userID: UUID
    let accessToken: String
    let refreshToken: String
    let tokenType: String
    let accessTokenExpiresIn: Int
    let emailVerified: Bool
}

private struct UserProfileResponse: Content {
    let userID: UUID
    let email: String
    let emailVerified: Bool
}

func normalizedEmail(_ value: String) -> String? {
    let email = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    guard email.count <= 254,
          let at = email.firstIndex(of: "@"),
          at != email.startIndex,
          email[at...].contains("."),
          !email.contains(" "),
          email.last != "."
    else { return nil }
    return email
}

func secureToken() -> String {
    var generator = SystemRandomNumberGenerator()
    let bytes = (0..<32).map { _ in UInt8.random(in: .min ... .max, using: &generator) }
    return Data(bytes).base64EncodedString()
        .replacingOccurrences(of: "+", with: "-")
        .replacingOccurrences(of: "/", with: "_")
        .replacingOccurrences(of: "=", with: "")
}

func tokenDigest(_ token: String) -> String {
    SHA256.hash(data: Data(token.utf8)).map { String(format: "%02x", $0) }.joined()
}

private func issueSession(for user: User, on request: Request) async throws -> AuthResponse {
    guard let userID = user.id else { throw Abort(.internalServerError) }
    let accessToken = secureToken()
    let refreshToken = secureToken()
    let accessExpiry = Date().addingTimeInterval(15 * 60)
    let refreshExpiry = Date().addingTimeInterval(30 * 24 * 60 * 60)
    let familyID = UUID()

    let session = AuthSession()
    session.userID = userID
    session.familyID = familyID
    session.accessTokenHash = tokenDigest(accessToken)
    session.accessExpiresAt = accessExpiry
    session.refreshTokenHash = tokenDigest(refreshToken)
    session.expiresAt = refreshExpiry
    session.userAgent = request.headers.first(name: .userAgent)
    try await session.save(on: request.db)

    guard let sessionID = session.id else { throw Abort(.internalServerError) }
    let record = RefreshTokenRecord()
    record.sessionID = sessionID
    record.familyID = familyID
    record.tokenHash = tokenDigest(refreshToken)
    record.expiresAt = refreshExpiry
    try await record.save(on: request.db)

    return AuthResponse(
        userID: userID,
        accessToken: accessToken,
        refreshToken: refreshToken,
        tokenType: "Bearer",
        accessTokenExpiresIn: 900,
        emailVerified: user.emailVerifiedAt != nil
    )
}

func isStrongPassword(_ password: String) -> Bool {
    (12...128).contains(password.count)
        && password.rangeOfCharacter(from: .lowercaseLetters) != nil
        && password.rangeOfCharacter(from: .uppercaseLetters) != nil
        && password.rangeOfCharacter(from: .decimalDigits) != nil
}

private func createOneTimeToken(for user: User, purpose: String, lifetime: TimeInterval, on database: Database) async throws -> String {
    guard let userID = user.id else { throw Abort(.internalServerError) }
    let rawToken = secureToken()
    let record = OneTimeAuthToken()
    record.userID = userID
    record.purpose = purpose
    record.tokenHash = tokenDigest(rawToken)
    record.expiresAt = Date().addingTimeInterval(lifetime)
    try await record.save(on: database)
    return rawToken
}

private func sendAuthEmail(to email: String, subject: String, actionPath: String, token: String, on request: Request) async throws {
    guard let apiKey = Environment.get("RESEND_API_KEY"), !apiKey.isEmpty,
          let sender = Environment.get("AUTH_EMAIL_FROM"), !sender.isEmpty,
          let publicURL = Environment.get("AUTH_PUBLIC_URL"), !publicURL.isEmpty
    else {
        throw Abort(.serviceUnavailable, reason: "Email delivery is not configured. Set RESEND_API_KEY, AUTH_EMAIL_FROM, and AUTH_PUBLIC_URL.")
    }

    var components = URLComponents(string: publicURL)
    components?.path = actionPath
    components?.queryItems = [URLQueryItem(name: "token", value: token)]
    guard let actionURL = components?.url?.absoluteString else {
        throw Abort(.internalServerError, reason: "AUTH_PUBLIC_URL is invalid.")
    }

    let payload = ResendEmailPayload(
        from: sender,
        to: [email],
        subject: subject,
        html: "<p>Use the secure link below. It expires automatically and can only be used once.</p><p><a href=\"\(actionURL)\">Continue</a></p>"
    )
    let response = try await request.client.post(URI(string: "https://api.resend.com/emails")) { outbound in
        outbound.headers.add(name: .authorization, value: "Bearer \(apiKey)")
        try outbound.content.encode(payload)
    }
    guard response.status == .ok || response.status == .created else {
        request.logger.error("Auth email provider returned status \(response.status.code)")
        throw Abort(.badGateway, reason: "The verification email could not be delivered.")
    }
}

private func oidcBrowserCompletionResponse(auth: AuthResponse) throws -> Response {
    guard let appURL = Environment.get("AUTH_WEB_APP_URL"),
          let components = URLComponents(string: appURL),
          components.scheme == "https",
          let host = components.host,
          components.user == nil,
          components.password == nil
    else {
        throw Abort(.serviceUnavailable, reason: "AUTH_WEB_APP_URL must be configured for browser-based OIDC sign-in.")
    }

    let origin = "https://\(host.lowercased())" + (components.port.map { ":\($0)" } ?? "")
    let encoded = try JSONEncoder().encode(auth)
    guard var payload = String(data: encoded, encoding: .utf8) else {
        throw Abort(.internalServerError, reason: "Unable to encode the OIDC browser session.")
    }
    payload = payload
        .replacingOccurrences(of: "<", with: "\\u003c")
        .replacingOccurrences(of: ">", with: "\\u003e")
        .replacingOccurrences(of: "&", with: "\\u0026")
    let nonce = secureToken()
    let html = """
    <!doctype html><html lang="en"><meta charset="utf-8"><meta name="referrer" content="no-referrer">
    <meta name="viewport" content="width=device-width,initial-scale=1"><title>Sign-in complete</title>
    <body><p>Completing secure sign-in…</p><script nonce="\(nonce)">
    if (window.opener) {
      window.opener.postMessage({type:"authplatform:oidc-success",payload:\(payload)},"\(origin)");
      window.close();
    } else {
      document.body.textContent = "Sign-in completed. Return to the AuthPlatform tab.";
    }
    </script></body></html>
    """

    let response = Response(status: .ok)
    response.headers.add(name: "Content-Type", value: "text/html; charset=utf-8")
    response.headers.add(name: "Cache-Control", value: "no-store")
    response.headers.add(name: "Referrer-Policy", value: "no-referrer")
    response.headers.add(name: "Content-Security-Policy", value: "default-src 'none'; script-src 'nonce-\(nonce)'; base-uri 'none'; frame-ancestors 'none'")
    response.body = .init(string: html)
    return response
}

private func webAppActionRedirect(flow: String, token: String) throws -> Response {
    guard let configuredURL = Environment.get("AUTH_WEB_APP_URL"),
          let components = URLComponents(string: configuredURL),
          components.scheme == "https",
          components.host != nil,
          components.user == nil,
          components.password == nil,
          components.query == nil,
          components.fragment == nil
    else {
        throw Abort(.serviceUnavailable, reason: "AUTH_WEB_APP_URL must be configured as the HTTPS AuthPlatform web-app URL.")
    }

    var destination = components
    destination.queryItems = [
        URLQueryItem(name: "flow", value: flow),
        URLQueryItem(name: "token", value: token)
    ]
    guard let url = destination.url else {
        throw Abort(.internalServerError, reason: "Unable to construct the AuthPlatform web-app action URL.")
    }

    let response = Response(status: .seeOther)
    response.headers.add(name: "Location", value: url.absoluteString)
    response.headers.add(name: "Referrer-Policy", value: "no-referrer")
    response.headers.add(name: "Cache-Control", value: "no-store")
    return response
}

private func webAuthnManager() throws -> WebAuthnManager {
    guard let relyingPartyID = Environment.get("WEBAUTHN_RP_ID"),
          !relyingPartyID.isEmpty,
          let origin = Environment.get("WEBAUTHN_ORIGIN"),
          !origin.isEmpty
    else {
        throw Abort(.serviceUnavailable, reason: "WEBAUTHN_RP_ID and WEBAUTHN_ORIGIN must be configured.")
    }
    return WebAuthnManager(configuration: .init(
        relyingPartyID: relyingPartyID,
        relyingPartyName: Environment.get("WEBAUTHN_RP_NAME") ?? "AuthPlatform",
        relyingPartyOrigin: origin
    ))
}

func decodeBase64URL(_ value: String) -> [UInt8]? {
    var base64 = value.replacing("-", with: "+").replacing("_", with: "/")
    while base64.count % 4 != 0 { base64.append("=") }
    return Data(base64Encoded: base64).map { Array($0) }
}

private func opaqueWebAuthnUserID(_ id: UUID) -> [UInt8] {
    Array(SHA256.hash(data: Data(id.uuidString.utf8)))
}

private func cookieValue(named name: String, from request: Request) -> String? {
    guard let cookieHeader = request.headers.first(name: .cookie) else { return nil }
    for component in cookieHeader.split(separator: ";") {
        let pair = component.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
        if pair.count == 2, pair[0].trimmingCharacters(in: .whitespaces) == name {
            return pair[1].trimmingCharacters(in: .whitespaces)
        }
    }
    return nil
}

private func bearerToken(from request: Request) -> String? {
    guard let authorization = request.headers.first(name: .authorization),
          authorization.lowercased().hasPrefix("bearer ")
    else { return nil }
    let token = String(authorization.dropFirst(7)).trimmingCharacters(in: .whitespaces)
    return token.isEmpty ? nil : token
}

private func verifyDeviceProof(for session: AuthSession, from request: Request, on database: Database) async throws {
    guard let bindingID = session.deviceBindingID else { return }
    guard let binding = try await DeviceBinding.find(bindingID, on: database),
          binding.userID == session.userID,
          binding.revokedAt == nil,
          let nonce = request.headers.first(name: "X-AuthPlatform-Device-Nonce"),
          let timestampText = request.headers.first(name: "X-AuthPlatform-Device-Timestamp"),
          let timestamp = Int64(timestampText),
          abs(Date().timeIntervalSince1970 - Double(timestamp)) <= 60,
          let signatureText = request.headers.first(name: "X-AuthPlatform-Device-Signature"),
          let signatureBytes = decodeBase64URL(signatureText),
          let signature = try? P256.Signing.ECDSASignature(rawRepresentation: Data(signatureBytes)),
          let publicKeyBytes = decodeBase64URL(binding.publicKey),
          let publicKey = try? P256.Signing.PublicKey(rawRepresentation: Data(publicKeyBytes)),
          (22...128).contains(nonce.count)
    else {
        throw Abort(.unauthorized, reason: "A valid cryptographic device proof is required for this session.")
    }

    let bodyData: Data
    if let buffer = request.body.data {
        bodyData = buffer.getData(at: buffer.readerIndex, length: buffer.readableBytes) ?? Data()
    } else {
        bodyData = Data()
    }
    let bodyHash = SHA256.hash(data: bodyData).map { String(format: "%02x", $0) }.joined()
    let signedMessage = "\(request.method.rawValue)\n\(request.url.path)\n\(request.url.query ?? "")\n\(timestampText)\n\(nonce)\n\(bodyHash)"
    guard publicKey.isValidSignature(signature, for: Data(signedMessage.utf8)) else {
        throw Abort(.unauthorized, reason: "Device proof verification failed.")
    }

    try await DeviceRequestNonce.query(on: database)
        .filter(\.$expiresAt < Date())
        .delete()
    let nonceRecord = DeviceRequestNonce()
    nonceRecord.deviceBindingID = bindingID
    nonceRecord.nonceHash = tokenDigest(nonce)
    nonceRecord.expiresAt = Date().addingTimeInterval(2 * 60)
    do {
        try await nonceRecord.save(on: database)
    } catch {
        throw Abort(.unauthorized, reason: "Device proof was already used.")
    }
    binding.lastUsedAt = Date()
    try await binding.save(on: database)
}

private func authenticatedSession(for request: Request) async throws -> AuthSession {
    guard let token = bearerToken(from: request) else {
        throw Abort(.unauthorized, reason: "A bearer access token is required.")
    }
    guard let session = try await AuthSession.query(on: request.db)
        .filter(\.$accessTokenHash == tokenDigest(token))
        .filter(\.$revokedAt == nil)
        .first(),
          session.accessExpiresAt > Date(),
          let user = try await User.find(session.userID, on: request.db),
          user.disabledAt == nil
    else {
        throw Abort(.unauthorized, reason: "Access token is invalid or expired.")
    }

    try await verifyDeviceProof(for: session, from: request, on: request.db)
    return session
}

private func authenticatedUser(for request: Request) async throws -> User {
    let session = try await authenticatedSession(for: request)
    guard let user = try await User.find(session.userID, on: request.db), user.disabledAt == nil else {
        throw Abort(.unauthorized, reason: "Account is unavailable.")
    }
    return user
}

typealias AuthEmailSender = @Sendable (_ email: String, _ subject: String, _ actionPath: String, _ token: String, _ request: Request) async throws -> Void

func routes(_ app: Application, emailSender: AuthEmailSender? = nil) throws {
    let deliverAuthEmail: AuthEmailSender = emailSender ?? { email, subject, actionPath, token, request in
        try await sendAuthEmail(to: email, subject: subject, actionPath: actionPath, token: token, on: request)
    }
    app.get("live") { _ async -> [String: String] in
        ["status": "alive", "service": "auth-platform"]
    }

    // Readiness requires PostgreSQL so Fly does not route traffic to an app
    // whose database connection or migrations are unavailable.
    app.get("health") { request async throws -> [String: String] in
        guard let sql = request.db as? SQLDatabase else {
            throw Abort(.serviceUnavailable, reason: "PostgreSQL is not configured.")
        }
        _ = try await sql.raw("SELECT 1").all()
        return ["status": "ok", "service": "auth-platform", "database": "ready"]
    }

    app.get("reset-password") { request async throws -> Response in
        let token = try request.query.get(String.self, at: "token")
        return try webAppActionRedirect(flow: "reset", token: token)
    }

    app.get("verify-email") { request async throws -> Response in
        let token = try request.query.get(String.self, at: "token")
        return try webAppActionRedirect(flow: "verify", token: token)
    }


    app.get("v1", "auth", "capabilities") { _ async -> AuthCapabilitiesResponse in
        func isConfigured(_ key: String) -> Bool {
            guard let value = Environment.get(key) else { return false }
            return !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }

        var methods = ["email-password"]
        if isConfigured("WEBAUTHN_RP_ID") && isConfigured("WEBAUTHN_ORIGIN") {
            methods.append("webauthn-passkey")
        }
        if isConfigured("MICROSOFT_CLIENT_ID")
            && isConfigured("MICROSOFT_CLIENT_SECRET")
            && isConfigured("MICROSOFT_REDIRECT_URI") {
            methods.append("microsoft-oidc")
        }

        let openAITokenAuthMethod = Environment.get("OPENAI_TOKEN_ENDPOINT_AUTH_METHOD") ?? "none"
        let openAIClientAuthReady = openAITokenAuthMethod == "none"
            || (openAITokenAuthMethod == "client_secret_basic" && isConfigured("OPENAI_CLIENT_SECRET"))
        if isConfigured("OPENAI_CLIENT_ID")
            && isConfigured("OPENAI_REDIRECT_URI")
            && openAIClientAuthReady {
            methods.append("openai-oidc")
        }

        // The client ID and callback are public configuration and can be
        // returned independently. Only advertise the method when the API key
        // needed by the server-side token/profile verifier is also present.
        let workosRedirectURI = isConfigured("WORKOS_WEB_REDIRECT_URI")
            ? Environment.get("WORKOS_WEB_REDIRECT_URI") : nil
        let workosClientID = isConfigured("WORKOS_CLIENT_ID") && workosRedirectURI != nil
            ? Environment.get("WORKOS_CLIENT_ID") : nil
        if workosClientID != nil && isConfigured("WORKOS_API_KEY") {
            methods.append("workos-authkit")
        }

        let microsoftSpaClientID = isConfigured("MICROSOFT_SPA_CLIENT_ID")
            && isConfigured("MICROSOFT_SPA_REDIRECT_URI")
            ? Environment.get("MICROSOFT_SPA_CLIENT_ID") : nil

        return AuthCapabilitiesResponse(
            protocols: ["openid-connect", "oauth2"],
            methods: methods,
            clients: ["ios", "web"],
            // These are public OAuth client identifiers; never expose provider secrets.
            workosClientID: workosClientID,
            workosRedirectURI: workosClientID == nil ? nil : workosRedirectURI,
            microsoftSpaClientID: microsoftSpaClientID
        )
    }

    app.post("v1", "auth", "register") { request async throws -> RegistrationResponse in
        let input = try request.content.decode(CredentialsRequest.self)
        guard let email = normalizedEmail(input.email) else {
            throw Abort(.badRequest, reason: "Enter a valid email address.")
        }
        guard isStrongPassword(input.password) else {
            throw Abort(.unprocessableEntity, reason: "Password must be 12–128 characters and include uppercase, lowercase, and a number.")
        }
        if let existingUser = try await User.query(on: request.db)
            .filter(\.$emailNormalized == email).first() {
            // A previous registration may have persisted the account before the
            // email provider failed. Allow a retry without changing its password
            // or creating a duplicate account.
            guard existingUser.emailVerifiedAt == nil, existingUser.disabledAt == nil,
                  let existingUserID = existingUser.id
            else {
                throw Abort(.conflict, reason: "An account with this email already exists.")
            }

            // Serialize retries for this account. The lock protects only the
            // database token lifecycle; provider I/O happens after commit.
            let retryToken = try await request.db.transaction { database -> String in
                guard let sql = database as? SQLDatabase else {
                    throw Abort(.internalServerError, reason: "Registration retry requires PostgreSQL.")
                }
                _ = try await sql.raw(
                    "SELECT id FROM users WHERE id = \(bind: existingUserID) FOR UPDATE"
                ).all()

                guard let lockedUser = try await User.find(existingUserID, on: database),
                      lockedUser.emailVerifiedAt == nil,
                      lockedUser.disabledAt == nil
                else {
                    throw Abort(.conflict, reason: "An account with this email already exists.")
                }

                let pendingTokens = try await OneTimeAuthToken.query(on: database)
                    .filter(\.$userID == existingUserID)
                    .filter(\.$purpose == "email_verification")
                    .filter(\.$consumedAt == nil).all()
                let now = Date()
                for pendingToken in pendingTokens {
                    pendingToken.consumedAt = now
                    try await pendingToken.save(on: database)
                }

                return try await createOneTimeToken(
                    for: lockedUser,
                    purpose: "email_verification",
                    lifetime: 24 * 60 * 60,
                    on: database
                )
            }

            // If delivery fails, the committed token remains the sole active
            // token until a subsequent retry replaces it. A later concurrent
            // retry may invalidate this link, but no database lock is held
            // while the external provider is called.
            try await deliverAuthEmail(email, "Verify your email", "/verify-email", retryToken, request)
            return RegistrationResponse(userID: existingUserID, emailVerificationRequired: true)
        }

        let user = User()
        user.emailNormalized = email
        user.passwordHash = try request.password.hash(input.password)
        try await user.save(on: request.db)
        let token = try await createOneTimeToken(for: user, purpose: "email_verification", lifetime: 24 * 60 * 60, on: request.db)
        try await deliverAuthEmail(email, "Verify your email", "/verify-email", token, request)
        guard let userID = user.id else { throw Abort(.internalServerError) }
        return RegistrationResponse(userID: userID, emailVerificationRequired: true)
    }

    app.post("v1", "auth", "login") { request async throws -> AuthResponse in
        let input = try request.content.decode(CredentialsRequest.self)
        guard let email = normalizedEmail(input.email),
              let user = try await User.query(on: request.db)
                .filter(\.$emailNormalized == email).first(),
              let passwordHash = user.passwordHash,
              user.disabledAt == nil,
              user.emailVerifiedAt != nil,
              try request.password.verify(input.password, created: passwordHash)
        else {
            throw Abort(.unauthorized, reason: "Email or password is incorrect.")
        }
        return try await issueSession(for: user, on: request)
    }

    app.post("v1", "auth", "verification", "request") { request async throws -> MessageResponse in
        let input = try request.content.decode(EmailRequest.self)
        guard let email = normalizedEmail(input.email) else {
            return MessageResponse(message: "If the account exists and needs verification, an email will be sent.")
        }
        if let user = try await User.query(on: request.db)
            .filter(\.$emailNormalized == email).first(),
           user.emailVerifiedAt == nil,
           user.disabledAt == nil {
            let token = try await createOneTimeToken(for: user, purpose: "email_verification", lifetime: 24 * 60 * 60, on: request.db)
            try await sendAuthEmail(to: email, subject: "Verify your email", actionPath: "/verify-email", token: token, on: request)
        }
        return MessageResponse(message: "If the account exists and needs verification, an email will be sent.")
    }

    app.post("v1", "auth", "verify-email") { request async throws -> MessageResponse in
        let input = try request.content.decode(TokenRequest.self)
        let digest = tokenDigest(input.token)
        let verified = try await request.db.transaction { database -> Bool in
            guard let sql = database as? SQLDatabase else {
                throw Abort(.internalServerError, reason: "One-time token verification requires PostgreSQL.")
            }
            _ = try await sql.raw("SELECT id FROM one_time_auth_tokens WHERE token_hash = \(bind: digest) FOR UPDATE").all()
            guard let token = try await OneTimeAuthToken.query(on: database)
                .filter(\.$tokenHash == digest)
                .filter(\.$purpose == "email_verification").first(),
                  token.consumedAt == nil,
                  token.expiresAt > Date(),
                  let tokenID = token.id
            else { return false }

            let userID = token.userID
            // Serialize all verification links for this account. The first
            // successful link consumes every other outstanding verification link.
            _ = try await sql.raw("SELECT id FROM users WHERE id = \(bind: userID) FOR UPDATE").all()
            guard let currentToken = try await OneTimeAuthToken.find(tokenID, on: database),
                  currentToken.consumedAt == nil,
                  currentToken.expiresAt > Date(),
                  let user = try await User.find(userID, on: database),
                  user.disabledAt == nil
            else { return false }

            let now = Date()
            let pendingTokens = try await OneTimeAuthToken.query(on: database)
                .filter(\.$userID == userID)
                .filter(\.$purpose == "email_verification")
                .filter(\.$consumedAt == nil).all()
            for pendingToken in pendingTokens {
                pendingToken.consumedAt = now
                try await pendingToken.save(on: database)
            }
            user.emailVerifiedAt = now
            try await user.save(on: database)
            return true
        }
        guard verified else { throw Abort(.unprocessableEntity, reason: "Verification token is invalid, expired, or already used.") }
        return MessageResponse(message: "Email verified. You can now sign in.")
    }

    app.post("v1", "auth", "password", "forgot") { request async throws -> MessageResponse in
        let input = try request.content.decode(EmailRequest.self)
        if let email = normalizedEmail(input.email),
           let user = try await User.query(on: request.db)
                .filter(\.$emailNormalized == email).first(),
           user.disabledAt == nil {
            let token = try await createOneTimeToken(for: user, purpose: "password_reset", lifetime: 30 * 60, on: request.db)
            try await sendAuthEmail(to: email, subject: "Reset your password", actionPath: "/reset-password", token: token, on: request)
        }
        return MessageResponse(message: "If the account exists, password-reset instructions will be sent.")
    }

    app.post("v1", "auth", "password", "reset") { request async throws -> MessageResponse in
        let input = try request.content.decode(PasswordResetRequest.self)
        guard isStrongPassword(input.newPassword) else {
            throw Abort(.unprocessableEntity, reason: "Password must be 12–128 characters and include uppercase, lowercase, and a number.")
        }
        let digest = tokenDigest(input.token)
        let changed = try await request.db.transaction { database -> Bool in
            guard let sql = database as? SQLDatabase else {
                throw Abort(.internalServerError, reason: "Password reset requires PostgreSQL.")
            }
            _ = try await sql.raw("SELECT id FROM one_time_auth_tokens WHERE token_hash = \(bind: digest) FOR UPDATE").all()
            guard let token = try await OneTimeAuthToken.query(on: database)
                .filter(\.$tokenHash == digest)
                .filter(\.$purpose == "password_reset").first(),
                  token.consumedAt == nil,
                  token.expiresAt > Date(),
                  let user = try await User.find(token.userID, on: database),
                  user.disabledAt == nil,
                  let userID = user.id,
                  let tokenID = token.id
            else { return false }

            // Serialize resets for one account, then re-read the token so a
            // concurrent reset cannot reuse a second still-pending link.
            _ = try await sql.raw("SELECT id FROM users WHERE id = \(bind: userID) FOR UPDATE").all()
            guard let currentToken = try await OneTimeAuthToken.find(tokenID, on: database),
                  currentToken.consumedAt == nil,
                  currentToken.expiresAt > Date()
            else { return false }

            let now = Date()
            let resetTokens = try await OneTimeAuthToken.query(on: database)
                .filter(\.$userID == userID)
                .filter(\.$purpose == "password_reset")
                .filter(\.$consumedAt == nil).all()
            for resetToken in resetTokens {
                resetToken.consumedAt = now
                try await resetToken.save(on: database)
            }

            user.passwordHash = try request.password.hash(input.newPassword)
            try await user.save(on: database)
            let sessions = try await AuthSession.query(on: database)
                .filter(\.$userID == userID).all()
            for session in sessions {
                session.revokedAt = now
                try await session.save(on: database)
            }
            return true
        }
        guard changed else { throw Abort(.unprocessableEntity, reason: "Password-reset token is invalid, expired, or already used.") }
        return MessageResponse(message: "Password updated. Sign in again with your new password.")
    }

    app.post("v1", "auth", "microsoft", "msal", "challenge") { request async throws -> MicrosoftMSALChallengeResponse in
        guard let clientID = Environment.get("MICROSOFT_SPA_CLIENT_ID"), !clientID.isEmpty,
              let redirectURI = Environment.get("MICROSOFT_SPA_REDIRECT_URI"),
              let redirect = URL(string: redirectURI), redirect.scheme == "https",
              redirect.host != nil
        else { throw Abort(.serviceUnavailable, reason: "Microsoft SPA client ID and HTTPS redirect URI are not configured.") }
        guard redirect.user == nil, redirect.password == nil, redirect.query == nil, redirect.fragment == nil,
              let configuredOrigin = Environment.get("AUTH_WEB_ORIGIN"),
              let origin = URLComponents(string: configuredOrigin),
              origin.scheme == "https", origin.host?.lowercased() == redirect.host?.lowercased(),
              origin.port == redirect.port,
              origin.path.isEmpty || origin.path == "/"
        else { throw Abort(.internalServerError, reason: "Microsoft SPA redirect URI must belong to the configured AuthPlatform web origin.") }
        let apiTenant = Environment.get("MICROSOFT_TENANT_ID") ?? "organizations"
        guard apiTenant.range(of: #"^[A-Za-z0-9.-]+$"#, options: .regularExpression) != nil else {
            throw Abort(.internalServerError, reason: "MICROSOFT_TENANT_ID is invalid.")
        }

        // Expired browser transactions are no longer usable; prune them before
        // issuing another challenge so nonce material is not retained indefinitely.
        try await OIDCLoginTransaction.query(on: request.db)
            .filter(\.$expiresAt < Date())
            .delete()

        let state = secureToken()
        let nonce = secureToken()
        let transaction = OIDCLoginTransaction()
        transaction.provider = "microsoft-msal"
        transaction.stateHash = tokenDigest(state)
        transaction.browserSessionHash = tokenDigest(state)
        transaction.nonce = nonce
        transaction.codeVerifier = "msal-spa"
        transaction.redirectURI = redirectURI
        transaction.expiresAt = Date().addingTimeInterval(10 * 60)
        try await transaction.save(on: request.db)

        let response = MicrosoftMSALChallengeResponse(
            state: state,
            nonce: nonce,
            clientID: clientID,
            authority: "https://login.microsoftonline.com/\(apiTenant)",
            redirectURI: redirectURI
        )
        return response
    }

    app.post("v1", "auth", "microsoft", "msal", "exchange") { request async throws -> AuthResponse in
        let input = try request.content.decode(MicrosoftMSALExchangeRequest.self)
        guard input.idToken.count <= 20000, input.state.count >= 32
        else { throw Abort(.unauthorized, reason: "Microsoft browser state or identity token is invalid.") }
        let stateHash = tokenDigest(input.state)
        let transaction = try await request.db.transaction { database -> OIDCTransactionSnapshot? in
            guard let sql = database as? SQLDatabase else { throw Abort(.internalServerError, reason: "Microsoft login requires PostgreSQL.") }
            _ = try await sql.raw("SELECT id FROM oidc_login_transactions WHERE state_hash = \(bind: stateHash) FOR UPDATE").all()
            guard let stored = try await OIDCLoginTransaction.query(on: database)
                .filter(\.$stateHash == stateHash).filter(\.$provider == "microsoft-msal").first(),
                stored.consumedAt == nil, stored.expiresAt > Date(),
                stored.browserSessionHash == tokenDigest(input.state)
            else { return nil }
            stored.consumedAt = Date()
            try await stored.save(on: database)
            return OIDCTransactionSnapshot(provider: "microsoft", nonce: stored.nonce, codeVerifier: "", redirectURI: stored.redirectURI)
        }
        guard let transaction else { throw Abort(.unauthorized, reason: "Microsoft state expired, was reused, or belongs to another browser.") }
        guard let clientID = Environment.get("MICROSOFT_SPA_CLIENT_ID"),
              let redirectURI = Environment.get("MICROSOFT_SPA_REDIRECT_URI"),
              transaction.redirectURI == redirectURI
        else { throw Abort(.unauthorized, reason: "Microsoft SPA configuration changed during sign-in.") }
        let tenant = Environment.get("MICROSOFT_TENANT_ID") ?? "organizations"
        let config = OIDCClientConfiguration(provider: "microsoft", clientID: clientID, clientSecret: nil,
            tokenEndpointAuthMethod: "none", redirectURI: redirectURI,
            discoveryURL: "https://login.microsoftonline.com/\(tenant)/v2.0/.well-known/openid-configuration")
        let discovery = try await loadOIDCDiscovery(config, on: request)
        let identity = try await verifyOIDCIdentity(provider: "microsoft", idToken: input.idToken,
            nonce: transaction.nonce, clientID: clientID, discovery: discovery, on: request)
        guard let email = normalizedEmail(identity.email) else { throw Abort(.unauthorized, reason: "Microsoft did not provide a usable account identifier.") }
        let user: User
        if let linked = try await OAuthAccount.query(on: request.db)
            .filter(\.$issuer == identity.issuer).filter(\.$subject == identity.subject).first(),
           let linkedUser = try await User.find(linked.userID, on: request.db) {
            guard linkedUser.disabledAt == nil else { throw Abort(.forbidden, reason: "This account is disabled.") }
            user = linkedUser
        } else {
            if try await User.query(on: request.db).filter(\.$emailNormalized == email).first() != nil {
                throw Abort(.conflict, reason: "An account already uses this email. Sign in to that account before linking Microsoft.")
            }
            let created = User()
            created.emailNormalized = email
            created.emailVerifiedAt = nil
            try await created.save(on: request.db)
            guard let userID = created.id else { throw Abort(.internalServerError) }
            let account = OAuthAccount()
            account.userID = userID; account.provider = "microsoft"; account.issuer = identity.issuer; account.subject = identity.subject
            try await account.save(on: request.db)
            user = created
        }
        let auth = try await issueSession(for: user, on: request)
        return auth
    }

    app.get("v1", "oidc", ":provider", "start") { request async throws -> Response in
        let provider = try request.parameters.require("provider").lowercased()
        let configuration = try oidcClientConfiguration(for: provider)
        let discovery = try await loadOIDCDiscovery(configuration, on: request)

        try await OIDCLoginTransaction.query(on: request.db)
            .filter(\.$expiresAt < Date())
            .delete()

        let state = secureToken()
        let nonce = secureToken()
        let verifier = secureToken()
        let browserSession = secureToken()
        let challenge = Data(SHA256.hash(data: Data(verifier.utf8))).base64URLEncodedString().asString()

        let transaction = OIDCLoginTransaction()
        transaction.provider = provider
        transaction.stateHash = tokenDigest(state)
        transaction.browserSessionHash = tokenDigest(browserSession)
        transaction.nonce = nonce
        transaction.codeVerifier = verifier
        transaction.redirectURI = configuration.redirectURI
        transaction.expiresAt = Date().addingTimeInterval(10 * 60)
        try await transaction.save(on: request.db)

        var authorization = URLComponents(string: discovery.authorizationEndpoint)
        authorization?.queryItems = [
            URLQueryItem(name: "client_id", value: configuration.clientID),
            URLQueryItem(name: "redirect_uri", value: configuration.redirectURI),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "scope", value: "openid profile email"),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "nonce", value: nonce),
            URLQueryItem(name: "code_challenge", value: challenge),
            URLQueryItem(name: "code_challenge_method", value: "S256")
        ]
        // Account selection is a UX hint only; tenant Conditional Access policies enforce MFA.
        if provider == "microsoft" {
            authorization?.queryItems?.append(URLQueryItem(name: "prompt", value: "select_account"))
        }
        guard let destination = authorization?.url?.absoluteString else {
            throw Abort(.internalServerError, reason: "Unable to construct the identity provider authorization URL.")
        }

        let response = Response(status: .seeOther)
        response.headers.add(name: "Location", value: destination)
        response.headers.add(
            name: "Set-Cookie",
            value: "__Host-oidc-session=\(browserSession); Path=/; Secure; HttpOnly; SameSite=Lax; Max-Age=600"
        )
        return response
    }

    app.get("v1", "oidc", ":provider", "callback") { request async throws -> Response in
        let provider = try request.parameters.require("provider").lowercased()
        let code = try request.query.get(String.self, at: "code")
        let state = try request.query.get(String.self, at: "state")
        guard let browserSession = cookieValue(named: "__Host-oidc-session", from: request) else {
            throw Abort(.unauthorized, reason: "OIDC browser session is missing.")
        }

        let stateHash = tokenDigest(state)
        let transaction = try await request.db.transaction { database -> OIDCTransactionSnapshot? in
            guard let sql = database as? SQLDatabase else {
                throw Abort(.internalServerError, reason: "OIDC transactions require PostgreSQL.")
            }
            _ = try await sql.raw("SELECT id FROM oidc_login_transactions WHERE state_hash = \(bind: stateHash) FOR UPDATE").all()
            guard let stored = try await OIDCLoginTransaction.query(on: database)
                .filter(\.$stateHash == stateHash)
                .filter(\.$provider == provider).first(),
                  stored.consumedAt == nil,
                  stored.expiresAt > Date(),
                  stored.browserSessionHash == tokenDigest(browserSession)
            else { return nil }

            stored.consumedAt = Date()
            try await stored.save(on: database)
            return OIDCTransactionSnapshot(
                provider: stored.provider,
                nonce: stored.nonce,
                codeVerifier: stored.codeVerifier,
                redirectURI: stored.redirectURI
            )
        }

        guard let transaction else {
            throw Abort(.unauthorized, reason: "OIDC state is invalid, expired, reused, or bound to another browser session.")
        }

        let configuration = try oidcClientConfiguration(for: provider)
        guard configuration.redirectURI == transaction.redirectURI else {
            throw Abort(.unauthorized, reason: "OIDC redirect URI no longer matches the stored transaction.")
        }
        let discovery = try await loadOIDCDiscovery(configuration, on: request)
        let idToken = try await exchangeOIDCCode(
            code,
            configuration: configuration,
            discovery: discovery,
            codeVerifier: transaction.codeVerifier,
            on: request
        )
        let identity = try await verifyOIDCIdentity(
            provider: provider,
            idToken: idToken,
            nonce: transaction.nonce,
            clientID: configuration.clientID,
            discovery: discovery,
            on: request
        )

        guard let email = normalizedEmail(identity.email) else {
            throw Abort(.unauthorized, reason: "The identity provider did not return a usable email address.")
        }

        let user: User
        if let linkedAccount = try await OAuthAccount.query(on: request.db)
            .filter(\.$issuer == identity.issuer)
            .filter(\.$subject == identity.subject).first(),
           let linkedUser = try await User.find(linkedAccount.userID, on: request.db) {
            guard linkedUser.disabledAt == nil else {
                throw Abort(.forbidden, reason: "This account is disabled.")
            }
            user = linkedUser
        } else {
            if try await User.query(on: request.db)
                .filter(\.$emailNormalized == email).first() != nil {
                throw Abort(.conflict, reason: "An account already uses this email. Sign in to that account before linking another identity provider.")
            }
            let newUser = User()
            newUser.emailNormalized = email
            newUser.emailVerifiedAt = identity.emailVerified ? Date() : nil
            try await newUser.save(on: request.db)
            guard let newUserID = newUser.id else { throw Abort(.internalServerError) }

            let account = OAuthAccount()
            account.userID = newUserID
            account.provider = provider
            account.issuer = identity.issuer
            account.subject = identity.subject
            try await account.save(on: request.db)
            user = newUser
        }

        let auth = try await issueSession(for: user, on: request)
        let response: Response
        if Environment.get("AUTH_WEB_APP_URL") != nil {
            response = try oidcBrowserCompletionResponse(auth: auth)
        } else {
            response = Response(status: .ok)
            try response.content.encode(auth)
        }
        response.headers.add(
            name: "Set-Cookie",
            value: "__Host-oidc-session=; Path=/; Secure; HttpOnly; SameSite=Lax; Max-Age=0"
        )
        return response
    }



    app.post("v1", "devices", "binding", "passkey", "options") { request async throws -> PasskeyAuthenticationOptionsResponse in
        let session = try await authenticatedSession(for: request)
        guard let sessionID = session.id,
              let user = try await User.find(session.userID, on: request.db),
              user.disabledAt == nil,
              user.emailVerifiedAt != nil
        else { throw Abort(.unauthorized, reason: "A verified account session is required.") }

        let storedCredentials = try await PasskeyCredential.query(on: request.db)
            .filter(\.$userID == session.userID).all()
        let descriptors = storedCredentials.compactMap { item -> PublicKeyCredentialDescriptor? in
            guard let bytes = decodeBase64URL(item.credentialID) else { return nil }
            return PublicKeyCredentialDescriptor(id: bytes)
        }
        guard !descriptors.isEmpty else {
            throw Abort(.forbidden, reason: "Register a passkey before binding this device.")
        }

        let options = try webAuthnManager().beginAuthentication(
            allowCredentials: descriptors,
            userVerification: .required
        )
        let challenge = PasskeyChallenge()
        challenge.userID = session.userID
        challenge.sessionID = sessionID
        challenge.ceremony = "device_binding"
        challenge.challenge = Data(options.challenge).base64URLEncodedString().asString()
        challenge.expiresAt = Date().addingTimeInterval(5 * 60)
        try await challenge.save(on: request.db)
        guard let challengeID = challenge.id else { throw Abort(.internalServerError) }
        return PasskeyAuthenticationOptionsResponse(challengeID: challengeID, publicKey: options)
    }

    app.post("v1", "devices", "binding", "passkey", "verify") { request async throws -> MessageResponse in
        let input = try request.content.decode(PasskeyAuthenticationFinishRequest.self)
        let session = try await authenticatedSession(for: request)
        guard let sessionID = session.id else { throw Abort(.internalServerError) }
        let manager = try webAuthnManager()
        let verified = try await request.db.transaction { database -> Bool in
            guard let sql = database as? SQLDatabase else {
                throw Abort(.internalServerError, reason: "Passkey step-up requires PostgreSQL.")
            }
            _ = try await sql.raw("SELECT id FROM passkey_challenges WHERE id = \(bind: input.challengeID) FOR UPDATE").all()
            guard let challenge = try await PasskeyChallenge.find(input.challengeID, on: database),
                  challenge.ceremony == "device_binding",
                  challenge.userID == session.userID,
                  challenge.sessionID == sessionID,
                  challenge.consumedAt == nil,
                  challenge.expiresAt > Date(),
                  let challengeBytes = decodeBase64URL(challenge.challenge),
                  let stored = try await PasskeyCredential.query(on: database)
                    .filter(\.$credentialID == input.credential.id.asString()).first(),
                  stored.userID == session.userID,
                  stored.signatureCounter >= 0,
                  stored.signatureCounter <= Int(UInt32.max),
                  let publicKey = decodeBase64URL(stored.publicKey),
                  let user = try await User.find(session.userID, on: database),
                  user.disabledAt == nil,
                  user.emailVerifiedAt != nil
            else { return false }

            let assertion = try manager.finishAuthentication(
                credential: input.credential,
                expectedChallenge: challengeBytes,
                credentialPublicKey: publicKey,
                credentialCurrentSignCount: UInt32(max(0, stored.signatureCounter)),
                requireUserVerification: true
            )
            let now = Date()
            stored.signatureCounter = Int(assertion.newSignCount)
            stored.backupState = assertion.credentialBackedUp
            stored.lastUsedAt = now
            try await stored.save(on: database)
            challenge.consumedAt = now
            try await challenge.save(on: database)
            session.strongAuthAt = now
            try await session.save(on: database)

            let event = AuditEvent()
            event.actorUserID = session.userID
            event.eventType = "security.device.passkey_step_up"
            event.occurredAt = now
            try await event.save(on: database)
            return true
        }
        guard verified else {
            throw Abort(.unauthorized, reason: "Passkey step-up failed or its challenge expired.")
        }
        return MessageResponse(message: "Passkey verified. Device enrollment is authorized for five minutes.")
    }

    app.post("v1", "devices", "binding", "challenge") { request async throws -> DeviceBindingChallengeResponse in
        let session = try await authenticatedSession(for: request)
        guard let authenticatedAt = session.strongAuthAt,
              authenticatedAt >= Date().addingTimeInterval(-5 * 60)
        else {
            throw Abort(.forbidden, reason: "Sign in again before enrolling a trusted device. Device enrollment requires recent authentication.")
        }
        try await DeviceBindingChallenge.query(on: request.db)
            .filter(\.$expiresAt < Date())
            .delete()
        let rawChallenge = secureToken()
        let challenge = DeviceBindingChallenge()
        challenge.userID = session.userID
        guard let sessionID = session.id else { throw Abort(.internalServerError) }
        challenge.sessionID = sessionID
        challenge.challengeHash = tokenDigest(rawChallenge)
        challenge.expiresAt = Date().addingTimeInterval(5 * 60)
        try await challenge.save(on: request.db)
        guard let challengeID = challenge.id else { throw Abort(.internalServerError) }
        return DeviceBindingChallengeResponse(challengeID: challengeID, challenge: rawChallenge)
    }

    app.post("v1", "devices", "binding", "verify") { request async throws -> DeviceBindingResponse in
        let input = try request.content.decode(DeviceBindingVerifyRequest.self)
        let session = try await authenticatedSession(for: request)
        guard let sessionID = session.id,
              (16...80).contains(input.deviceID.count),
              input.deviceID.range(of: "^[A-Za-z0-9_-]+$", options: .regularExpression) != nil,
              !input.deviceName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              input.deviceName.count <= 80,
              let publicKeyBytes = decodeBase64URL(input.publicKey),
              let signatureBytes = decodeBase64URL(input.signature),
              let publicKey = try? P256.Signing.PublicKey(rawRepresentation: Data(publicKeyBytes)),
              let signature = try? P256.Signing.ECDSASignature(rawRepresentation: Data(signatureBytes)),
              publicKey.isValidSignature(signature, for: Data(input.challenge.utf8))
        else {
            throw Abort(.badRequest, reason: "Device binding data or cryptographic proof is invalid.")
        }

        let result = try await request.db.transaction { database -> DeviceBinding in
            guard let sql = database as? SQLDatabase else {
                throw Abort(.internalServerError, reason: "Atomic device binding requires PostgreSQL.")
            }
            _ = try await sql.raw("SELECT id FROM device_binding_challenges WHERE id = \(bind: input.challengeID) FOR UPDATE").all()
            guard let challenge = try await DeviceBindingChallenge.find(input.challengeID, on: database),
                  challenge.userID == session.userID,
                  challenge.sessionID == sessionID,
                  challenge.challengeHash == tokenDigest(input.challenge),
                  challenge.consumedAt == nil,
                  challenge.expiresAt > Date()
            else { throw Abort(.unprocessableEntity, reason: "Device challenge is invalid, expired, or already used.") }

            challenge.consumedAt = Date()
            try await challenge.save(on: database)

            if let existing = try await DeviceBinding.query(on: database)
                .filter(\.$userID == session.userID)
                .filter(\.$deviceID == input.deviceID).first() {
                if existing.revokedAt == nil {
                    guard existing.publicKey == input.publicKey else {
                        throw Abort(.conflict, reason: "This device ID is already bound to a different cryptographic key.")
                    }
                } else {
                    existing.deviceName = input.deviceName.trimmingCharacters(in: .whitespacesAndNewlines)
                    existing.publicKey = input.publicKey
                    existing.keyAlgorithm = "P-256 ECDSA/SHA-256"
                    existing.revokedAt = nil
                }
                existing.lastUsedAt = Date()
                try await existing.save(on: database)
                session.deviceBindingID = existing.id
                session.strongAuthAt = nil
                try await session.save(on: database)
                let event = AuditEvent()
                event.actorUserID = session.userID
                event.eventType = "security.device.bind"
                event.occurredAt = Date()
                event.requestMetadata = "device_id=" + input.deviceID
                try await event.save(on: database)
                return existing
            }

            let binding = DeviceBinding()
            binding.userID = session.userID
            binding.deviceID = input.deviceID
            binding.deviceName = input.deviceName.trimmingCharacters(in: .whitespacesAndNewlines)
            binding.publicKey = input.publicKey
            binding.keyAlgorithm = "P-256 ECDSA/SHA-256"
            binding.lastUsedAt = Date()
            try await binding.save(on: database)
            session.deviceBindingID = binding.id
            session.strongAuthAt = nil
            try await session.save(on: database)
            let event = AuditEvent()
            event.actorUserID = session.userID
            event.eventType = "security.device.bind"
            event.occurredAt = Date()
            event.requestMetadata = "device_id=" + input.deviceID
            try await event.save(on: database)
            return binding
        }
        guard let id = result.id else { throw Abort(.internalServerError) }
        return DeviceBindingResponse(id: id, deviceID: result.deviceID, deviceName: result.deviceName,
            keyAlgorithm: result.keyAlgorithm, createdAt: result.createdAt, lastUsedAt: result.lastUsedAt)
    }

    app.get("v1", "devices") { request async throws -> [DeviceBindingResponse] in
        let user = try await authenticatedUser(for: request)
        guard let userID = user.id else { throw Abort(.internalServerError) }
        let bindings = try await DeviceBinding.query(on: request.db)
            .filter(\.$userID == userID)
            .filter(\.$revokedAt == nil)
            .sort(\.$createdAt, .descending)
            .all()
        return bindings.compactMap { binding in
            guard let id = binding.id else { return nil }
            return DeviceBindingResponse(id: id, deviceID: binding.deviceID, deviceName: binding.deviceName,
                keyAlgorithm: binding.keyAlgorithm, createdAt: binding.createdAt, lastUsedAt: binding.lastUsedAt)
        }
    }

    app.delete("v1", "devices", ":bindingID") { request async throws -> HTTPStatus in
        let user = try await authenticatedUser(for: request)
        guard let userID = user.id,
              let bindingID = request.parameters.get("bindingID").flatMap(UUID.init(uuidString:)),
              let binding = try await DeviceBinding.find(bindingID, on: request.db),
              binding.userID == userID,
              binding.revokedAt == nil
        else { throw Abort(.notFound, reason: "Device binding was not found.") }
        let now = Date()
        binding.revokedAt = now
        try await binding.save(on: request.db)
        let event = AuditEvent()
        event.actorUserID = userID
        event.eventType = "security.device.revoke"
        event.occurredAt = now
        event.requestMetadata = "device_id=" + binding.deviceID
        try await event.save(on: request.db)
        let sessions = try await AuthSession.query(on: request.db)
            .filter(\.$deviceBindingID == bindingID)
            .filter(\.$revokedAt == nil)
            .all()
        for session in sessions {
            session.revokedAt = now
            try await session.save(on: request.db)
            if let sessionID = session.id {
                let records = try await RefreshTokenRecord.query(on: request.db)
                    .filter(\.$sessionID == sessionID)
                    .filter(\.$revokedAt == nil)
                    .all()
                for record in records { record.revokedAt = now; try await record.save(on: request.db) }
            }
        }
        return .noContent
    }

    app.post("v1", "passkeys", "registration", "options") { request async throws -> PasskeyRegistrationOptionsResponse in
        let user = try await authenticatedUser(for: request)
        guard let userID = user.id else { throw Abort(.internalServerError) }
        let manager = try webAuthnManager()
        let options = manager.beginRegistration(
            user: PublicKeyCredentialUserEntity(
                id: opaqueWebAuthnUserID(userID),
                name: user.emailNormalized,
                displayName: user.emailNormalized
            )
        )
        let challenge = PasskeyChallenge()
        challenge.userID = userID
        challenge.ceremony = "registration"
        challenge.challenge = Data(options.challenge).base64URLEncodedString().asString()
        challenge.expiresAt = Date().addingTimeInterval(5 * 60)
        try await challenge.save(on: request.db)
        guard let challengeID = challenge.id else { throw Abort(.internalServerError) }
        return PasskeyRegistrationOptionsResponse(challengeID: challengeID, publicKey: options)
    }

    app.post("v1", "passkeys", "registration", "verify") { request async throws -> MessageResponse in
        let user = try await authenticatedUser(for: request)
        guard let userID = user.id else { throw Abort(.internalServerError) }
        let input = try request.content.decode(PasskeyRegistrationFinishRequest.self)
        let manager = try webAuthnManager()

        let registered = try await request.db.transaction { database -> Bool in
            guard let sql = database as? SQLDatabase else {
                throw Abort(.internalServerError, reason: "Passkey registration requires PostgreSQL.")
            }
            _ = try await sql.raw("SELECT id FROM passkey_challenges WHERE id = \(bind: input.challengeID) FOR UPDATE").all()
            guard let challenge = try await PasskeyChallenge.find(input.challengeID, on: database),
                  challenge.userID == userID,
                  challenge.ceremony == "registration",
                  challenge.consumedAt == nil,
                  challenge.expiresAt > Date(),
                  let challengeBytes = decodeBase64URL(challenge.challenge)
            else { return false }

            let credential = try await manager.finishRegistration(
                challenge: challengeBytes,
                credentialCreationData: input.credential,
                requireUserVerification: true,
                confirmCredentialIDNotRegisteredYet: { credentialID in
                    try await PasskeyCredential.query(on: database)
                        .filter(\.$credentialID == credentialID).first() == nil
                }
            )

            let stored = PasskeyCredential()
            stored.userID = userID
            stored.credentialID = credential.id
                .replacing("+", with: "-")
                .replacing("/", with: "_")
                .replacing("=", with: "")
            stored.publicKey = Data(credential.publicKey).base64URLEncodedString().asString()
            stored.signatureCounter = Int(credential.signCount)
            stored.aaguid = credential.aaguid.map { String(describing: $0) }
            stored.transports = ""
            stored.backupEligible = credential.backupEligible
            stored.backupState = credential.isBackedUp
            try await stored.save(on: database)

            challenge.consumedAt = Date()
            try await challenge.save(on: database)
            return true
        }

        guard registered else {
            throw Abort(.unprocessableEntity, reason: "Passkey registration challenge is invalid, expired, or already used.")
        }
        return MessageResponse(message: "Passkey registered.")
    }

    app.post("v1", "passkeys", "authentication", "options") { request async throws -> PasskeyAuthenticationOptionsResponse in
        let input = try request.content.decode(PasskeyAuthenticationOptionsRequest.self)
        guard let email = normalizedEmail(input.email),
              let user = try await User.query(on: request.db)
                .filter(\.$emailNormalized == email).first(),
              user.disabledAt == nil,
              user.emailVerifiedAt != nil,
              let userID = user.id
        else { throw Abort(.unauthorized, reason: "Passkey sign-in could not be started.") }

        let storedCredentials = try await PasskeyCredential.query(on: request.db)
            .filter(\.$userID == userID).all()
        let descriptors = storedCredentials.compactMap { item -> PublicKeyCredentialDescriptor? in
            guard let bytes = decodeBase64URL(item.credentialID) else { return nil }
            return PublicKeyCredentialDescriptor(id: bytes)
        }
        guard !descriptors.isEmpty else { throw Abort(.unauthorized, reason: "No passkeys are registered for this account.") }

        let options = try webAuthnManager().beginAuthentication(
            allowCredentials: descriptors,
            userVerification: .required
        )
        let challenge = PasskeyChallenge()
        challenge.userID = userID
        challenge.ceremony = "authentication"
        challenge.challenge = Data(options.challenge).base64URLEncodedString().asString()
        challenge.expiresAt = Date().addingTimeInterval(5 * 60)
        try await challenge.save(on: request.db)
        guard let challengeID = challenge.id else { throw Abort(.internalServerError) }
        return PasskeyAuthenticationOptionsResponse(challengeID: challengeID, publicKey: options)
    }

    app.post("v1", "passkeys", "authentication", "verify") { request async throws -> AuthResponse in
        let input = try request.content.decode(PasskeyAuthenticationFinishRequest.self)
        let manager = try webAuthnManager()
        let userID = try await request.db.transaction { database -> UUID? in
            guard let sql = database as? SQLDatabase else {
                throw Abort(.internalServerError, reason: "Passkey authentication requires PostgreSQL.")
            }
            _ = try await sql.raw("SELECT id FROM passkey_challenges WHERE id = \(bind: input.challengeID) FOR UPDATE").all()
            guard let challenge = try await PasskeyChallenge.find(input.challengeID, on: database),
                  challenge.ceremony == "authentication",
                  challenge.consumedAt == nil,
                  challenge.expiresAt > Date(),
                  let challengeBytes = decodeBase64URL(challenge.challenge),
                  let stored = try await PasskeyCredential.query(on: database)
                    .filter(\.$credentialID == input.credential.id.asString()).first(),
                  stored.userID == challenge.userID,
                  stored.signatureCounter >= 0,
                  stored.signatureCounter <= Int(UInt32.max),
                  let publicKey = decodeBase64URL(stored.publicKey),
                  let user = try await User.find(stored.userID, on: database),
                  user.disabledAt == nil,
                  user.emailVerifiedAt != nil,
                  let verifiedUserID = user.id
            else { return nil }

            let verified = try manager.finishAuthentication(
                credential: input.credential,
                expectedChallenge: challengeBytes,
                credentialPublicKey: publicKey,
                credentialCurrentSignCount: UInt32(max(0, stored.signatureCounter)),
                requireUserVerification: true
            )
            stored.signatureCounter = Int(verified.newSignCount)
            stored.backupState = verified.credentialBackedUp
            stored.lastUsedAt = Date()
            try await stored.save(on: database)
            challenge.consumedAt = Date()
            try await challenge.save(on: database)
            return verifiedUserID
        }

        guard let userID,
              let user = try await User.find(userID, on: request.db)
        else { throw Abort(.unauthorized, reason: "Passkey assertion is invalid, expired, or already used.") }
        return try await issueSession(for: user, on: request)
    }

    app.post("v1", "auth", "refresh") { request async throws -> AuthResponse in
        let input = try request.content.decode(RefreshRequest.self)
        let digest = tokenDigest(input.refreshToken)
        if let presented = try await RefreshTokenRecord.query(on: request.db)
            .filter(\.$tokenHash == digest).first(),
           let presentedSession = try await AuthSession.find(presented.sessionID, on: request.db),
           presentedSession.deviceBindingID != nil {
            try await verifyDeviceProof(for: presentedSession, from: request, on: request.db)
        }

        // Lock the presented token row inside the transaction. A concurrent
        // request waits here, then observes consumed_at and triggers reuse defense.
        let rotated: AuthResponse? = try await request.db.transaction { database in
            guard let sql = database as? SQLDatabase else {
                throw Abort(.internalServerError, reason: "Atomic refresh requires PostgreSQL.")
            }
            _ = try await sql.raw("""
                SELECT id FROM refresh_token_records
                WHERE token_hash = \(bind: digest)
                FOR UPDATE
                """).all()

            guard let record = try await RefreshTokenRecord.query(on: database)
                .filter(\.$tokenHash == digest).first(),
                  let session = try await AuthSession.find(record.sessionID, on: database)
            else {
                throw Abort(.unauthorized, reason: "Refresh token is invalid.")
            }

            if record.consumedAt != nil {
                let familySessions = try await AuthSession.query(on: database)
                    .filter(\.$familyID == record.familyID).all()
                for familySession in familySessions {
                    familySession.revokedAt = Date()
                    try await familySession.save(on: database)
                }
                // Return nil so revocations commit; throwing here would roll back.
                return nil
            }

            guard record.revokedAt == nil,
                  record.expiresAt > Date(),
                  session.revokedAt == nil,
                  session.expiresAt > Date(),
                  let user = try await User.find(session.userID, on: database),
                  user.disabledAt == nil
            else {
                throw Abort(.unauthorized, reason: "Refresh token is expired or revoked.")
            }

            let now = Date()
            record.consumedAt = now
            try await record.save(on: database)

            let accessToken = secureToken()
            let refreshToken = secureToken()
            let accessExpiry = now.addingTimeInterval(15 * 60)
            let refreshExpiry = now.addingTimeInterval(30 * 24 * 60 * 60)
            session.accessTokenHash = tokenDigest(accessToken)
            session.accessExpiresAt = accessExpiry
            session.refreshTokenHash = tokenDigest(refreshToken)
            session.expiresAt = refreshExpiry
            session.rotatedAt = now
            try await session.save(on: database)

            guard let sessionID = session.id, let userID = user.id else {
                throw Abort(.internalServerError)
            }
            let nextRecord = RefreshTokenRecord()
            nextRecord.sessionID = sessionID
            nextRecord.familyID = session.familyID
            nextRecord.tokenHash = tokenDigest(refreshToken)
            nextRecord.expiresAt = refreshExpiry
            try await nextRecord.save(on: database)

            return AuthResponse(
                userID: userID,
                accessToken: accessToken,
                refreshToken: refreshToken,
                tokenType: "Bearer",
                accessTokenExpiresIn: 900,
                emailVerified: user.emailVerifiedAt != nil
            )
        }

        guard let rotated else {
            throw Abort(.unauthorized, reason: "Refresh-token reuse detected; this session family was revoked.")
        }
        return rotated
    }

    app.post("v1", "auth", "logout") { request async throws -> HTTPStatus in
        let input = try request.content.decode(RefreshRequest.self)
        let digest = tokenDigest(input.refreshToken)
        try await request.db.transaction { database in
            guard let sql = database as? SQLDatabase else {
                throw Abort(.internalServerError, reason: "Atomic session revocation requires PostgreSQL.")
            }
            _ = try await sql.raw("""
                SELECT id FROM refresh_token_records
                WHERE token_hash = \(bind: digest)
                FOR UPDATE
                """).all()

            guard let record = try await RefreshTokenRecord.query(on: database)
                .filter(\.$tokenHash == digest).first(),
                  let session = try await AuthSession.find(record.sessionID, on: database)
            else { return }

            let now = Date()
            record.revokedAt = now
            try await record.save(on: database)
            session.revokedAt = now
            try await session.save(on: database)
        }
        return .noContent
    }

    app.get("v1", "users", "me") { request async throws -> UserProfileResponse in
        let user = try await authenticatedUser(for: request)
        guard let userID = user.id else { throw Abort(.internalServerError) }
        return UserProfileResponse(
            userID: userID,
            email: user.emailNormalized,
            emailVerified: user.emailVerifiedAt != nil
        )
    }
    app.post("v1", "auth", "workos", "exchange") { request async throws -> AuthResponse in
        guard let workOSToken = bearerToken(from: request) else {
            throw Abort(.unauthorized, reason: "A WorkOS access token is required.")
        }
        let identity = try await verifyWorkOSAccessToken(workOSToken, on: request)

        // A transaction-scoped advisory lock serializes simultaneous first logins
        // for this external subject. The unique (issuer, subject) constraint remains
        // the final integrity guard in PostgreSQL.
        let user = try await request.db.transaction { database -> User in
            guard let sql = database as? SQLDatabase else {
                throw Abort(.internalServerError, reason: "WorkOS identity mapping requires PostgreSQL.")
            }
            let lockKey = "workos:\(identity.issuer):\(identity.subject)"
            _ = try await sql.raw("SELECT pg_advisory_xact_lock(hashtext(\(bind: lockKey)))").all()

            if let account = try await OAuthAccount.query(on: database)
                .filter(\.$provider == "workos")
                .filter(\.$issuer == identity.issuer)
                .filter(\.$subject == identity.subject)
                .first(),
               let existing = try await User.find(account.userID, on: database),
               existing.disabledAt == nil,
               existing.emailVerifiedAt != nil {
                return existing
            }

            // Never silently link a WorkOS identity to a local account by email.
            // The user must complete an authenticated, explicit account-link flow.
            if try await User.query(on: database)
                .filter(\.$emailNormalized == identity.email).first() != nil {
                throw Abort(.conflict, reason: "An account already uses this email. Sign in to that account and explicitly link WorkOS first.")
            }

            let created = User()
            created.emailNormalized = identity.email
            created.emailVerifiedAt = Date()
            try await created.save(on: database)
            guard let createdID = created.id else { throw Abort(.internalServerError) }

            let account = OAuthAccount()
            account.userID = createdID
            account.provider = "workos"
            account.issuer = identity.issuer
            account.subject = identity.subject
            try await account.save(on: database)
            return created
        }

        guard let userID = user.id else { throw Abort(.internalServerError) }
        let event = AuditEvent()
        event.actorUserID = userID
        event.eventType = "auth.workos.login"
        event.occurredAt = Date()
        try await event.save(on: request.db)

        // WorkOS tokens are never returned to the iOS app as AuthPlatform tokens.
        // This issues the project's own short-lived access + rotating refresh session.
        return try await issueSession(for: user, on: request)
    }

    app.post("v1", "auth", "workos", "link") { request async throws -> HTTPStatus in
        let localUser = try await authenticatedUser(for: request)
        guard let header = request.headers.first(name: "X-WorkOS-Authorization"),
              header.lowercased().hasPrefix("bearer "),
              !header.dropFirst(7).trimmingCharacters(in: .whitespaces).isEmpty
        else {
            throw Abort(.unauthorized, reason: "A WorkOS bearer token is required to link this identity.")
        }
        let workOSToken = String(header.dropFirst(7)).trimmingCharacters(in: .whitespaces)
        let identity = try await verifyWorkOSAccessToken(workOSToken, on: request)
        guard let localUserID = localUser.id else { throw Abort(.internalServerError) }

        try await request.db.transaction { database in
            guard let sql = database as? SQLDatabase else {
                throw Abort(.internalServerError, reason: "WorkOS identity linking requires PostgreSQL.")
            }
            let lockKey = "workos:\(identity.issuer):\(identity.subject)"
            _ = try await sql.raw("SELECT pg_advisory_xact_lock(hashtext(\(bind: lockKey)))").all()

            if let existing = try await OAuthAccount.query(on: database)
                .filter(\.$provider == "workos")
                .filter(\.$issuer == identity.issuer)
                .filter(\.$subject == identity.subject)
                .first() {
                guard existing.userID == localUserID else {
                    throw Abort(.conflict, reason: "This WorkOS identity is already linked to another account.")
                }
                return
            }

            let account = OAuthAccount()
            account.userID = localUserID
            account.provider = "workos"
            account.issuer = identity.issuer
            account.subject = identity.subject
            try await account.save(on: database)
        }

        let event = AuditEvent()
        event.actorUserID = localUserID
        event.eventType = "auth.workos.link"
        event.occurredAt = Date()
        try await event.save(on: request.db)
        return .noContent
    }

    // Backward-compatible v1 reads remain available. Versioned writes and
    // paginated synchronization are exposed under v2 so older clients never
    // misinterpret the new page response or silently bypass item concurrency.
    app.get("v1", "vault", "items") { request async throws -> [EncryptedVaultItemResponse] in
        let user = try await authenticatedUser(for: request)
        guard let userID = user.id else { throw Abort(.internalServerError) }
        let items = try await EncryptedVaultItem.query(on: request.db)
            .filter(\.$userID == userID)
            .sort(\.$createdAt, .ascending)
            .sort(\.$id, .ascending)
            .all()
        return items.map(EncryptedVaultItemResponse.init)
    }

    app.get("v1", "vault", "items", ":clientItemID") { request async throws -> EncryptedVaultItemResponse in
        let user = try await authenticatedUser(for: request)
        guard let userID = user.id,
              let clientItemID = request.parameters.get("clientItemID", as: UUID.self),
              let item = try await EncryptedVaultItem.query(on: request.db)
                .filter(\.$userID == userID)
                .filter(\.$clientItemID == clientItemID)
                .first()
        else { throw Abort(.notFound, reason: "Vault item was not found.") }
        return EncryptedVaultItemResponse(item)
    }

    app.post("v1", "vault", "items") { _ async throws -> HTTPStatus in
        throw Abort(.upgradeRequired, reason: "Vault writes require the versioned v2 API. Update the AuthPlatform client.")
    }

    app.delete("v1", "vault", "items", ":clientItemID") { _ async throws -> HTTPStatus in
        throw Abort(.upgradeRequired, reason: "Vault deletion requires the versioned v2 API. Update the AuthPlatform client.")
    }

    // Versioned, paginated encrypted vault synchronization. The server stores
    // opaque client-encrypted AES-GCM envelopes and never receives a decryption key.
    app.get("v2", "vault", "items") { request async throws -> EncryptedVaultItemPage in
        let user = try await authenticatedUser(for: request)
        guard let userID = user.id else { throw Abort(.internalServerError) }

        let limit = try request.query.get(Int?.self, at: "limit") ?? 100
        let offset = try request.query.get(Int?.self, at: "offset") ?? 0
        guard (1...200).contains(limit), offset >= 0 else {
            throw Abort(.badRequest, reason: "Vault pagination requires limit 1...200 and a non-negative offset.")
        }

        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let snapshot: Date
        if let rawSnapshot = try request.query.get(String?.self, at: "snapshot") {
            guard let parsed = formatter.date(from: rawSnapshot) else {
                throw Abort(.badRequest, reason: "Vault snapshot cursor is invalid.")
            }
            snapshot = parsed
        } else {
            snapshot = Date()
        }

        // created_at is immutable and tombstones remain in the table, so offset
        // pagination is stable within this snapshot even when an item is updated.
        let items = try await EncryptedVaultItem.query(on: request.db)
            .filter(\.$userID == userID)
            .filter(\.$createdAt <= snapshot)
            .sort(\.$createdAt, .ascending)
            .sort(\.$id, .ascending)
            .range(offset..<(offset + limit + 1))
            .all()

        let hasMore = items.count > limit
        let pageItems = Array(items.prefix(limit)).map(EncryptedVaultItemResponse.init)
        return EncryptedVaultItemPage(
            items: pageItems,
            nextOffset: hasMore ? offset + limit : nil,
            snapshot: formatter.string(from: snapshot)
        )
    }

    app.post("v2", "vault", "items") { request async throws -> Response in
        let user = try await authenticatedUser(for: request)
        guard let userID = user.id else { throw Abort(.internalServerError) }
        let input = try request.content.decode(EncryptedVaultItemWriteRequest.self)

        guard input.formatVersion == 1 else {
            throw Abort(.unprocessableEntity, reason: "Unsupported encrypted vault format version.")
        }
        guard input.ciphertext.utf8.count <= 1_400_000,
              let ciphertext = Data(base64Encoded: input.ciphertext),
              ciphertext.count <= 1_000_000,
              let nonce = Data(base64Encoded: input.nonce), nonce.count == 12,
              let tag = Data(base64Encoded: input.authenticationTag), tag.count == 16
        else {
            throw Abort(.unprocessableEntity, reason: "Vault item must contain a base64 AES-GCM ciphertext, 12-byte nonce, and 16-byte authentication tag.")
        }

        let item = try await request.db.transaction { database -> EncryptedVaultItem in
            guard let sql = database as? SQLDatabase else {
                throw Abort(.internalServerError, reason: "Versioned vault writes require PostgreSQL.")
            }
            let lockKey = "vault:\(userID.uuidString):\(input.clientItemID.uuidString)"
            _ = try await sql.raw("SELECT pg_advisory_xact_lock(hashtext(\(bind: lockKey)))").all()
            _ = try await sql.raw("""
                SELECT id FROM encrypted_vault_items
                WHERE user_id = \(bind: userID) AND client_item_id = \(bind: input.clientItemID)
                FOR UPDATE
                """).all()

            let existing = try await EncryptedVaultItem.query(on: database)
                .filter(\.$userID == userID)
                .filter(\.$clientItemID == input.clientItemID)
                .first()

            if let existing {
                guard existing.deletedAt == nil else {
                    throw Abort(.conflict, reason: "A deleted vault item ID cannot be reused. Restore it as a new item with a new ID.")
                }
                guard let expectedVersion = input.expectedVersion,
                      expectedVersion == existing.version else {
                    throw Abort(.conflict, reason: "Vault item version conflict. Fetch the latest item before retrying.")
                }
                existing.ciphertext = input.ciphertext
                existing.nonce = input.nonce
                existing.authenticationTag = input.authenticationTag
                existing.formatVersion = input.formatVersion
                existing.version += 1
                try await existing.save(on: database)
                return existing
            }

            guard input.expectedVersion == nil || input.expectedVersion == 0 else {
                throw Abort(.conflict, reason: "Vault item does not exist at the expected version. Refresh the vault before retrying.")
            }
            let created = EncryptedVaultItem()
            created.userID = userID
            created.clientItemID = input.clientItemID
            created.ciphertext = input.ciphertext
            created.nonce = input.nonce
            created.authenticationTag = input.authenticationTag
            created.formatVersion = input.formatVersion
            created.version = 1
            try await created.save(on: database)
            return created
        }

        let response = Response(status: item.version == 1 ? .created : .ok)
        try response.content.encode(EncryptedVaultItemResponse(item))
        return response
    }

    app.get("v2", "vault", "items", ":clientItemID") { request async throws -> EncryptedVaultItemResponse in
        let user = try await authenticatedUser(for: request)
        guard let userID = user.id,
              let clientItemID = request.parameters.get("clientItemID", as: UUID.self),
              let item = try await EncryptedVaultItem.query(on: request.db)
                .filter(\.$userID == userID)
                .filter(\.$clientItemID == clientItemID)
                .first()
        else {
            throw Abort(.notFound, reason: "Vault item was not found.")
        }
        return EncryptedVaultItemResponse(item)
    }

    app.delete("v2", "vault", "items", ":clientItemID") { request async throws -> HTTPStatus in
        let user = try await authenticatedUser(for: request)
        guard let userID = user.id,
              let clientItemID = request.parameters.get("clientItemID", as: UUID.self),
              let expectedVersion = request.headers.first(name: "If-Match").flatMap(Int.init)
        else {
            throw Abort(.badRequest, reason: "A numeric If-Match item version is required for deletion.")
        }

        try await request.db.transaction { database in
            guard let sql = database as? SQLDatabase else {
                throw Abort(.internalServerError, reason: "Versioned vault deletion requires PostgreSQL.")
            }
            let lockKey = "vault:\(userID.uuidString):\(clientItemID.uuidString)"
            _ = try await sql.raw("SELECT pg_advisory_xact_lock(hashtext(\(bind: lockKey)))").all()
            _ = try await sql.raw("""
                SELECT id FROM encrypted_vault_items
                WHERE user_id = \(bind: userID) AND client_item_id = \(bind: clientItemID)
                FOR UPDATE
                """).all()
            guard let item = try await EncryptedVaultItem.query(on: database)
                .filter(\.$userID == userID)
                .filter(\.$clientItemID == clientItemID)
                .first()
            else { throw Abort(.notFound, reason: "Vault item was not found.") }

            if item.deletedAt != nil { return }
            guard item.version == expectedVersion else {
                throw Abort(.conflict, reason: "Vault item version conflict. Fetch the latest item before deleting.")
            }
            item.deletedAt = Date()
            item.version += 1
            try await item.save(on: database)
        }
        return .noContent
    }

    registerDeviceAuthorizationRoutes(app)
}

private struct DeviceAuthorizationStartRequest: Content {
    let clientID: String
    let scope: String?

    enum CodingKeys: String, CodingKey {
        case clientID = "client_id"
        case scope
    }
}

private struct DeviceAuthorizationStartResponse: Content {
    let deviceCode: String
    let userCode: String
    let verificationURI: String
    let verificationURIComplete: String
    let expiresIn: Int
    let interval: Int

    enum CodingKeys: String, CodingKey {
        case deviceCode = "device_code"
        case userCode = "user_code"
        case verificationURI = "verification_uri"
        case verificationURIComplete = "verification_uri_complete"
        case expiresIn = "expires_in"
        case interval
    }
}

private struct DeviceAuthorizationApprovalRequest: Content {
    let userCode: String

    enum CodingKeys: String, CodingKey {
        case userCode = "user_code"
    }
}

private struct DeviceAuthorizationTokenRequest: Content {
    let grantType: String
    let deviceCode: String
    let clientID: String

    enum CodingKeys: String, CodingKey {
        case grantType = "grant_type"
        case deviceCode = "device_code"
        case clientID = "client_id"
    }
}

private struct DeviceAuthorizationTokenResponse: Content {
    let accessToken: String
    let tokenType: String
    let expiresIn: Int
    let refreshToken: String
    let scope: String

    enum CodingKeys: String, CodingKey {
        case accessToken = "access_token"
        case tokenType = "token_type"
        case expiresIn = "expires_in"
        case refreshToken = "refresh_token"
        case scope
    }
}

private struct DeviceAuthorizationOAuthError: Content {
    let error: String
    let errorDescription: String

    enum CodingKeys: String, CodingKey {
        case error
        case errorDescription = "error_description"
    }
}

private struct DeviceAuthorizationApprovalResponse: Content {
    let message: String
}

private struct DeviceAuthorizationPollDecision {
    let outcome: String
    let userID: UUID?
    let scope: String
}

private func deviceAuthorizationUserCode() -> String {
    let alphabet = Array("ABCDEFGHJKLMNPQRSTUVWXYZ23456789")
    var generator = SystemRandomNumberGenerator()
    let characters = (0..<8).map { _ in alphabet.randomElement(using: &generator)! }
    return String(characters.prefix(4)) + "-" + String(characters.suffix(4))
}

private func deviceAuthorizationVerificationURI() throws -> URLComponents {
    let raw = Environment.get("AUTH_DEVICE_VERIFICATION_URI") ?? "https://authplatform-web.onrender.com/"
    guard let components = URLComponents(string: raw),
          components.scheme == "https",
          components.host != nil,
          components.user == nil,
          components.password == nil,
          components.query == nil,
          components.fragment == nil
    else {
        throw Abort(.serviceUnavailable, reason: "AUTH_DEVICE_VERIFICATION_URI must be an HTTPS URL without credentials, query, or fragment.")
    }
    return components
}

private func deviceAuthorizationError(_ code: String, status: HTTPResponseStatus = .badRequest) throws -> Response {
    let response = Response(status: status)
    try response.content.encode(DeviceAuthorizationOAuthError(error: code, errorDescription: code))
    response.headers.replaceOrAdd(name: .cacheControl, value: "no-store")
    response.headers.replaceOrAdd(name: .pragma, value: "no-cache")
    return response
}

private func registerDeviceAuthorizationRoutes(_ app: Application) {
    let grantType = "urn:ietf:params:oauth:grant-type:device_code"

    // RFC 8628: the CLI receives the device_code and user_code; only the hash
    // of the device_code is persisted. The user code is short-lived and one-time.
    app.post("oauth", "device", "code") { request async throws -> Response in
        let input = try request.content.decode(DeviceAuthorizationStartRequest.self)
        let expectedClientID = Environment.get("AUTH_DEVICE_CLIENT_ID") ?? "authplatform-cli"
        guard input.clientID == expectedClientID else {
            throw Abort(.unauthorized, reason: "The device authorization client is not registered.")
        }
        let scope = (input.scope ?? "authplatform").trimmingCharacters(in: .whitespacesAndNewlines)
        guard scope == "authplatform" else {
            throw Abort(.badRequest, reason: "invalid_scope")
        }

        let verification = try deviceAuthorizationVerificationURI()
        let rawDeviceCode = secureToken()
        let userCode = deviceAuthorizationUserCode()
        let record = DeviceAuthorization()
        record.deviceCodeHash = tokenDigest(rawDeviceCode)
        record.userCode = userCode
        record.clientID = expectedClientID
        record.scope = scope
        record.status = "pending"
        record.expiresAt = Date().addingTimeInterval(10 * 60)
        record.intervalSeconds = 5
        try await record.save(on: request.db)

        var complete = verification
        complete.queryItems = [URLQueryItem(name: "user_code", value: userCode)]
        guard let verificationURL = verification.url?.absoluteString,
              let completeURL = complete.url?.absoluteString
        else { throw Abort(.internalServerError, reason: "The device verification URL is invalid.") }

        let response = Response(status: .ok)
        try response.content.encode(DeviceAuthorizationStartResponse(
            deviceCode: rawDeviceCode,
            userCode: userCode,
            verificationURI: verificationURL,
            verificationURIComplete: completeURL,
            expiresIn: 600,
            interval: 5
        ))
        // The response contains the bearer-like device_code. It must never be
        // cached by an intermediary, browser, or CLI HTTP cache.
        response.headers.replaceOrAdd(name: .cacheControl, value: "no-store")
        response.headers.replaceOrAdd(name: .pragma, value: "no-cache")
        return response
    }

    // Approval is tied to the authenticated AuthPlatform account. For Microsoft
    // accounts, Entra Conditional Access is responsible for enforcing MFA.
    app.post("oauth", "device", "approve") { request async throws -> DeviceAuthorizationApprovalResponse in
        let input = try request.content.decode(DeviceAuthorizationApprovalRequest.self)
        let user = try await authenticatedUser(for: request)
        guard let userID = user.id, user.disabledAt == nil else {
            throw Abort(.unauthorized, reason: "A valid signed-in account is required.")
        }
        let normalizedCode = input.userCode.uppercased().filter { $0.isLetter || $0.isNumber }
        guard normalizedCode.count == 8 else {
            throw Abort(.badRequest, reason: "Enter the eight-character device user code.")
        }
        let canonicalCode = String(normalizedCode.prefix(4)) + "-" + String(normalizedCode.suffix(4))
        let approved = try await request.db.transaction { database -> Bool in
            guard let sql = database as? SQLDatabase else {
                throw Abort(.internalServerError, reason: "Device authorization requires PostgreSQL.")
            }
            _ = try await sql.raw("SELECT id FROM oauth_device_authorizations WHERE user_code = \(bind: canonicalCode) FOR UPDATE").all()
            guard let authorization = try await DeviceAuthorization.query(on: database)
                .filter(\.$userCode == canonicalCode).first(),
                  authorization.status == "pending",
                  authorization.expiresAt > Date()
            else { return false }
            authorization.status = "approved"
            authorization.userID = userID
            authorization.approvedAt = Date()
            try await authorization.save(on: database)
            let event = AuditEvent()
            event.actorUserID = userID
            event.eventType = "oauth.device.approved"
            event.occurredAt = Date()
            event.requestMetadata = "client_id=" + authorization.clientID
            try await event.save(on: database)
            return true
        }
        guard approved else {
            throw Abort(.conflict, reason: "The device code is invalid, expired, already approved, or already used.")
        }
        return DeviceAuthorizationApprovalResponse(message: "Device approved. Return to your CLI; it can now complete sign-in.")
    }

    app.post("oauth", "device", "deny") { request async throws -> DeviceAuthorizationApprovalResponse in
        let input = try request.content.decode(DeviceAuthorizationApprovalRequest.self)
        let user = try await authenticatedUser(for: request)
        guard let userID = user.id else { throw Abort(.unauthorized) }
        let normalizedCode = input.userCode.uppercased().filter { $0.isLetter || $0.isNumber }
        guard normalizedCode.count == 8 else {
            throw Abort(.badRequest, reason: "Enter the eight-character device user code.")
        }
        let code = String(normalizedCode.prefix(4)) + "-" + String(normalizedCode.suffix(4))
        let denied = try await request.db.transaction { database -> Bool in
            guard let sql = database as? SQLDatabase else {
                throw Abort(.internalServerError, reason: "Device authorization requires PostgreSQL.")
            }
            _ = try await sql.raw("SELECT id FROM oauth_device_authorizations WHERE user_code = \(bind: code) FOR UPDATE").all()
            guard let authorization = try await DeviceAuthorization.query(on: database)
                .filter(\.$userCode == code).first(),
                  authorization.status == "pending",
                  authorization.expiresAt > Date()
            else { return false }
            authorization.status = "denied"
            try await authorization.save(on: database)
            let event = AuditEvent()
            event.actorUserID = userID
            event.eventType = "oauth.device.denied"
            event.occurredAt = Date()
            event.requestMetadata = "client_id=" + authorization.clientID
            try await event.save(on: database)
            return true
        }
        guard denied else {
            throw Abort(.conflict, reason: "The device code is invalid, expired, or no longer pending.")
        }
        return DeviceAuthorizationApprovalResponse(message: "Device authorization denied.")
    }

    // The CLI polls this endpoint. A row lock and consumed-state transition ensure
    // that concurrent polls can never mint more than one AuthPlatform session.
    app.post("oauth", "device", "token") { request async throws -> Response in
        let input = try request.content.decode(DeviceAuthorizationTokenRequest.self)
        let expectedClientID = Environment.get("AUTH_DEVICE_CLIENT_ID") ?? "authplatform-cli"
        guard input.clientID == expectedClientID else {
            return try deviceAuthorizationError("invalid_client", status: .unauthorized)
        }
        guard input.grantType == grantType else {
            return try deviceAuthorizationError("unsupported_grant_type")
        }

        let codeHash = tokenDigest(input.deviceCode)
        let decision = try await request.db.transaction { database -> DeviceAuthorizationPollDecision in
            guard let sql = database as? SQLDatabase else {
                throw Abort(.internalServerError, reason: "Device authorization requires PostgreSQL.")
            }
            _ = try await sql.raw("SELECT id FROM oauth_device_authorizations WHERE device_code_hash = \(bind: codeHash) FOR UPDATE").all()
            guard let authorization = try await DeviceAuthorization.query(on: database)
                .filter(\.$deviceCodeHash == codeHash)
                .filter(\.$clientID == expectedClientID)
                .first(),
                  authorization.consumedAt == nil
            else {
                return DeviceAuthorizationPollDecision(outcome: "invalid_grant", userID: nil, scope: "")
            }

            let now = Date()
            if authorization.expiresAt <= now {
                authorization.status = "expired"
                try await authorization.save(on: database)
                return DeviceAuthorizationPollDecision(outcome: "expired_token", userID: nil, scope: authorization.scope)
            }

            let pollingBaseline = authorization.lastPolledAt ?? authorization.createdAt
            if let pollingBaseline,
               now.timeIntervalSince(pollingBaseline) < Double(authorization.intervalSeconds) {
                authorization.intervalSeconds += 5
                authorization.lastPolledAt = now
                try await authorization.save(on: database)
                return DeviceAuthorizationPollDecision(outcome: "slow_down", userID: nil, scope: authorization.scope)
            }

            authorization.lastPolledAt = now
            switch authorization.status {
            case "pending":
                try await authorization.save(on: database)
                return DeviceAuthorizationPollDecision(outcome: "authorization_pending", userID: nil, scope: authorization.scope)
            case "denied":
                try await authorization.save(on: database)
                return DeviceAuthorizationPollDecision(outcome: "access_denied", userID: nil, scope: authorization.scope)
            case "approved":
                guard let userID = authorization.userID else {
                    return DeviceAuthorizationPollDecision(outcome: "invalid_grant", userID: nil, scope: authorization.scope)
                }
                authorization.status = "consumed"
                authorization.consumedAt = now
                try await authorization.save(on: database)
                return DeviceAuthorizationPollDecision(outcome: "authorized", userID: userID, scope: authorization.scope)
            default:
                return DeviceAuthorizationPollDecision(outcome: "invalid_grant", userID: nil, scope: authorization.scope)
            }
        }

        guard decision.outcome == "authorized", let userID = decision.userID,
              let user = try await User.find(userID, on: request.db),
              user.disabledAt == nil
        else {
            return try deviceAuthorizationError(decision.outcome)
        }

        let auth = try await issueSession(for: user, on: request)
        let response = Response(status: .ok)
        try response.content.encode(DeviceAuthorizationTokenResponse(
            accessToken: auth.accessToken,
            tokenType: "Bearer",
            expiresIn: auth.accessTokenExpiresIn,
            refreshToken: auth.refreshToken,
            scope: decision.scope
        ))
        response.headers.replaceOrAdd(name: .cacheControl, value: "no-store")
        response.headers.replaceOrAdd(name: .pragma, value: "no-cache")
        return response
    }
}
