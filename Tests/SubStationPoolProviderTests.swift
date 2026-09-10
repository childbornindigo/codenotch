import XCTest
@testable import Codenotch

final class SubStationPoolProviderTests: XCTestCase {
    func testBuildsOneClaudeRingPerAnthropicPoolEntry() async {
        let providers = SubStationPoolProvider.providers(from: response(pool: [
            entry(id: "acct2-dsskerritt11", provider: "anthropic"),
            entry(id: "acct3-claude-oauth-0e6c421f", provider: "anthropic"),
        ]))

        XCTAssertEqual(providers.map(\.id), [
            "substation-acct2-dsskerritt11",
            "substation-acct3-claude-oauth-0e6c421f",
        ])
        XCTAssertEqual(providers.map(\.displayName), [
            "Claude (dsskerritt11)",
            "Claude (new account)",
        ])
    }

    func testHidesDeadClaudeCodeEntryAndNonAnthropicEntries() async {
        let providers = SubStationPoolProvider.providers(from: response(pool: [
            entry(id: "acct-cc-oauth", provider: "anthropic"),
            entry(id: "chatgpt-pro-1", provider: "openai"),
            entry(id: "acct3-claude-oauth-0e6c421f", provider: "anthropic"),
        ]))

        XCTAssertEqual(providers.map(\.id), ["substation-acct3-claude-oauth-0e6c421f"])
    }

    func testKeepsOlderStatusPayloadsWithoutProviderField() async {
        let providers = SubStationPoolProvider.providers(from: response(pool: [
            entry(id: "future-acct", provider: nil),
        ]))

        XCTAssertEqual(providers.first?.id, "substation-future-acct")
        XCTAssertEqual(providers.first?.displayName, "future-acct")
    }

    private func response(pool: [RHStatusEndpoint.PoolEntry]) -> RHStatusEndpoint.Response {
        RHStatusEndpoint.Response(pool: pool, rhFleet: [:])
    }

    private func entry(id: String, provider: String?) -> RHStatusEndpoint.PoolEntry {
        RHStatusEndpoint.PoolEntry(id: id,
                                   provider: provider,
                                   status: "ok",
                                   usage: nil,
                                   retryAfterSeconds: nil,
                                   reason: nil,
                                   benched: nil,
                                   benchedReason: nil)
    }
}
