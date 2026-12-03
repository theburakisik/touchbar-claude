// macOS side of the command buttons: who is in front, which tab, which processes run there,
// permissions, and posting keystrokes. The decisions themselves live in TouchBarClaudeCore.
import AppKit
import ApplicationServices
import Carbon.HIToolbox
import TouchBarClaudeCore

enum Accessibility {
    static var isTrusted: Bool { AXIsProcessTrusted() }

    /// Shows the system "would like to control this computer" prompt (once per launch is enough).
    static func request() {
        let key = "AXTrustedCheckOptionPrompt"  // kAXTrustedCheckOptionPrompt
        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }

    /// The focused app according to the accessibility system, read live (not via our run loop).
    static func focusedAppPID() -> pid_t? { focusedApp().pid }

    /// The app's own answer to "are you frontmost?" (AXFrontmost), with the AX error when unreadable.
    static func isFrontmost(_ pid: pid_t) -> (frontmost: Bool?, error: AXError?) {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 1.5)
        var value: CFTypeRef?
        let error = AXUIElementCopyAttributeValue(app, kAXFrontmostAttribute as CFString, &value)
        guard error == .success else { return (nil, error) }
        return ((value as? Bool) ?? (value as? NSNumber)?.boolValue, nil)
    }

    /// Same, with the AX error when it cannot be read.
    static func focusedApp() -> (pid: pid_t?, error: AXError?) {
        let system = AXUIElementCreateSystemWide()
        var value: CFTypeRef?
        let error = AXUIElementCopyAttributeValue(system, kAXFocusedApplicationAttribute as CFString, &value)
        guard error == .success else { return (nil, error) }
        guard let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return (nil, .failure) }
        var pid: pid_t = 0
        let pidError = AXUIElementGetPid(value as! AXUIElement, &pid)
        return pidError == .success ? (pid, nil) : (nil, pidError)
    }
}

enum Automation {
    /// Apple Events permission for `bundleID`. With `ask` the system prompt may appear and this
    /// blocks until the user answers, so only call that off the main thread.
    static func status(_ bundleID: String, ask: Bool) -> Permission {
        var address = AEAddressDesc()
        let bytes = Array(bundleID.utf8)
        guard AECreateDesc(DescType(typeApplicationBundleID), bytes, bytes.count, &address) == noErr else { return .unknown }
        defer { AEDisposeDesc(&address) }
        let status = AEDeterminePermissionToAutomateTarget(&address, AEEventClass(typeWildCard), AEEventID(typeWildCard), ask)
        switch Int(status) {
        case Int(noErr): return .granted
        case errAEEventNotPermitted: return .denied
        case errAEEventWouldRequireUserConsent: return .notDetermined
        default: return .unknown  // e.g. procNotFound
        }
    }

    /// The tty of the focused tab, e.g. "/dev/ttys004". Only call when permission is granted.
    static func focusedTTY(_ terminal: SupportedTerminal) -> String? {
        let source = switch terminal {
        case .appleTerminal: #"tell application id "com.apple.Terminal" to return tty of selected tab of front window"#
        case .iTerm2: #"tell application id "com.googlecode.iterm2" to return tty of current session of current window"#
        }
        var error: NSDictionary?
        guard let tty = NSAppleScript(source: source)?.executeAndReturnError(&error).stringValue, isValidTTY(tty) else { return nil }
        return tty
    }
}

enum TTYProcesses {
    /// Processes whose controlling terminal is `tty`; nil when it cannot be read.
    static func list(_ tty: String) -> [TTYProcess]? {
        var st = stat()
        guard stat(tty, &st) == 0 else { return nil }
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_TTY, Int32(bitPattern: UInt32(truncatingIfNeeded: st.st_rdev))]
        var size = 0
        guard sysctl(&mib, 4, nil, &size, nil, 0) == 0 else { return nil }
        let stride = MemoryLayout<kinfo_proc>.stride
        var procs = [kinfo_proc](repeating: kinfo_proc(), count: size / stride + 8)
        size = procs.count * stride
        guard sysctl(&mib, 4, &procs, &size, nil, 0) == 0 else { return nil }
        return procs.prefix(size / stride).map { p in
            let pid = p.kp_proc.p_pid
            return TTYProcess(pid: pid, processGroup: p.kp_eproc.e_pgid, foregroundGroup: p.kp_eproc.e_tpgid,
                              looksLikeClaude: mentionsClaude(pid))
        }
    }

    /// Native installs run ~/.local/share/claude/versions/X (argv[0] "claude"); npm installs run
    /// node with .../bin/claude as argv[1].
    private static func mentionsClaude(_ pid: pid_t) -> Bool {
        var path = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        var names: [String] = []
        if proc_pidpath(pid, &path, UInt32(path.count)) > 0 {
            names.append(String(decoding: path.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self))
        }
        names += arguments(pid).prefix(2)
        return names.contains { $0.lowercased().contains("claude") }
    }

    private static func arguments(_ pid: pid_t) -> [String] {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return [] }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0 else { return [] }
        let argc = buffer.withUnsafeBytes { $0.load(as: Int32.self) }
        // Layout: argc, exec path, NULs, argv[0], argv[1], ...
        let fields = buffer[MemoryLayout<Int32>.size..<size].split(separator: 0, omittingEmptySubsequences: true)
        return fields.dropFirst().prefix(Int(max(argc, 0))).map { String(decoding: $0, as: UTF8.self) }
    }
}

/// Posts keystrokes straight to one process (the terminal), so nothing lands in another app even
/// if focus changes mid-sequence. Characters go in as Unicode strings, so the keyboard layout
/// (Turkish Q/F, ...) does not matter; Esc and Return are layout-independent key codes; for Ctrl-C
/// the key that types "c" in the current layout is looked up.
enum KeySender {
    static func post(_ stroke: KeyStroke, to pid: pid_t) {
        switch stroke {
        case .escape: key(CGKeyCode(kVK_Escape), flags: [], to: pid)
        case .enter: key(CGKeyCode(kVK_Return), flags: [], to: pid)
        case .interrupt: key(keyCode(for: "c") ?? CGKeyCode(kVK_ANSI_C), flags: .maskControl, to: pid)
        case .character(let c): key(0, flags: [], unicode: String(c), to: pid)
        case .commandShift(let code): key(CGKeyCode(code), flags: [.maskCommand, .maskShift], to: pid)
        case .verify, .pause: break
        }
    }

    private static func key(_ code: CGKeyCode, flags: CGEventFlags, unicode: String? = nil, to pid: pid_t) {
        let source = CGEventSource(stateID: .hidSystemState)
        for down in [true, false] {
            guard let event = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down) else { continue }
            event.flags = flags
            if let unicode {
                let utf16 = Array(unicode.utf16)
                event.keyboardSetUnicodeString(stringLength: utf16.count, unicodeString: utf16)
            }
            event.postToPid(pid)
        }
    }

    /// What `code` types (unshifted) in the current keyboard layout.
    static func character(for code: CGKeyCode) -> String? {
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let raw = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        let data = Unmanaged<CFData>.fromOpaque(raw).takeUnretainedValue() as Data
        return data.withUnsafeBytes { buffer -> String? in
            guard let layout = buffer.baseAddress?.assumingMemoryBound(to: UCKeyboardLayout.self) else { return nil }
            var dead: UInt32 = 0
            var chars = [UniChar](repeating: 0, count: 4)
            var length = 0
            let status = UCKeyTranslate(layout, code, UInt16(kUCKeyActionDown), 0, UInt32(LMGetKbdType()),
                                        OptionBits(kUCKeyTranslateNoDeadKeysBit), &dead, chars.count, &length, &chars)
            return status == noErr && length > 0 ? String(utf16CodeUnits: chars, count: length) : nil
        }
    }

    /// The virtual key that types `character` (unshifted) in the current keyboard layout.
    static func keyCode(for character: Character) -> CGKeyCode? {
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let raw = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        let data = Unmanaged<CFData>.fromOpaque(raw).takeUnretainedValue() as Data
        return data.withUnsafeBytes { buffer -> CGKeyCode? in
            guard let layout = buffer.baseAddress?.assumingMemoryBound(to: UCKeyboardLayout.self) else { return nil }
            for code in 0..<128 {
                var dead: UInt32 = 0
                var chars = [UniChar](repeating: 0, count: 4)
                var length = 0
                let status = UCKeyTranslate(layout, UInt16(code), UInt16(kUCKeyActionDown), 0, UInt32(LMGetKbdType()),
                                            OptionBits(kUCKeyTranslateNoDeadKeysBit), &dead, chars.count, &length, &chars)
                if status == noErr, length == 1, String(utf16CodeUnits: chars, count: 1) == String(character) {
                    return CGKeyCode(code)
                }
            }
            return nil
        }
    }
}

/// Read-only look at the Claude desktop app: its menu bar and focused window through the
/// accessibility API (needs the Accessibility grant; nothing is pressed or opened), and its settings file.
enum ClaudeDesktop {
    /// Reads everything the desktop decision needs and notes, without content, each step that failed.
    static func facts(pid: pid_t) -> DesktopFacts {
        var notes: [String] = []
        var apiDisabled = false
        func note(_ step: String, _ error: AXError) {
            if error == .apiDisabled { apiDisabled = true }
            notes.append("\(step)=ax\(error.rawValue)")
        }
        // The system-wide "focused application" answers -25204 (cannot complete) whenever this app is
        // in front (seen 2026-12-01, Claude 6.28899.6), so ask the app itself whether it is frontmost.
        let focus = Accessibility.isFrontmost(pid)
        if let error = focus.error { note("frontmost", error) } else if focus.frontmost != true { notes.append("frontmost=no") }

        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 1.5)
        let menus = menus(app, note: note)
        let codeTab = codeTabSelected(menus: menus)
        if codeTab == nil, !menus.isEmpty { notes.append("go=absent-m\(menus.count)-i\(menus.map(\.count).reduce(0, +))") }
        let window = window(app, note: note)

        let config = configData()
        if case .failure(let e) = config { notes.append("config=err\(e.code)") }
        let custom = customShortcutsSet(configJSON: try? config.get())
        if custom == nil, case .success = config { notes.append("config=parse") }

        let key = modelMenuKey(charOnKeyI: KeySender.character(for: CGKeyCode(physicalKeyI)),
                               keyTypingI: KeySender.keyCode(for: "i").map { UInt16($0) })
        if key == nil { notes.append("key=none") }
        return DesktopFacts(codeTabSelected: codeTab, mainWindowFocused: isMainClaudeWindow(window), customShortcuts: custom,
                            shortcutKey: key, focusAgrees: focus.frontmost == true, axNotReady: apiDisabled, notes: notes)
    }

    struct ReadError: Error { var code: Int }

    /// .success(nil) when the file does not exist (the app then uses its default shortcuts).
    static func configData() -> Result<Data?, ReadError> {
        let url = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Claude/claude_desktop_config.json")
        guard FileManager.default.fileExists(atPath: url.path) else { return .success(nil) }
        do { return .success(try Data(contentsOf: url)) } catch { return .failure(ReadError(code: (error as NSError).code)) }
    }

    private static func attribute(_ element: AXUIElement, _ name: String, _ error: inout AXError) -> CFTypeRef? {
        var value: CFTypeRef?
        error = AXUIElementCopyAttributeValue(element, name as CFString, &value)
        return error == .success ? value : nil
    }

    private static func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var error = AXError.success
        return attribute(element, name, &error)
    }

    private static func children(_ element: AXUIElement) -> [AXUIElement] {
        (attribute(element, kAXChildrenAttribute) as? [AXUIElement]) ?? []
    }

    /// Titles and check marks of every top-level menu's items (reading does not open a menu).
    private static func menus(_ app: AXUIElement, note: (String, AXError) -> Void) -> [[MenuItemFact]] {
        var error = AXError.success
        guard let bar = attribute(app, kAXMenuBarAttribute, &error), CFGetTypeID(bar) == AXUIElementGetTypeID() else {
            note("menubar", error)
            return []
        }
        var topError = AXError.success
        guard let top = attribute(bar as! AXUIElement, kAXChildrenAttribute, &topError) as? [AXUIElement] else {
            note("menutop", topError)
            return []
        }
        return top.flatMap(children).map { menu in
            children(menu).map { item in
                let mark = attribute(item, kAXMenuItemMarkCharAttribute) as? String
                return MenuItemFact(title: attribute(item, kAXTitleAttribute) as? String, marked: !(mark ?? "").isEmpty)
            }
        }
    }

    private static func window(_ app: AXUIElement, note: (String, AXError) -> Void) -> WindowFact? {
        var error = AXError.success
        guard let value = attribute(app, kAXFocusedWindowAttribute, &error), CFGetTypeID(value) == AXUIElementGetTypeID() else {
            note("window", error)
            return nil
        }
        let window = value as! AXUIElement
        let sheet = children(window).contains { attribute($0, kAXRoleAttribute) as? String == "AXSheet" }
        return WindowFact(subrole: attribute(window, kAXSubroleAttribute) as? String,
                          title: attribute(window, kAXTitleAttribute) as? String, hasSheet: sheet)
    }
}

enum UserInput {
    /// Seconds since a real key was pressed (any app). Needs no permission.
    static var secondsSinceKey: Double {
        CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .keyDown)
    }
}
