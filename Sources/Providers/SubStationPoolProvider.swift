import Foundation
import os

/// One ring per Anthropic account SubStation rotates requests through.
///
/// Reads the same usage endpoint `ClaudeOAuthProvider` reads — the numbers are
/// still Anthropic's, so this is `.official` too. The only thing that differs
/// is where the bearer token comes from: SubStation's own token-pool file
/// rather than a keychain item Claude Code manages. See
/// `SUBSTATION-PROVIDER-PLAN.md` for the shape this was designed against.
actor SubStationPoolProvider: UsageProvider {
    nonisolated let id: String
    nonisolated let displayName: String
    nonisolated let glyph = ProviderGlyph.claude

    /// The pool entry's own `id` (e.g. `"acct2-dsskerritt11"`) — distinct from
    /// `id`, which is namespaced so it can never collide with the
    /// keychain-backed `"claude"` provider if both are shown at once.
    private let entryID: String
    private let tokenPoolURL: URL
    private let poolStateURL: URL

    private let endpoint = URL(string: "https://api.anthropic.com/api/oauth/usage")!
    private let session: URLSession
    private let archive: UsageArchive

    /// Set when the endpoint (or the pool's own cooldown) says to wait. Until
    /// it passes, refreshes are skipped without touching the network — same
    /// bargain `ClaudeOAuthProvider` makes.
    private var retryNoEarlierThan: Date?
    private var consecutiveRateLimits = 0

    init(entryID: String,
         displayName: String,
         tokenPoolURL: URL = SubStationPoolProvider.defaultTokenPoolURL,
         poolStateURL: URL = SubStationPoolProvider.defaultPoolStateURL,
         session: URLSession = .shared,
         archive: UsageArchive = UsageArchive()) {
        self.entryID = entryID
        self.id = "substation-\(entryID)"
        self.displayName = displayName
        self.tokenPoolURL = tokenPoolURL
        self.poolStateURL = poolStateURL
        self.session = session
        self.archive = archive
        self.retryNoEarlierThan = archive.loadBackoffUntil(providerID: self.id)
    }

    static let defaultTokenPoolURL = URL(fileURLWithPath: NSHomeDirectory())
        .appendingPathComponent(".substation/token-pool.json")
    static let defaultPoolStateURL = URL(fileURLWithPath: NSHomeDirectory())
        .appendingPathComponent(".substation/pool-state.json")

    /// One instance per `anthropic` entry in the token pool, in file order —
    /// the same shape `ClaudeOAuthProvider` uses for multiple `ClaudeProfile`s.
    /// `token-pool.json` also carries live secrets for other providers (an
    /// OpenAI refresh token among them), which is why this filters to
    /// `provider == "anthropic"` rather than reading every entry it finds.
    static func loadAll(tokenPoolURL: URL = defaultTokenPoolURL,
                         poolStateURL: URL = defaultPoolStateURL) -> [SubStationPoolProvider] {
        guard let pool = TokenPool.load(from: tokenPoolURL) else { return [] }
        return pool.tokens
            .filter { $0.provider == "anthropic" }
            .map { entry in
                SubStationPoolProvider(
                    entryID: entry.id,
                    displayName: entry.id,
                    tokenPoolURL: tokenPoolURL,
                    poolStateURL: poolStateURL
                )
            }
    }

    func fetchSnapshot() async throws -> ProviderSnapshot {
        if let retryNoEarlierThan, retryNoEarlierThan > Date() {
            let remaining = retryNoEarlierThan.timeIntervalSinceNow
            Log.usage.debug("\(self.id, privacy: .public): skipping fetch, backing off for \(remaining, format: .fixed(precision: 0))s")
            throw UsageProviderError.rateLimited(retryAfter: remaining)
        }

        // Health bookkeeping is re-read on every fetch, not cached: it is an
        // ordinary file SubStation itself rewrites on every rotation, not
        // something this app owns a copy of. It carries no usage percentage —
        // only whether the live fetch below is worth attempting at all.
        if let health = PoolState.load(from: poolStateURL)?.entry(withID: entryID) {
            if health.dead {
                throw UsageProviderError.nothingMetered("Marked dead in the pool")
            }
            if let cooldownUntil = health.cooldownDate, cooldownUntil > Date() {
                throw UsageProviderError.rateLimited(retryAfter: cooldownUntil.timeIntervalSinceNow)
            }
        }

        do {
            let snapshot = try await fetch()
            retryNoEarlierThan = nil
            consecutiveRateLimits = 0
            archive.saveBackoffUntil(nil, providerID: id)
            return snapshot
        } catch let error as UsageProviderError {
            if case .rateLimited(let retryAfter) = error {
                consecutiveRateLimits += 1
                retryNoEarlierThan = Date().addingTimeInterval(retryAfter)
                archive.saveBackoffUntil(retryNoEarlierThan, providerID: id)
            }
            throw error
        }
    }

    private func fetch() async throws -> ProviderSnapshot {
        guard let token = currentToken() else {
            // The pool file exists but no longer carries this entry — the
            // account was rotated out from under this instance.
            throw UsageProviderError.needsAuth
        }

        var request = URLRequest(url: endpoint)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("oauth-2025-04-20", forHTTPHeaderField: "anthropic-beta")
        request.timeoutInterval = 15

        Log.usage.debug("\(self.id, privacy: .public): GET /api/oauth/usage")
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0

        if status == 401 || status == 403 {
            // Rejected but unexpired: SubStation's copy has gone stale or the
            // account behind it was pulled. Not this app's credential to
            // refresh — the next pool read will pick up whatever SubStation
            // rotates in next.
            throw UsageProviderError.needsAuth
        }
        if status == 429 {
            throw UsageProviderError.rateLimited(
                retryAfter: Self.backoff(
                    forAttempt: consecutiveRateLimits,
                    retryAfter: Self.retryAfter(from: response)
                )
            )
        }
        guard (200..<300).contains(status) else {
            throw UsageProviderError.badResponse(status: status)
        }

        let payload = try Self.decoder.decode(UsageResponse.self, from: data)
        return ProviderSnapshot(
            id: id,
            displayName: displayName,
            glyph: glyph,
            fidelity: .official,
            status: .ok,
            windows: payload.limitWindows(),
            headlineID: "session"
        )
    }

    /// Read straight from the pool file on every call — an ordinary file, not
    /// a keychain item, so there is no prompt to avoid re-reading behind and
    /// nothing worth caching in memory.
    private func currentToken() -> String? {
        TokenPool.load(from: tokenPoolURL)?.tokens
            .first { $0.id == entryID && $0.provider == "anthropic" }?
            .token
    }

    static func backoff(forAttempt attempt: Int, retryAfter: TimeInterval?) -> TimeInterval {
        let floor: TimeInterval = 60
        let ceiling: TimeInterval = 15 * 60
        let doubled = floor * pow(2, Double(min(attempt, 4)))
        return min(ceiling, max(doubled, retryAfter ?? 0))
    }

    static func retryAfter(from response: URLResponse?) -> TimeInterval? {
        guard let header = (response as? HTTPURLResponse)?
            .value(forHTTPHeaderField: "Retry-After")?
            .trimmingCharacters(in: .whitespaces)
        else { return nil }

        if let seconds = TimeInterval(header) { return max(0, seconds) }

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "GMT")
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        guard let date = formatter.date(from: header) else { return nil }
        return max(0, date.timeIntervalSinceNow)
    }

    /// SubStation manages this token pool itself; the notch only ever reads
    /// it, so there is nowhere for a sign-in or sign-out here to reach.
    nonisolated var signInRoute: SignInRoute {
        .guidance("Managed by SubStation's own token pool at ~/.substation/token-pool.json.")
    }
    nonisolated func forgetCachedCredential() {}
    nonisolated func account() -> ProviderAccount? {
        ProviderAccount(label: entryID, plan: nil, source: "SubStation", manageURL: nil)
    }

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let withFraction = ISO8601DateFormatter()
        withFraction.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        decoder.dateDecodingStrategy = .custom { decoder in
            let text = try decoder.singleValueContainer().decode(String.self)
            if let date = withFraction.date(from: text) ?? plain.date(from: text) { return date }
            throw DecodingError.dataCorrupted(
                .init(codingPath: decoder.codingPath, debugDescription: "Unparseable date \(text)")
            )
        }
        return decoder
    }()
}

/// `~/.substation/token-pool.json`'s `tokens` array — every provider SubStation
/// rotates, not only Anthropic's. Callers filter to the provider they want.
private struct TokenPool: Decodable {
    struct Entry: Decodable {
        let id: String
        let provider: String
        let token: String
    }
    let tokens: [Entry]

    static func load(from url: URL) -> TokenPool? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(TokenPool.self, from: data)
    }
}

/// `~/.substation/pool-state.json` — rotation health bookkeeping, no usage
/// numbers. What backs a status when the live fetch itself shouldn't run.
private struct PoolState: Decodable {
    struct Entry: Decodable {
        let id: String
        let dead: Bool
        let cooldownUntil: Double?

        /// Milliseconds-since-epoch, the same unit the pool's other timestamp
        /// fields use.
        var cooldownDate: Date? {
            cooldownUntil.map { Date(timeIntervalSince1970: $0 / 1000) }
        }
    }
    let entries: [Entry]

    func entry(withID id: String) -> Entry? {
        entries.first { $0.id == id }
    }

    static func load(from url: URL) -> PoolState? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try? decoder.decode(PoolState.self, from: data)
    }
}
