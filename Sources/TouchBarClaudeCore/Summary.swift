import Foundation

/// How Clawd looks, by priority: waiting for permission > sub-agent working > main working > idle.
public enum Look: Int, Comparable, Sendable {
    case idle, main, subagents, waiting
    public static func < (a: Look, b: Look) -> Bool { a.rawValue < b.rawValue }
}

/// What the Touch Bar shows: the look of the session the owner works in (see `activeSession`), except
/// that a permission wait in any session wins, because it needs the owner.
public struct Summary: Equatable, Sendable {
    public var look: Look
    /// Busy sessions of any kind, for the log.
    public var activeSessions: Int
    /// The session Clawd and the usage strip describe; nil when no live session has hook state.
    public var session: String?

    public init(look: Look, activeSessions: Int, session: String? = nil) {
        self.look = look
        self.activeSessions = activeSessions
        self.session = session
    }

    /// For the log only; the Touch Bar shows no permanent text.
    public var text: String {
        let base = switch look {
        case .idle: "idle"
        case .main: "main agent working"
        case .subagents: "sub-agent working"
        case .waiting: "waiting for permission"
        }
        return activeSessions > 1 ? "\(base) (\(activeSessions) sessions busy)" : base
    }
}

/// One session's look. Busy states that have not changed for `staleAfter` seconds (e.g. after an Esc
/// interrupt, which fires no Stop hook) count as idle; a sub-agent silent for `agentStaleAfter`
/// seconds (a missed SubagentStop) no longer counts.
public func look(of s: SessionState, now: Double, staleAfter: Double = 30 * 60, agentStaleAfter: Double = 10 * 60) -> Look {
    let fresh = now - s.updated <= staleAfter
    let agents = (s.agents ?? [:]).values.filter { now - $0 <= agentStaleAfter }
    if fresh && (s.phase == .waiting || s.waitingAgent != nil) { return .waiting }
    if !agents.isEmpty { return .subagents }
    if fresh && s.phase != .idle { return .main }
    return .idle
}

/// The live session the owner touched last: the newest UserPromptSubmit of a main agent. Sub-agent
/// events and status line writes never count, so a background sub-agent finishing in another
/// conversation cannot take over. State files from before `prompted` existed rank below any prompt,
/// by their last hook. The app cannot see which tab or desktop conversation is on screen.
public func activeSession(_ states: [SessionState], isAlive: (Int32) -> Bool) -> SessionState? {
    states.filter { $0.pid.map(isAlive) ?? true }
        .max { ($0.prompted ?? -1, $0.updated, $0.session) < ($1.prompted ?? -1, $1.updated, $1.session) }
}

/// Sessions whose process is gone are ignored.
public func summarize(_ states: [SessionState], now: Double, staleAfter: Double = 30 * 60,
                      isAlive: (Int32) -> Bool) -> Summary {
    let live = states.filter { $0.pid.map(isAlive) ?? true }
    let looks = live.map { look(of: $0, now: now, staleAfter: staleAfter) }
    let active = activeSession(live, isAlive: isAlive)
    let shown: Look = looks.contains(.waiting) ? .waiting : active.map { look(of: $0, now: now, staleAfter: staleAfter) } ?? .idle
    return Summary(look: shown, activeSessions: looks.filter { $0 != .idle }.count, session: active?.session)
}
