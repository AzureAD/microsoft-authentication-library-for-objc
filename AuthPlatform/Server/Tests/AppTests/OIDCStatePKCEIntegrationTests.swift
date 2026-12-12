import XCTest
import Vapor
import Fluent
@testable import App

final class OIDCStatePKCEIntegrationTests: XCTestCase {
    func testPKCEChallengeMatchesRFC7636S256Vector() throws {
        let verifier = "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"
        XCTAssertEqual(
            try oidcPKCEChallenge(for: verifier),
            "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM"
        )
    }

    func testPKCERejectsMalformedVerifiers() {
        XCTAssertFalse(isValidOIDCCodeVerifier(""))
        XCTAssertFalse(isValidOIDCCodeVerifier(String(repeating: "a", count: 42)))
        XCTAssertFalse(isValidOIDCCodeVerifier(String(repeating: "a", count: 129)))
        XCTAssertFalse(isValidOIDCCodeVerifier(String(repeating: "a", count: 42) + "/"))
        XCTAssertTrue(isValidOIDCCodeVerifier(String(repeating: "a", count: 43)))
        XCTAssertTrue(isValidOIDCCodeVerifier(String(repeating: "A-z_~.", count: 21)))
    }

    func testStateIsBoundToProviderAndBrowserSession() async throws {
        let app = try await makeTestApplication()
        addTeardownBlock { try await app.asyncShutdown() }

        let state = secureToken()
        let browserSession = secureToken()
        let transaction = try await insertTransaction(
            on: app,
            state: state,
            browserSession: browserSession
        )

        let wrongSession = try await consumeOIDCTransaction(
            state: state,
            provider: "microsoft",
            browserSession: secureToken(),
            on: app.db
        )
        XCTAssertNil(wrongSession)

        let wrongProvider = try await consumeOIDCTransaction(
            state: state,
            provider: "openai",
            browserSession: browserSession,
            on: app.db
        )
        XCTAssertNil(wrongProvider)

        let persisted = try await OIDCLoginTransaction.find(try XCTUnwrap(transaction.id), on: app.db)
        XCTAssertNotEqual(persisted?.stateHash, state, "Only a digest of OAuth state may be persisted.")
        XCTAssertNil(persisted?.consumedAt, "Rejected attempts must not consume a valid transaction.")

        let valid = try await consumeOIDCTransaction(
            state: state,
            provider: "microsoft",
            browserSession: browserSession,
            on: app.db
        )
        XCTAssertEqual(valid?.provider, "microsoft")
        XCTAssertEqual(valid?.codeVerifier, transaction.codeVerifier)
    }

    func testMalformedStoredPKCEVerifierCannotReachCodeExchange() async throws {
        let app = try await makeTestApplication()
        addTeardownBlock { try await app.asyncShutdown() }

        let state = secureToken()
        let browserSession = secureToken()
        let transaction = try await insertTransaction(
            on: app,
            state: state,
            browserSession: browserSession
        )
        transaction.codeVerifier = "invalid/verifier"
        try await transaction.save(on: app.db)

        let result = try await consumeOIDCTransaction(
            state: state,
            provider: "microsoft",
            browserSession: browserSession,
            on: app.db
        )
        XCTAssertNil(result, "A malformed verifier must be rejected before the callback exchanges its code.")

        let persisted = try await OIDCLoginTransaction.find(try XCTUnwrap(transaction.id), on: app.db)
        XCTAssertNil(persisted?.consumedAt)
    }

    func testExpiredStateCannotBeConsumed() async throws {
        let app = try await makeTestApplication()
        addTeardownBlock { try await app.asyncShutdown() }

        let state = secureToken()
        let browserSession = secureToken()
        let transaction = try await insertTransaction(
            on: app,
            state: state,
            browserSession: browserSession,
            expiresAt: Date().addingTimeInterval(-1)
        )

        let result = try await consumeOIDCTransaction(
            state: state,
            provider: "microsoft",
            browserSession: browserSession,
            on: app.db
        )
        XCTAssertNil(result)

        let persisted = try await OIDCLoginTransaction.find(try XCTUnwrap(transaction.id), on: app.db)
        XCTAssertNil(persisted?.consumedAt)
    }

    func testConcurrentStateReplayAllowsExactlyOneConsumption() async throws {
        let app = try await makeTestApplication()
        addTeardownBlock { try await app.asyncShutdown() }

        let state = secureToken()
        let browserSession = secureToken()
        _ = try await insertTransaction(on: app, state: state, browserSession: browserSession)

        async let first = consumeOIDCTransaction(
            state: state,
            provider: "microsoft",
            browserSession: browserSession,
            on: app.db
        )
        async let second = consumeOIDCTransaction(
            state: state,
            provider: "microsoft",
            browserSession: browserSession,
            on: app.db
        )
        let (firstResult, secondResult) = try await (first, second)
        XCTAssertEqual([firstResult, secondResult].compactMap { $0 }.count, 1)
    }

    private func makeTestApplication() async throws -> Application {
        guard let databaseURL = Environment.get("DATABASE_URL"), !databaseURL.isEmpty else {
            throw XCTSkip("Set DATABASE_URL to a disposable PostgreSQL test database.")
        }
        let app = try await Application.make(.testing)
        do {
            try await configure(app)
            try await app.autoMigrate()
            return app
        } catch {
            try? await app.asyncShutdown()
            throw error
        }
    }

    @discardableResult
    private func insertTransaction(
        on app: Application,
        state: String,
        browserSession: String,
        expiresAt: Date = Date().addingTimeInterval(600)
    ) async throws -> OIDCLoginTransaction {
        let transaction = OIDCLoginTransaction()
        transaction.provider = "microsoft"
        transaction.stateHash = tokenDigest(state)
        transaction.browserSessionHash = tokenDigest(browserSession)
        transaction.nonce = secureToken()
        transaction.codeVerifier = secureToken()
        transaction.redirectURI = "http://localhost:3000/v1/oidc/microsoft/callback"
        transaction.expiresAt = expiresAt
        try await transaction.save(on: app.db)
        return transaction
    }
}
