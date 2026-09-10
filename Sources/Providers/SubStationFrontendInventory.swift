import Foundation

/// Builds the visible provider list when SubStation is present.
///
/// SubStation pool entries are first-class providers. When the pool already
/// exposes a vendor account, the local credential reader for the same vendor is
/// suppressed so the notch does not draw two rings for one effective quota.
/// The Right Hand fleet ring is not part of the pool and stays as its own
/// aggregate activity target.
enum SubStationFrontendInventory {
    static func merged(
        localProviders: [any UsageProvider],
        subStationProviders: [SubStationPoolProvider],
        rightHandProvider: any UsageProvider = RightHandFleetProvider(),
        webProviders: [any UsageProvider] = []
    ) -> [any UsageProvider] {
        let poolKinds = Set(subStationProviders.map(\.poolProviderKind))
        let locals = localProviders.filter { local in
            !isDuplicate(localProviderID: local.id, poolKinds: poolKinds)
        }
        return locals + subStationProviders + [rightHandProvider] + webProviders
    }

    static func isDuplicate(
        localProviderID: String,
        poolKinds: Set<PoolProviderKind>
    ) -> Bool {
        if poolKinds.contains(.openai),
           localProviderID == "codex" || localProviderID.hasPrefix("codex-") {
            return true
        }
        if poolKinds.contains(.anthropic), ClaudeProfile.isClaude(providerID: localProviderID) {
            return true
        }
        return false
    }
}
