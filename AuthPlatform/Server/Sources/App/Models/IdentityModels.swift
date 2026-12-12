import Fluent
import Foundation

final class User: Model, @unchecked Sendable {
    static let schema = "users"

    @ID(key: .id) var id: UUID?
    @Field(key: "email_normalized") var emailNormalized: String
    @OptionalField(key: "password_hash") var passwordHash: String?
    @OptionalField(key: "email_verified_at") var emailVerifiedAt: Date?
    @OptionalField(key: "disabled_at") var disabledAt: Date?
    @Timestamp(key: "created_at", on: .create) var createdAt: Date?
    @Timestamp(key: "updated_at", on: .update) var updatedAt: Date?

    init() {}
}

final class PasskeyCredential: Model, @unchecked Sendable {
    static let schema = "passkey_credentials"

    @ID(key: .id) var id: UUID?
    @Field(key: "user_id") var userID: UUID
    @Field(key: "credential_id") var credentialID: String
    @Field(key: "public_key") var publicKey: String
    @Field(key: "signature_counter") var signatureCounter: Int
    @OptionalField(key: "aaguid") var aaguid: String?
    @Field(key: "transports") var transports: String
    @Field(key: "backup_eligible") var backupEligible: Bool
    @Field(key: "backup_state") var backupState: Bool
    @Timestamp(key: "created_at", on: .create) var createdAt: Date?
    @OptionalField(key: "last_used_at") var lastUsedAt: Date?

    init() {}
}

final class AuthSession: Model, @unchecked Sendable {
    static let schema = "auth_sessions"

    @ID(key: .id) var id: UUID?
    @Field(key: "user_id") var userID: UUID
    @Field(key: "family_id") var familyID: UUID
    @Field(key: "access_token_hash") var accessTokenHash: String
    @Field(key: "access_expires_at") var accessExpiresAt: Date
    @Field(key: "refresh_token_hash") var refreshTokenHash: String
    @Field(key: "expires_at") var expiresAt: Date
    @OptionalField(key: "rotated_at") var rotatedAt: Date?
    @OptionalField(key: "revoked_at") var revokedAt: Date?
    @OptionalField(key: "user_agent") var userAgent: String?
    @OptionalField(key: "risk_metadata") var riskMetadata: String?
    @OptionalField(key: "device_binding_id") var deviceBindingID: UUID?
    @OptionalField(key: "strong_auth_at") var strongAuthAt: Date?
    @Timestamp(key: "created_at", on: .create) var createdAt: Date?

    init() {}
}

final class OAuthAccount: Model, @unchecked Sendable {
    static let schema = "oauth_accounts"

    @ID(key: .id) var id: UUID?
    @Field(key: "user_id") var userID: UUID
    @Field(key: "provider") var provider: String
    @Field(key: "issuer") var issuer: String
    @Field(key: "subject") var subject: String
    @Timestamp(key: "created_at", on: .create) var createdAt: Date?

    init() {}
}

final class AuditEvent: Model, @unchecked Sendable {
    static let schema = "audit_events"

    @ID(key: .id) var id: UUID?
    @OptionalField(key: "actor_user_id") var actorUserID: UUID?
    @Field(key: "event_type") var eventType: String
    @Field(key: "occurred_at") var occurredAt: Date
    @OptionalField(key: "request_metadata") var requestMetadata: String?

    init() {}
}


final class RefreshTokenRecord: Model, @unchecked Sendable {
    static let schema = "refresh_token_records"

    @ID(key: .id) var id: UUID?
    @Field(key: "session_id") var sessionID: UUID
    @Field(key: "family_id") var familyID: UUID
    @Field(key: "token_hash") var tokenHash: String
    @Field(key: "expires_at") var expiresAt: Date
    @OptionalField(key: "consumed_at") var consumedAt: Date?
    @OptionalField(key: "revoked_at") var revokedAt: Date?
    @Timestamp(key: "created_at", on: .create) var createdAt: Date?

    init() {}
}


final class OneTimeAuthToken: Model, @unchecked Sendable {
    static let schema = "one_time_auth_tokens"

    @ID(key: .id) var id: UUID?
    @Field(key: "user_id") var userID: UUID
    @Field(key: "purpose") var purpose: String
    @Field(key: "token_hash") var tokenHash: String
    @Field(key: "expires_at") var expiresAt: Date
    @OptionalField(key: "consumed_at") var consumedAt: Date?
    @Timestamp(key: "created_at", on: .create) var createdAt: Date?

    init() {}
}

final class AuthRateLimit: Model, @unchecked Sendable {
    static let schema = "auth_rate_limits"

    @ID(key: .id) var id: UUID?
    @Field(key: "bucket_key") var bucketKey: String
    @Field(key: "window_started_at") var windowStartedAt: Date
    @Field(key: "request_count") var requestCount: Int

    init() {}
}


final class PasskeyChallenge: Model, @unchecked Sendable {
    static let schema = "passkey_challenges"

    @ID(key: .id) var id: UUID?
    @Field(key: "user_id") var userID: UUID
    @Field(key: "ceremony") var ceremony: String
    @OptionalField(key: "session_id") var sessionID: UUID?
    @Field(key: "challenge") var challenge: String
    @Field(key: "expires_at") var expiresAt: Date
    @OptionalField(key: "consumed_at") var consumedAt: Date?
    @Timestamp(key: "created_at", on: .create) var createdAt: Date?

    init() {}
}


final class OIDCLoginTransaction: Model, @unchecked Sendable {
    static let schema = "oidc_login_transactions"

    @ID(key: .id) var id: UUID?
    @Field(key: "provider") var provider: String
    @Field(key: "state_hash") var stateHash: String
    @Field(key: "browser_session_hash") var browserSessionHash: String
    @Field(key: "nonce") var nonce: String
    @Field(key: "code_verifier") var codeVerifier: String
    @Field(key: "redirect_uri") var redirectURI: String
    @Field(key: "expires_at") var expiresAt: Date
    @OptionalField(key: "consumed_at") var consumedAt: Date?
    @Timestamp(key: "created_at", on: .create) var createdAt: Date?

    init() {}
}


final class DeviceBinding: Model, @unchecked Sendable {
    static let schema = "device_bindings"

    @ID(key: .id) var id: UUID?
    @Field(key: "user_id") var userID: UUID
    @Field(key: "device_id") var deviceID: String
    @Field(key: "device_name") var deviceName: String
    @Field(key: "public_key") var publicKey: String
    @Field(key: "key_algorithm") var keyAlgorithm: String
    @Timestamp(key: "created_at", on: .create) var createdAt: Date?
    @OptionalField(key: "last_used_at") var lastUsedAt: Date?
    @OptionalField(key: "revoked_at") var revokedAt: Date?

    init() {}
}

final class DeviceBindingChallenge: Model, @unchecked Sendable {
    static let schema = "device_binding_challenges"

    @ID(key: .id) var id: UUID?
    @Field(key: "user_id") var userID: UUID
    @Field(key: "session_id") var sessionID: UUID
    @Field(key: "challenge_hash") var challengeHash: String
    @Field(key: "expires_at") var expiresAt: Date
    @OptionalField(key: "consumed_at") var consumedAt: Date?
    @Timestamp(key: "created_at", on: .create) var createdAt: Date?

    init() {}
}


final class DeviceRequestNonce: Model, @unchecked Sendable {
    static let schema = "device_request_nonces"

    @ID(key: .id) var id: UUID?
    @Field(key: "device_binding_id") var deviceBindingID: UUID
    @Field(key: "nonce_hash") var nonceHash: String
    @Field(key: "expires_at") var expiresAt: Date
    @Timestamp(key: "created_at", on: .create) var createdAt: Date?

    init() {}
}
