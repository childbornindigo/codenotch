import Darwin
import Foundation

/// One agent session, whichever tool it belongs to.
///
/// Deliberately a *display* model rather than a mirror of any one tool's file
/// format: Claude Code publishes a session registry, Cursor keeps composer rows
/// in SQLite, and neither shape belongs in the notch. Each monitor does its own
/// parsing and hands back this.
struct AgentSession: Identifiable, Equatable {
    /// What the session is doing right now.
    enum State: Equatable {
        case busy
        case waiting
        case success
        case idle
    }

    let id: String
    /// What to call it in the tooltip.
    let name: String
    /// The quieter second line — where it is running, or what it is doing.
    let detail: String
    let state: State
    /// Set while `waiting`: what it wants from you.
    let waitingFor: String?
    /// When it entered its current state.
    let since: Date
    /// The agent's own process, when the tool publishes one.
    ///
    /// Only used to find the window it is running in — see `SessionFocus`.
    /// Nil for the tools that report activity from a database or a log file
    /// rather than from a process, and a nil here costs nothing but the ability
    /// to jump to that session.
    let processID: pid_t?
    /// False when the source had no usable timestamp for this session; the UI
    /// suppresses elapsed time instead of inventing one from a placeholder.
    let hasTimestamp: Bool

    /// Written out rather than synthesised so `processID` can default to nil:
    /// four of the five monitors have no pid to give, and `hasTimestamp` can
    /// default to true for sources that do publish real state-change times.
    init(
        id: String,
        name: String,
        detail: String,
        state: State,
        waitingFor: String?,
        since: Date,
        processID: pid_t? = nil,
        hasTimestamp: Bool = true
    ) {
        self.id = id
        self.name = name
        self.detail = detail
        self.state = state
        self.waitingFor = waitingFor
        self.since = since
        self.processID = processID
        self.hasTimestamp = hasTimestamp
    }

    /// Busy first, then waiting, then success, then idle; ties are newest first.
    static func orderedByPriority(_ sessions: [AgentSession]) -> [AgentSession] {
        sessions.sorted { a, b in
            let rank: (AgentSession) -> Int = {
                switch $0.state {
                case .busy:    return 0
                case .waiting: return 1
                case .success: return 2
                case .idle:    return 3
                }
            }
            return rank(a) == rank(b) ? a.since > b.since : rank(a) < rank(b)
        }
    }
}
