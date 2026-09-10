import XCTest
@testable import Codenotch

/// `RightHandLaneMonitor` reduces the mini's `rh_fleet` payload into
/// `AgentSession`s for the notch tooltip. These pin the three fixes made to
/// that reduction: dead ("GONE") lanes are dropped before mapping, a lane
/// with no usable timestamp never gets a fabricated elapsed time, and the
/// tooltip's busy-first ordering actually ranks busy before waiting.
@MainActor
final class RightHandLaneMonitorTests: XCTestCase {
    private func record(state: String?, busySince: Double? = nil,
                         lastProgress: Double? = nil) -> LaneRecord {
        LaneRecord(state: state, stallLabel: nil, busyLabel: nil,
                   busySince: busySince, lastProgress: lastProgress)
    }

    // MARK: (a) GONE lanes are filtered before mapping

    /// `read()` itself reaches the network, so this exercises the same
    /// filter/map/sort reduction through `sessions(from:)`, the pure seam
    /// `read()` delegates to.
    func testGoneLanesAreDroppedFromTheFleet() {
        let fleet: [String: LaneRecord] = [
            "mypeptide": record(state: "WORKING", busySince: 1_787_900_000),
            "gcreno": record(state: "GONE", lastProgress: 1_786_000_000),
            "lux-export": record(state: "GONE")
        ]

        let sessions = RightHandLaneMonitor.sessions(from: fleet)

        XCTAssertEqual(sessions.map(\.id), ["mypeptide"])
    }

    /// An unrecognized state is not the same thing as "GONE" — it still
    /// falls through to `.idle` in `session(laneID:record:)` rather than
    /// being filtered out pre-mapping.
    func testUnrecognizedStateFallsThroughToIdleRatherThanBeingFiltered() {
        let fleet: [String: LaneRecord] = [
            "flex": record(state: "SOMETHING-NEW")
        ]

        let sessions = RightHandLaneMonitor.sessions(from: fleet)

        XCTAssertEqual(sessions.map(\.id), ["flex"])
        XCTAssertEqual(sessions.first?.state, .idle)
    }

    // MARK: (b) No timestamp means no fabricated elapsed time

    /// `mpadmin`-while-WORKING and `lux-export` in practice: no `busySince`,
    /// no `lastProgress`. `since` still gets `.distantPast` as an internal
    /// sort sentinel, but `hasTimestamp` must be `false` so nothing renders
    /// an elapsed time derived from it.
    func testNoTimestampMapsToHasTimestampFalse() {
        let session = RightHandLaneMonitor.session(
            laneID: "mpadmin",
            record: record(state: "WORKING")
        )

        XCTAssertFalse(session.hasTimestamp)
        XCTAssertEqual(session.since, .distantPast)
    }

    /// WORKING derives elapsed from `busySince`.
    func testWorkingLaneTimestampComesFromBusySince() {
        let session = RightHandLaneMonitor.session(
            laneID: "mypeptide",
            record: record(state: "WORKING", busySince: 1_787_900_000, lastProgress: 1)
        )

        XCTAssertTrue(session.hasTimestamp)
        XCTAssertEqual(session.since, Date(timeIntervalSince1970: 1_787_900_000))
    }

    /// WAITING derives elapsed from `lastProgress`.
    func testWaitingLaneTimestampComesFromLastProgress() {
        let session = RightHandLaneMonitor.session(
            laneID: "collective",
            record: record(state: "WAITING", lastProgress: 1_787_800_000)
        )

        XCTAssertTrue(session.hasTimestamp)
        XCTAssertEqual(session.since, Date(timeIntervalSince1970: 1_787_800_000))
    }

    /// Every other monitor's call sites never pass `hasTimestamp` and must
    /// keep defaulting to `true` — this is the "no ripple" guarantee the fix
    /// depends on.
    func testHasTimestampDefaultsToTrueForOrdinaryCallSites() {
        let session = AgentSession(id: "s", name: "s", detail: "d",
                                    state: .busy, waitingFor: nil, since: Date())

        XCTAssertTrue(session.hasTimestamp)
    }

    // MARK: (c) Busy-first ordering

    func testBusyOutranksWaitingOutranksIdle() {
        let now = Date()
        func session(_ id: String, _ state: AgentSession.State, minutesAgo: Double) -> AgentSession {
            AgentSession(id: id, name: id, detail: "", state: state,
                         waitingFor: nil, since: now.addingTimeInterval(-minutesAgo * 60))
        }

        let sessions = [
            session("idle-1", .idle, minutesAgo: 1),
            session("waiting-1", .waiting, minutesAgo: 5),
            session("busy-1", .busy, minutesAgo: 10)
        ]

        let ordered = AgentSession.orderedByPriority(sessions)

        XCTAssertEqual(ordered.map(\.id), ["busy-1", "waiting-1", "idle-1"])
    }

    /// Within the same rank, most-recent (`since` closer to now) sorts first.
    func testTiesWithinARankBreakByMostRecentFirst() {
        let now = Date()
        func session(_ id: String, minutesAgo: Double) -> AgentSession {
            AgentSession(id: id, name: id, detail: "", state: .busy,
                         waitingFor: nil, since: now.addingTimeInterval(-minutesAgo * 60))
        }

        let sessions = [
            session("older", minutesAgo: 30),
            session("newer", minutesAgo: 1)
        ]

        let ordered = AgentSession.orderedByPriority(sessions)

        XCTAssertEqual(ordered.map(\.id), ["newer", "older"])
    }
}
