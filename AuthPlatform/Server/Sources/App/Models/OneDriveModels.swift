import Fluent
import Foundation

final class OneDriveOAuthTransaction: Model, @unchecked Sendable {
    static let schema = "onedrive_oauth_transactions"
    @ID(key: .id) var id: UUID?
    @Field(key: "user_id") var userID: UUID
    @Field(key: "state_hash") var stateHash: String
    @Field(key: "code_verifier") var codeVerifier: String
    @Field(key: "expires_at") var expiresAt: Date
    @OptionalField(key: "consumed_at") var consumedAt: Date?
    @Timestamp(key: "created_at", on: .create) var createdAt: Date?
    init() {}
}

final class OneDriveConnection: Model, @unchecked Sendable {
    static let schema = "onedrive_connections"
    @ID(key: .id) var id: UUID?
    @Field(key: "user_id") var userID: UUID
    @Field(key: "provider_subject") var providerSubject: String
    @OptionalField(key: "tenant_id") var tenantID: String?
    @Field(key: "encrypted_refresh_token") var encryptedRefreshToken: String
    @OptionalField(key: "encrypted_access_token") var encryptedAccessToken: String?
    @Field(key: "granted_scopes") var grantedScopes: String
    @OptionalField(key: "token_expires_at") var tokenExpiresAt: Date?
    @OptionalField(key: "revoked_at") var revokedAt: Date?
    @Timestamp(key: "created_at", on: .create) var createdAt: Date?
    @Timestamp(key: "updated_at", on: .update) var updatedAt: Date?
    init() {}
}
