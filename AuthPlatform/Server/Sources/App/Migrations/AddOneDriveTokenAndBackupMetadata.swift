import Fluent

struct AddOneDriveTokenAndBackupMetadata: AsyncMigration {
    func prepare(on database: Database) async throws {
        try await database.schema(OneDriveConnection.schema)
            .field("encrypted_access_token", .string)
            .update()

        try await database.schema("onedrive_backup_records")
            .id()
            .field("user_id", .uuid, .required, .references(User.schema, "id", onDelete: .cascade))
            .field("drive_item_id", .string, .required)
            .field("backup_name", .string, .required)
            .field("sha256", .string, .required)
            .field("byte_count", .int64, .required)
            .field("created_at", .datetime, .required)
            .unique(on: "user_id", "drive_item_id")
            .create()
    }

    func revert(on database: Database) async throws {
        try await database.schema("onedrive_backup_records").delete()
        try await database.schema(OneDriveConnection.schema)
            .deleteField("encrypted_access_token")
            .update()
    }
}
