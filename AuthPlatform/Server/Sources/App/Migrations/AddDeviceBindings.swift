import Fluent

struct AddDeviceBindings: AsyncMigration {
    func prepare(on database: Database) async throws {
        try await database.schema(DeviceBinding.schema)
            .id()
            .field("user_id", .uuid, .required, .references(User.schema, "id", onDelete: .cascade))
            .field("device_id", .string, .required)
            .field("device_name", .string, .required)
            .field("public_key", .string, .required)
            .field("key_algorithm", .string, .required)
            .field("created_at", .datetime)
            .field("last_used_at", .datetime)
            .field("revoked_at", .datetime)
            .unique(on: "user_id", "device_id")
            .create()

        try await database.schema(AuthSession.schema)
            .field("device_binding_id", .uuid, .references(DeviceBinding.schema, "id", onDelete: .setNull))
            .field("strong_auth_at", .datetime)
            .update()

        try await database.schema(PasskeyChallenge.schema)
            .field("session_id", .uuid, .references(AuthSession.schema, "id", onDelete: .cascade))
            .update()

        try await database.schema(DeviceBindingChallenge.schema)
            .id()
            .field("user_id", .uuid, .required, .references(User.schema, "id", onDelete: .cascade))
            .field("session_id", .uuid, .required, .references(AuthSession.schema, "id", onDelete: .cascade))
            .field("challenge_hash", .string, .required)
            .field("expires_at", .datetime, .required)
            .field("consumed_at", .datetime)
            .field("created_at", .datetime)
            .unique(on: "challenge_hash")
            .create()

        try await database.schema(DeviceRequestNonce.schema)
            .id()
            .field("device_binding_id", .uuid, .required, .references(DeviceBinding.schema, "id", onDelete: .cascade))
            .field("nonce_hash", .string, .required)
            .field("expires_at", .datetime, .required)
            .field("created_at", .datetime)
            .unique(on: "nonce_hash")
            .create()
    }

    func revert(on database: Database) async throws {
        try await database.schema(DeviceRequestNonce.schema).delete()
        try await database.schema(DeviceBindingChallenge.schema).delete()
        try await database.schema(PasskeyChallenge.schema)
            .deleteField("session_id")
            .update()
        try await database.schema(AuthSession.schema)
            .deleteField("strong_auth_at")
            .deleteField("device_binding_id")
            .update()
        try await database.schema(DeviceBinding.schema).delete()
    }
}
