// Claude Code hook handler. As a hook (no arguments) it reads the event JSON on stdin, updates the
// session's state file, prints nothing and always exits 0 within 2 seconds.
// With arguments it is a small CLI for installing the hooks and the status line capture; see `usage`.
import Foundation
import TouchBarClaudeCore

signal(SIGPIPE, SIG_IGN)
signal(SIGALRM) { _ in _exit(0) }  // never hold Claude up, whatever happens
alarm(2)

let usage = """
    usage: touchbar-claude-hook                       (as a Claude Code hook: reads stdin)
           touchbar-claude-hook print-settings        print a settings JSON with only our hooks
           touchbar-claude-hook install [--settings FILE] [--write]
               merge our hooks into FILE (default ~/.claude/settings.json); prints only what would
               change (hook entries and statusLine.command, never other settings) and changes
               nothing unless --write is given (then a .bak copy is kept)
           touchbar-claude-hook install-statusline [--settings FILE] [--write]
               wrap FILE's statusLine command with our capture, same dry run / --write / .bak rules
           touchbar-claude-hook uninstall [--settings FILE] [--write]
               take our hooks and the status line capture back out of FILE (the old status line
               command comes back as it was); same dry run / --write / .bak rules
           touchbar-claude-hook statusline ['OLD COMMAND']
               (as the status line) save the usage fields, then run OLD COMMAND with the same stdin
    """

func fail(_ message: String, status: Int32 = 1) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(status)
}

/// Reads `--settings FILE` (default ~/.claude/settings.json); a missing file counts as empty.
func readSettings(_ args: [String]) -> (path: String, settings: [String: Any]) {
    let path = args.firstIndex(of: "--settings").flatMap { args.indices.contains($0 + 1) ? args[$0 + 1] : nil }
        ?? NSString(string: "~/.claude/settings.json").expandingTildeInPath
    guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)) else { return (path, [:]) }
    guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
        fail("\(path) is not a JSON object; not touching it")
    }
    return (path, object)
}

/// The dry run's output: only the changed hook entries and statusLine.command, never the whole file.
func printChanges(from before: [String: Any], to after: [String: Any], path: String) {
    let name = URL(fileURLWithPath: path).lastPathComponent
    print("--- \(name) (now)\n+++ \(name) (with --write)")
    for line in HookInstaller.changes(from: before, to: after) { print(line) }
    fflush(stdout)
}

/// Keeps a timestamped copy of `path` (if it exists), then writes `data` atomically. A symlinked
/// settings file (dotfiles) is written through the link, so the link itself stays.
func save(_ data: Data, to path: String) throws {
    let path = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
    if FileManager.default.fileExists(atPath: path) {
        let stamp = path + ".bak-\(Int(Date().timeIntervalSince1970))"
        var backup = stamp
        var n = 1
        while FileManager.default.fileExists(atPath: backup) { n += 1; backup = stamp + "-\(n)" }
        try FileManager.default.copyItem(atPath: path, toPath: backup)
        FileHandle.standardError.write(Data("backup: \(backup)\n".utf8))
    }
    try data.write(to: URL(fileURLWithPath: path), options: .atomic)
}

/// The status line: save what we need, then become the old status line command with the same stdin,
/// so its output and exit status are exactly what they were without us.
func runStatusLine(_ rest: [String]) -> Never {
    let input = (try? FileHandle.standardInput.readToEnd()) ?? Data()
    let now = Date().timeIntervalSince1970
    if let snapshot = UsageSnapshot.parse(statusLine: input, now: now, pid: claudeProcessID()) {
        let store = UsageStore(directory: StateStore.defaultDirectory())
        try? store.write(snapshot)
        store.prune(now: now, isAlive: processIsAlive)
    }
    guard let command = rest.first, !command.isEmpty else { exit(0) }
    // Our own signal settings must not leak into the old command.
    signal(SIGPIPE, SIG_DFL)
    signal(SIGALRM, SIG_DFL)
    // stdin is used up: hand the same bytes over through an unlinked temp file.
    let path = NSTemporaryDirectory() + "touchbar-claude-statusline-\(getpid())-\(UUID().uuidString)"
    let fd = open(path, O_RDWR | O_CREAT | O_EXCL, 0o600)
    if fd >= 0 {
        unlink(path)
        input.withUnsafeBytes { buffer in
            var offset = 0
            while offset < buffer.count {
                let n = write(fd, buffer.baseAddress! + offset, buffer.count - offset)
                if n <= 0 { break }
                offset += n
            }
        }
        lseek(fd, 0, SEEK_SET)
        dup2(fd, STDIN_FILENO)
        close(fd)
    }
    let argv: [UnsafeMutablePointer<CChar>?] = [strdup("sh"), strdup("-c"), strdup(command), nil]
    execv("/bin/sh", argv)
    fail("statusline: cannot run /bin/sh", status: 127)
}

func runCLI(_ args: [String]) -> Never {
    alarm(0)
    let selfPath = Bundle.main.executablePath ?? CommandLine.arguments[0]
    let command = "'" + selfPath.replacingOccurrences(of: "'", with: "'\\''") + "'"
    switch args.first {
    case "print-settings":
        guard let data = try? HookInstaller.json(HookInstaller.hooksSettings(command: command)) else { fail("encode failed") }
        print(String(decoding: data, as: UTF8.self))
    case "statusline":
        runStatusLine(Array(args.dropFirst()))
    case "install-statusline":
        let (path, current) = readSettings(args)
        do {
            let (merged, changed) = try StatusLineInstaller.merge(current, executable: command)
            let data = try HookInstaller.json(merged)
            guard args.contains("--write") else {
                if changed { printChanges(from: current, to: merged, path: path) }
                fail(changed ? "dry run: the status line capture would run first. Re-run with --write to save." : "already installed; nothing to do", status: 0)
            }
            if !changed { fail("already installed; nothing to do", status: 0) }
            try save(data, to: path)
            FileHandle.standardError.write(Data("statusLine now runs the capture first\n".utf8))
        } catch {
            fail("install-statusline failed: \(error)")
        }
    case "uninstall":
        let (path, current) = readSettings(args)
        do {
            let (withoutHooks, removed) = try HookInstaller.remove(current)
            let (result, lineChanged) = StatusLineInstaller.remove(withoutHooks)
            let data = try HookInstaller.json(result)
            let summary = (removed.isEmpty ? [] : ["hooks for: \(removed.joined(separator: ", "))"])
                + (lineChanged ? ["the status line capture"] : [])
            guard !summary.isEmpty else { fail("nothing of ours in \(path); nothing to do", status: 0) }
            guard args.contains("--write") else {
                printChanges(from: current, to: result, path: path)
                fail("dry run: would remove \(summary.joined(separator: " and ")). Re-run with --write to save.", status: 0)
            }
            try save(data, to: path)
            FileHandle.standardError.write(Data("removed \(summary.joined(separator: " and "))\n".utf8))
        } catch {
            fail("uninstall failed: \(error)")
        }
    case "install":
        let (path, current) = readSettings(args)
        do {
            let (merged, added) = try HookInstaller.merge(current, command: command)
            let data = try HookInstaller.json(merged)
            guard args.contains("--write") else {
                if !added.isEmpty { printChanges(from: current, to: merged, path: path) }
                fail(added.isEmpty ? "already installed; nothing to do" : "dry run: would add \(added.joined(separator: ", ")). Re-run with --write to save.", status: 0)
            }
            if added.isEmpty { fail("already installed; nothing to do", status: 0) }
            try save(data, to: path)
            FileHandle.standardError.write(Data("added hooks for: \(added.joined(separator: ", "))\n".utf8))
        } catch {
            fail("install failed: \(error)")
        }
    default:
        fail(usage)
    }
    exit(0)
}

let args = Array(CommandLine.arguments.dropFirst())
if !args.isEmpty { runCLI(args) }

let input = (try? FileHandle.standardInput.readToEnd()) ?? Data()
let now = Date().timeIntervalSince1970
let store = StateStore(directory: StateStore.defaultDirectory())
let handled = HookHandler.handle(input, store: store, now: now, pid: claudeProcessID())

// Optional transition log for debugging: event, session, resulting phase and tool. Nothing else.
// The file is made readable only by you (0600).
if let logPath = ProcessInfo.processInfo.environment["TOUCHBAR_CLAUDE_DEBUG_LOG"], !logPath.isEmpty, let (event, result) = handled {
    let outcome: String
    switch result {
    case .set(let s): outcome = s.phase.rawValue + (s.tool.map { " \($0)" } ?? "")
        + " agents=\(s.agents?.count ?? 0)" + (s.waitingAgent == nil ? "" : " agent-waiting")
    case .remove: outcome = "removed"
    case .none: outcome = "unchanged"
    }
    let name = event.name + (event.notificationType.map { "(\($0))" } ?? "") + (event.agentID == nil ? "" : "[sub]")
    let line = String(format: "%.3f", now) + " \(name) session=\(event.sessionID.prefix(8)) -> \(outcome)\n"
    appendPrivately(line, to: URL(fileURLWithPath: logPath))
}
exit(0)
