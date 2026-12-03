import Foundation

/// Builds and merges the `hooks` section of a Claude Code settings file.
public enum HookInstaller {
    /// UserPromptSubmit gives "thinking"; PermissionRequest gives "waiting" at once (Notification's
    /// permission_prompt only fires after ~6 s); PostToolUseFailure/PermissionDenied/StopFailure keep
    /// failed paths from sticking; SessionStart/SessionEnd add and remove the session;
    /// SubagentStart/SubagentStop track sub-agents (their tool events carry `agent_id`).
    public static let events = [
        "SessionStart", "UserPromptSubmit", "PreToolUse", "PermissionRequest", "PostToolUse",
        "PostToolUseFailure", "PermissionDenied", "Notification", "SubagentStart", "SubagentStop",
        "Stop", "StopFailure", "SessionEnd",
    ]

    public struct MergeError: Error, CustomStringConvertible {
        public let description: String
    }

    static func entry(command: String) -> [String: Any] {
        ["hooks": [["type": "command", "command": command, "timeout": 5]]]
    }

    /// Our hooks alone, e.g. for `claude --settings <file>`.
    public static func hooksSettings(command: String) -> [String: Any] {
        ["hooks": Dictionary(uniqueKeysWithValues: events.map { ($0, [entry(command: command)]) })]
    }

    /// The binary's file name; any hook command that is just a path to it (quoted or not) is ours.
    public static let binaryName = "touchbar-claude-hook"

    /// True for `'/any/path/touchbar-claude-hook'` or `/any/path/touchbar-claude-hook` with no arguments:
    /// our hook, possibly installed from another copy of the binary.
    public static func isOurs(_ command: String) -> Bool {
        let t = command.trimmingCharacters(in: .whitespaces)
        let path: String
        if t.hasPrefix("'") {
            guard let unquoted = StatusLineInstaller.shellUnquote(t) else { return false }
            path = unquoted
        } else {
            guard !t.contains(" "), !t.contains("'") else { return false }
            path = t
        }
        return path == binaryName || path.hasSuffix("/" + binaryName)
    }

    /// Adds our hook to every event in `settings`, keeping everything already there.
    /// Events that already run `command` are left alone, so running it twice changes nothing. An entry that
    /// runs another copy of the binary (installed from a different path) is pointed at `command` instead of
    /// adding a second one, so moving the binary never makes every hook run twice.
    public static func merge(_ settings: [String: Any], command: String) throws -> (settings: [String: Any], added: [String]) {
        var settings = settings
        guard var hooks = (settings["hooks"] ?? [String: Any]()) as? [String: Any] else {
            throw MergeError(description: "\"hooks\" is not an object; not touching it")
        }
        var added: [String] = []
        for event in events {
            guard var groups = (hooks[event] ?? [Any]()) as? [Any] else {
                throw MergeError(description: "\"hooks.\(event)\" is not an array; not touching it")
            }
            let present = groups.contains { group in
                ((group as? [String: Any])?["hooks"] as? [[String: Any]])?.contains { $0["command"] as? String == command } == true
            }
            if present { continue }
            var repointed = false
            groups = groups.map { group in
                guard !repointed, var g = group as? [String: Any], var list = g["hooks"] as? [[String: Any]],
                      let i = list.firstIndex(where: { ($0["command"] as? String).map(isOurs) == true }) else { return group }
                list[i]["command"] = command
                g["hooks"] = list
                repointed = true
                return g
            }
            if !repointed { groups.append(entry(command: command)) }
            hooks[event] = groups
            added.append(event)
        }
        settings["hooks"] = hooks
        return (settings, added)
    }

    /// Takes every hook entry that runs any copy of our binary out of `settings`, and groups and events
    /// left empty by that; everything else stays. Returns the events that had one.
    public static func remove(_ settings: [String: Any]) throws -> (settings: [String: Any], removed: [String]) {
        var settings = settings
        guard let current = settings["hooks"] else { return (settings, []) }
        guard var hooks = current as? [String: Any] else {
            throw MergeError(description: "\"hooks\" is not an object; not touching it")
        }
        var removed: [String] = []
        for (event, value) in hooks {
            guard let groups = value as? [Any] else { continue }
            var touched = false
            let kept: [Any] = groups.compactMap { group in
                guard var g = group as? [String: Any], let list = g["hooks"] as? [[String: Any]] else { return group }
                let rest = list.filter { !(($0["command"] as? String).map(isOurs) ?? false) }
                guard rest.count != list.count else { return group }
                touched = true
                if rest.isEmpty { return nil }
                g["hooks"] = rest
                return g
            }
            guard touched else { continue }
            removed.append(event)
            hooks[event] = kept.isEmpty ? nil : kept
        }
        settings["hooks"] = hooks.isEmpty ? nil : hooks
        return (settings, removed.sorted())
    }

    /// What a dry run shows: only the hook entries and the status line command that differ between
    /// `before` and `after`, one `-`/`+` line each, like a unified diff. No other key or value is ever
    /// printed, so the output is safe to show (settings files can hold tokens in `env` or other hooks).
    public static func changes(from before: [String: Any], to after: [String: Any]) -> [String] {
        func commands(_ settings: [String: Any]) -> [String: [String]] {
            var result: [String: [String]] = [:]
            for (event, value) in settings["hooks"] as? [String: Any] ?? [:] {
                for group in value as? [Any] ?? [] {
                    guard let g = group as? [String: Any], let list = g["hooks"] as? [[String: Any]] else { continue }
                    let matcher = (g["matcher"] as? String).map { $0.isEmpty ? "" : "[\($0)]" } ?? ""
                    result[event + matcher, default: []] += list.compactMap { $0["command"] as? String }
                }
            }
            return result
        }
        func minus(_ a: [String], _ b: [String]) -> [String] {
            var rest = b
            return a.filter { item in
                guard let i = rest.firstIndex(of: item) else { return true }
                rest.remove(at: i)
                return false
            }
        }
        let old = commands(before), new = commands(after)
        let rank = { (key: String) in events.firstIndex { key == $0 || key.hasPrefix($0 + "[") } ?? events.count }
        let keys = Set(old.keys).union(new.keys).sorted { (rank($0), $0) < (rank($1), $1) }
        var lines: [String] = []
        for key in keys {
            let (a, b) = (old[key] ?? [], new[key] ?? [])
            lines += minus(a, b).map { "- hooks.\(key): \($0)" } + minus(b, a).map { "+ hooks.\(key): \($0)" }
        }
        let lineBefore = (before["statusLine"] as? [String: Any])?["command"] as? String
        let lineAfter = (after["statusLine"] as? [String: Any])?["command"] as? String
        if lineBefore != lineAfter {
            if let lineBefore { lines.append("- statusLine.command: \(lineBefore)") }
            if let lineAfter { lines.append("+ statusLine.command: \(lineAfter)") }
        }
        return lines
    }

    public static func json(_ object: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    }
}
