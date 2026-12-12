import Crypto
import XCTest
import Vapor
import Fluent
import XCTVapor
@testable import App

private struct DeviceChallengePayload: Content {
    let challengeID: UUID
    let challenge: String
}

private struct DeviceEnrollmentPayload: Content {
    let challengeID: UUID
    let challenge: String
    let deviceID: String
    let deviceName: String
    let publicKey: String
    let signature: String
}

private struct DeviceEnrollmentResponse: Content {
    let id: UUID
    let deviceID: String
    let deviceName: String
    let keyAlgorithm: String
}

final class DeviceBindingIntegrationTests: XCTestCase {
    func testEnrollmentRequiresRecentAuthenticationAndDeviceProofProtectsRequests() async throws {
        guard Environment.get("DATABASE_URL") != nil else {
            throw XCTSkip("Set DATABASE_URL to a disposable PostgreSQL test database.")
        }

        let app = try await Application.make(.testing)
        do {
            try await configure(app)
        try await app.autoMigrate()

        let user = User()
        user.emailNormalized = "device-binding-\(UUID().uuidString.lowercased())@example.test"
        user.emailVerifiedAt = Date()
        user.passwordHash = "unused-by-device-binding-route"
        try await user.save(on: app.db)
        let userID = try XCTUnwrap(user.id)

        let accessToken = secureToken()
        let rawRefreshToken = secureToken()
        let familyID = UUID()
        let session = AuthSession()
        session.userID = userID
        session.familyID = familyID
        session.accessTokenHash = tokenDigest(accessToken)
        session.accessExpiresAt = Date().addingTimeInterval(900)
        session.refreshTokenHash = tokenDigest(rawRefreshToken)
        session.expiresAt = Date().addingTimeInterval(86_400)
        try await session.save(on: app.db)
        let sessionID = try XCTUnwrap(session.id)

        let refreshRecord = RefreshTokenRecord()
        refreshRecord.sessionID = sessionID
        refreshRecord.familyID = familyID
        refreshRecord.tokenHash = tokenDigest(rawRefreshToken)
        refreshRecord.expiresAt = Date().addingTimeInterval(86_400)
        try await refreshRecord.save(on: app.db)

        var unauthenticatedEnrollmentStatus: HTTPStatus = .internalServerError
        try await app.test(.POST, "v1/devices/binding/challenge", beforeRequest: { request in
            request.headers.add(name: .authorization, value: "Bearer \(accessToken)")
            try request.content.encode([String: String]())
        }, afterResponse: { response async in
            unauthenticatedEnrollmentStatus = response.status
        })
        XCTAssertEqual(unauthenticatedEnrollmentStatus, .forbidden,
                       "A password session without passkey step-up must not enroll a device.")

        session.strongAuthAt = Date()
        try await session.save(on: app.db)

        let privateKey = P256.Signing.PrivateKey()
        let publicKey = Data(privateKey.publicKey.rawRepresentation).base64URLEncoded
        let deviceID = UUID().uuidString.replacingOccurrences(of: "-", with: "")
        let deviceName = "XCTest Safari device"
        var challenge: DeviceChallengePayload?

        try await app.test(.POST, "v1/devices/binding/challenge", beforeRequest: { request in
            request.headers.add(name: .authorization, value: "Bearer \(accessToken)")
            try request.content.encode([String: String]())
        }, afterResponse: { response async in
            XCTAssertEqual(response.status, .ok)
            do {
                challenge = try response.content.decode(DeviceChallengePayload.self)
            } catch {
                XCTFail("Failed to decode device challenge response: \(error)")
            }
        })
        let issuedChallenge = try XCTUnwrap(challenge)

        let challengeSignature = try privateKey.signature(for: Data(issuedChallenge.challenge.utf8))
        let enrollmentPayload = DeviceEnrollmentPayload(
            challengeID: issuedChallenge.challengeID,
            challenge: issuedChallenge.challenge,
            deviceID: deviceID,
            deviceName: deviceName,
            publicKey: publicKey,
            signature: Data(challengeSignature.rawRepresentation).base64URLEncoded
        )
        var binding: DeviceEnrollmentResponse?
        try await app.test(.POST, "v1/devices/binding/verify", beforeRequest: { request in
            request.headers.add(name: .authorization, value: "Bearer \(accessToken)")
            try request.content.encode(enrollmentPayload)
        }, afterResponse: { response async in
            XCTAssertEqual(response.status, .ok)
            do {
                binding = try response.content.decode(DeviceEnrollmentResponse.self)
            } catch {
                XCTFail("Failed to decode device enrollment response: \(error)")
            }
        })
        let enrolledBinding = try XCTUnwrap(binding)
        XCTAssertEqual(enrolledBinding.deviceID, deviceID)
        XCTAssertEqual(enrolledBinding.deviceName, deviceName)
        XCTAssertEqual(enrolledBinding.keyAlgorithm, "P-256 ECDSA/SHA-256")

        let listPath = "/v1/devices"
        let timestamp = String(Int64(Date().timeIntervalSince1970))
        let nonce = secureToken()
        let emptyBodyHash = SHA256.hash(data: Data()).map { String(format: "%02x", $0) }.joined()
        let signedMessage = "GET\n\(listPath)\n\n\(timestamp)\n\(nonce)\n\(emptyBodyHash)"
        let listSignature = try privateKey.signature(for: Data(signedMessage.utf8))
        let signatureText = Data(listSignature.rawRepresentation).base64URLEncoded

        var listStatus: HTTPStatus = .internalServerError
        try await app.test(.GET, listPath, beforeRequest: { request in
            request.headers.add(name: .authorization, value: "Bearer \(accessToken)")
            request.headers.add(name: "X-AuthPlatform-Device-Timestamp", value: timestamp)
            request.headers.add(name: "X-AuthPlatform-Device-Nonce", value: nonce)
            request.headers.add(name: "X-AuthPlatform-Device-Signature", value: signatureText)
        }, afterResponse: { response async in
            listStatus = response.status
        })
        XCTAssertEqual(listStatus, .ok, "A valid device signature must authorize its bound session.")

        var replayStatus: HTTPStatus = .internalServerError
        try await app.test(.GET, listPath, beforeRequest: { request in
            request.headers.add(name: .authorization, value: "Bearer \(accessToken)")
            request.headers.add(name: "X-AuthPlatform-Device-Timestamp", value: timestamp)
            request.headers.add(name: "X-AuthPlatform-Device-Nonce", value: nonce)
            request.headers.add(name: "X-AuthPlatform-Device-Signature", value: signatureText)
        }, afterResponse: { response async in
            replayStatus = response.status
        })
        XCTAssertEqual(replayStatus, .unauthorized, "A previously used device nonce must be rejected.")

        let deletePath = "/v1/devices/\(enrolledBinding.id.uuidString)"
        let deleteTimestamp = String(Int64(Date().timeIntervalSince1970))
        let deleteNonce = secureToken()
        let deleteMessage = "DELETE\n\(deletePath)\n\n\(deleteTimestamp)\n\(deleteNonce)\n\(emptyBodyHash)"
        let deleteSignature = try privateKey.signature(for: Data(deleteMessage.utf8))
        var revokeStatus: HTTPStatus = .internalServerError
        try await app.test(.DELETE, deletePath, beforeRequest: { request in
            request.headers.add(name: .authorization, value: "Bearer \(accessToken)")
            request.headers.add(name: "X-AuthPlatform-Device-Timestamp", value: deleteTimestamp)
            request.headers.add(name: "X-AuthPlatform-Device-Nonce", value: deleteNonce)
            request.headers.add(name: "X-AuthPlatform-Device-Signature", value: Data(deleteSignature.rawRepresentation).base64URLEncoded)
        }, afterResponse: { response async in
            revokeStatus = response.status
        })
        XCTAssertEqual(revokeStatus, .noContent)

        let persistedBinding = try await DeviceBinding.find(enrolledBinding.id, on: app.db)
        XCTAssertNotNil(persistedBinding?.revokedAt)
        let persistedSession = try await AuthSession.find(sessionID, on: app.db)
        XCTAssertNotNil(persistedSession?.revokedAt)
        } catch {
            try? await app.asyncShutdown()
            throw error
        }
        try await app.asyncShutdown()
    }
}

private extension Data {
    var base64URLEncoded: String {
        base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}
