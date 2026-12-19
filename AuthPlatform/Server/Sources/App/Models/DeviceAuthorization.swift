import Fluent
import Foundation

final class DeviceAuthorization: Model, @unchecked Sendable {
    static let schema = "oauth_device_authorizations"

    @ID(key: .id) var id: UUID?
    @Field(key: "device_code_hash") var deviceCodeHash: String
    @Field(key: "user_code") var userCode: String
    @Field(key: "client_id") var clientID: String
    @Field(key: "scope") var scope: String
    @Field(key: "status") var status: String
    @OptionalField(key: "user_id") var userID: UUID?
    @Field(key: "expires_at") var expiresAt: Date
    @Field(key: "interval_seconds") var intervalSeconds: Int
    @OptionalField(key: "last_polled_at") var lastPolledAt: Date?
    @OptionalField(key: "approved_at") var approvedAt: Date?
    @OptionalField(key: "consumed_at") var consumedAt: Date?
    @Timestamp(key: "created_at", on: .create) var createdAt: Date?

    init() {}
}
