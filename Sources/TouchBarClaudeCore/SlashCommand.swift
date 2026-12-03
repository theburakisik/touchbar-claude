import Foundation

/// The Touch Bar button. Nothing else can ever be typed.
public enum SlashCommand: String, CaseIterable, Sendable {
    case model

    public var text: String { "/" + rawValue }
}

/// Terminals we know how to ask "which tab is in front?". iTerm2 is untested.
public enum SupportedTerminal: String, CaseIterable, Sendable {
    case appleTerminal = "com.apple.Terminal"
    case iTerm2 = "com.googlecode.iterm2"
}

public enum Permission: Equatable, Sendable {
    case granted, denied, notDetermined, unknown
}

/// One process attached to the focused tab's tty.
public struct TTYProcess: Equatable, Sendable {
    public var pid: Int32
    public var processGroup: Int32
    /// The tty's foreground process group (the job the user is talking to).
    public var foregroundGroup: Int32
    /// Executable path or argv[0]/argv[1] mentions "claude".
    public var looksLikeClaude: Bool

    public init(pid: Int32, processGroup: Int32, foregroundGroup: Int32, looksLikeClaude: Bool) {
        self.pid = pid
        self.processGroup = processGroup
        self.foregroundGroup = foregroundGroup
        self.looksLikeClaude = looksLikeClaude
    }
}

/// The Claude Code session running in the foreground of a tab: a foreground process that looks
/// like Claude and whose pid a hook recorded. A plain shell, a suspended (Ctrl-Z) Claude or a Claude
/// without our hooks all give nil.
public func foregroundClaudeSession(_ processes: [TTYProcess], sessions: [SessionState],
                                    isAlive: (Int32) -> Bool) -> SessionState? {
    let foreground = processes.filter { $0.foregroundGroup > 0 && $0.processGroup == $0.foregroundGroup && $0.looksLikeClaude }
    let pids = Set(foreground.map(\.pid))
    return sessions
        .filter { $0.pid.map { pids.contains($0) && isAlive($0) } == true }
        .max { $0.updated < $1.updated }
}

/// "/dev/ttys004" only; anything else from AppleScript is treated as unknown.
public func isValidTTY(_ path: String) -> Bool {
    guard path.hasPrefix("/dev/ttys") else { return false }
    let digits = path.dropFirst("/dev/ttys".count)
    return !digits.isEmpty && digits.count <= 4 && digits.allSatisfy(\.isASCII) && digits.allSatisfy(\.isNumber)
}

/// The Claude desktop app (bundle id read from /Applications/Claude.app, version 6.28899.6).
public let claudeDesktopBundleID = "com.anthropic.claudefordesktop"

/// macOS virtual key of the physical "I" key (kVK_ANSI_I), the same in every layout.
public let physicalKeyI: UInt16 = 34

/// What could be read about the desktop app right before deciding; nil means "could not read".
/// In the Code tab the official shortcut ⌘⇧I opens the model menu (code.claude.com/docs/en/desktop,
/// "Keyboard shortcuts"; default binding `openModelMenu cmd+shift+i` in the app bundle). It types
/// nothing, sends nothing and does not stop a running turn (that is Esc).
public struct DesktopFacts: Equatable, Sendable {
    /// Go menu: the "Code" item (right after "Claude") carries the check mark.
    public var codeTabSelected: Bool?
    /// The focused window is the main window: standard, titled "Claude", no sheet attached.
    public var mainWindowFocused: Bool?
    /// The owner set custom keyboard shortcuts in the app, so ⌘⇧I may mean something else.
    public var customShortcuts: Bool?
    /// The key to press with ⌘⇧ in the current keyboard layout; nil when the layout has none.
    public var shortcutKey: UInt16?
    /// The accessibility focused app is the same process as NSWorkspace's frontmost app.
    public var focusAgrees: Bool
    /// An accessibility call answered "API disabled" although the process counts as trusted
    /// (grant given while the app was running): reopening the app is the known way out.
    public var axNotReady: Bool
    /// Content-free notes on what could not be read (step names, AX error numbers, counts), for the log.
    public var notes: [String]

    public init(codeTabSelected: Bool?, mainWindowFocused: Bool?, customShortcuts: Bool?, shortcutKey: UInt16?,
                focusAgrees: Bool = true, axNotReady: Bool = false, notes: [String] = []) {
        self.codeTabSelected = codeTabSelected
        self.mainWindowFocused = mainWindowFocused
        self.customShortcuts = customShortcuts
        self.shortcutKey = shortcutKey
        self.focusAgrees = focusAgrees
        self.axNotReady = axNotReady
        self.notes = notes
    }
}

/// One menu item as the accessibility API shows it.
public struct MenuItemFact: Equatable, Sendable {
    public var title: String?
    public var marked: Bool

    public init(title: String?, marked: Bool) {
        self.title = title
        self.marked = marked
    }
}

/// Go menu has "Claude" then "Code", the current one checked. nil when no such pair exists
/// (other app version or language): then nothing is pressed.
public func codeTabSelected(menus: [[MenuItemFact]]) -> Bool? {
    for items in menus {
        for (previous, item) in zip(items, items.dropFirst()) where previous.title == "Claude" && item.title == "Code" {
            return item.marked
        }
    }
    return nil
}

/// The focused window as the accessibility API shows it.
public struct WindowFact: Equatable, Sendable {
    public var subrole: String?
    public var title: String?
    public var hasSheet: Bool

    public init(subrole: String?, title: String?, hasSheet: Bool) {
        self.subrole = subrole
        self.title = title
        self.hasSheet = hasSheet
    }
}

/// Only the main window, with no sheet (save panel, alert) that could catch the shortcut.
public func isMainClaudeWindow(_ window: WindowFact?) -> Bool? {
    guard let window else { return nil }
    return window.subrole == "AXStandardWindow" && window.title == "Claude" && !window.hasSheet
}

/// `preferences.epitaxyPrefs.customShortcuts` in ~/Library/Application Support/Claude/claude_desktop_config.json
/// (where the app keeps rebound shortcuts). nil data = no file = defaults. Unparsable = nil (unknown).
public func customShortcutsSet(configJSON data: Data?) -> Bool? {
    guard let data else { return false }
    guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
    guard let preferences = root["preferences"] as? [String: Any],
          let prefs = preferences["epitaxyPrefs"] as? [String: Any],
          let custom = prefs["customShortcuts"], !(custom is NSNull) else { return false }
    if let map = custom as? [String: Any] { return !map.isEmpty }
    if let list = custom as? [Any] { return !list.isEmpty }
    return true
}

/// Which key to press with ⌘⇧. The app matches the letter "i", and for a non-Latin letter on the key
/// (Turkish "ı", Cyrillic, ...) the physical I key. So: the physical I key when it types "i" or a
/// non-ASCII letter; otherwise (Dvorak, ...) the key that types "i"; else none.
public func modelMenuKey(charOnKeyI: String?, keyTypingI: UInt16?) -> UInt16? {
    if let c = charOnKeyI, c.count == 1 {
        if c == "i" || c == "I" { return physicalKeyI }
        if !c.unicodeScalars.allSatisfy(\.isASCII) && c.allSatisfy(\.isLetter) { return physicalKeyI }
    }
    return keyTypingI
}

/// Everything the decision needs, gathered right before deciding.
public struct PressContext: Sendable {
    public var frontmostBundleID: String?
    public var accessibilityTrusted: Bool
    /// Apple Events permission for the frontmost terminal.
    public var automation: Permission
    /// Processes on the focused tab's tty; nil when the tab could not be determined.
    public var tabProcesses: [TTYProcess]?
    public var sessions: [SessionState]
    /// Seconds since the user last pressed a real key anywhere.
    public var secondsSinceUserKey: Double
    public var isAlive: @Sendable (Int32) -> Bool
    /// Read only when the desktop app is in front.
    public var desktop: DesktopFacts?

    public init(frontmostBundleID: String?, accessibilityTrusted: Bool, automation: Permission,
                tabProcesses: [TTYProcess]?, sessions: [SessionState], secondsSinceUserKey: Double,
                isAlive: @escaping @Sendable (Int32) -> Bool, desktop: DesktopFacts? = nil) {
        self.frontmostBundleID = frontmostBundleID
        self.accessibilityTrusted = accessibilityTrusted
        self.automation = automation
        self.tabProcesses = tabProcesses
        self.sessions = sessions
        self.secondsSinceUserKey = secondsSinceUserKey
        self.isAlive = isAlive
        self.desktop = desktop
    }
}

/// Where keystrokes go: this terminal app, this Claude process.
public struct Target: Equatable, Sendable {
    public var terminal: SupportedTerminal
    public var claudePID: Int32
}

public enum Refusal: String, Error, Sendable {
    case notTerminal = "not-a-terminal"
    case noAccessibility = "no-accessibility"
    case noAutomation = "no-automation"
    case tabUnknown = "tab-unknown"
    case noClaude = "no-claude-in-tab"
    case busy = "claude-busy"
    case userTyping = "user-typing"
    case tooSoon = "too-soon"
    case targetChanged = "target-changed"
    // Claude desktop app
    case notCodeTab = "not-code-tab"
    case notMainWindow = "not-main-window"
    case desktopUnknown = "desktop-unreadable"
    case axNotReady = "ax-not-ready"
    case focusUnknown = "focus-unknown"
    case menuUnreadable = "menu-unreadable"
    case configUnreadable = "config-unreadable"
    case customShortcuts = "custom-shortcuts"
    case noShortcutKey = "no-shortcut-key"
}

public enum Decision: Equatable, Sendable {
    case send(Target)
    /// Desktop app: press ⌘⇧ + this key (opens the model menu). Nothing is typed.
    case openModelMenu(key: UInt16)
    case refuse(Refusal)

    public var logText: String {
        switch self {
        case .send: "send"
        case .openModelMenu: "send-shortcut"
        case .refuse(let r): "refused:" + r.rawValue
        }
    }
}

/// Checks that hold for every keystroke: right app in front, permissions, a Claude Code session in
/// the foreground of the focused tab, and that session idle (so no permission dialog can catch keys).
public func target(in context: PressContext) -> Result<Target, Refusal> {
    guard let id = context.frontmostBundleID, let terminal = SupportedTerminal(rawValue: id) else { return .failure(.notTerminal) }
    guard context.accessibilityTrusted else { return .failure(.noAccessibility) }
    guard context.automation == .granted else { return .failure(.noAutomation) }
    guard let processes = context.tabProcesses else { return .failure(.tabUnknown) }
    guard let session = foregroundClaudeSession(processes, sessions: context.sessions, isAlive: context.isAlive),
          let pid = session.pid else { return .failure(.noClaude) }
    // Raw phase, not the stale-adjusted one: unknown means busy.
    // Background sub-agents alone do not block (the prompt takes input meanwhile); an open
    // sub-agent permission dialog does, since it could catch keys.
    guard session.phase == .idle, session.waitingAgent == nil else { return .failure(.busy) }
    return .success(Target(terminal: terminal, claudePID: pid))
}

/// Checks for the desktop app: Accessibility (to read its menu and post the key), the Code tab
/// selected, the main window focused with no sheet, no custom shortcuts, a key for ⌘⇧I.
public func desktopShortcutKey(in context: PressContext) -> Result<UInt16, Refusal> {
    guard context.frontmostBundleID == claudeDesktopBundleID else { return .failure(.notTerminal) }
    guard context.accessibilityTrusted else { return .failure(.noAccessibility) }
    guard let facts = context.desktop else { return .failure(.desktopUnknown) }
    guard !facts.axNotReady else { return .failure(.axNotReady) }
    guard facts.focusAgrees else { return .failure(.focusUnknown) }
    // ⌘⇧I outside the Code tab is "new incognito chat" in the Chat tab (app bundle shortcut table).
    guard let codeTab = facts.codeTabSelected else { return .failure(.menuUnreadable) }
    guard codeTab else { return .failure(.notCodeTab) }
    guard facts.mainWindowFocused == true else { return .failure(.notMainWindow) }
    guard let custom = facts.customShortcuts else { return .failure(.configUnreadable) }
    guard !custom else { return .failure(.customShortcuts) }
    guard let key = facts.shortcutKey else { return .failure(.noShortcutKey) }
    return .success(key)
}

/// Desktop re-check right before the key: same app, same key, still valid.
public func recheckDesktop(_ context: PressContext, expectedKey: UInt16) -> Refusal? {
    switch desktopShortcutKey(in: context) {
    case .failure(let r): return r
    case .success(let k): return k == expectedKey ? nil : .targetChanged
    }
}

/// Re-check before each keystroke group: same target, still valid.
public func recheck(_ context: PressContext, expected: Target) -> Refusal? {
    switch target(in: context) {
    case .failure(let r): return r
    case .success(let t): return t == expected ? nil : .targetChanged
    }
}

/// Decides what a button press does. Holds the little state there is: the time of the last send.
public struct CommandGate: Sendable {
    /// Our sequence starts with Ctrl-C; Claude Code exits on two Ctrl-C within about a second.
    public var minSendGap = 2.5
    /// Don't mix our keys with the user's (their own Esc or Ctrl-C could pair with ours).
    public var minUserKeyGap = 1.5

    public private(set) var lastSend = -Double.infinity

    public init() {}

    public mutating func press(_ command: SlashCommand, context: PressContext, now: Double) -> Decision {
        let decision = decide(command, context: context, now: now)
        switch decision {
        case .send, .openModelMenu: lastSend = now
        case .refuse: break
        }
        return decision
    }

    private func decide(_ command: SlashCommand, context: PressContext, now: Double) -> Decision {
        if context.frontmostBundleID == claudeDesktopBundleID {
            let key: UInt16
            switch desktopShortcutKey(in: context) {
            case .failure(let r): return .refuse(r)
            case .success(let k): key = k
            }
            guard context.secondsSinceUserKey >= minUserKeyGap else { return .refuse(.userTyping) }
            guard now - lastSend >= minSendGap else { return .refuse(.tooSoon) }
            return .openModelMenu(key: key)
        }
        let target: Target
        switch TouchBarClaudeCore.target(in: context) {
        case .failure(let r): return .refuse(r)
        case .success(let t): target = t
        }
        guard context.secondsSinceUserKey >= minUserKeyGap else { return .refuse(.userTyping) }
        guard now - lastSend >= minSendGap else { return .refuse(.tooSoon) }
        return .send(target)
    }
}

public enum KeyStroke: Equatable, Sendable {
    /// Re-check focus and target before going on.
    case verify
    case escape
    /// Ctrl-C.
    case interrupt
    case character(Character)
    case enter
    case pause(Double)
    /// ⌘⇧ + this virtual key (desktop app shortcut).
    case commandShift(UInt16)
}

/// Esc closes an open picker (e.g. a previous /model) without choosing anything; the pause keeps the
/// terminal from reading Esc + next key as one Alt sequence. Ctrl-C then clears any draft in the
/// prompt (Claude Code keeps it in history: ↑ brings it back). The command is typed character by
/// character and Enter waits for autocomplete to settle; with the exact name typed, Claude Code runs
/// that command.
public func keyPlan(for command: SlashCommand) -> [KeyStroke] {
    [.verify, .escape, .pause(0.25), .verify, .interrupt, .pause(0.15), .verify]
        + command.text.map { .character($0) }
        + [.pause(0.3), .verify, .enter]
}

/// Desktop app: one re-check, then ⌘⇧I. No Esc (it stops a running turn there), no Ctrl-C, no
/// text, no Enter: the draft in the prompt box stays as it is.
public func desktopKeyPlan(key: UInt16) -> [KeyStroke] {
    [.verify, .commandShift(key)]
}

/// One log line: time, command, frontmost app id, decision. Never tab, screen or terminal contents.
/// `detail` carries content-free notes (step names, error numbers, counts); anything else is dropped.
public func commandLogLine(_ command: SlashCommand, frontmost: String?, decision: String, now: Date,
                           detail: [String] = []) -> String {
    let time = ISO8601DateFormatter().string(from: now)
    let front = (frontmost ?? "none").filter { $0.isLetter || $0.isNumber || $0 == "." || $0 == "-" }
    let notes = detail.joined(separator: ",").filter { $0.isASCII && ($0.isLetter || $0.isNumber || "-=,".contains($0)) }
    let tail = notes.isEmpty ? "" : " detail=" + notes.prefix(160)
    return "\(time) command=\(command.text) front=\(front.isEmpty ? "none" : front) decision=\(decision)\(tail)\n"
}
