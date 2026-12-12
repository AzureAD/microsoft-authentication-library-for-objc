import Crypto
import Foundation
import Fluent
import JWTKit
import SQLKit
import Vapor

struct OIDCDiscoveryDocument: Decodable {
    let issuer: String
    let authorizationEndpoint: String
    let tokenEndpoint: String
    let jwksURI: String

    enum CodingKeys: String, CodingKey {
        case issuer
        case authorizationEndpoint = "authorization_endpoint"
        case tokenEndpoint = "token_endpoint"
        case jwksURI = "jwks_uri"
    }
}

struct OIDCTokenResponse: Decodable {
    let idToken: String

    enum CodingKeys: String, CodingKey {
        case idToken = "id_token"
    }
}

struct OIDCClientConfiguration {
    let provider: String
    let clientID: String
    let clientSecret: String?
    let tokenEndpointAuthMethod: String
    let redirectURI: String
    let discoveryURL: String
}

struct VerifiedOIDCIdentity {
    let issuer: String
    let subject: String
    let email: String
    let emailVerified: Bool
    let displayName: String?
    let tenantID: UUID?
}

struct OIDCTransactionSnapshot: Sendable {
    let provider: String
    let nonce: String
    let codeVerifier: String
    let redirectURI: String
}

func isValidOIDCCodeVerifier(_ verifier: String) -> Bool {
    (43...128).contains(verifier.utf8.count)
        && verifier.range(of: #"^[A-Za-z0-9._~-]+$"#, options: .regularExpression) != nil
}

func oidcPKCEChallenge(for verifier: String) throws -> String {
    guard isValidOIDCCodeVerifier(verifier) else {
        throw Abort(.badRequest, reason: "OIDC PKCE verifier is malformed.")
    }
    return Data(SHA256.hash(data: Data(verifier.utf8))).base64URLEncodedString().asString()
}

func consumeOIDCTransaction(
    state: String,
    provider: String,
    browserSession: String,
    on database: Database
) async throws -> OIDCTransactionSnapshot? {
    let stateHash = tokenDigest(state)
    guard database is SQLDatabase else {
        throw Abort(.internalServerError, reason: "OIDC transactions require PostgreSQL.")
    }
    return try await database.transaction { transactionDatabase in
        guard let transactionSQL = transactionDatabase as? SQLDatabase else {
            throw Abort(.internalServerError, reason: "OIDC transactions require PostgreSQL.")
        }
        _ = try await transactionSQL.raw(
            "SELECT id FROM oidc_login_transactions WHERE state_hash = \(bind: stateHash) FOR UPDATE"
        ).all()
        guard let stored = try await OIDCLoginTransaction.query(on: transactionDatabase)
            .filter(\.$stateHash == stateHash)
            .filter(\.$provider == provider).first(),
              stored.consumedAt == nil,
              stored.expiresAt > Date(),
              stored.browserSessionHash == tokenDigest(browserSession),
              isValidOIDCCodeVerifier(stored.codeVerifier)
        else { return nil }

        stored.consumedAt = Date()
        try await stored.save(on: transactionDatabase)
        return OIDCTransactionSnapshot(
            provider: stored.provider,
            nonce: stored.nonce,
            codeVerifier: stored.codeVerifier,
            redirectURI: stored.redirectURI
        )
    }
}

private struct OpenAIIdentityToken: JWTPayload {
    let issuer: IssuerClaim
    let subject: SubjectClaim
    let audience: AudienceClaim
    let expires: ExpirationClaim
    let issuedAt: IssuedAtClaim
    let notBefore: NotBeforeClaim?
    let nonce: String?
    let email: String?
    let emailVerified: Bool?
    let name: String?

    enum CodingKeys: String, CodingKey {
        case issuer = "iss"
        case subject = "sub"
        case audience = "aud"
        case expires = "exp"
        case issuedAt = "iat"
        case notBefore = "nbf"
        case nonce
        case email
        case emailVerified = "email_verified"
        case name
    }

    func verify(using _: some JWTAlgorithm) async throws {
        try expires.verifyNotExpired()
        try notBefore?.verifyNotBefore(currentDate: Date().addingTimeInterval(-300))
        guard issuedAt.value <= Date().addingTimeInterval(300) else {
            throw JWTError.claimVerificationFailure(failedClaim: issuedAt, reason: "Issued-at time is in the future.")
        }
        guard issuer.value == "https://auth.openai.com" else {
            throw JWTError.claimVerificationFailure(failedClaim: issuer, reason: "Unexpected OpenAI identity issuer.")
        }
        guard !subject.value.isEmpty else {
            throw JWTError.claimVerificationFailure(failedClaim: subject, reason: "Missing subject.")
        }
    }
}

private struct MicrosoftIdentityToken: JWTPayload {
    let issuer: IssuerClaim
    let subject: SubjectClaim
    let audience: AudienceClaim
    let expires: ExpirationClaim
    let issuedAt: IssuedAtClaim
    let notBefore: NotBeforeClaim?
    let tenantId: TenantIDClaim
    let nonce: String?
    let email: String?
    let preferredUsername: String?
    let name: String?

    enum CodingKeys: String, CodingKey {
        case issuer = "iss"
        case subject = "sub"
        case audience = "aud"
        case expires = "exp"
        case issuedAt = "iat"
        case notBefore = "nbf"
        case tenantId = "tid"
        case nonce
        case email
        case preferredUsername = "preferred_username"
        case name
    }

    func verify(using _: some JWTAlgorithm) async throws {
        try expires.verifyNotExpired()
        try notBefore?.verifyNotBefore(currentDate: Date())

        guard issuedAt.value <= Date().addingTimeInterval(300) else {
            throw JWTError.claimVerificationFailure(
                failedClaim: issuedAt,
                reason: "Issued-at time is in the future."
            )
        }
        guard !subject.value.isEmpty else {
            throw JWTError.claimVerificationFailure(
                failedClaim: subject,
                reason: "Missing subject."
            )
        }
    }
}

func oidcClientConfiguration(for provider: String) throws -> OIDCClientConfiguration {
    switch provider.lowercased() {
    case "openai":
        guard let clientID = Environment.get("OPENAI_CLIENT_ID"), !clientID.isEmpty,
              let redirectURI = Environment.get("OPENAI_REDIRECT_URI"), !redirectURI.isEmpty
        else {
            throw Abort(.serviceUnavailable, reason: "OPENAI_CLIENT_ID and OPENAI_REDIRECT_URI must be configured.")
        }
        let authMethod = Environment.get("OPENAI_TOKEN_ENDPOINT_AUTH_METHOD") ?? "none"
        guard authMethod == "none" || authMethod == "client_secret_basic" else {
            throw Abort(.internalServerError, reason: "OPENAI_TOKEN_ENDPOINT_AUTH_METHOD must be none or client_secret_basic.")
        }
        let secret = Environment.get("OPENAI_CLIENT_SECRET")
        if authMethod == "client_secret_basic" && (secret == nil || secret?.isEmpty == true) {
            throw Abort(.serviceUnavailable, reason: "OPENAI_CLIENT_SECRET is required for client_secret_basic.")
        }
        return OIDCClientConfiguration(
            provider: "openai",
            clientID: clientID,
            clientSecret: secret,
            tokenEndpointAuthMethod: authMethod,
            redirectURI: redirectURI,
            discoveryURL: "https://auth.openai.com/.well-known/openid-configuration"
        )
    case "microsoft":
        guard let clientID = Environment.get("MICROSOFT_CLIENT_ID"), !clientID.isEmpty,
              let clientSecret = Environment.get("MICROSOFT_CLIENT_SECRET"), !clientSecret.isEmpty,
              let redirectURI = Environment.get("MICROSOFT_REDIRECT_URI"), !redirectURI.isEmpty
        else {
            throw Abort(.serviceUnavailable, reason: "MICROSOFT_CLIENT_ID, MICROSOFT_CLIENT_SECRET, and MICROSOFT_REDIRECT_URI must be configured.")
        }
        let tenant = Environment.get("MICROSOFT_TENANT_ID") ?? "common"
        guard tenant.range(of: #"^[A-Za-z0-9.-]+$"#, options: .regularExpression) != nil else {
            throw Abort(.internalServerError, reason: "MICROSOFT_TENANT_ID is invalid.")
        }
        return OIDCClientConfiguration(
            provider: "microsoft",
            clientID: clientID,
            clientSecret: clientSecret,
            tokenEndpointAuthMethod: "client_secret_post",
            redirectURI: redirectURI,
            discoveryURL: "https://login.microsoftonline.com/\(tenant)/v2.0/.well-known/openid-configuration"
        )
    default:
        throw Abort(.notFound, reason: "Unsupported identity provider.")
    }
}

func loadOIDCDiscovery(_ configuration: OIDCClientConfiguration, on request: Request) async throws -> OIDCDiscoveryDocument {
    let response = try await request.client.get(URI(string: configuration.discoveryURL))
    guard response.status == .ok else {
        throw Abort(.badGateway, reason: "Identity provider discovery failed.")
    }
    let document = try response.content.decode(OIDCDiscoveryDocument.self)
    let expectedHost = configuration.provider == "openai" ? "auth.openai.com" : "login.microsoftonline.com"
    let endpointURLs = [
        URL(string: document.authorizationEndpoint),
        URL(string: document.tokenEndpoint),
        URL(string: document.jwksURI)
    ]
    guard endpointURLs.allSatisfy({ $0?.scheme == "https" && $0?.host == expectedHost }) else {
        throw Abort(.badGateway, reason: "Identity provider discovery returned an unexpected or insecure endpoint.")
    }

    if configuration.provider == "openai" {
        guard document.issuer == "https://auth.openai.com" else {
            throw Abort(.badGateway, reason: "OpenAI discovery issuer did not match the configured provider.")
        }
    } else {
        guard document.issuer.hasPrefix("https://login.microsoftonline.com/"),
              document.issuer.hasSuffix("/v2.0"),
              !document.issuer.contains("..")
        else {
            throw Abort(.badGateway, reason: "Microsoft discovery issuer is invalid.")
        }
    }
    return document
}

private func formEncodedComponent(_ value: String) -> String {
    var components = URLComponents()
    components.queryItems = [URLQueryItem(name: "v", value: value)]
    return String((components.percentEncodedQuery ?? "v=").dropFirst(2))
}

func exchangeOIDCCode(
    _ code: String,
    configuration: OIDCClientConfiguration,
    discovery: OIDCDiscoveryDocument,
    codeVerifier: String,
    on request: Request
) async throws -> String {
    var fields = [
        URLQueryItem(name: "grant_type", value: "authorization_code"),
        URLQueryItem(name: "code", value: code),
        URLQueryItem(name: "redirect_uri", value: configuration.redirectURI),
        URLQueryItem(name: "client_id", value: configuration.clientID),
        URLQueryItem(name: "code_verifier", value: codeVerifier)
    ]

    var components = URLComponents()
    if configuration.tokenEndpointAuthMethod == "client_secret_post", let secret = configuration.clientSecret {
        fields.append(URLQueryItem(name: "client_secret", value: secret))
    }
    components.queryItems = fields
    guard let body = components.percentEncodedQuery else {
        throw Abort(.internalServerError, reason: "Unable to encode OIDC token request.")
    }

    let response = try await request.client.post(URI(string: discovery.tokenEndpoint)) { outbound in
        outbound.headers.add(name: "Content-Type", value: "application/x-www-form-urlencoded")
        outbound.headers.add(name: "Accept", value: "application/json")
        if configuration.tokenEndpointAuthMethod == "client_secret_basic", let secret = configuration.clientSecret {
            let credentials = "\(formEncodedComponent(configuration.clientID)):\(formEncodedComponent(secret))"
            let encoded = Data(credentials.utf8).base64EncodedString()
            outbound.headers.add(name: .authorization, value: "Basic \(encoded)")
        }
        outbound.body = .init(string: body)
    }

    guard response.status == .ok else {
        request.logger.warning("OIDC token exchange failed for provider \(configuration.provider)")
        throw Abort(.unauthorized, reason: "Identity provider rejected the authorization code.")
    }
    let tokenResponse = try response.content.decode(OIDCTokenResponse.self)
    return tokenResponse.idToken
}

func verifyOIDCIdentity(
    provider: String,
    idToken: String,
    nonce: String,
    clientID: String,
    discovery: OIDCDiscoveryDocument,
    on request: Request
) async throws -> VerifiedOIDCIdentity {
    let jwksResponse = try await request.client.get(URI(string: discovery.jwksURI))
    guard jwksResponse.status == .ok else {
        throw Abort(.badGateway, reason: "Identity provider signing keys could not be loaded.")
    }
    let jwks = try jwksResponse.content.decode(JWKS.self)
    let keys = try await JWTKeyCollection().add(jwks: jwks)

    switch provider {
    case "openai":
        let claims = try await keys.verify(idToken, as: OpenAIIdentityToken.self)
        guard claims.audience.value == [clientID],
              claims.issuer.value == discovery.issuer,
              claims.nonce == nonce,
              let email = claims.email,
              !email.isEmpty,
              claims.emailVerified == true
        else {
            throw Abort(.unauthorized, reason: "OpenAI identity token claims are invalid or the email is not verified.")
        }
        return VerifiedOIDCIdentity(
            issuer: claims.issuer.value,
            subject: claims.subject.value,
            email: email,
            emailVerified: true,
            displayName: claims.name,
            tenantID: nil
        )
    case "microsoft":
        let claims = try await keys.verify(idToken, as: MicrosoftIdentityToken.self)
        guard let tenantID = claims.tenantId.value,
              claims.audience.value == [clientID],
              claims.nonce == nonce,
              let parsedTenantID = UUID(uuidString: tenantID),
              claims.issuer.value == discovery.issuer.replacingOccurrences(
                of: "{tenantid}",
                with: tenantID,
                options: .caseInsensitive
              ),
              let email = claims.email ?? claims.preferredUsername,
              !email.isEmpty
        else {
            throw Abort(.unauthorized, reason: "Microsoft identity token claims are invalid or no email claim is available.")
        }
        return VerifiedOIDCIdentity(
            issuer: claims.issuer.value,
            subject: claims.subject.value,
            email: email,
            emailVerified: false,
            displayName: claims.name,
            tenantID: parsedTenantID
        )
    default:
        throw Abort(.notFound, reason: "Unsupported identity provider.")
    }
}
