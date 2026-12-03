import Foundation

/// What one Claude Code session is doing right now, ordered by how much it needs attention.
public enum Phase: String, Codable, Sendable, Comparable {
    case idle, thinking, running, waiting

    private var rank: Int {
        switch self {
        case .idle: 0
        case .thinking: 1
        case .running: 2
        case .waiting: 3
        }
    }

    public static func < (a: Phase, b: Phase) -> Bool { a.rank < b.rank }
}

/// Everything we persist about a session. Deliberately no prompts, commands or file paths.
public struct SessionState: Codable, Equatable, Sendable {
    public var session: String
    public var phase: Phase
    public var tool: String?
    /// Seconds since 1970.
    public var updated: Double
    /// The Claude Code process, so readers can drop sessions whose process is gone.
    public var pid: Int32?
    /// Sub-agents seen working: opaque agent id -> last hook from it (seconds since 1970). nil when none.
    public var agents: [String: Double]?
    /// The sub-agent whose permission dialog is open, if any.
    public var waitingAgent: String?
    /// Last UserPromptSubmit of the main agent (seconds since 1970): the owner's own activity, which
    /// decides the session the Touch Bar describes. Sub-agent and background events never set it.
    public var prompted: Double?
    /// Colour slot of each open sub-agent (see `AgentPaint`); nil before the first sub-agent.
    public var paint: AgentPaint?

    public init(session: String, phase: Phase, tool: String? = nil, updated: Double, pid: Int32? = nil,
                agents: [String: Double]? = nil, waitingAgent: String? = nil, prompted: Double? = nil,
                paint: AgentPaint? = nil) {
        self.session = session
        self.phase = phase
        self.tool = tool
        self.updated = updated
        self.pid = pid
        self.agents = agents
        self.waitingAgent = waitingAgent
        self.prompted = prompted
        self.paint = paint
    }
}
