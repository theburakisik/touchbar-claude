import Foundation

/// Colours of Clawd, as 0xRRGGBB. Same table and rule as the chatbox strip (mod/agent-strip/hooks/register.tsx).
public enum ClawdPalette {
    public static let coral: UInt32 = 0xD77757
    public static let coralCheek: UInt32 = 0xF2A08C
    public static let grey: UInt32 = 0x8F8A83
    public static let yellow: UInt32 = 0xF2C230
    public static let yellowCheek: UInt32 = 0xE0872E

    /// Sub-agent colours: body and cheek. No coral, yellow or grey.
    public static let fixed: [(body: UInt32, cheek: UInt32)] = [
        (0x8E7CF0, 0xC4BAF7),
        (0x26A69A, 0x93D3CD),
        (0xD65DB1, 0xEBAED8),
        (0x5DB04A, 0xAED8A5),
        (0x3F8FE8, 0x9FC7F4),
        (0xA35BD9, 0xD1ADEC),
        (0x22A0C0, 0x91D0E0),
        (0x8A9E2E, 0xC5CF97),
    ]

    /// Slot 8 and up: golden-angle hues that skip red to yellow, HSL(hue, 55%, 52%); cheek half way to white.
    public static func colour(slot: Int) -> (body: UInt32, cheek: UInt32) {
        if fixed.indices.contains(slot) { return fixed[slot] }
        // Slots come from the state file: keep a corrupt one (negative, huge) from overflowing.
        let slot = min(max(slot, fixed.count), 1_000_000)
        var hue = (200 + Double(slot - fixed.count) * 137.5).truncatingRemainder(dividingBy: 360)
        if hue < 70 { hue += 80 }
        if hue > 340 { hue -= 250 }
        let rgb = [0.0, 8, 4].map { n -> Double in
            let k = (n + hue / 30).truncatingRemainder(dividingBy: 12)
            return 0.52 - 0.55 * 0.48 * max(-1, min(k - 3, 9 - k, 1))
        }
        func pack(_ c: [Double]) -> UInt32 { c.reduce(0) { $0 << 8 | UInt32(($1 * 255).rounded()) } }
        return (pack(rgb), pack(rgb.map { $0 + (1 - $0) * 0.5 }))
    }
}

/// One sub-agent's colour slot and the moment it got it (seconds since 1970).
public struct AgentSlot: Codable, Equatable, Sendable {
    public var slot: Int
    public var since: Double
    public init(slot: Int, since: Double) {
        self.slot = slot
        self.since = since
    }
}

/// Colour slots of a session's open sub-agents plus the slot to try next; written by the hook with the
/// session state, so colours survive app restarts.
public struct AgentPaint: Codable, Equatable, Sendable {
    public var slots: [String: AgentSlot]
    public var next: Int
    public init(slots: [String: AgentSlot] = [:], next: Int = 0) {
        self.slots = slots
        self.next = next
    }

    /// The chatbox strip's `assign`: an agent keeps its slot while it is open; a new one takes the first slot
    /// from `next` on that no open agent holds (after all eight fixed ones: 8, 9, ...); an agent that is gone
    /// frees its slot, and because `next` moves on, the next new agent does not take it straight away.
    /// `ids` in the order they opened (the hook sees one new agent per event).
    public func assigning(_ ids: [String], now: Double) -> AgentPaint {
        var slots = self.slots.filter { ids.contains($0.key) }
        var used = Set(slots.values.map(\.slot))
        let count = ClawdPalette.fixed.count
        // `next` comes from the state file: any value, even Int.max, must not overflow below.
        var next = ((self.next % count) + count) % count
        for id in ids where slots[id] == nil {
            var slot = (0..<count).map { (next + $0) % count }.first { !used.contains($0) } ?? count
            while used.contains(slot) { slot += 1 }
            slots[id] = AgentSlot(slot: slot, since: now)
            used.insert(slot)
            if slot < count { next = (slot + 1) % count }
        }
        return AgentPaint(slots: slots, next: next)
    }
}

/// One Clawd on the bar.
public struct CrewMember: Equatable, Sendable {
    public enum Activity: Equatable, Sendable { case idle, working, waiting }
    public var id: String
    public var activity: Activity
    /// 0 for the main agent.
    public var slot: Int
    /// When it started (seconds since 1970); the phase of its routine counts from here.
    public var since: Double

    public init(id: String, activity: Activity, slot: Int, since: Double) {
        self.id = id
        self.activity = activity
        self.slot = slot
        self.since = since
    }

    public var look: Look {
        switch activity {
        case .idle: .idle
        case .working: .main
        case .waiting: .waiting
        }
    }

    /// Body and cheek; nil cheek means none (idle). Sub-agents use their slot's colour.
    public func colours(isMain: Bool) -> (body: UInt32, cheek: UInt32?) {
        switch activity {
        case .idle: (ClawdPalette.grey, nil)
        case .waiting: (ClawdPalette.yellow, ClawdPalette.yellowCheek)
        case .working:
            isMain ? (ClawdPalette.coral, ClawdPalette.coralCheek)
                : { let c = ClawdPalette.colour(slot: slot); return (c.body, c.cheek) }()
        }
    }
}

/// What the Clawd area shows: the active session's main agent and its live sub-agents.
public struct Crew: Equatable, Sendable {
    /// Its `since` is left at 0: the app counts the main routine from when the main look changed.
    public var main: CrewMember.Activity
    /// In the order they started (then by id).
    public var agents: [CrewMember]
    public var session: String?

    public init(main: CrewMember.Activity, agents: [CrewMember] = [], session: String? = nil) {
        self.main = main
        self.agents = agents
        self.session = session
    }
}

/// The hook's colour slots for `s`, completed for agents it has none for (state files written before the
/// hook assigned colours): those take free slots in the order they were last heard from.
public func paint(of s: SessionState) -> AgentPaint {
    let old = s.paint ?? AgentPaint()
    let agents = s.agents ?? [:]
    let missing = agents.filter { old.slots[$0.key] == nil }.sorted { ($0.value, $0.key) < ($1.value, $1.key) }
    guard !missing.isEmpty else { return old }
    var result = old
    for (id, heard) in missing {
        result = result.assigning(Array(result.slots.keys) + [id], now: heard)
    }
    return result
}

/// The main Clawd: yellow when any live session waits for the owner (except a sub-agent of the active
/// session, which turns its own Clawd yellow), coral while the active session's main agent works, else grey.
/// Sub-agents: those of the active session heard from within `agentStaleAfter`; one with an open permission
/// dialog is waiting. Same stale rules as `look(of:now:)`.
public func crew(_ states: [SessionState], now: Double, staleAfter: Double = 30 * 60, agentStaleAfter: Double = 10 * 60,
                 isAlive: (Int32) -> Bool) -> Crew {
    let live = states.filter { $0.pid.map(isAlive) ?? true }
    guard let active = activeSession(live, isAlive: isAlive) else { return Crew(main: .idle) }
    let fresh = now - active.updated <= staleAfter
    let othersWait = live.contains { $0.session != active.session && look(of: $0, now: now, staleAfter: staleAfter) == .waiting }
    let main: CrewMember.Activity = othersWait || (fresh && active.phase == .waiting) ? .waiting
        : fresh && active.phase != .idle ? .working : .idle
    let slots = paint(of: active).slots
    let agents = (active.agents ?? [:]).filter { now - $0.value <= agentStaleAfter }.keys.map { id -> CrewMember in
        let slot = slots[id] ?? AgentSlot(slot: 0, since: now)
        return CrewMember(id: id, activity: fresh && active.waitingAgent == id ? .waiting : .working, slot: slot.slot, since: slot.since)
    }.sorted { ($0.since, $0.id) < ($1.since, $1.id) }
    return Crew(main: main, agents: agents, session: active.session)
}

/// Where the small Clawds sit: cell `i` is column `i / 2`, bottom row for even `i`, top row for odd, so a
/// cell keeps its place whatever the number of columns.
public enum CrewGrid {
    /// Keeps every visible agent in the cell it had; new ones take the lowest free cell. When more agents run
    /// than there are cells, the last cell shows "+N" instead and `hidden` is N: nobody is dropped silently.
    /// Waiting agents are always among the visible ones, then those already on the bar, then by start order.
    public static func place(_ ids: [String], waiting: Set<String> = [], previous: [String: Int], cells: Int)
        -> (cells: [String: Int], hidden: Int) {
        let capacity = ids.count > cells ? max(0, cells - 1) : cells
        let ranked = ids.filter { waiting.contains($0) }
            + ids.filter { !waiting.contains($0) && previous[$0] != nil }
            + ids.filter { !waiting.contains($0) && previous[$0] == nil }
        let shown = Set(ranked.prefix(capacity))
        var result: [String: Int] = [:]
        var taken = Set<Int>()
        for id in ids where shown.contains(id) {
            if let cell = previous[id], cell < capacity, !taken.contains(cell) {
                result[id] = cell
                taken.insert(cell)
            }
        }
        for id in ids where shown.contains(id) && result[id] == nil {
            let cell = (0..<capacity).first { !taken.contains($0) }!
            result[id] = cell
            taken.insert(cell)
        }
        return (result, ids.count - result.count)
    }
}

/// Widths of the Clawd area and the usage strip for a number of sub-agents. Their sum never changes, so the
/// /model button and the system keys never move; only a few steps, so the bar re-lays out rarely.
public struct BarLayout: Equatable, Sendable {
    /// The main Clawd's item (1 pt per 20 SVG units).
    public static let mainWidth: CGFloat = 44
    /// Pitch of the small Clawds' columns (half size: 1 pt per art pixel, 1 device pixel on 2x): their
    /// 22 pt canvas, which every pose stays inside (see the tests), so neighbours never touch.
    public static let columnWidth: CGFloat = 22
    /// Two rows of small Clawds, 15 pt each.
    public static let rows = 2
    /// Clawd area + usage strip; what the bar had before (44 + 450).
    public static let total: CGFloat = 494

    /// `full`: bars beside the numbers (as before). The others: thin bars under the numbers, countdowns on the
    /// label line; `tight` also uses slightly smaller type.
    public enum Strip: Equatable, Sendable { case full, roomy, compact, tight }

    public var columns: Int
    public var strip: Strip
    public var cells: Int { columns * Self.rows }
    public var clawdWidth: CGFloat { Self.mainWidth + CGFloat(columns) * Self.columnWidth + (columns > 0 ? 2 : 0) }
    public var stripWidth: CGFloat { Self.total - clawdWidth }

    public init(columns: Int, strip: Strip) {
        self.columns = columns
        self.strip = strip
    }

    /// No sub-agent: the full strip. 1-4: 2 columns; 5-8: 4; more: 6 (12 Clawds; beyond that 11 and "+N").
    public static let steps: [BarLayout] = [
        BarLayout(columns: 0, strip: .full),
        BarLayout(columns: 2, strip: .roomy),
        BarLayout(columns: 4, strip: .compact),
        BarLayout(columns: 6, strip: .tight),
    ]

    /// Usage strip blocks (model, context, 5 hours, week, project) and the gap between them; they fill
    /// `stripWidth` exactly.
    public static func blocks(_ strip: Strip) -> (widths: [CGFloat], gap: CGFloat) {
        switch strip {
        case .full: ([76, 82, 88, 84, 84], 9)
        case .roomy: ([76, 70, 74, 70, 78], 9)
        case .compact: ([74, 62, 68, 62, 66], 7)
        case .tight: ([70, 58, 64, 56, 52], 4)
        }
    }

    public static func step(for agents: Int) -> Int {
        steps.firstIndex { $0.cells >= agents } ?? steps.count - 1
    }
}

/// Grows the Clawd area at once (an agent must never wait for room), shrinks it only after fewer agents have
/// run for `shrinkAfter` seconds, so agents that come and go quickly do not make the strip jump back and forth.
public struct LayoutHold: Equatable, Sendable {
    public var step = 0
    public var lowSince: Double?
    public let shrinkAfter: Double

    public init(shrinkAfter: Double = 8) { self.shrinkAfter = shrinkAfter }

    public mutating func update(agents: Int, now: Double) -> BarLayout {
        let wanted = BarLayout.step(for: agents)
        if wanted >= step {
            step = wanted
            lowSince = nil
        } else if let since = lowSince {
            if now - since >= shrinkAfter {
                step = wanted
                lowSince = nil
            }
        } else {
            lowSince = now
        }
        return BarLayout.steps[step]
    }
}
