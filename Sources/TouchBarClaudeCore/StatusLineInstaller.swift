import Foundation

/// Puts our capture in front of the user's status line: `<self> statusline '<old command>'`.
/// The wrapper saves the documented fields it needs, then runs the old command with the same stdin,
/// so the old status line prints exactly what it printed before.
public enum StatusLineInstaller {
    /// Single-quoted for /bin/sh.
    public static func shellQuote(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }

    /// `executable` is the already quoted path of touchbar-claude-hook.
    public static func wrapped(_ oldCommand: String?, executable: String) -> String {
        let base = executable + " statusline"
        guard let old = oldCommand, !old.trimmingCharacters(in: .whitespaces).isEmpty else { return base }
        return base + " " + shellQuote(old)
    }

    /// Undoes `shellQuote` for a string that is exactly one quoted word; nil otherwise.
    static func shellUnquote(_ s: String) -> String? {
        guard s.count >= 2, s.hasPrefix("'"), s.hasSuffix("'") else { return nil }
        let inner = String(s.dropFirst().dropLast())
        let parts = inner.components(separatedBy: "'\\''")
        guard !parts.contains(where: { $0.contains("'") }) else { return nil }
        return parts.joined(separator: "'")
    }

    /// Splits a status line command we wrote, from any copy of the binary, into the old command it runs
    /// (nil when it runs none). nil when `command` is not ours.
    public static func unwrap(_ command: String) -> (old: String?, executable: String)? {
        guard let range = command.range(of: " statusline") else { return nil }
        let executable = String(command[..<range.lowerBound])
        guard HookInstaller.isOurs(executable) else { return nil }
        let rest = command[range.upperBound...]
        if rest.isEmpty { return (nil, executable) }
        guard rest.hasPrefix(" "), let old = shellUnquote(String(rest.dropFirst())) else { return nil }
        return (old, executable)
    }

    /// Returns the new settings and whether anything changed. Keeps every other `statusLine` key
    /// (padding, refreshInterval, ...) and every other setting. Running it twice changes nothing.
    public static func merge(_ settings: [String: Any], executable: String) throws -> (settings: [String: Any], changed: Bool) {
        var settings = settings
        let base = executable + " statusline"
        guard let current = settings["statusLine"] else {
            settings["statusLine"] = ["type": "command", "command": base]
            return (settings, true)
        }
        guard var line = current as? [String: Any], line["type"] as? String == "command",
              let command = line["command"] as? String else {
            throw HookInstaller.MergeError(description: "\"statusLine\" is not a command status line; not touching it")
        }
        if command == base || command.hasPrefix(base + " ") { return (settings, false) }
        // Wrapped by another copy of the binary: point it at this one, never wrap twice.
        if let ours = unwrap(command) {
            line["command"] = wrapped(ours.old, executable: executable)
        } else {
            line["command"] = wrapped(command, executable: executable)
        }
        settings["statusLine"] = line
        return (settings, true)
    }

    /// Undoes `merge`: the wrapped command comes back as it was; a status line that was only our capture
    /// is removed. Anything that is not ours is left alone. Returns whether anything changed.
    public static func remove(_ settings: [String: Any]) -> (settings: [String: Any], changed: Bool) {
        var settings = settings
        guard var line = settings["statusLine"] as? [String: Any], let command = line["command"] as? String,
              let ours = unwrap(command) else { return (settings, false) }
        if let old = ours.old {
            line["command"] = old
            settings["statusLine"] = line
        } else {
            settings["statusLine"] = nil
        }
        return (settings, true)
    }
}
