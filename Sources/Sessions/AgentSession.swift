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
    /// False when the source had no usable timestamp for this session — the
    /// elapsed-time display suppresses itself instead of deriving a number
    /// from `since`, which would otherwise be a fabricated placeholder.
    let hasTimestamp: Bool

    /// Explicit memberwise init (rather than the implicit one) so
    /// `hasTimestamp` can default to `true`: a stored property default alone
    /// would drop the parameter from Swift's implicit memberwise init
    /// entirely, leaving `RightHandLaneMonitor` with no way to pass `false`.
    /// Every other call site (`ClaudeSessionMonitor`, `CursorActivityMonitor`,
    /// `CodexActivityMonitor`, `AntigravityActivityMonitor`, etc.) always has
    /// a real timestamp and keeps compiling unchanged by omitting the
    /// argument.
    init(
        id: String,
        name: String,
        detail: String,
        state: State,
        waitingFor: String?,
        since: Date,
        hasTimestamp: Bool = true
    ) {
        self.id = id
        self.name = name
        self.detail = detail
        self.state = state
        self.waitingFor = waitingFor
        self.since = since
        self.hasTimestamp = hasTimestamp
    }

    /// Busy first, then waiting, then idle; ties broken most-recent-first.
    /// What `SessionList.ordered` in `TooltipCard.swift` renders with — pulled
    /// out to a pure function so the ranking is testable without reaching
    /// into a `private` computed property on a SwiftUI `View` struct.
    static func orderedByPriority(_ sessions: [AgentSession]) -> [AgentSession] {
        sessions.sorted { a, b in
            let rank: (AgentSession) -> Int = {
                switch $0.state { case .busy: 0; case .waiting: 1; case .idle: 2 }
            }
            return rank(a) == rank(b) ? a.since > b.since : rank(a) < rank(b)
        }
    }
}
