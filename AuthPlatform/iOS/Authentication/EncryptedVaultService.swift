import CryptoKit
import Foundation
import Security

/// Bridges the device-only Keychain credential store to the server's opaque
/// AES-GCM envelope API. Plaintext is never passed to AuthPlatformAPI.
enum EncryptedVaultService {
    static func stableItemID(for credential: StoredPasswordCredential) -> UUID {
        let identity = "\(credential.service.lowercased())\u{0}\(credential.username.lowercased())"
        let digest = SHA256.hash(data: Data(identity.utf8))
        var hex = digest.prefix(16).map { String(format: "%02x", $0) }.joined()
        let versionIndex = hex.index(hex.startIndex, offsetBy: 12)
        hex.replaceSubrange(versionIndex...versionIndex, with: "5")
        let variantIndex = hex.index(hex.startIndex, offsetBy: 16)
        hex.replaceSubrange(variantIndex...variantIndex, with: "a")
        let formatted = [
            hex.prefix(8),
            hex.dropFirst(8).prefix(4),
            hex.dropFirst(12).prefix(4),
            hex.dropFirst(16).prefix(4),
            hex.dropFirst(20).prefix(12)
        ].map { String($0) }.joined(separator: "-")
        return UUID(uuidString: formatted)!
    }

    /// Synchronize using server versions as compare-and-swap tokens. A local edit
    /// wins over the snapshot read at the start of this sync; stale writes are rejected
    /// by the API instead of silently overwriting a concurrent device update.
    static func synchronize(api: AuthPlatformAPI, accessToken: String) async throws -> Int {
        guard VaultCryptography.hasVaultKey() else {
            throw VaultCryptography.VaultError.keyUnavailable(errSecItemNotFound)
        }

        let remote = try await api.listVaultItems(accessToken: accessToken)
        var changed = 0
        var seenRemoteIDs = Set<UUID>()

        for record in remote {
            seenRemoteIDs.insert(record.clientItemID)
            if record.isDeleted {
                if let credential = try findLocalCredential(for: record.clientItemID) {
                    try SharedCredentialVault.delete(service: credential.service, username: credential.username)
                    changed += 1
                }
                continue
            }

            let envelope = EncryptedVaultItemEnvelope(
                clientItemID: record.clientItemID,
                ciphertext: record.ciphertext,
                nonce: record.nonce,
                authenticationTag: record.authenticationTag,
                formatVersion: record.formatVersion
            )
            let remoteCredential = try VaultCryptography.open(envelope, as: StoredPasswordCredential.self)
            guard !remoteCredential.service.isEmpty,
                  !remoteCredential.username.isEmpty,
                  stableItemID(for: remoteCredential) == record.clientItemID else {
                throw SyncError.invalidCredential
            }

            if let localCredential = try SharedCredentialVault.credential(
                service: remoteCredential.service,
                username: remoteCredential.username
            ) {
                // Preserve a local edit and update the server only against the version
                // just read. A concurrent write returns HTTP 409 and remains visible.
                if localCredential != remoteCredential {
                    let localEnvelope = try VaultCryptography.seal(
                        localCredential,
                        clientItemID: record.clientItemID
                    )
                    _ = try await api.saveVaultItem(
                        localEnvelope,
                        expectedVersion: record.version,
                        accessToken: accessToken
                    )
                }
            } else {
                try SharedCredentialVault.save(remoteCredential)
                changed += 1
            }
        }

        // Upload only credentials that do not exist on the remote snapshot. Existing
        // items were either accepted unchanged or updated with their observed version;
        // tombstoned IDs are not resurrected by this pass.
        for credential in try SharedCredentialVault.allCredentials() {
            let id = stableItemID(for: credential)
            guard !seenRemoteIDs.contains(id) else { continue }
            let envelope = try VaultCryptography.seal(credential, clientItemID: id)
            _ = try await api.saveVaultItem(envelope, expectedVersion: nil, accessToken: accessToken)
        }
        return changed
    }

    /// Read the current server version before deleting. The If-Match precondition
    /// prevents a stale device from deleting a newer edit; local deletion happens
    /// only after the server tombstone is accepted (or already exists).
    static func delete(_ credential: StoredPasswordCredential, api: AuthPlatformAPI, accessToken: String) async throws {
        let id = stableItemID(for: credential)
        let remote = try await api.listVaultItems(accessToken: accessToken)
        if let record = remote.first(where: { $0.clientItemID == id }), !record.isDeleted {
            try await api.deleteVaultItem(
                clientItemID: id,
                expectedVersion: record.version,
                accessToken: accessToken
            )
        }
        try SharedCredentialVault.delete(service: credential.service, username: credential.username)
    }

    private static func findLocalCredential(for itemID: UUID) throws -> StoredPasswordCredential? {
        try SharedCredentialVault.allCredentials().first {
            stableItemID(for: $0) == itemID
        }
    }

    enum SyncError: LocalizedError {
        case invalidCredential

        var errorDescription: String? {
            "A decrypted vault record did not contain a valid credential. No data was uploaded."
        }
    }
}
