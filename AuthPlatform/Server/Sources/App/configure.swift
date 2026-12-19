import Fluent
import FluentPostgresDriver
import Vapor

func configure(_ app: Application, emailSender: AuthEmailSender? = nil) async throws {
    guard let databaseURL = Environment.get("DATABASE_URL"), !databaseURL.isEmpty else {
        throw Abort(.internalServerError, reason: "DATABASE_URL must be configured as a PostgreSQL URL.")
    }

    try app.databases.use(.postgres(url: databaseURL), as: .psql)

    app.http.server.configuration.hostname = Environment.get("HOST") ?? "127.0.0.1"
    app.http.server.configuration.port = Environment.get("PORT").flatMap(Int.init) ?? 8080

    // Browser access is disabled unless an exact HTTPS origin is explicitly configured.
    // This keeps existing native/server clients unchanged and avoids wildcard CORS.
    if let configuredOrigin = Environment.get("AUTH_WEB_ORIGIN")?
        .trimmingCharacters(in: .whitespacesAndNewlines),
       !configuredOrigin.isEmpty {
        guard let originComponents = URLComponents(string: configuredOrigin),
              originComponents.scheme == "https",
              let host = originComponents.host,
              originComponents.user == nil,
              originComponents.password == nil,
              originComponents.path.isEmpty || originComponents.path == "/",
              originComponents.query == nil,
              originComponents.fragment == nil
        else {
            throw Abort(.internalServerError, reason: "AUTH_WEB_ORIGIN must be an exact HTTPS origin without credentials, a path, query, or fragment.")
        }

        let allowedOrigin = "https://\(host.lowercased())"
            + (originComponents.port.map { ":\($0)" } ?? "")
        let cors = CORSMiddleware(configuration: .init(
            allowedOrigin: .custom(allowedOrigin),
            allowedMethods: [.GET, .POST, .DELETE, .OPTIONS],
            allowedHeaders: [
                .accept, .authorization, .contentType, .origin,
                HTTPHeaders.Name("X-AuthPlatform-Device-Nonce"),
                HTTPHeaders.Name("X-AuthPlatform-Device-Timestamp"),
                HTTPHeaders.Name("X-AuthPlatform-Device-Signature")
            ],
            allowCredentials: false,
            cacheExpiration: 300
        ))
        app.middleware.use(cors, at: .beginning)
    }

    app.migrations.add(CreateIdentitySchema())
    app.migrations.add(AddRefreshTokenHistory())
    app.migrations.add(AddAuthSecurityTables())
    app.migrations.add(CreateEncryptedVaultItems())
    app.migrations.add(AddEncryptedVaultItemVersion())
    app.migrations.add(AddDeviceBindings())
    app.migrations.add(AddOAuthDeviceAuthorizations())
    app.middleware.use(AuthRateLimitMiddleware(maximumRequests: 120, windowSeconds: 60))
    try routes(app, emailSender: emailSender)
}
