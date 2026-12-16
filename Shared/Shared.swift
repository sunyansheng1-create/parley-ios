import Foundation
import MatrixRustSDK

enum Config {
    static let homeserver = "https://matrix.koifortune.top"
    static let appGroup = "group.com.hkkaifu.parley"
    static let pushGatewayURL = "https://im.koifortune.top/_matrix/push/v1/notify"
    static let pushAppID = "com.hkkaifu.parley.ios"
    static let appName = "Parley"
    static let serverName = "matrix.koifortune.top"
    /// Supplied automatically during in-app sign-up, so users never type an invite code.
    /// It only keeps drive-by bots away from the raw /register endpoint.
    static let registrationToken = "6f31e9d19e356158bf9ef520cec6e807"

    /// "alice" / "@alice" / "@alice:matrix.koifortune.top" -> "@alice:matrix.koifortune.top"
    static func fullUserId(_ input: String) -> String {
        var s = input.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if s.hasPrefix("@") { s.removeFirst() }
        if s.contains(":") { return "@" + s }
        return "@\(s):\(serverName)"
    }

    /// "@alice:matrix.koifortune.top" -> "alice"
    static func shortName(_ userId: String) -> String {
        var s = userId
        if s.hasPrefix("@") { s.removeFirst() }
        if let i = s.firstIndex(of: ":"), String(s[s.index(after: i)...]) == serverName { s = String(s[..<i]) }
        return s
    }

    /// Settings that the notification extension also needs (message preview, sound).
    static var sharedDefaults: UserDefaults { UserDefaults(suiteName: appGroup) ?? .standard }
    static let callBase = "https://im.koifortune.top/call/v1"

    static var containerURL: URL {
        if let url = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup) {
            return url
        }
        // Fallback for builds without the App Group entitlement (e.g. unsigned simulator builds).
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    }

    static var dataDir: URL { containerURL.appendingPathComponent("matrix-data", isDirectory: true) }
    static var cacheDir: URL { containerURL.appendingPathComponent("matrix-cache", isDirectory: true) }
}

/// The session persisted in the shared App Group container so the app and the
/// notification service extension use the same login.
struct StoredSession: Codable {
    var accessToken: String
    var refreshToken: String?
    var userId: String
    var deviceId: String
    var homeserverUrl: String
    var oauthData: String?
    var slidingSync: String
    var passphrase: String

    init(session: Session, passphrase: String) {
        accessToken = session.accessToken
        refreshToken = session.refreshToken
        userId = session.userId
        deviceId = session.deviceId
        homeserverUrl = session.homeserverUrl
        oauthData = session.oauthData
        slidingSync = StoredSession.encode(session.slidingSyncVersion)
        self.passphrase = passphrase
    }

    var sdkSession: Session {
        Session(accessToken: accessToken,
                refreshToken: refreshToken,
                userId: userId,
                deviceId: deviceId,
                homeserverUrl: homeserverUrl,
                oauthData: oauthData,
                slidingSyncVersion: StoredSession.decode(slidingSync))
    }

    static func encode(_ v: SlidingSyncVersion) -> String {
        switch v {
        case .none: return "none"
        case .unstable: return "unstable"
        case .stable: return "stable"
        }
    }

    static func decode(_ s: String) -> SlidingSyncVersion {
        switch s {
        case "stable": return .stable
        case "none": return .none
        default: return .unstable
        }
    }
}

enum SessionStore {
    static var fileURL: URL { Config.containerURL.appendingPathComponent("session.json") }

    static func load() -> StoredSession? {
        guard let data = try? Data(contentsOf: fileURL) else { return nil }
        return try? JSONDecoder().decode(StoredSession.self, from: data)
    }

    static func save(_ s: StoredSession) {
        guard let data = try? JSONEncoder().encode(s) else { return }
        try? FileManager.default.createDirectory(at: Config.containerURL, withIntermediateDirectories: true)
        try? data.write(to: fileURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    static func clear() {
        try? FileManager.default.removeItem(at: fileURL)
        try? FileManager.default.removeItem(at: Config.dataDir)
        try? FileManager.default.removeItem(at: Config.cacheDir)
    }
}

final class SessionDelegate: ClientSessionDelegate, @unchecked Sendable {
    func retrieveSessionFromKeychain(userId: String) throws -> Session {
        guard let s = SessionStore.load() else {
            throw NSError(domain: "Parley", code: 1, userInfo: [NSLocalizedDescriptionKey: "No stored session"])
        }
        return s.sdkSession
    }

    func saveSessionInKeychain(session: Session) {
        let passphrase = SessionStore.load()?.passphrase ?? ""
        SessionStore.save(StoredSession(session: session, passphrase: passphrase))
    }
}

enum ClientFactory {
    private static var tracingStarted = false
    private static let lock = NSLock()

    static func startTracing() {
        lock.lock(); defer { lock.unlock() }
        if tracingStarted { return }
        tracingStarted = true
        let cfg = TracingConfiguration(logLevel: .info,
                                       traceLogPacks: [],
                                       extraTargets: [],
                                       writeToStdoutOrSystem: true,
                                       writeToFiles: nil,
                                       sentryConfig: nil)
        try? initPlatform(config: cfg, useLightweightTokioRuntime: false)
    }

    static func builder(holder: String, passphrase: String, constrained: Bool = false) -> ClientBuilder {
        startTracing()
        try? FileManager.default.createDirectory(at: Config.dataDir, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: Config.cacheDir, withIntermediateDirectories: true)
        var b = ClientBuilder()
            .sqliteStore(config: SqliteStoreBuilder(dataPath: Config.dataDir.path, cachePath: Config.cacheDir.path)
                .passphrase(passphrase: passphrase))
            .crossProcessLockConfig(crossProcessLockConfig: .multiProcess(holderName: holder))
            .slidingSyncVersionBuilder(versionBuilder: .discover)
            .autoEnableCrossSigning(autoEnableCrossSigning: true)
            .autoEnableBackups(autoEnableBackups: true)
            .setSessionDelegate(sessionDelegate: SessionDelegate())
        if constrained { b = b.systemIsMemoryConstrained() }
        return b
    }

    /// Build a client from the persisted session.
    static func restore(holder: String,
                        stored: StoredSession,
                        roomLoadSettings: RoomLoadSettings = .all,
                        constrained: Bool = false) async throws -> Client {
        let client = try await builder(holder: holder, passphrase: stored.passphrase, constrained: constrained)
            .homeserverUrl(url: stored.homeserverUrl)
            .build()
        try await client.restoreSessionWith(session: stored.sdkSession, roomLoadSettings: roomLoadSettings)
        return client
    }
}
