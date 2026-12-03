import Foundation

/// The few fields we read from a hook's stdin JSON. Everything else (prompt, tool_input, ...) is ignored.
public struct HookEvent: Decodable, Equatable, Sendable {
    public var name: String
    public var sessionID: String
    public var toolName: String?
    public var notificationType: String?
    /// Set when the hook fires inside a sub-agent (and on SubagentStart/SubagentStop).
    public var agentID: String?
    /// Stop only: how many background sub-agents are still running (nil when the field is absent).
    public var backgroundSubagents: Int?

    enum CodingKeys: String, CodingKey {
        case name = "hook_event_name"
        case sessionID = "session_id"
        case toolName = "tool_name"
        case notificationType = "notification_type"
        case agentID = "agent_id"
        case backgroundTasks = "background_tasks"
    }

    private struct BackgroundTask: Decodable { var type: String? }

    public init(name: String, sessionID: String, toolName: String? = nil, notificationType: String? = nil,
                agentID: String? = nil, backgroundSubagents: Int? = nil) {
        self.name = name
        self.sessionID = sessionID
        self.toolName = toolName
        self.notificationType = notificationType
        self.agentID = agentID
        self.backgroundSubagents = backgroundSubagents
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        sessionID = try c.decode(String.self, forKey: .sessionID)
        toolName = try? c.decodeIfPresent(String.self, forKey: .toolName)
        notificationType = try? c.decodeIfPresent(String.self, forKey: .notificationType)
        let agent: String? = (try? c.decodeIfPresent(String.self, forKey: .agentID)) ?? nil
        agentID = agent?.isEmpty == false ? agent : nil
        // Only the count of sub-agent entries is kept; any other shape counts as "unknown".
        let tasks: [BackgroundTask]? = (try? c.decodeIfPresent([BackgroundTask].self, forKey: .backgroundTasks)) ?? nil
        backgroundSubagents = tasks?.filter { $0.type == "subagent" }.count
    }

    public static func parse(_ data: Data) -> HookEvent? {
        try? JSONDecoder().decode(HookEvent.self, from: data)
    }
}

public enum Transition: Equatable, Sendable {
    case set(SessionState)
    case remove
    case none
}

/// Pure state machine: what a session's state becomes after a hook event.
/// `phase`/`tool` describe the main agent; sub-agents are tracked apart in `agents`/`waitingAgent`.
public func transition(from previous: SessionState?, on event: HookEvent, now: Double, pid: Int32?) -> Transition {
    var agents = previous?.agents ?? [:]
    var waitingAgent = previous?.waitingAgent
    let prompted = event.name == "UserPromptSubmit" && event.agentID == nil ? now : previous?.prompted
    func set(_ phase: Phase, tool: String? = nil) -> Transition {
        // Colours: open agents keep theirs, a new one takes the next free slot (same rule as the chatbox strip).
        let old = previous?.paint ?? AgentPaint()
        let ids = agents.keys.sorted { (old.slots[$0]?.since ?? .infinity, $0) < (old.slots[$1]?.since ?? .infinity, $1) }
        let paint = previous?.paint == nil && agents.isEmpty ? nil : old.assigning(ids, now: now)
        return .set(SessionState(session: event.sessionID, phase: phase, tool: tool.map(shortToolName),
                                 updated: now, pid: pid ?? previous?.pid,
                                 agents: agents.isEmpty ? nil : agents, waitingAgent: waitingAgent, prompted: prompted,
                                 paint: paint))
    }
    if let agent = event.agentID, event.name != "SessionEnd" {
        // A sub-agent's own events never change the main agent's phase.
        switch event.name {
        case "SubagentStop":
            agents[agent] = nil
            if waitingAgent == agent { waitingAgent = nil }
        case "PermissionRequest":
            agents[agent] = now
            waitingAgent = agent
        case "Notification":
            guard ["permission_prompt", "elicitation_dialog"].contains(event.notificationType) else { return .none }
            agents[agent] = now
            waitingAgent = agent
        default:
            // Any later event from that agent means its dialog was answered.
            agents[agent] = now
            if waitingAgent == agent { waitingAgent = nil }
        }
        return set(previous?.phase ?? .idle, tool: previous?.tool)
    }
    switch event.name {
    case "SessionStart":
        agents = [:]
        waitingAgent = nil
        return set(.idle)
    case "Stop":
        // Stop lists the background work still running. Foreground sub-agents are over by now, so
        // only that many entries can be real: keep the most recently heard ones, drop missed stops.
        if let running = event.backgroundSubagents {
            if running < agents.count {
                let keep = Set(agents.sorted { ($0.value, $0.key) > ($1.value, $1.key) }.prefix(running).map(\.key))
                agents = agents.filter { keep.contains($0.key) }
            }
            if let w = waitingAgent, agents[w] == nil { waitingAgent = nil }
        }
        return set(.idle)
    case "StopFailure":
        return set(.idle)
    case "UserPromptSubmit", "PostToolUse", "PostToolUseFailure", "PermissionDenied":
        return set(.thinking)
    case "PreToolUse":
        return set(.running, tool: event.toolName)
    case "PermissionRequest":
        return set(.waiting, tool: event.toolName ?? previous?.tool)
    case "Notification":
        switch event.notificationType {
        case "permission_prompt", "elicitation_dialog":
            // Fires ~6 s after the dialog appears; only trust it while a tool is pending.
            guard previous == nil || previous!.phase >= .running else { return .none }
            return set(.waiting, tool: previous?.tool)
        case "idle_prompt":
            // Only sent when no background agent is running.
            agents = [:]
            waitingAgent = nil
            return set(.idle)
        default:
            return .none
        }
    case "SessionEnd":
        return .remove
    default:
        return .none
    }
}

/// "mcp__server__do_thing" -> "do_thing"; long names are cut so they fit on the Touch Bar.
func shortToolName(_ name: String) -> String {
    let base = name.hasPrefix("mcp__") ? String(name.split(separator: "__").last ?? Substring(name)) : name
    return base.count > 24 ? String(base.prefix(23)) + "…" : base
}
