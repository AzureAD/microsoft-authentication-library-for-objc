import Fluent

struct AddOAuthTenantID: AsyncMigration {
    func prepare(on database: Database) async throws {
        try await database.schema(OAuthAccount.schema)
            .field("tenant_id", .uuid)
            .update()
    }

    func revert(on database: Database) async throws {
        try await database.schema(OAuthAccount.schema)
            .deleteField("tenant_id")
            .update()
    }
}
