import Fluent

struct AddOneDriveIntegration: AsyncMigration {
    func prepare(on database: Database) async throws {
        try await database.schema(OneDriveOAuthTransaction.schema)
            .id()
            .field("user_id", .uuid, .required, .references(User.schema, "id", onDelete: .cascade))
            .field("state_hash", .string, .required)
            .field("code_verifier", .string, .required)
            .field("expires_at", .datetime, .required)
            .field("consumed_at", .datetime)
            .field("created_at", .datetime)
            .unique(on: "state_hash")
            .create()

        try await database.schema(OneDriveConnection.schema)
            .id()
            .field("user_id", .uuid, .required, .references(User.schema, "id", onDelete: .cascade))
            .field("provider_subject", .string, .required)
            .field("tenant_id", .string)
            .field("encrypted_refresh_token", .string, .required)
            .field("granted_scopes", .string, .required)
            .field("token_expires_at", .datetime)
            .field("revoked_at", .datetime)
            .field("created_at", .datetime)
            .field("updated_at", .datetime)
            .unique(on: "user_id")
            .create()
    }

    func revert(on database: Database) async throws {
        try await database.schema(OneDriveConnection.schema).delete()
        try await database.schema(OneDriveOAuthTransaction.schema).delete()
    }
}
