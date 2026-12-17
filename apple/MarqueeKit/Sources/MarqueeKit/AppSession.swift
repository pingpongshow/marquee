import Foundation
import HTTPTypes
import MarqueeAPI
import Network
import Observation
import OpenAPIRuntime
import OpenAPIURLSession
#if canImport(UIKit)
import UIKit
#endif

public typealias Schemas = Components.Schemas
public typealias Item = Components.Schemas.ItemSummary
public typealias ItemDetail = Components.Schemas.ItemDetail
public typealias User = Components.Schemas.User

/// Errors shown to people, with the server's own message when it sent one.
public struct MarqueeError: LocalizedError, Sendable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

/// Sign-in needs the code from an authenticator app (two-factor, USER-9).
public struct TwoFactorRequired: LocalizedError, Sendable {
    public var errorDescription: String? { t("Enter the code from your authenticator app.") }
}

/// The signed-in token, readable from the networking threads.
final class TokenBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: String?
    var token: String? {
        get { lock.lock(); defer { lock.unlock() }; return value }
        set { lock.lock(); value = newValue; lock.unlock() }
    }
}

/// Adds the bearer token to every API request.
struct AuthMiddleware: ClientMiddleware {
    let token: @Sendable () -> String?
    /// The token of the person whose playback is being ended, for requests made (and tasks
    /// started) while it ends: they finish after the token has changed to the next person's, or
    /// to none, and with it the server refused them, so its sessions ran on until they timed out.
    @TaskLocal static var leaving: String?

    func intercept(_ request: HTTPRequest, body: HTTPBody?, baseURL: URL, operationID: String,
                   next: @Sendable (HTTPRequest, HTTPBody?, URL) async throws -> (HTTPResponse, HTTPBody?)) async throws -> (HTTPResponse, HTTPBody?) {
        var request = request
        if let t = Self.leaving ?? token() { request.headerFields[.authorization] = "Bearer \(t)" }
        // Text the server writes (errors, row titles) comes back in the app's language.
        request.headerFields[.acceptLanguage] = I18nCatalog.current.tag
        return try await next(request, body, baseURL)
    }
}

/// The server sends RFC 3339 dates with or without fractional seconds.
struct FlexibleDateTranscoder: DateTranscoder {
    func encode(_ date: Date) throws -> String { date.formatted(.iso8601) }
    func decode(_ string: String) throws -> Date {
        if let d = try? Date(string, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)) { return d }
        if let d = try? Date(string, strategy: .iso8601) { return d }
        throw MarqueeError("Unreadable date \(string)")
    }
}

/// Everything about the current connection: which server, which address, who's signed in.
@MainActor @Observable
public final class AppSession {
    public enum State: Equatable { case noServer, connecting, signedOut, signedIn }

    public private(set) var state: State = .noServer
    public private(set) var server: ServerRecord?
    /// The address in use (LAN or Tailscale).
    public private(set) var baseURL: URL?
    public private(set) var info: Schemas.SystemInfo?
    /// Muse shows unless an admin turned it off on this server (an older server doesn't say).
    public var museOn: Bool { info?.muse != false }
    public private(set) var me: User? {
        didSet {
            // Keep the image key, so image URLs use it from the start next time.
            if let key = me?.imageKey, !key.isEmpty, key != imageKey {
                imageKey = key
                if let id = server?.id { ServerStore.setImageKey(key, for: id) }
            }
            // Changes made offline are tagged with this person (USER-18).
            if let user = me?.id, let id = server?.id { OfflineSync.rememberUser(user, server: id) }
        }
    }
    /// The image key (D85) for the signed-in person, remembered across launches.
    private var imageKey: String?
    public private(set) var lastError: String?
    public private(set) var client: Client?
    /// For requests the server holds open (watch together's long polls).
    public private(set) var longPollClient: Client?
    /// True while the address is being re-checked in the background (the app stays usable).
    public private(set) var isReconnecting = false
    /// The server can't be reached (see ServerReachability): the app shows what's downloaded
    /// until it can, and signs nobody out. Only changes when it flips, so what reads it doesn't
    /// redraw at every check.
    public private(set) var isOffline = false
    /// On mobile data (or a phone's hotspot): music is asked for at a lower bitrate, so a slow
    /// connection doesn't run out of song part-way.
    @ObservationIgnored public private(set) var onMobileData = false
    /// Whether the last check of the addresses reached the server.
    @ObservationIgnored public private(set) var lastCheckReached = false
    /// Called when the signed-in person goes away or changes (sign out, profile switch,
    /// forgetting the server), so playback that belongs to them can stop.
    @ObservationIgnored public var onUserChange: (() -> Void)?
    /// Waits (briefly) for what `onUserChange` started to reach the server: signing out ends the
    /// token once it has.
    @ObservationIgnored public var userPlaybackEnded: (() async -> Void)?

    private let tokenBox = TokenBox()
    private var token: String? {
        get { tokenBox.token }
        set { tokenBox.token = newValue }
    }
    private let pathMonitor = NWPathMonitor()
    /// The last network seen: its status and the kinds of interface in use.
    @ObservationIgnored private var lastPath: String?
    @ObservationIgnored private var pathDebounce: Task<Void, Never>?
    @ObservationIgnored private var reconnectTask: Task<Void, Never>?
    /// The server `reconnectTask` is connecting to.
    @ObservationIgnored private var reconnectServerID: String?
    @ObservationIgnored private var reachability = ServerReachability()
    /// A check of the addresses waiting to happen (a failed request, a failed check to confirm).
    @ObservationIgnored private var checkSoon: Task<Void, Never>?
    /// While offline: keeps checking, so the app comes back by itself.
    @ObservationIgnored private var offlineChecks: Task<Void, Never>?
    /// The URL sessions behind `client` and `longPollClient`, invalidated when they're replaced.
    @ObservationIgnored private var urlSessions: [URLSession] = []

    public init() {
        OfflineSync.shared.app = self
        if let id = ServerStore.currentServerID, let s = ServerStore.servers.first(where: { $0.id == id }) {
            server = s
            token = ServerStore.token(for: s.id)
            imageKey = token == nil ? nil : ServerStore.imageKey(for: s.id)
            state = .connecting
            Task { await reconnect() }
        }
        // Re-check the address when the network changes (Wi-Fi ↔ cellular, leaving home).
        // Path updates come in bursts and often repeat the same network, so they're
        // debounced and only a real change re-probes.
        pathMonitor.pathUpdateHandler = { [weak self] path in
            let kinds: [NWInterface.InterfaceType] = [.wifi, .cellular, .wiredEthernet, .other, .loopback]
            let signature = "\(path.status)|" + kinds.filter { path.usesInterfaceType($0) }.map { "\($0)" }.joined(separator: ",")
                + "|" + path.availableInterfaces.map(\.name).joined(separator: ",")
            let satisfied = path.status == .satisfied
            let mobile = path.isExpensive || path.usesInterfaceType(.cellular)
            Task { @MainActor in
                self?.onMobileData = mobile
                self?.pathChanged(signature, satisfied: satisfied)
            }
        }
        pathMonitor.start(queue: .global(qos: .utility))
    }

    private func pathChanged(_ signature: String, satisfied: Bool) {
        let first = lastPath == nil
        guard signature != lastPath else { return }
        lastPath = signature
        guard server != nil else { return }
        guard !first else {
            // The first check is already on its way; no network is known at once.
            if !satisfied { updateReachability { $0.networkChanged(satisfied: false) } }
            return
        }
        pathDebounce?.cancel()
        pathDebounce = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled, let self, self.server != nil else { return }
            self.updateReachability { $0.networkChanged(satisfied: satisfied) }
            await self.reconnect()
        }
    }

    // MARK: - Offline

    private func updateReachability(_ change: (inout ServerReachability) -> Void) {
        change(&reachability)
        if isOffline != reachability.isOffline { isOffline = reachability.isOffline }
        if isOffline { keepChecking() }
    }

    /// Checks the addresses shortly; several calls meanwhile make one check.
    private func checkAddresses(after seconds: Double) {
        guard checkSoon == nil else { return }
        checkSoon = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard let self else { return }
            self.checkSoon = nil
            guard self.server != nil else { return }
            await self.reconnect()
        }
    }

    /// While offline: 5 seconds between checks to begin with, up to half a minute.
    private func keepChecking() {
        guard offlineChecks == nil else { return }
        offlineChecks = Task { [weak self] in
            var wait = 5.0
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(wait))
                guard let self, self.isOffline, self.server != nil else { break }
                await self.reconnect()
                wait = min(30, wait * 1.5)
            }
            self?.offlineChecks = nil
        }
    }

    /// An API request failed for want of the network: one error isn't offline, so see whether
    /// the server still answers.
    private func requestFailedForNetwork() {
        guard server != nil, reachability.checkAfterRequestFailure else { return }
        checkAddresses(after: 1)
    }

    private func resetReachability() {
        reachability = ServerReachability()
        isOffline = false
    }

    // MARK: - Devices

    public static var deviceInfo: Schemas.DeviceInfo {
        #if os(tvOS)
        let platform: Schemas.DeviceInfo.PlatformPayload = .tvos
        let name = UIDevice.current.name
        #elseif os(iOS)
        let platform: Schemas.DeviceInfo.PlatformPayload = UIDevice.current.userInterfaceIdiom == .pad ? .ipados : .ios
        let name = UIDevice.current.name
        #else
        let platform: Schemas.DeviceInfo.PlatformPayload = .macos
        let name = Host.current().localizedName ?? "Mac"
        #endif
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        return .init(clientId: ServerStore.clientID, name: name, platform: platform, product: ServerStore.otherApp == nil ? "Marquee" : "DJm Studio", version: version)
    }

    // MARK: - Connecting

    private func makeClient(_ base: URL, timeout: TimeInterval = 20) -> (Client, URLSession) {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = timeout
        config.waitsForConnectivity = false
        let session = URLSession(configuration: config)
        let client = Client(serverURL: base.appending(path: "api/v1"),
                            configuration: .init(dateTranscoder: FlexibleDateTranscoder()),
                            transport: URLSessionTransport(configuration: .init(session: session)),
                            middlewares: [AuthMiddleware(token: { [box = tokenBox] in box.token })]
                                + (OfflineSync.simulateOffline ? [OfflineChangesMiddleware()] : [])
                                // Last: nearest the network, so it only sees real failures.
                                + [ReachabilityMiddleware { [weak self] in
                                    Task { @MainActor in self?.requestFailedForNetwork() }
                                }])
        return (client, session)
    }

    /// Uses `url` for the API clients: the current ones stay when the address hasn't changed;
    /// otherwise new ones replace them and the old sessions finish what they're doing and go.
    private func setClients(for url: URL) {
        if client != nil, longPollClient != nil, baseURL == url { return }
        dropClients()
        let (c, s) = makeClient(url)
        let (lp, ls) = makeClient(url, timeout: 45) // the server waits up to 25 s
        urlSessions = [s, ls]
        baseURL = url
        client = c
        longPollClient = lp
    }

    private func dropClients() {
        for s in urlSessions { s.finishTasksAndInvalidate() }
        urlSessions = []
        client = nil
        longPollClient = nil
    }

    /// Fetches /system/info from a URL with a short timeout.
    nonisolated static func probe(_ base: URL, timeout: TimeInterval = 2.5) async -> Schemas.SystemInfo? {
        var req = URLRequest(url: base.appending(path: "api/v1/system/info"))
        req.timeoutInterval = timeout
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        let dec = JSONDecoder()
        return try? dec.decode(Schemas.SystemInfo.self, from: data)
    }

    /// Adds a server by address (LAN or Tailscale) and makes it current.
    public func addServer(lan: String, remote: String) async throws {
        func parse(_ s: String) -> URL? {
            let t = s.trimmingCharacters(in: .whitespaces)
            guard !t.isEmpty else { return nil }
            var withScheme = t.contains("://") ? t : "http://\(t)"
            if URL(string: withScheme)?.port == nil, !t.contains(":") { withScheme += ":32500" }
            return URL(string: withScheme)
        }
        let lanURL = parse(lan), remoteURL = parse(remote)
        for url in [lanURL, remoteURL].compactMap({ $0 }) {
            if let info = await Self.probe(url, timeout: 6) {
                var record = ServerStore.servers.first(where: { $0.id == info.serverId }) ?? ServerRecord(id: info.serverId, name: info.serverName, lanURL: nil, remoteURL: nil)
                record.name = info.serverName
                if let lanURL { record.lanURL = lanURL }
                if let remoteURL { record.remoteURL = remoteURL }
                if info.networkClass == .remote, record.remoteURL == nil { record.remoteURL = url }
                if server?.id != record.id, me != nil { endUserPlayback() }
                use(record)
                await reconnect()
                return
            }
        }
        throw MarqueeError(t("Couldn't reach a Marquee server at that address."))
    }

    /// Adds a server found with Bonjour.
    public func addDiscovered(_ found: DiscoveredServer) async throws {
        try await addServer(lan: found.url.absoluteString, remote: "")
    }

    private func use(_ record: ServerRecord) {
        if server?.id != record.id {
            // Another server: the old one's clients mustn't carry this server's token, and its
            // person and details don't belong here.
            dropClients()
            baseURL = nil
            info = nil
            me = nil
            resetReachability()
        }
        // A reconnect already running is for the server as it was: the next one starts afresh.
        reconnectServerID = nil
        ServerStore.save(record)
        ServerStore.currentServerID = record.id
        server = record
        token = ServerStore.token(for: record.id)
        imageKey = token == nil ? nil : ServerStore.imageKey(for: record.id)
    }

    /// Picks the best address for the current network and checks the session. Calls while
    /// one is already running wait for it rather than starting another.
    /// Checks the addresses again (or joins a check under way) and says whether the server answered.
    public func serverReachable() async -> Bool {
        await reconnect()
        return lastCheckReached
    }

    public func reconnect() async {
        // Only a reconnect to the current server is joined: one still running for a server
        // that was forgotten or replaced meanwhile gives up when it notices, without connecting.
        if let running = reconnectTask, reconnectServerID != nil, reconnectServerID == server?.id { await running.value; return }
        let task = Task { await performReconnect() }
        reconnectTask = task
        reconnectServerID = server?.id
        await task.value
        if reconnectTask == task { reconnectTask = nil }
    }

    private func performReconnect() async {
        guard var record = server else { state = .noServer; return }
        // Only the first connection shows "Connecting…"; once there's a client the app stays
        // up (a playing video, where you are) while the address is re-checked. Started offline,
        // there's no client but the offline library is up: that stays too.
        if client == nil, !isOffline { state = .connecting }
        isReconnecting = true
        defer { isReconnecting = false }
        var chosen: (URL, Schemas.SystemInfo)?
        for url in record.candidates {
            if let info = await Self.probe(url) { chosen = (url, info); break }
        }
        guard let (url, info) = chosen, server?.id == record.id else {
            if server?.id == record.id {
                lastCheckReached = false
                lastError = t("Can't reach {server}. Check that you're on the home network or connected to Tailscale.", ["server": record.name])
                state = token == nil ? .signedOut : .signedIn
                updateReachability { $0.checked(reached: false) }
                // Not offline on one failed check: a second soon decides.
                if !isOffline { checkAddresses(after: 2) }
            }
            return
        }
        updateReachability { $0.checked(reached: true) }
        lastCheckReached = true
        // Learn the remote address the server advertises (Settings → Remote Access).
        if record.remoteURL == nil, let r = info.remoteUrl, let u = URL(string: r) {
            record.remoteURL = u
            ServerStore.save(record)
            server = record
        }
        lastError = nil
        setClients(for: url)
        self.info = info
        guard let c = client, let sentToken = token else { state = .signedOut; return }
        let response = try? await c.getMe()
        // The server, the person or the connection may have changed while /me was asked
        // (forgetting the server, signing out, a newer reconnect): this answer is stale then.
        guard server?.id == record.id, let current = token, current == sentToken else { return }
        switch response {
        case .ok(let ok):
            if let user = try? ok.body.json { update(me: user) }
            state = .signedIn
            // Back in touch: send what was changed while offline (USER-18).
            Task { await OfflineSync.shared.flush() }
        case .unauthorized:
            signOutLocally()
        default:
            state = .signedIn // unreachable or a server error: stay signed in with what's known
        }
    }

    // MARK: - Signing in

    private func signedIn(_ auth: Schemas.AuthResult) {
        if let old = me?.id, old != auth.user.id { endUserPlayback() }
        if me?.id != auth.user.id { forgetImageKey() } // another person's key; theirs comes with /me
        token = auth.token
        if let id = server?.id { ServerStore.setToken(auth.token, for: id) }
        me = auth.user
        state = .signedIn
        // The image key only comes with /me.
        Task {
            await refreshMe()
            await OfflineSync.shared.flush()
        }
    }

    public func signIn(username: String, password: String, totpCode: String? = nil) async throws {
        guard let client else { throw MarqueeError(t("Not connected")) }
        switch try await client.login(body: .json(.init(username: username, password: password, totpCode: totpCode, device: Self.deviceInfo))) {
        case .ok(let ok): signedIn(try ok.body.json)
        case .unauthorized(let r):
            switch try? r.body.json.code {
            case "totp_required": throw TwoFactorRequired()
            case "invalid_totp": throw MarqueeError(t("That code didn't work. Try the newest one."))
            default: throw MarqueeError(t("Incorrect username or password."))
            }
        case .tooManyRequests(let r): throw MarqueeError((try? r.body.json.message) ?? t("Too many attempts. Wait a minute."))
        default: throw MarqueeError(t("Sign-in failed."))
        }
    }

    public func profiles() async throws -> [Schemas.Profile] {
        guard let client else { return [] }
        return try await client.listSignInProfiles().ok.body.json
    }

    /// PIN sign-in from the "Who's watching?" picker.
    public func pinSignIn(userID: Int64, pin: String?, password: String? = nil, totpCode: String? = nil) async throws {
        guard let client else { throw MarqueeError(t("Not connected")) }
        switch try await client.pinLogin(body: .json(.init(userId: userID, pin: pin, password: password, totpCode: totpCode, device: Self.deviceInfo))) {
        case .ok(let ok): signedIn(try ok.body.json)
        case .unauthorized(let r):
            if (try? r.body.json.code) == "totp_required" { throw TwoFactorRequired() }
            throw MarqueeError((try? r.body.json.message) ?? t("Incorrect PIN."))
        case .forbidden(let r): throw MarqueeError((try? r.body.json.message) ?? t("PIN sign-in isn't allowed here."))
        case .tooManyRequests(let r): throw MarqueeError((try? r.body.json.message) ?? t("Too many attempts."))
        default: throw MarqueeError(t("Sign-in failed."))
        }
    }

    /// Quick Connect: returns the code to show; call `pollQuickConnect` until it succeeds.
    public func startQuickConnect() async throws -> Schemas.QuickConnectStart {
        guard let client else { throw MarqueeError(t("Not connected")) }
        return try await client.startQuickConnect(body: .json(.init(device: Self.deviceInfo))).ok.body.json
    }

    /// Returns true once approved (and signs in), false while pending; throws when expired.
    public func pollQuickConnect(secret: String) async throws -> Bool {
        guard let client else { throw MarqueeError(t("Not connected")) }
        let st = try await client.pollQuickConnect(path: .init(secret: secret)).ok.body.json
        switch st.status {
        case .approved:
            if let auth = st.auth { signedIn(auth); return true }
            throw MarqueeError(t("Approval failed."))
        case .pending: return false
        case .expired: throw MarqueeError(t("The code expired."))
        }
    }

    /// Switches to another profile on this device (PIN where needed).
    public func switchProfile(to userID: Int64, pin: String?, password: String?) async throws {
        guard let client else { return }
        switch try await client.switchProfile(path: .init(userId: userID), body: .json(.init(pin: pin, password: password, device: Self.deviceInfo))) {
        case .ok(let ok): signedIn(try ok.body.json)
        case .unauthorized(let r): throw MarqueeError((try? r.body.json.message) ?? t("Incorrect PIN."))
        case .tooManyRequests(let r): throw MarqueeError((try? r.body.json.message) ?? t("Too many attempts."))
        default: throw MarqueeError(t("Couldn't switch profile."))
        }
    }

    public func signOut() async {
        // Their playback ends first, while the token still works.
        endUserPlayback()
        await userPlaybackEnded?()
        _ = try? await client?.logout()
        signOutLocally()
    }

    /// Ends the signed-in person's playback (onUserChange) as them: its requests go with their
    /// token, though it changes before they're sent.
    private func endUserPlayback() {
        AuthMiddleware.$leaving.withValue(token) { onUserChange?() }
    }

    private func signOutLocally() {
        endUserPlayback()
        token = nil
        me = nil
        forgetImageKey()
        if let id = server?.id { ServerStore.setToken(nil, for: id) }
        state = server == nil ? .noServer : .signedOut
    }

    public func forgetServer() {
        endUserPlayback()
        if let id = server?.id { ServerStore.forget(id) }
        server = nil
        reconnectServerID = nil
        resetReachability()
        // What's ending (a room's Stop, the last reports) goes on the connection it started on,
        // so that connection stays until it has.
        let sessions = urlSessions
        urlSessions = []
        let ended = userPlaybackEnded
        Task {
            await ended?()
            for s in sessions { s.finishTasksAndInvalidate() }
        }
        dropClients()
        baseURL = nil
        info = nil
        token = nil
        me = nil
        imageKey = nil
        state = .noServer
    }

    private func forgetImageKey() {
        imageKey = nil
        if let id = server?.id { ServerStore.setImageKey(nil, for: id) }
    }

    public func refreshMe() async {
        let sentToken = token
        guard let me = try? await client?.getMe().ok.body.json else { return }
        // Signed out, or another person signed in, while it was asked: the answer is stale.
        guard sentToken != nil, token == sentToken else { return }
        update(me: me)
    }

    /// Takes a fresh /me unless only its last-seen time moved: the app's pages and every poster
    /// read who's signed in, and would all redraw for nothing each time the app came back.
    private func update(me fresh: User) {
        var a = fresh, b = me
        a.lastSeenAt = nil
        b?.lastSeenAt = nil
        if a != b { me = fresh }
    }

    /// Fetches /system/info again: the admin may have changed a switch it carries, such as
    /// rating requests (USER-19). Called when the app returns to the foreground.
    public func refreshInfo() async {
        guard let url = baseURL, let fresh = await Self.probe(url), baseURL == url else { return }
        info = fresh
    }

    // MARK: - URLs

    /// How image, person photo and avatar URLs authenticate: the image key from /me (D85),
    /// which grants those images and nothing else, or the token until the key is known.
    /// The stored key, which `me` keeps up to date, so artwork doesn't depend on the rest of `me`.
    private var imageAuth: URLQueryItem {
        if let imageKey { return .init(name: "key", value: imageKey) }
        return .init(name: "token", value: token)
    }

    private static var displayScale: Int {
        #if canImport(UIKit)
        max(1, Int(UITraitCollection.current.displayScale.rounded()))
        #else
        2
        #endif
    }

    /// Artwork URL usable directly (images authenticate with the image key). `width` is in
    /// points; the URL asks for that many pixels times the screen scale.
    public func imageURL(_ artworkID: Int64?, width: Int) -> URL? {
        imageURL(artworkID, pixels: width * Self.displayScale)
    }

    /// Artwork URL for an exact pixel width.
    public func imageURL(_ artworkID: Int64?, pixels: Int) -> URL? {
        guard let artworkID, let baseURL else { return nil }
        var c = URLComponents(url: baseURL.appending(path: "api/v1/images/\(artworkID)"), resolvingAgainstBaseURL: false)!
        c.queryItems = [.init(name: "w", value: String(max(1, pixels))), imageAuth]
        return c.url
    }

    /// A stable cache key for an artwork image at a width (points): the same on every address
    /// (LAN or Tailscale) and whether the URL carries the token or the image key, so switching
    /// networks or learning the key doesn't download everything again.
    public func imageCacheKey(_ artworkID: Int64?, width: Int) -> String? {
        guard let artworkID else { return nil }
        return "\(server?.id ?? "-")/art/\(artworkID)/w\(width * Self.displayScale)"
    }

    /// Whether image URLs authenticate with the image key (true) or still with the bearer
    /// token (false: /me hasn't answered yet). Token URLs shouldn't go into a disk cache.
    public var imageURLsUseKey: Bool { imageKey != nil }

    /// The picture its owner gave a playlist or collection (MUSIC-30); nil when it has none
    /// and shows the mosaic. The version is in the URL, so a changed picture loads again.
    public func playlistImageURL(_ playlist: Components.Schemas.Playlist, width: Int) -> URL? {
        guard let version = playlist.imageVersion, let baseURL else { return nil }
        var c = URLComponents(url: baseURL.appending(path: "api/v1/playlists/\(playlist.id)/image"), resolvingAgainstBaseURL: false)!
        c.queryItems = [.init(name: "w", value: String(max(1, width * Self.displayScale))), .init(name: "v", value: version), imageAuth]
        return c.url
    }

    public func personPhotoURL(_ personID: Int64, width: Int) -> URL? {
        guard let baseURL else { return nil }
        var c = URLComponents(url: baseURL.appending(path: "api/v1/people/\(personID)/photo"), resolvingAgainstBaseURL: false)!
        c.queryItems = [.init(name: "w", value: String(width * 2)), imageAuth]
        return c.url
    }

    /// Resolves a server-relative URL (avatars, stream URLs) against the current address.
    public func absolute(_ path: String?) -> URL? {
        guard let path, let baseURL else { return nil }
        if let u = URL(string: path), u.scheme != nil { return u }
        var c = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)!
        let parts = path.split(separator: "?", maxSplits: 1)
        c.path = String(parts[0])
        var items = parts.count > 1 ? (URLComponents(string: "?" + parts[1])?.queryItems ?? []) : []
        if path.hasPrefix("/api/v1/users/") { items.append(imageAuth) } // avatars
        c.queryItems = items.isEmpty ? nil : items
        return c.url
    }

    /// A server URL that authenticates with the token parameter (downloads, which run in
    /// the background where the API middleware doesn't apply).
    public func authorizedURL(_ path: String) -> URL? {
        guard let u = absolute(path), var c = URLComponents(url: u, resolvingAgainstBaseURL: false) else { return nil }
        c.queryItems = (c.queryItems ?? []) + [.init(name: "token", value: token)]
        return c.url
    }

    public var isRemote: Bool { info?.networkClass == .remote }
}
