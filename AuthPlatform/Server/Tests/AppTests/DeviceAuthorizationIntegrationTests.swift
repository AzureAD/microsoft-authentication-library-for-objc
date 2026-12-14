import XCTest
import Vapor
import Fluent
import XCTVapor
@testable import App

private struct DeviceCodeStartResponse: Content {
    let deviceCode: String
    let userCode: String
    let verificationURI: String
    let verificationURIComplete: String
    let expiresIn: Int
    let interval: Int

    enum CodingKeys: String, CodingKey {
        case deviceCode = "device_code"
        case userCode = "user_code"
        case verificationURI = "verification_uri"
        case verificationURIComplete = "verification_uri_complete"
        case expiresIn = "expires_in"
        case interval
    }
}

private struct DeviceCodeApprovalRequest: Content {
    let userCode: String

    enum CodingKeys: String, CodingKey {
        case userCode = "user_code"
    }
}

private struct DeviceCodeTokenRequest: Content {
    let grantType: String
    let deviceCode: String
    let clientID: String

    enum CodingKeys: String, CodingKey {
        case grantType = "grant_type"
        case deviceCode = "device_code"
        case clientID = "client_id"
    }
}

private struct DeviceCodeTokenResponse: Content {
    let accessToken: String
    let tokenType: String
    let expiresIn: Int
    let refreshToken: String

    enum CodingKeys: String, CodingKey {
        case accessToken = "access_token"
        case tokenType = "token_type"
        case expiresIn = "expires_in"
        case refreshToken = "refresh_token"
    }
}

private struct DeviceOAuthError: Content {
    let error: String
}

final class DeviceAuthorizationIntegrationTests: XCTestCase {
    func testDeviceCodeRequiresAuthenticatedApprovalAndCanBeExchangedOnlyOnce() async throws {
        guard Environment.get("DATABASE_URL") != nil else {
            throw XCTSkip("Set DATABASE_URL to a disposable PostgreSQL test database.")
        }

        let app = try await Application.make(.testing)
        do {
            try await configure(app)
            try await app.autoMigrate()

            let user = User()
            user.emailNormalized = "device-flow-\(UUID().uuidString.lowercased())@example.test"
            user.emailVerifiedAt = Date()
            try await user.save(on: app.db)
            let userID = try XCTUnwrap(user.id)

            let accessToken = secureToken()
            let refreshToken = secureToken()
            let familyID = UUID()
            let session = AuthSession()
            session.userID = userID
            session.familyID = familyID
            session.accessTokenHash = tokenDigest(accessToken)
            session.accessExpiresAt = Date().addingTimeInterval(900)
            session.refreshTokenHash = tokenDigest(refreshToken)
            session.expiresAt = Date().addingTimeInterval(86_400)
            try await session.save(on: app.db)
            guard let sessionID = session.id else { throw XCTSkip("Session ID was not generated.") }

            let refreshRecord = RefreshTokenRecord()
            refreshRecord.sessionID = sessionID
            refreshRecord.familyID = familyID
            refreshRecord.tokenHash = tokenDigest(refreshToken)
            refreshRecord.expiresAt = Date().addingTimeInterval(86_400)
            try await refreshRecord.save(on: app.db)

            var issued: DeviceCodeStartResponse?
            try await app.test(.POST, "oauth/device/code", beforeRequest: { request in
                request.headers.add(name: .contentType, value: "application/x-www-form-urlencoded")
                request.body = .init(string: "client_id=authplatform-cli&scope=authplatform")
            }, afterResponse: { response async in
                XCTAssertEqual(response.status, .ok)
                XCTAssertEqual(response.headers.first(name: .cacheControl), "no-store")
                XCTAssertEqual(response.headers.first(name: .pragma), "no-cache")
                issued = try? response.content.decode(DeviceCodeStartResponse.self)
            })
            let challenge = try XCTUnwrap(issued)
            XCTAssertEqual(challenge.expiresIn, 600)
            XCTAssertEqual(challenge.interval, 5)
            XCTAssertTrue(challenge.userCode.contains("-"))
            XCTAssertTrue(challenge.verificationURI.hasPrefix("https://"))

            var unauthenticatedApprovalStatus: HTTPStatus = .internalServerError
            try await app.test(.POST, "oauth/device/approve", beforeRequest: { request in
                try request.content.encode(DeviceCodeApprovalRequest(userCode: challenge.userCode))
            }, afterResponse: { response async in
                unauthenticatedApprovalStatus = response.status
            })
            XCTAssertEqual(unauthenticatedApprovalStatus, .unauthorized)

            var approvalStatus: HTTPStatus = .internalServerError
            try await app.test(.POST, "oauth/device/approve", beforeRequest: { request in
                request.headers.add(name: .authorization, value: "Bearer \(accessToken)")
                try request.content.encode(DeviceCodeApprovalRequest(userCode: challenge.userCode))
            }, afterResponse: { response async in
                approvalStatus = response.status
            })
            XCTAssertEqual(approvalStatus, .ok)

            // RFC 8628 requires the client to wait at least the advertised interval
            // before its first poll as well as between subsequent polls.
            try await Task.sleep(nanoseconds: 5_100_000_000)
            var tokenResult: DeviceCodeTokenResponse?
            try await app.test(.POST, "oauth/device/token", beforeRequest: { request in
                request.headers.add(name: .contentType, value: "application/x-www-form-urlencoded")
                request.body = .init(string: "grant_type=urn%3Aietf%3Aparams%3Aoauth%3Agrant-type%3Adevice_code&device_code=\(challenge.deviceCode)&client_id=authplatform-cli")
            }, afterResponse: { response async in
                XCTAssertEqual(response.status, .ok)
                tokenResult = try? response.content.decode(DeviceCodeTokenResponse.self)
            })
            let tokens = try XCTUnwrap(tokenResult)
            XCTAssertEqual(tokens.tokenType, "Bearer")
            XCTAssertFalse(tokens.accessToken.isEmpty)
            XCTAssertFalse(tokens.refreshToken.isEmpty)

            var replayError: DeviceOAuthError?
            try await app.test(.POST, "oauth/device/token", beforeRequest: { request in
                request.headers.add(name: .contentType, value: "application/x-www-form-urlencoded")
                request.body = .init(string: "grant_type=urn%3Aietf%3Aparams%3Aoauth%3Agrant-type%3Adevice_code&device_code=\(challenge.deviceCode)&client_id=authplatform-cli")
            }, afterResponse: { response async in
                XCTAssertEqual(response.status, .badRequest)
                replayError = try? response.content.decode(DeviceOAuthError.self)
            })
            XCTAssertEqual(replayError?.error, "invalid_grant")
        } catch {
            try? await app.asyncShutdown()
            throw error
        }
        try await app.asyncShutdown()
    }
}
