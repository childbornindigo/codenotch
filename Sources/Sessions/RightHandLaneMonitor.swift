import Combine
import Foundation

/// Reads `rh_fleet` off the mini's `RHStatusEndpoint` — the same shape
/// Right Hand's own tmux-lane watcher used to write straight to
/// `rh-watch-state.json`, one entry per lane (`mypeptide`, `lux`,
/// `collective`, `flex`, `brain`, `gcreno`, ...) — and publishes one
/// `AgentSession` per lane found in it.
///
/// These lanes aren't independent providers with their own quota; they're one
/// fleet. `ActivitySummary`'s existing reduction (any lane waiting → the whole
/// ring shows waiting/amber; else any lane busy → working; else idle) is
/// already the "one thing worth knowing at a glance" this is for, so this
/// monitor is registered under a single synthetic id (`"rh-fleet"`, see
/// `RightHandFleetProvider` below) rather than one id per lane.
///
/// Polled on an interval rather than file-watched, same as when this read the
/// file directly: `CodexActivityMonitor`/`AntigravityActivityMonitor` show
/// this codebase is comfortable polling a source it does not own on its own
/// cadence rather than reaching for a `DispatchSource` on every source, and an
/// HTTP status endpoint has nothing to watch a descriptor on regardless.
@MainActor
final class RightHandLaneMonitor: ObservableObject, AgentActivityMonitor {
    @Published private(set) var sessions: [AgentSession] = []
    var sessionsPublisher: AnyPublisher<[AgentSession], Never> { $sessions.eraseToAnyPublisher() }

    private let interval: TimeInterval
    private var timer: Timer?

    init(interval: TimeInterval = 5) {
        self.interval = interval
    }

    func start() {
        rescan()
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.rescan() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    private func rescan() {
        Task { [weak self] in
            let found = await Self.read()
            await MainActor.run {
                guard let self, found != self.sessions else { return }
                self.sessions = found
            }
        }
    }

    /// No `~/.rh-status-token` yet, or the endpoint could not be reached:
    /// degrades to no lanes rather than throwing — the same "nothing to show
    /// yet" this app treats as normal everywhere else a credential is missing.
    static func read() async -> [AgentSession] {
        guard let response = try? await RHStatusEndpoint.fetch() else { return [] }
        return sessions(from: response.rhFleet)
    }

    /// The pure fleet-dict-to-sessions reduction `read()` applies after its
    /// network fetch — split out so the "GONE" filter is testable without a
    /// live `RHStatusEndpoint`.
    ///
    /// "GONE" lanes (dead/absent — the watcher's own terminology, distinct
    /// from an unrecognized state, which still falls through to `.idle` in
    /// `session(laneID:record:)`) are dropped before mapping: they carry no
    /// live state and can otherwise show a huge stale elapsed off a days-old
    /// `last_progress`, crowding out real working lanes.
    static func sessions(from rhFleet: [String: LaneRecord]) -> [AgentSession] {
        rhFleet
            .filter { $0.value.state != "GONE" }
            .map { laneID, record in session(laneID: laneID, record: record) }
            .sorted { $0.id < $1.id }
    }

    static func session(laneID: String, record: LaneRecord) -> AgentSession {
        let state: AgentSession.State
        switch record.state {
        case "WORKING": state = .busy
        case "WAITING": state = .waiting
        // Unrecognized values are treated conservatively as idle rather than
        // guessed at or crash-worthy — the watcher's vocabulary can grow.
        default: state = .idle
        }

        let detail = (state == .busy ? record.busyLabel : record.stallLabel) ?? ""
        let waitingFor = state == .waiting ? record.stallLabel : nil
        let sinceEpoch = (state == .busy ? record.busySince : nil) ?? record.lastProgress
        let since = sinceEpoch.map { Date(timeIntervalSince1970: $0) } ?? .distantPast

        return AgentSession(
            id: laneID,
            name: laneID.capitalized,
            detail: detail,
            state: state,
            waitingFor: waitingFor,
            since: since,
            hasTimestamp: sinceEpoch != nil
        )
    }
}

/// One lane's entry in `rh-watch-state.json`. Every field but `state` is
/// optional — the watcher does not write `busy_label`/`busy_since` for a lane
/// that has never gone busy this run, as seen on `lux` in practice.
struct LaneRecord: Decodable {
    let state: String?
    let stallLabel: String?
    let busyLabel: String?
    let busySince: Double?
    let lastProgress: Double?
}

/// The `"rh-fleet"` ring's base provider.
///
/// The fleet has no quota of its own to meter — it exists so
/// `RightHandLaneMonitor`'s activity arc has a ring to sit inside, the same
/// way any other provider's arc sits inside its usage ring. An always-empty
/// `windows` keeps `hasReading` false, so the ring draws a dash rather than an
/// invented percentage, and needs no new `Fidelity` case.
struct RightHandFleetProvider: UsageProvider {
    let id = "rh-fleet"
    let displayName = "Right Hand"
    let glyph = ProviderGlyph.third

    func fetchSnapshot() async throws -> ProviderSnapshot {
        ProviderSnapshot(
            id: id,
            displayName: displayName,
            glyph: glyph,
            fidelity: .derived,
            status: .ok,
            windows: [],
            headlineID: nil
        )
    }

    func account() -> ProviderAccount? { nil }
    var signInRoute: SignInRoute { .guidance("Reads the Right Hand lane watcher's own state file; nothing to sign into.") }
    func signOut() async {}
    func presentSignIn() {}
    func forgetCachedCredential() {}
}
