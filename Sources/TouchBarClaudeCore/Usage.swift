import Foundation

/// One rate-limit window as the status line reported it.
public struct UsageWindow: Codable, Equatable, Sendable {
    /// 0 to 100, as reported (may have a decimal).
    public var usedPercent: Double
    /// Unix epoch seconds.
    public var resetsAt: Double

    public init(usedPercent: Double, resetsAt: Double) {
        self.usedPercent = usedPercent
        self.resetsAt = resetsAt
    }
}

/// What one status line run told us. Only fields Claude Code documents for the status line input
/// (https://code.claude.com/docs/en/statusline#available-data); anything it left out stays nil.
/// Deliberately no paths: the project is the folder's last component only.
public struct UsageSnapshot: Codable, Equatable, Sendable {
    public var session: String
    /// When we captured it (seconds since 1970).
    public var updated: Double
    /// The Claude Code process that ran the status line.
    public var pid: Int32?
    /// `model.display_name`, e.g. "Opus 5.5".
    public var model: String?
    /// `effort.level`; absent when the model takes no effort.
    public var effort: String?
    /// Input tokens of the last response: `context_window.current_usage` input + cache creation + cache read
    /// (the same sum `used_percentage` is computed from). nil before the first response and after /compact.
    public var contextUsed: Int?
    /// `context_window.context_window_size`.
    public var contextSize: Int?
    /// `rate_limits.five_hour`; only for claude.ai subscribers, after the first response.
    public var fiveHour: UsageWindow?
    /// `rate_limits.seven_day`.
    public var sevenDay: UsageWindow?
    /// Last path component of `workspace.project_dir` (else `workspace.current_dir`, else `cwd`).
    public var project: String?

    public init(session: String, updated: Double, pid: Int32? = nil, model: String? = nil, effort: String? = nil,
                contextUsed: Int? = nil, contextSize: Int? = nil, fiveHour: UsageWindow? = nil,
                sevenDay: UsageWindow? = nil, project: String? = nil) {
        self.session = session
        self.updated = updated
        self.pid = pid
        self.model = model
        self.effort = effort
        self.contextUsed = contextUsed
        self.contextSize = contextSize
        self.fiveHour = fiveHour
        self.sevenDay = sevenDay
        self.project = project
    }

    /// Parses the JSON Claude Code writes to a status line command's stdin. nil without a session id.
    /// Wrong types, nulls and missing objects simply leave the field nil: never a default number.
    public static func parse(statusLine data: Data, now: Double, pid: Int32?) -> UsageSnapshot? {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let session = root["session_id"] as? String, !session.isEmpty else { return nil }
        func object(_ value: Any?) -> [String: Any]? { value as? [String: Any] }
        func number(_ value: Any?) -> Double? {
            // JSONSerialization gives NSNumber for both numbers and booleans; refuse booleans.
            guard let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() else { return nil }
            let d = n.doubleValue
            // Finite and within what an Int holds (token counts, epoch seconds), else unusable.
            return d.isFinite && abs(d) < 1e15 ? d : nil
        }
        func text(_ value: Any?) -> String? {
            guard let s = (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty else { return nil }
            return s
        }
        func window(_ value: Any?) -> UsageWindow? {
            guard let w = object(value), let used = number(w["used_percentage"]), used >= 0,
                  let resets = number(w["resets_at"]), resets > 0 else { return nil }
            return UsageWindow(usedPercent: used, resetsAt: resets)
        }

        var snapshot = UsageSnapshot(session: session, updated: now, pid: pid)
        snapshot.model = text(object(root["model"])?["display_name"])
        snapshot.effort = text(object(root["effort"])?["level"])
        let context = object(root["context_window"])
        if let size = number(context?["context_window_size"]), size > 0 { snapshot.contextSize = Int(size) }
        if let usage = object(context?["current_usage"]) {
            let parts = ["input_tokens", "cache_creation_input_tokens", "cache_read_input_tokens"].map { number(usage[$0]) }
            // All zeros right after /compact means "not measured yet" per the docs.
            if parts.allSatisfy({ $0 != nil && $0! >= 0 }) {
                let sum = parts.reduce(0) { $0 + $1! }
                if sum > 0 { snapshot.contextUsed = Int(sum) }
            }
        }
        let limits = object(root["rate_limits"])
        snapshot.fiveHour = window(limits?["five_hour"])
        snapshot.sevenDay = window(limits?["seven_day"])
        let workspace = object(root["workspace"])
        if let dir = text(workspace?["project_dir"]) ?? text(workspace?["current_dir"]) ?? text(root["cwd"]) {
            let name = URL(fileURLWithPath: dir).lastPathComponent
            snapshot.project = name.isEmpty || name == "/" ? nil : name
        }
        return snapshot
    }
}

/// One small JSON file per session under `<state directory>/usage/`, like `StateStore`.
public struct UsageStore: Sendable {
    public let directory: URL
    public var usageDirectory: URL { directory.appendingPathComponent("usage", isDirectory: true) }

    public init(directory: URL) { self.directory = directory }

    func fileURL(for session: String) -> URL? {
        StateStore(directory: directory).fileURL(for: session).map {
            usageDirectory.appendingPathComponent($0.lastPathComponent)
        }
    }

    public func write(_ snapshot: UsageSnapshot) throws {
        guard let url = fileURL(for: snapshot.session) else { return }
        try FileManager.default.createDirectory(at: usageDirectory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try JSONEncoder().encode(snapshot).write(to: url, options: .atomic)
    }

    public func all() -> [UsageSnapshot] {
        let files = (try? FileManager.default.contentsOfDirectory(at: usageDirectory, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "json" }.compactMap {
            guard let data = readSmallFile($0) else { return nil }
            return try? JSONDecoder().decode(UsageSnapshot.self, from: data)
        }
    }

    /// Deletes snapshots whose Claude process is gone or that are older than `maxAge` seconds.
    public func prune(now: Double, maxAge: Double = 24 * 3600, isAlive: (Int32) -> Bool) {
        for s in all() where now - s.updated > maxAge || s.pid.map({ !isAlive($0) }) == true {
            if let url = fileURL(for: s.session) { try? FileManager.default.removeItem(at: url) }
        }
    }
}

/// What the Touch Bar strip shows. nil fields are drawn as "—".
public struct UsageDisplay: Equatable, Sendable {
    public var model: String?
    public var effort: String?
    public var contextUsed: Int?
    public var contextSize: Int?
    public var fiveHour: UsageWindow?
    public var sevenDay: UsageWindow?
    public var project: String?

    public init(model: String? = nil, effort: String? = nil, contextUsed: Int? = nil, contextSize: Int? = nil,
                fiveHour: UsageWindow? = nil, sevenDay: UsageWindow? = nil, project: String? = nil) {
        self.model = model
        self.effort = effort
        self.contextUsed = contextUsed
        self.contextSize = contextSize
        self.fiveHour = fiveHour
        self.sevenDay = sevenDay
        self.project = project
    }

    /// Context fill 0...1, only when both numbers are known.
    public var contextFraction: Double? {
        guard let used = contextUsed, let size = contextSize, size > 0 else { return nil }
        return min(1, Double(used) / Double(size))
    }
}

/// Session facts (model, effort, context, project) come from `session` (the one Clawd describes, see
/// `activeSession`); without a snapshot of it they stay nil ("—"), never another session's numbers.
/// With no session given (no hook state at all) they come from the most recently captured live session.
/// Rate limits are per account, so each window is the newest live reading of it; a window whose reset
/// time has passed is dropped (its value since the reset is unknown), as Claude Code itself does.
/// Snapshots of a Claude process that is gone are ignored.
public func usageDisplay(_ snapshots: [UsageSnapshot], now: Double, isAlive: (Int32) -> Bool,
                         session: String? = nil) -> UsageDisplay {
    let live = snapshots.filter { $0.pid.map(isAlive) ?? true }.sorted { $0.updated > $1.updated }
    var display = UsageDisplay()
    if let s = session.map({ id in live.first { $0.session == id } }) ?? live.first {
        display.model = s.model
        display.effort = s.effort
        display.contextUsed = s.contextUsed
        display.contextSize = s.contextSize
        display.project = s.project
    }
    display.fiveHour = live.lazy.compactMap(\.fiveHour).first { $0.resetsAt > now }
    display.sevenDay = live.lazy.compactMap(\.sevenDay).first { $0.resetsAt > now }
    return display
}

/// 950 -> "950", 39933 -> "40k", 224000 -> "224k", 1000000 -> "1M", 1500000 -> "1.5M".
public func formatTokens(_ n: Int) -> String {
    if n < 1000 { return "\(max(0, n))" }
    if n < 999_500 { return "\(Int((Double(n) / 1000).rounded()))k" }
    let m = (Double(n) / 100_000).rounded() / 10
    return m == m.rounded() ? "\(Int(m))M" : String(format: "%.1fM", m)
}

/// Time until a reset: "45m", "2h33m", "6d23h"; "<1m" in the last minute. Never rounds up.
public func formatCountdown(until resetsAt: Double, now: Double) -> String {
    // Clamped so a corrupt snapshot (resetsAt far in the future, NaN) cannot trap the Int conversion.
    let seconds = resetsAt - now
    let minutes = seconds.isFinite ? Int(min(max(0, seconds), 1e9) / 60) : 0
    if minutes < 1 { return "<1m" }
    if minutes < 60 { return "\(minutes)m" }
    if minutes < 24 * 60 { return "\(minutes / 60)h\(String(format: "%02d", minutes % 60))m" }
    return "\(minutes / (24 * 60))d\((minutes / 60) % 24)h"
}

/// Whole percent, rounded down so 100% only appears when the window is really used up.
public func formatPercent(_ value: Double) -> String {
    guard value.isFinite else { return "—" }
    return "\(Int(min(max(0, value), 1e9).rounded(.down)))%"
}
