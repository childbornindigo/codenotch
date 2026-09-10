import Foundation
import os

/// One ring per Anthropic account SubStation rotates requests through.
///
/// Reads the same usage numbers `ClaudeOAuthProvider` reads — the numbers are
/// still Anthropic's, so this is `.official` too — but by way of the mini's
/// own `RHStatusEndpoint` rather than a direct fetch: this app's only real
/// deployment target is Dee's MacBook, and the token pool / rotation-health
/// files this provider is modeled on only exist on the mini. See
/// `SUBSTATION-PROVIDER-PLAN.md` for the shape this was designed against.
actor SubStationPoolProvider: UsageProvider {
    nonisolated let id: String
    nonisolated let displayName: String
    nonisolated let glyph = ProviderGlyph.claude

    /// The pool entry's own `id` (e.g. `"acct2-dsskerritt11"`) — distinct from
    /// `id`, which is namespaced so it can never collide with the
    /// keychain-backed `"claude"` provider if both are shown at once.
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
         displayName: String,
         session: URLSession = .shared,
         archive: UsageArchive = UsageArchive()) {
        self.entryID = entryID
        self.id = "substation-\(entryID)"
        self.displayName = displayName
        self.session = session
        self.archive = archive
        self.retryNoEarlierThan = archive.loadBackoffUntil(providerID: self.id)
    }

    /// One instance per `anthropic` entry in the status endpoint's `pool` —
    /// the same shape `ClaudeOAuthProvider` uses for multiple `ClaudeProfile`s.
    /// This now needs the network (the token pool it used to enumerate
    /// locally lives only on the mini), so this is `async`; see the call site
    /// in `AppDelegate.swift`. A missing `~/.rh-status-token` or an
    /// unreachable endpoint yields no providers rather than throwing — the
    /// same "nothing to show yet" the rest of this app treats as normal
    /// rather than fatal.
    /// Pool entry ids the notch does not surface. `acct-cc-oauth` is a dead
    /// Claude Code setup token with no org access; it is left in the pool but
    /// not shown as a ring.
    private static let hiddenEntryIDs: Set<String> = ["acct-cc-oauth"]

    /// Human labels for the accounts, keyed by pool entry id. An unmapped id
    /// falls back to its raw id so a newly added account still shows.
    private static let displayNames: [String: String] = [
        "acct-main-oauth": "Claude (main)",
        "acct2-dsskerritt11": "Claude (dsskerritt11)",
        "acct3-claude-oauth-0e6c421f": "Claude (new account)",
    ]

    static func loadAll() async -> [SubStationPoolProvider] {
        guard let response = try? await RHStatusEndpoint.fetch() else { return [] }
        return providers(from: response)
    }

    static func providers(from response: RHStatusEndpoint.Response) -> [SubStationPoolProvider] {
        return response.pool.compactMap { entry in
            guard !hiddenEntryIDs.contains(entry.id) else { return nil }
            guard entry.provider == nil || entry.provider == "anthropic" else { return nil }
            let name = displayNames[entry.id] ?? entry.id
            return SubStationPoolProvider(entryID: entry.id, displayName: name)
        }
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

        // Benched accounts (e.g. the main Claude OAuth with no active
        // subscription) still get a ring so the whole pool is visible, but
        // show a calm "parked" state instead of a red error — unless the pool
        // has since started metering them "ok", in which case fall through.
        if entry.benched == true, entry.status != "ok" {
            throw UsageProviderError.nothingMetered(
                entry.benchedReason ?? entry.reason ?? "Benched — no active subscription"
            )
        }

        switch entry.status {
        case "unsupported":
            throw UsageProviderError.nothingMetered(entry.reason ?? "Marked dead in the pool")
        case "rateLimited":
            throw UsageProviderError.rateLimited(retryAfter: entry.retryAfterSeconds ?? 60)
        case "ok":
            guard let usage = entry.usage else {
                throw UsageProviderError.badResponse(status: 0)
            }
            return ProviderSnapshot(
                id: id,
                displayName: displayName,
                glyph: glyph,
                fidelity: .official,
                status: .ok,
                windows: usage.limitWindows(),
                headlineID: "session"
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
