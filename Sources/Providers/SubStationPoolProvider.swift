import Foundation
import os

/// One ring per account SubStation rotates requests through.
///
/// Usage comes by way of the mini's sanitized `RHStatusEndpoint`: this app's
/// deployment target is Dee's MacBook, and the token pool / rotation-health
/// files this provider is modeled on only exist on the mini. The pool decides
/// which accounts exist and what safe labels they carry; Codenotch reflects
/// that inventory rather than baking account names into the app.
actor SubStationPoolProvider: UsageProvider {
    nonisolated let id: String
    nonisolated let displayName: String
    nonisolated let glyph: ProviderGlyph
    nonisolated let poolProviderKind: PoolProviderKind

    /// The pool entry's own id — distinct from `id`, which is namespaced so it
    /// can never collide with the keychain-backed local providers if both are
    /// shown at once.
    private let entryID: String

    private let session: URLSession
    private let archive: UsageArchive

    /// Set when the endpoint (or the pool's own cooldown, relayed through it)
    /// says to wait. Until it passes, refreshes are skipped without touching
    /// the network — same bargain `ClaudeOAuthProvider` makes. The wait length
    /// itself is now the server's call (`retryAfterSeconds`, off its own
    /// `pool-state.json` cooldown), not computed here.
    private var retryNoEarlierThan: Date?

    init(entryID: String,
         providerKind: PoolProviderKind,
         displayName: String,
         session: URLSession = .shared,
         archive: UsageArchive = UsageArchive()) {
        self.entryID = entryID
        self.poolProviderKind = providerKind
        self.id = "substation-\(entryID)"
        self.displayName = displayName
        self.glyph = providerKind.glyph
        self.session = session
        self.archive = archive
        self.retryNoEarlierThan = archive.loadBackoffUntil(providerID: self.id)
    }

    init(entry: RHStatusEndpoint.PoolEntry,
         session: URLSession = .shared,
         archive: UsageArchive = UsageArchive()) {
        let providerKind = PoolProviderKind(rawProvider: entry.provider)
        let displayName = Self.displayName(for: entry)
        self.entryID = entry.id
        self.poolProviderKind = providerKind
        self.id = "substation-\(entry.id)"
        self.displayName = displayName
        self.glyph = providerKind.glyph
        self.session = session
        self.archive = archive
        self.retryNoEarlierThan = archive.loadBackoffUntil(providerID: self.id)
    }

    /// One instance per entry in the status endpoint's `pool`.
    /// This now needs the network (the token pool it used to enumerate
    /// locally lives only on the mini), so this is `async`; see the call site
    /// in `AppDelegate.swift`. A missing `~/.rh-status-token` or an
    /// unreachable endpoint yields no providers rather than throwing — the
    /// same "nothing to show yet" the rest of this app treats as normal
    /// rather than fatal.
    static func loadAll() async -> [SubStationPoolProvider] {
        guard let response = try? await RHStatusEndpoint.fetch() else { return [] }
        return providers(from: response)
    }

    static func providers(from response: RHStatusEndpoint.Response) -> [SubStationPoolProvider] {
        response.pool.map { SubStationPoolProvider(entry: $0) }
    }

    static func displayName(for entry: RHStatusEndpoint.PoolEntry) -> String {
        [entry.displayLabel, entry.label, entry.name]
            .compactMap { text -> String? in
                guard let text else { return nil }
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                return trimmed.isEmpty ? nil : trimmed
            }
            .first ?? (PoolProviderKind(rawProvider: entry.provider) == .openai ? "Codex" : entry.id)
    }

    func fetchSnapshot() async throws -> ProviderSnapshot {
        if let retryNoEarlierThan, retryNoEarlierThan > Date() {
            let remaining = retryNoEarlierThan.timeIntervalSinceNow
            Log.usage.debug("\(self.id, privacy: .public): skipping fetch, backing off for \(remaining, format: .fixed(precision: 0))s")
            throw UsageProviderError.rateLimited(retryAfter: remaining)
        }

        do {
            let snapshot = try await fetch()
            retryNoEarlierThan = nil
            archive.saveBackoffUntil(nil, providerID: id)
            return snapshot
        } catch let error as UsageProviderError {
            if case .rateLimited(let retryAfter) = error {
                retryNoEarlierThan = Date().addingTimeInterval(retryAfter)
                archive.saveBackoffUntil(retryNoEarlierThan, providerID: id)
            }
            throw error
        }
    }

    private func fetch() async throws -> ProviderSnapshot {
        let response: RHStatusEndpoint.Response
        do {
            response = try await RHStatusEndpoint.fetch(session: session)
        } catch RHStatusEndpoint.FetchError.noToken {
            // No `~/.rh-status-token` on this machine yet — the same
            // "nothing to read" status `dead: true` maps to below, since
            // there is equally nothing this provider can do about it itself.
            throw UsageProviderError.nothingMetered("No ~/.rh-status-token found")
        }

        guard let entry = response.pool.first(where: { $0.id == entryID }) else {
            // The endpoint's pool no longer carries this entry — the account
            // was rotated out from under this instance.
            throw UsageProviderError.needsAuth
        }

        return try Self.snapshot(
            from: entry,
            providerID: id,
            displayName: displayName,
            glyph: glyph,
            headlineID: poolProviderKind.headlineID
        )
    }

    static func snapshot(from entry: RHStatusEndpoint.PoolEntry,
                         providerID: String,
                         displayName: String,
                         glyph: ProviderGlyph,
                         headlineID: String?) throws -> ProviderSnapshot {
        // Benched accounts (e.g. a Claude OAuth with no active subscription)
        // still get a ring so the whole pool is visible, but show a calm
        // "parked" state instead of a red error — unless the pool has since
        // started metering them "ok", in which case fall through.
        if entry.benched == true, entry.status != "ok" {
            throw UsageProviderError.nothingMetered(
                entry.benchedReason ?? entry.reason ?? "Benched - no active subscription"
            )
        }

        switch entry.status {
        case "unsupported":
            throw UsageProviderError.nothingMetered(entry.reason ?? "Marked dead in the pool")
        case "rateLimited":
            throw UsageProviderError.rateLimited(retryAfter: entry.retryAfterSeconds ?? 60)
        case "ok":
            let windows = entry.usage?.windows ?? []
            // Anthropic dropped the 5-hour session window; with only the weekly
            // window left, the declared "session" headline matches nothing and
            // the ring renders blank. Fall back to the weekly window, then to
            // whatever the first window is.
            let resolvedHeadline: String? = {
                guard let headlineID else { return nil }
                if windows.contains(where: { $0.id == headlineID }) { return headlineID }
                return windows.first(where: { $0.id.hasPrefix("weekly") })?.id ?? windows.first?.id
            }()
            return ProviderSnapshot(
                id: providerID,
                displayName: displayName,
                glyph: glyph,
                fidelity: .official,
                status: .ok,
                windows: windows,
                headlineID: resolvedHeadline,
                block: entry.usage?.block
            )
        default:
            throw UsageProviderError.badResponse(status: 0)
        }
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
}

enum PoolProviderKind: String, Equatable, Hashable {
    case anthropic
    case openai
    case unknown

    init(rawProvider: String?) {
        switch rawProvider?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "anthropic", "claude":
            self = .anthropic
        case "openai", "codex", "chatgpt":
            self = .openai
        default:
            self = .unknown
        }
    }

    var glyph: ProviderGlyph {
        switch self {
        case .anthropic: return .claude
        case .openai:    return .openai
        case .unknown:   return .third
        }
    }

    var headlineID: String? {
        switch self {
        case .anthropic: return "session"
        case .openai:    return "primary"
        case .unknown:   return nil
        }
    }
}
