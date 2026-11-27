import XCTest
@testable import Codenotch

final class SubStationPoolProviderTests: XCTestCase {
    func testBuildsOneRingForEveryPoolEntryIncludingAnthropicAndOpenAI() {
        let providers = SubStationPoolProvider.providers(from: response(pool: [
            entry(id: "anthropic-a", provider: "anthropic", displayLabel: "Claude main"),
            entry(id: "openai-a", provider: "openai", displayLabel: "Codex pool"),
        ]))

        XCTAssertEqual(providers.map(\.id), [
            "substation-anthropic-a",
            "substation-openai-a",
        ])
        XCTAssertEqual(providers.map(\.displayName), ["Claude main", "Codex pool"])
        XCTAssertEqual(providers.map(\.glyph), [.claude, .openai])
    }

    func testDisplayNameComesFromSafeMetadataWithIDFallback() {
        let providers = SubStationPoolProvider.providers(from: response(pool: [
            entry(id: "display", provider: "anthropic", displayLabel: "  Display  ", label: "Label", name: "Name"),
            entry(id: "label", provider: "anthropic", label: "Label"),
            entry(id: "name", provider: "anthropic", name: "Name"),
            entry(id: "fallback", provider: "anthropic"),
            entry(id: "chatgpt-pro-2", provider: "openai"),
        ]))

        XCTAssertEqual(providers.map(\.displayName), ["Display", "Label", "Name", "fallback", "Codex"])
    }

    func testUnknownFutureProviderIDStillGetsARing() {
        let provider = SubStationPoolProvider.providers(from: response(pool: [
            entry(id: "future-pool-7", provider: "futureai"),
        ])).first

        XCTAssertEqual(provider?.id, "substation-future-pool-7")
        XCTAssertEqual(provider?.displayName, "future-pool-7")
        XCTAssertEqual(provider?.glyph, .third)
        XCTAssertEqual(provider?.poolProviderKind, .unknown)
    }

    func testProviderTypeChangeChangesGlyphAndHeadlineWithoutChangingID() {
        let openAI = SubStationPoolProvider.providers(from: response(pool: [
            entry(id: "same-account", provider: "openai", displayLabel: "Pool"),
        ])).first
        let anthropic = SubStationPoolProvider.providers(from: response(pool: [
            entry(id: "same-account", provider: "anthropic", displayLabel: "Pool"),
        ])).first

        XCTAssertEqual(openAI?.id, anthropic?.id)
        XCTAssertEqual(openAI?.glyph, .openai)
        XCTAssertEqual(openAI?.poolProviderKind.headlineID, "primary")
        XCTAssertEqual(anthropic?.glyph, .claude)
        XCTAssertEqual(anthropic?.poolProviderKind.headlineID, "session")
    }

    func testBenchedEntryIsParkedUntilItBecomesActive() throws {
        let parked = entry(id: "bench", provider: "anthropic", status: "unsupported",
                           reason: "No active subscription", benched: true,
                           benchedReason: "Benched until paid")

        XCTAssertThrowsError(try SubStationPoolProvider.snapshot(
            from: parked,
            providerID: "substation-bench",
            displayName: "Bench",
            glyph: .claude,
            headlineID: "session"
        )) { error in
            guard case UsageProviderError.nothingMetered(let message) = error else {
                return XCTFail("benched account was not parked")
            }
            XCTAssertEqual(message, "Benched until paid")
        }

        let active = entry(id: "bench", provider: "anthropic", status: "ok",
                           usage: usage(id: "session", label: "Current session",
                                        usedFraction: 0.25),
                           benched: true)
        let snapshot = try SubStationPoolProvider.snapshot(
            from: active,
            providerID: "substation-bench",
            displayName: "Bench",
            glyph: .claude,
            headlineID: "session"
        )

        XCTAssertEqual(snapshot.status, .ok)
        XCTAssertEqual(snapshot.windows.first?.id, "session")
        XCTAssertEqual(snapshot.usedFraction, 0.25)
    }

    func testAnthropicHeadlineFallsBackToWeeklyWhenSessionWindowIsGone() throws {
        let weeklyOnly = entry(id: "acct", provider: "anthropic", status: "ok",
                               usage: usage(id: "weekly_all", label: "All models", usedFraction: 0.68))
        let snapshot = try SubStationPoolProvider.snapshot(
            from: weeklyOnly,
            providerID: "substation-acct",
            displayName: "Acct",
            glyph: .claude,
            headlineID: "session"
        )

        XCTAssertEqual(snapshot.headlineID, "weekly_all")
        XCTAssertEqual(snapshot.usedFraction, 0.68)
    }

    @MainActor
    func testRuntimeInventoryAddsAndRemovesProvidersOnRefresh() async {
        let script = InventoryScript([
            [StubProvider(id: "pool-a", displayName: "A", glyph: .claude)],
            [
                StubProvider(id: "pool-a", displayName: "A", glyph: .claude),
                StubProvider(id: "pool-b", displayName: "B", glyph: .openai),
            ],
            [StubProvider(id: "pool-b", displayName: "B", glyph: .openai)],
        ])
        let store = store(initial: script.nextSync(), inventory: script)

        await store.refresh()
        XCTAssertEqual(store.snapshots.map(\.id), ["pool-a", "pool-b"])

        await store.refresh()
        XCTAssertEqual(store.snapshots.map(\.id), ["pool-b"])
    }

    @MainActor
    func testRuntimeInventoryUpdatesProviderTypeAndLabelOnRefresh() async {
        let script = InventoryScript([
            [StubProvider(id: "pool", displayName: "Old label", glyph: .openai, headlineID: "primary")],
            [StubProvider(id: "pool", displayName: "New label", glyph: .claude, headlineID: "session")],
        ])
        let store = store(initial: script.nextSync(), inventory: script)

        await store.refresh()

        XCTAssertEqual(store.snapshots.first?.id, "pool")
        XCTAssertEqual(store.snapshots.first?.displayName, "New label")
        XCTAssertEqual(store.snapshots.first?.glyph, .claude)
        XCTAssertEqual(store.snapshots.first?.headlineID, "session")
        XCTAssertEqual(store.providerSummaries.first?.name, "New label")
    }

    func testEquivalentSubStationPoolEntriesSuppressLocalCredentialRings() {
        let pool = SubStationPoolProvider.providers(from: response(pool: [
            entry(id: "pool-claude", provider: "anthropic", displayLabel: "Claude pool"),
            entry(id: "pool-openai", provider: "openai", displayLabel: "Codex pool"),
        ]))
        let merged = SubStationFrontendInventory.merged(
            localProviders: [
                StubProvider(id: "claude", displayName: "Claude", glyph: .claude),
                StubProvider(id: "claude-work", displayName: "Claude work", glyph: .claude),
                StubProvider(id: "codex", displayName: "Codex", glyph: .openai),
                StubProvider(id: "codex-work", displayName: "Codex work", glyph: .openai),
                StubProvider(id: "cursor", displayName: "Cursor", glyph: .cursor),
            ],
            subStationProviders: pool
        )

        XCTAssertEqual(merged.map(\.id), [
            "cursor",
            "substation-pool-claude",
            "substation-pool-openai",
            "rh-fleet",
        ])
    }

    @MainActor
    private func store(initial: [any UsageProvider], inventory: InventoryScript) -> UsageStore {
        let defaultsName = "SubStationPoolProviderTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: defaultsName)!
        defaults.removePersistentDomain(forName: defaultsName)
        return UsageStore(
            providers: initial,
            archive: UsageArchive(defaults: defaults),
            providerInventory: { await inventory.next() }
        )
    }

    private func response(pool: [RHStatusEndpoint.PoolEntry]) -> RHStatusEndpoint.Response {
        RHStatusEndpoint.Response(pool: pool, rhFleet: [:])
    }

    private func entry(id: String,
                       provider: String?,
                       displayLabel: String? = nil,
                       label: String? = nil,
                       name: String? = nil,
                       status: String = "ok",
                       usage: SubStationUsage? = nil,
                       retryAfterSeconds: Double? = nil,
                       reason: String? = nil,
                       benched: Bool? = nil,
                       benchedReason: String? = nil) -> RHStatusEndpoint.PoolEntry {
        RHStatusEndpoint.PoolEntry(id: id,
                                   provider: provider,
                                   displayLabel: displayLabel,
                                   label: label,
                                   name: name,
                                   status: status,
                                   usage: usage,
                                   retryAfterSeconds: retryAfterSeconds,
                                   reason: reason,
                                   benched: benched,
                                   benchedReason: benchedReason)
    }

    private func usage(id: String,
                       label: String,
                       usedFraction: Double) -> SubStationUsage {
        SubStationUsage(windows: [
            LimitWindow(id: id, label: label, usedFraction: usedFraction,
                        resetsAt: Date(timeIntervalSince1970: 1_788_000_000))
        ])
    }
}

private final class InventoryScript {
    private var steps: [[any UsageProvider]]

    init(_ steps: [[any UsageProvider]]) {
        self.steps = steps
    }

    func nextSync() -> [any UsageProvider] {
        steps.removeFirst()
    }

    func next() async -> [any UsageProvider]? {
        guard !steps.isEmpty else { return nil }
        return steps.removeFirst()
    }
}

private final class StubProvider: UsageProvider, @unchecked Sendable {
    let id: String
    let displayName: String
    let glyph: ProviderGlyph
    let headlineID: String?

    init(id: String,
         displayName: String,
         glyph: ProviderGlyph,
         headlineID: String? = nil) {
        self.id = id
        self.displayName = displayName
        self.glyph = glyph
        self.headlineID = headlineID
    }

    func fetchSnapshot() async throws -> ProviderSnapshot {
        ProviderSnapshot(
            id: id,
            displayName: displayName,
            glyph: glyph,
            fidelity: .official,
            status: .ok,
            windows: [
                LimitWindow(id: headlineID ?? "window", label: "Window",
                            usedFraction: 0.5,
                            resetsAt: Date(timeIntervalSince1970: 1_788_000_000))
            ],
            headlineID: headlineID
        )
    }
}
