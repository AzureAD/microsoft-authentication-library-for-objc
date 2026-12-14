import Fluent

struct AddOAuthDeviceAuthorizations: AsyncMigration {
    func prepare(on database: Database) async throws {
        try await database.schema(DeviceAuthorization.schema)
            .id()
            .field("device_code_hash", .string, .required)
            .field("user_code", .string, .required)
            .field("client_id", .string, .required)
            .field("scope", .string, .required)
            .field("status", .string, .required)
            .field("user_id", .uuid, .references(User.schema, "id", onDelete: .setNull))
            .field("expires_at", .datetime, .required)
            .field("interval_seconds", .int, .required)
            .field("last_polled_at", .datetime)
            .field("approved_at", .datetime)
            .field("consumed_at", .datetime)
            .field("created_at", .datetime)
            .unique(on: "device_code_hash")
            .unique(on: "user_code")
            .create()
    }

    func revert(on database: Database) async throws {
        try await database.schema(DeviceAuthorization.schema).delete()
    }
}
