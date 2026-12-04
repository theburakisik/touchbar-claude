// Shows Claude Code's state on the Touch Bar from a background (accessory) app that never takes
// focus: Clawds (the main agent's plus one per running sub-agent, colour = state), a usage strip (model, context, 5-hour and weekly limits, project,
// all from the status line capture) and a /model button that types into the focused terminal tab
// when (and only when) that tab runs an idle Claude Code session, or presses the documented ⌘⇧I
// (open model menu) in the Claude desktop app's Code tab. Uses the private system-modal Touch Bar API.
// The panel steps aside while an app other than a terminal or the Claude desktop app is in front, and comes
// back by itself (PanelPresence; `--always-show` or the `AlwaysShow` default keep it up everywhere).
// Stop with Ctrl-C or SIGTERM: the Touch Bar is handed back before exit.
import AppKit
import TouchBarClaudeCore

func log(_ message: String) {
    let line = String(format: "[%.3f] ", Date().timeIntervalSince1970) + message + "\n"
    FileHandle.standardError.write(Data(line.utf8))
}

/// Button decisions: `$TOUCHBAR_CLAUDE_COMMAND_LOG`, else ~/Library/Logs/TouchBarClaude/commands.log.
enum CommandLog {
    static let url: URL = {
        if let path = ProcessInfo.processInfo.environment["TOUCHBAR_CLAUDE_COMMAND_LOG"], !path.isEmpty {
            return URL(fileURLWithPath: path)
        }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/TouchBarClaude/commands.log")
    }()

    static func write(_ command: SlashCommand, frontmost: String?, decision: String, detail: [String] = []) {
        let line = commandLogLine(command, frontmost: frontmost, decision: decision, now: Date(), detail: detail)
        log(line.trimmingCharacters(in: .newlines))
        appendPrivately(line, to: url, createFolder: true)  // folder 0700, file 0600
    }
}

/// `--debug-press <command>` (only honoured by an instance started with `--debug-presses`) runs the
/// same press handler as a Touch Bar tap, for testing without touching the Touch Bar. Test only: while
/// the flag is on, any process of yours can trigger a press, so never start the app with it for daily use.
let debugPressNotification = Notification.Name("dev.touchbar-claude.debug-press")
/// `--debug-bar minimize|dismiss|reopen` (same gate): drives the system-modal bar like the close box would.
let debugBarNotification = Notification.Name("dev.touchbar-claude.debug-bar")
/// `--debug-front <bundle id>` (same gate): handled as if that app had just come to the front.
let debugFrontNotification = Notification.Name("dev.touchbar-claude.debug-front")
/// `--debug`: also log every app activation with its bundle id (otherwise only the panel's state changes).
let debugLogging = CommandLine.arguments.contains("--debug")

/// A Clawd's colours: body and cheek (nil: no cheeks, the idle look). Eyes and highlights never change.
struct Tint: Hashable {
    var body: UInt32
    var cheek: UInt32?

    static let idle = Tint(body: ClawdPalette.grey, cheek: nil)

    init(body: UInt32, cheek: UInt32?) {
        self.body = body
        self.cheek = cheek
    }

    init(_ member: CrewMember, isMain: Bool) {
        let c = member.colours(isMain: isMain)
        self.init(body: c.body, cheek: c.cheek)
    }

    static func rgb(_ hex: UInt32) -> NSColor {
        NSColor(srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }

    func color(_ paint: Clawd.Paint) -> NSColor {
        switch paint {
        case .body: Self.rgb(body)
        case .eye: Self.rgb(0x1E1E1E)
        case .highlight: .white
        case .cheek: Self.rgb(cheek ?? body)
        }
    }
}

extension Clawd {
    /// Draws into the current (y-down) context with hard pixel edges, at `art` points per 20 SVG units
    /// (1: the bar's main Clawd, 0.5: the small ones, one device pixel per unit step on 2x). `rect` must
    /// start on a whole point.
    static func paint(in rect: NSRect, tint: Tint, pose: Pose = .rest, art: CGFloat = 1) {
        guard let cg = NSGraphicsContext.current?.cgContext else { return }
        cg.saveGState()
        cg.setShouldAntialias(false)
        let canvas = CGSize(width: rect.width / art, height: rect.height / art)
        for p in parts(active: tint.cheek != nil, pose: pose, canvas: canvas) {
            tint.color(p.paint).setFill()
            CGRect(x: rect.minX + p.rect.minX * art, y: rect.minY + p.rect.minY * art,
                   width: p.rect.width * art, height: p.rect.height * art).fill()
        }
        cg.restoreGState()
    }

    /// One frame as a bitmap of `size` points at `scale` device pixels per point (transparent background).
    static func render(tint: Tint, pose: Pose, size: NSSize, scale: CGFloat, art: CGFloat = 1) -> CGImage? {
        let w = Int((size.width * scale).rounded()), h = Int((size.height * scale).rounded())
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let cg = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                 bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        cg.translateBy(x: 0, y: CGFloat(h))
        cg.scaleBy(x: scale, y: -scale)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: cg, flipped: true)
        paint(in: NSRect(origin: .zero, size: size), tint: tint, pose: pose, art: art)
        NSGraphicsContext.restoreGraphicsState()
        return cg.makeImage()
    }

    /// For the Control Strip button: the rest pose at the same 1 pt per 20 units as the main Clawd.
    static func image(tint: Tint) -> NSImage {
        let image = NSImage(size: NSSize(width: 32, height: 22), flipped: true) { rect in
            paint(in: rect, tint: tint)
            return true
        }
        image.accessibilityDescription = "Claude"
        return image
    }
}

/// The Clawd area: the main agent's Clawd (44x30 pt) and, to its right, one half-size Clawd (22x15 pt) per
/// running sub-agent in two rows, then "+N" when more run than fit. Each (tint, pose, size, scale) is rendered
/// once and only copied after that; a pose change redraws just that Clawd's cell.
final class CrewView: NSView {
    struct Sprite: Equatable {
        var tint: Tint
        var pose: Pose
    }
    static let small = NSSize(width: 22, height: 15)
    private struct Key: Hashable { var tint: Tint; var pose: Pose; var art: CGFloat; var scale: CGFloat }
    private static var frames: [Key: NSImage] = [:]

    var layout = BarLayout.steps[0] { didSet { if layout != oldValue { needsDisplay = true } } }
    var main = Sprite(tint: .idle, pose: .rest) { didSet { if main != oldValue { setNeedsDisplay(Self.mainRect) } } }
    /// Cell index -> sprite.
    var agents: [Int: Sprite] = [:] {
        didSet {
            for cell in Set(agents.keys).union(oldValue.keys) where agents[cell] != oldValue[cell] {
                setNeedsDisplay(Self.rect(cell: cell))
            }
        }
    }
    /// Agents not shown; drawn as "+N" in the last cell.
    var overflow = 0 { didSet { if overflow != oldValue { needsDisplay = true } } }

    override var isFlipped: Bool { true }

    static let mainRect = NSRect(origin: .zero, size: Clawd.canvas)
    static func rect(cell: Int) -> NSRect {
        // Canvases 22 pt wide side by side; 1 pt after the main Clawd's canvas.
        NSRect(x: BarLayout.mainWidth + 1 + CGFloat(cell / 2) * BarLayout.columnWidth,
               y: cell % 2 == 0 ? Clawd.canvas.height - small.height : 0, width: small.width, height: small.height)
    }

    static func frame(_ sprite: Sprite, art: CGFloat, scale: CGFloat) -> NSImage? {
        let key = Key(tint: sprite.tint, pose: sprite.pose, art: art, scale: scale)
        if let image = frames[key] { return image }
        if frames.count > 4000 { frames.removeAll() }
        let size = NSSize(width: Clawd.canvas.width * art, height: Clawd.canvas.height * art)
        guard let cg = Clawd.render(tint: sprite.tint, pose: sprite.pose, size: size, scale: scale, art: art) else { return nil }
        let image = NSImage(cgImage: cg, size: size)
        frames[key] = image
        return image
    }

    private func draw(_ sprite: Sprite, in rect: NSRect, art: CGFloat) {
        guard let image = Self.frame(sprite, art: art, scale: window?.backingScaleFactor ?? 2) else { return }
        image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true,
                   hints: [.interpolation: NSNumber(value: NSImageInterpolation.none.rawValue)])
    }

    override func draw(_ dirtyRect: NSRect) {
        if Self.mainRect.intersects(dirtyRect) { draw(main, in: Self.mainRect, art: 1) }
        for (cell, sprite) in agents where Self.rect(cell: cell).intersects(dirtyRect) {
            draw(sprite, in: Self.rect(cell: cell), art: 0.5)
        }
        if overflow > 0, layout.cells > 0 {
            // The last cell (top right) holds the count; the cell below it still shows a Clawd.
            let last = Self.rect(cell: layout.cells - 1)
            let box = NSRect(x: last.minX - 3, y: 1, width: last.width + 4, height: 14)
            guard box.intersects(dirtyRect) else { return }
            let style = NSMutableParagraphStyle()
            style.alignment = .center
            NSAttributedString(string: "+\(overflow)", attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .bold),
                .foregroundColor: NSColor.white, .paragraphStyle: style,
            ]).draw(with: box, options: [.usesLineFragmentOrigin])
        }
    }
}

/// MODEL · CONTEXT · 5 HOURS · WEEK · PROJECT in one fixed-width view: a tiny label over a value or
/// a thin bar. Every number comes from `UsageDisplay`; a missing one is drawn as "—", never guessed.
/// While a press message is active the strip shows that message instead.
/// Four widths (`BarLayout.Strip`): full (450 pt, bars beside the numbers); roomy (404), compact (360) and
/// tight (316) give room to sub-agent Clawds: thin bars under the numbers, countdowns on the label line.
final class UsageStripView: NSView {
    enum Block: CaseIterable { case model, context, fiveHour, week, project }
    struct Metrics {
        var widths: [Block: CGFloat]
        var gap: CGFloat
        var width: CGFloat { Block.allCases.reduce(0) { $0 + widths[$1]! } + gap * CGFloat(Block.allCases.count - 1) }
    }
    static func metrics(_ variant: BarLayout.Strip) -> Metrics {
        let b = BarLayout.blocks(variant)
        return Metrics(widths: Dictionary(uniqueKeysWithValues: zip(Block.allCases, b.widths)), gap: b.gap)
    }
    var variant = BarLayout.Strip.full {
        didSet {
            guard variant != oldValue else { return }
            invalidateIntrinsicContentSize()
            needsDisplay = true
        }
    }

    struct Content: Equatable {
        var display = UsageDisplay()
        var message: String?
        var messageColor = NSColor.systemYellow
        /// Countdowns change once a minute.
        var minute = 0
    }
    var content = Content() { didSet { if content != oldValue { needsDisplay = true } } }
    var now: () -> Double = { Date().timeIntervalSince1970 }

    override var isFlipped: Bool { true }
    override var intrinsicContentSize: NSSize { NSSize(width: Self.metrics(variant).width, height: 30) }

    static let labelColor = NSColor(white: 0.62, alpha: 1)
    static let track = NSColor(white: 0.28, alpha: 1)
    static let dash = "—"

    func text(_ string: String, _ font: NSFont, _ color: NSColor, in rect: NSRect, align: NSTextAlignment = .left, kern: CGFloat = 0) {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        style.alignment = align
        NSAttributedString(string: string, attributes: [.font: font, .foregroundColor: color, .paragraphStyle: style, .kern: kern])
            .draw(with: rect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }

    static func width(_ string: String, _ font: NSFont) -> CGFloat { ceil((string as NSString).size(withAttributes: [.font: font]).width) }

    static func fill(for fraction: Double) -> NSColor {
        fraction >= 0.9 ? .systemRed : fraction >= 0.7 ? .systemOrange : NSColor(white: 0.86, alpha: 1)
    }

    override func draw(_ dirtyRect: NSRect) {
        if let message = content.message {
            text(message, .systemFont(ofSize: 13, weight: .medium), content.messageColor,
                 in: NSRect(x: 2, y: 6, width: bounds.width - 4, height: 18))
            return
        }
        if variant != .full { return drawNarrow() }
        let labelFont = NSFont.systemFont(ofSize: 8, weight: .semibold)
        let valueFont = NSFont.systemFont(ofSize: 12, weight: .medium)
        let numberFont = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        let d = content.display
        let t = now()
        let metrics = Self.metrics(.full)
        var x: CGFloat = 0
        for block in Block.allCases {
            let w = metrics.widths[block]!
            let labelRect = NSRect(x: x, y: 2, width: w, height: 11)
            let valueRect = NSRect(x: x, y: 13, width: w, height: 16)
            func label(_ s: String) { text(s, labelFont, Self.labelColor, in: labelRect, kern: 0.5) }
            func value(_ s: String?) { text(s ?? Self.dash, valueFont, s == nil ? Self.labelColor : .white, in: valueRect) }
            /// Thin bar on the left, number on the right; no fraction means an empty track.
            func meter(_ fraction: Double?, _ number: String?) {
                let shown = number ?? Self.dash
                let textWidth = max(Self.width(shown, numberFont), 22)
                text(shown, numberFont, number == nil ? Self.labelColor : .white,
                     in: NSRect(x: x + w - textWidth, y: 14, width: textWidth, height: 15), align: .right)
                let bar = NSRect(x: x, y: 19.5, width: max(8, w - textWidth - 5), height: 3)
                Self.track.setFill()
                NSBezierPath(roundedRect: bar, xRadius: 1.5, yRadius: 1.5).fill()
                if let f = fraction, f > 0 {
                    Self.fill(for: f).setFill()
                    var used = bar
                    used.size.width = max(2, bar.width * min(1, f))
                    NSBezierPath(roundedRect: used, xRadius: 1.5, yRadius: 1.5).fill()
                }
            }
            switch block {
            case .model:
                label(d.effort.map { "MODEL · \($0.uppercased())" } ?? "MODEL")
                value(d.model)
            case .context:
                label("CONTEXT")
                let size = d.contextSize.map(formatTokens)
                let used = d.contextUsed.map(formatTokens)
                meter(d.contextFraction, size == nil && used == nil ? nil : "\(used ?? Self.dash)/\(size ?? Self.dash)")
            case .fiveHour, .week:
                let window = block == .fiveHour ? d.fiveHour : d.sevenDay
                let name = block == .fiveHour ? "5 HOURS" : "WEEK"
                label(window.map { "\(name) · \(formatCountdown(until: $0.resetsAt, now: t))" } ?? name)
                meter(window.map { $0.usedPercent / 100 }, window.map { formatPercent($0.usedPercent) })
            case .project:
                label("PROJECT")
                value(d.project)
            }
            x += w + metrics.gap
        }
    }

    /// Roomy, compact and tight: label on top (countdowns on its right), value below, a 2 pt bar along the bottom;
    /// no letter spacing.
    func drawNarrow() {
        let tight = variant == .tight
        let labelFont = NSFont.systemFont(ofSize: tight ? 7.5 : 8, weight: .semibold)
        let valueFont = NSFont.systemFont(ofSize: tight ? 11 : 12, weight: .medium)
        let numberFont = NSFont.monospacedDigitSystemFont(ofSize: tight ? 10.5 : 11, weight: .medium)
        let smallFont = NSFont.monospacedDigitSystemFont(ofSize: tight ? 7.5 : 8, weight: .semibold)
        let d = content.display
        let t = now()
        let metrics = Self.metrics(variant)
        var x: CGFloat = 0
        for block in Block.allCases {
            let w = metrics.widths[block]!
            func label(_ s: String) { text(s, labelFont, Self.labelColor, in: NSRect(x: x, y: 1, width: w, height: 11)) }
            func value(_ s: String?, _ font: NSFont) {
                text(s ?? Self.dash, font, s == nil ? Self.labelColor : .white, in: NSRect(x: x, y: 10.5, width: w, height: 16))
            }
            func meter(_ fraction: Double?) {
                let bar = NSRect(x: x, y: 26.5, width: w, height: 2)
                Self.track.setFill()
                NSBezierPath(roundedRect: bar, xRadius: 1, yRadius: 1).fill()
                if let f = fraction, f > 0 {
                    Self.fill(for: f).setFill()
                    var used = bar
                    used.size.width = max(2, bar.width * min(1, f))
                    NSBezierPath(roundedRect: used, xRadius: 1, yRadius: 1).fill()
                }
            }
            switch block {
            case .model:
                label(d.effort.map { "MODEL · \($0.uppercased())" } ?? "MODEL")
                value(d.model, valueFont)
            case .context:
                label("CONTEXT")
                let size = d.contextSize.map(formatTokens)
                let used = d.contextUsed.map(formatTokens)
                value(size == nil && used == nil ? nil : "\(used ?? Self.dash)/\(size ?? Self.dash)", numberFont)
                meter(d.contextFraction)
            case .fiveHour, .week:
                let window = block == .fiveHour ? d.fiveHour : d.sevenDay
                label(block == .fiveHour ? "5 HOURS" : "WEEK")
                value(window.map { formatPercent($0.usedPercent) }, numberFont)
                if let window {
                    // Countdown to the reset on the label line's right.
                    text(formatCountdown(until: window.resetsAt, now: t), smallFont, Self.labelColor,
                         in: NSRect(x: x, y: 1, width: w, height: 11), align: .right)
                }
                meter(window.map { $0.usedPercent / 100 })
            case .project:
                label("PROJECT")
                value(d.project, valueFont)
            }
            x += w + metrics.gap
        }
    }
}

/// Every shown Clawd's picture at `now` and when the next one changes (seconds since 1970; infinity when
/// none will). `moving` false (bar hidden, displays asleep, Reduce Motion): all stand still.
@MainActor func crewSprites(_ crew: Crew, cells: [String: Int], mainSince: Double, now: Double, moving: Bool)
    -> (main: CrewView.Sprite, agents: [Int: CrewView.Sprite], next: Double) {
    var soonest = Double.infinity
    func pose(_ member: CrewMember) -> Pose {
        guard moving else { return .rest }
        // A millisecond ahead, so a timer that fires on the edge already sees the new pose.
        let t = ClawdMotion.elapsed(now: now + 0.001, since: member.since, slot: member.slot)
        let frame = ClawdMotion.frame(look: member.look, elapsed: t, reduceMotion: false)
        if let next = frame.next { soonest = min(soonest, now + 0.001 + next - t) }
        return frame.pose
    }
    let main = CrewMember(id: "main", activity: crew.main, slot: 0, since: mainSince)
    let mainSprite = CrewView.Sprite(tint: Tint(main, isMain: true), pose: pose(main))
    var agents: [Int: CrewView.Sprite] = [:]
    for member in crew.agents {
        guard let cell = cells[member.id] else { continue }
        agents[cell] = .init(tint: Tint(member, isMain: false), pose: pose(member))
    }
    return (mainSprite, agents, soonest)
}

/// Thin wrappers around the private NSTouchBar class methods; every call is a no-op if missing.
@MainActor enum SystemModal {
    private typealias BarFn = @convention(c) (AnyClass, Selector, NSTouchBar) -> Void
    private typealias PresentFn = @convention(c) (AnyClass, Selector, NSTouchBar, NSString?) -> Void
    private typealias ItemFn = @convention(c) (AnyClass, Selector, NSTouchBarItem) -> Void
    private typealias PresenceFn = @convention(c) (NSString, ObjCBool) -> Void

    private static func method<T>(_ cls: AnyClass, _ name: String, as: T.Type) -> (Selector, T)? {
        let sel = NSSelectorFromString(name)
        guard let m = class_getClassMethod(cls, sel) else { log("missing +[\(cls) \(name)]"); return nil }
        return (sel, unsafeBitCast(method_getImplementation(m), to: T.self))
    }

    private static let present = method(NSTouchBar.self, "presentSystemModalTouchBar:systemTrayItemIdentifier:", as: PresentFn.self)
    private static let dismiss = method(NSTouchBar.self, "dismissSystemModalTouchBar:", as: BarFn.self)
    private static let minimizeBar = method(NSTouchBar.self, "minimizeSystemModalTouchBar:", as: BarFn.self)
    private static let addTray = method(NSTouchBarItem.self, "addSystemTrayItem:", as: ItemFn.self)
    private static let removeTray = method(NSTouchBarItem.self, "removeSystemTrayItem:", as: ItemFn.self)
    private static let setPresence: PresenceFn? = {
        guard let lib = dlopen("/System/Library/PrivateFrameworks/DFRFoundation.framework/DFRFoundation", RTLD_NOW),
              let sym = dlsym(lib, "DFRElementSetControlStripPresenceForIdentifier") else { return nil }
        return unsafeBitCast(sym, to: PresenceFn.self)
    }()

    /// Puts the Clawd in the Control Strip without presenting the bar (launch while another app is in front).
    static func registerTray(_ tray: NSTouchBarItem) {
        addTray.map { $0.1(NSTouchBarItem.self, $0.0, tray) }
        setPresence?(tray.identifier.rawValue as NSString, true)
    }

    static func show(_ bar: NSTouchBar, tray: NSTouchBarItem) {
        registerTray(tray)
        present.map { $0.1(NSTouchBar.self, $0.0, bar, tray.identifier.rawValue as NSString) }
    }

    /// Tapping the tray item: the item is already registered, adding it again is not needed.
    static func reopen(_ bar: NSTouchBar, tray: NSTouchBarItem) {
        present.map { $0.1(NSTouchBar.self, $0.0, bar, tray.identifier.rawValue as NSString) }
        keepTray(tray)
    }

    static func keepTray(_ tray: NSTouchBarItem) { setPresence?(tray.identifier.rawValue as NSString, true) }
    static func minimize(_ bar: NSTouchBar) { minimizeBar.map { $0.1(NSTouchBar.self, $0.0, bar) } }
    static func dismissBar(_ bar: NSTouchBar) { dismiss.map { $0.1(NSTouchBar.self, $0.0, bar) } }

    static func hide(_ bar: NSTouchBar, tray: NSTouchBarItem) {
        dismiss.map { $0.1(NSTouchBar.self, $0.0, bar) }
        removeTray.map { $0.1(NSTouchBarItem.self, $0.0, tray) }
        setPresence?(tray.identifier.rawValue as NSString, false)
    }
}

@MainActor final class Controller: NSObject, NSApplicationDelegate, NSTouchBarDelegate {
    static let buttonWidth: CGFloat = 100
    /// One identifier per layout step: a new identifier makes the Touch Bar lay the item out again at its new
    /// width (it hides an item that grows in place).
    static func clawdID(_ l: BarLayout) -> NSTouchBarItem.Identifier { .init("dev.touchbar-claude.clawd.\(l.columns)") }
    static func stripID(_ l: BarLayout) -> NSTouchBarItem.Identifier { .init("dev.touchbar-claude.usage.\(l.strip)") }
    static func buttonID(_ c: SlashCommand) -> NSTouchBarItem.Identifier { .init("dev.touchbar-claude.cmd." + c.rawValue) }
    /// SF Symbol shown before each command's text.
    static func symbol(_ c: SlashCommand) -> String {
        switch c {
        case .model: "cpu"
        }
    }

    let store = StateStore(directory: StateStore.defaultDirectory())
    let usage = UsageStore(directory: StateStore.defaultDirectory())
    let bar = NSTouchBar()
    let tray = NSCustomTouchBarItem(identifier: .init("dev.touchbar-claude.tray"))
    let strip = UsageStripView()
    let crewView = CrewView()
    var crewWidth: NSLayoutConstraint?
    var stripWidth: NSLayoutConstraint?
    var layout = BarLayout.steps[0]
    var hold = LayoutHold()
    var crew = Crew(main: .idle)
    /// Which cell each shown sub-agent holds, so nobody moves when others come and go.
    var cells: [String: Int] = [:]
    var hiddenAgents = 0
    /// The number of cells the current placement was made for.
    var placedFor = -1
    var visibility: NSKeyValueObservation?
    var buttons: [SlashCommand: NSButton] = [:]
    var shown: Summary?
    var message: (text: String, color: NSColor, until: Double)?
    var timer: Timer?
    /// One-shot, set for the moment the pose next changes; nil while nothing moves.
    var animationTimer: Timer?
    /// When the main Clawd's look last changed (seconds since 1970): its routine starts from the top then.
    var mainSince = 0.0
    /// The bar is on screen and the displays are awake; otherwise nothing animates.
    var barVisible = true
    var screensAsleep = false
    var reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    var gate = CommandGate()
    var sending = false
    var askedAccessibility = false
    var askingAutomation = false
    var lastTrusted: Bool?
    /// Shown in Claude apps, stepped aside in others (see PanelPresence). Settings: `--always-show` or the
    /// `AlwaysShow` default keep the old always-on bar; the `ShowInApps` default adds apps.
    var panel = PanelPresence(settings: PanelSettings(arguments: CommandLine.arguments,
                                                      alwaysShowDefault: UserDefaults.standard.bool(forKey: "AlwaysShow"),
                                                      showInAppsDefault: UserDefaults.standard.stringArray(forKey: "ShowInApps")),
                              ownBundleID: Bundle.main.bundleIdentifier)
    /// The decision for the latest activated app, run after a short pause so a burst of switches ends in one change.
    var pendingFront: DispatchWorkItem?
    static let frontDebounce = 0.12

    func applicationDidFinishLaunching(_ notification: Notification) {
        log("state directory: \(store.directory.path)")
        log("command log: \(CommandLog.url.path)")
        bar.delegate = self
        // Left to right like the reference: Clawds, usage strip, /model. Every item has a fixed width:
        // the Touch Bar silently hides what does not fit (items end at 674 pt; the Control Strip starts at 701).
        bar.defaultItemIdentifiers = items(layout)
        tray.view = NSButton(image: Clawd.image(tint: .idle), target: self, action: #selector(reopen))
        refresh()
        // Launched while another app is in front (a Login Item, say): only the Clawd in the Control Strip.
        let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        let first = panel.launch(front: front)
        logPanel(from: nil, action: first, front: front, reason: "launch")
        if first == .present {
            SystemModal.show(bar, tray: tray)
        } else {
            SystemModal.registerTray(tray)
            barVisible = false
        }
        if panel.settings.alwaysShow { log("panel: always shown (--always-show or AlwaysShow)") }
        // The close box (X) hides the bar without telling us; keep the Control Strip way back alive. Stepping
        // aside sets the panel's state before dismissing, so that "hidden" does not count as the close box.
        visibility = bar.observe(\.isVisible, options: [.new]) { [weak self] _, _ in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    // As it is now: a late notification must not undo a newer change.
                    let visible = self.bar.isVisible
                    log("system modal bar \(visible ? "shown" : "hidden")")
                    if !visible { SystemModal.keepTray(self.tray) }
                    let old = self.panel.state
                    if self.panel.barVisibility(visible) {
                        log("panel: \(old.rawValue) -> \(self.panel.state.rawValue) (bar \(visible ? "shown" : "hidden"))")
                    }
                    self.barVisible = visible
                    self.updateRefreshRate()
                    self.animate()
                }
            }
        }
        let workspace = NSWorkspace.shared.notificationCenter
        // No polling: the system says when another app comes to the front. Never activates us.
        workspace.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            let id = app?.bundleIdentifier, pid = app?.processIdentifier
            MainActor.assumeIsolated {
                guard pid != getpid() else { return }
                self.frontSoon(id, reason: "activated")
            }
        }
        // After sleep or a user switch, check again: an activation may have been missed.
        workspace.addObserver(forName: NSWorkspace.sessionDidBecomeActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { self.frontSoon(NSWorkspace.shared.frontmostApplication?.bundleIdentifier, reason: "session") }
        }
        workspace.addObserver(forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                self.reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
                log("reduce motion: \(self.reduceMotion)")
                self.animate()
            }
        }
        for (name, asleep) in [(NSWorkspace.screensDidSleepNotification, true), (NSWorkspace.screensDidWakeNotification, false)] {
            workspace.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated {
                    self.screensAsleep = asleep
                    self.animate()
                    if !asleep { self.frontSoon(NSWorkspace.shared.frontmostApplication?.bundleIdentifier, reason: "wake") }
                }
            }
        }
        updateRefreshRate()
        if CommandLine.arguments.contains("--debug-presses") {
            DistributedNotificationCenter.default().addObserver(forName: debugPressNotification, object: nil, queue: .main) { note in
                let name = note.object as? String
                MainActor.assumeIsolated {
                    if let command = name.flatMap(SlashCommand.init(rawValue:)) { self.press(command) }
                }
            }
            DistributedNotificationCenter.default().addObserver(forName: debugBarNotification, object: nil, queue: .main) { note in
                let action = note.object as? String
                MainActor.assumeIsolated {
                    log("debug bar: \(action ?? "?")")
                    switch action {
                    case "minimize": SystemModal.minimize(self.bar)
                    case "dismiss": SystemModal.dismissBar(self.bar)
                    case "reopen": self.reopen()
                    default: break
                    }
                }
            }
            DistributedNotificationCenter.default().addObserver(forName: debugFrontNotification, object: nil, queue: .main) { note in
                let id = note.object as? String
                MainActor.assumeIsolated {
                    log("debug front: \(id ?? "?")")
                    self.frontSoon(id, reason: "debug")
                }
            }
            log("debug presses enabled")
        }
    }

    func items(_ l: BarLayout) -> [NSTouchBarItem.Identifier] {
        [Self.clawdID(l), Self.stripID(l)] + SlashCommand.allCases.map(Self.buttonID)
    }

    /// Fixed widths per layout step: the Clawd area plus the strip always add up to the same width.
    func touchBar(_ touchBar: NSTouchBar, makeItemForIdentifier id: NSTouchBarItem.Identifier) -> NSTouchBarItem? {
        let item = NSCustomTouchBarItem(identifier: id)
        if let l = BarLayout.steps.first(where: { Self.clawdID($0) == id }) {
            crewView.removeFromSuperview()
            crewView.translatesAutoresizingMaskIntoConstraints = false
            crewWidth?.isActive = false
            crewWidth = crewView.widthAnchor.constraint(equalToConstant: l.clawdWidth)
            crewWidth?.isActive = true
            if crewView.constraints.allSatisfy({ $0.firstAttribute != .height }) {
                crewView.heightAnchor.constraint(equalToConstant: Clawd.canvas.height).isActive = true
            }
            crewView.layout = l
            item.view = crewView
            item.visibilityPriority = .high
            return item
        }
        if let l = BarLayout.steps.first(where: { Self.stripID($0) == id }) {
            strip.removeFromSuperview()
            strip.translatesAutoresizingMaskIntoConstraints = false
            stripWidth?.isActive = false
            stripWidth = strip.widthAnchor.constraint(equalToConstant: l.stripWidth)
            stripWidth?.isActive = true
            if strip.constraints.allSatisfy({ $0.firstAttribute != .height }) {
                strip.heightAnchor.constraint(equalToConstant: 30).isActive = true
            }
            strip.variant = l.strip
            item.view = strip
            item.visibilityPriority = .high
            return item
        }
        guard let command = SlashCommand.allCases.first(where: { Self.buttonID($0) == id }) else { return nil }
        let button = NSButton(title: command.text, target: self, action: #selector(tapped(_:)))
        if let symbol = NSImage(systemSymbolName: Self.symbol(command), accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 13, weight: .medium)) {
            button.image = symbol
            button.imagePosition = .imageLeading
        }
        button.tag = SlashCommand.allCases.firstIndex(of: command)!
        buttons[command] = button
        button.translatesAutoresizingMaskIntoConstraints = false
        button.widthAnchor.constraint(equalToConstant: Self.buttonWidth).isActive = true
        item.view = button
        item.visibilityPriority = .high
        return item
    }

    func refresh() {
        let now = Date().timeIntervalSince1970
        let trusted = Accessibility.isTrusted
        if trusted != lastTrusted {
            log("accessibility: \(trusted ? "granted" : "missing")")
            lastTrusted = trusted
        }
        // Clawd and the strip describe the same session (the one the owner prompted last).
        let states = store.all()
        let summary = summarize(states, now: now, isAlive: processIsAlive)
        var content = UsageStripView.Content(minute: Int(now / 60))
        if let m = message, now < m.until {
            content.message = m.text
            content.messageColor = m.color
        } else {
            message = nil
            content.display = usageDisplay(usage.all(), now: now, isAlive: processIsAlive, session: summary.session)
        }
        strip.content = content
        if summary != shown {
            shown = summary
            log("display: \(summary.text) session=\(summary.session.map { String($0.prefix(8)) } ?? "none")")
        }
        updateCrew(TouchBarClaudeCore.crew(states, now: now, isAlive: processIsAlive), now: now)
    }

    /// Applies who is on the bar: layout step, cells, tints. Animates only when something changed.
    func updateCrew(_ next: Crew, now: Double) {
        let wanted = hold.update(agents: next.agents.count, now: now)
        if wanted != layout {
            log("layout: \(wanted.columns) columns, strip \(wanted.strip), \(next.agents.count) sub-agents")
            layout = wanted
            crewView.layout = wanted
            bar.defaultItemIdentifiers = items(wanted)
            // Found on the bar: after some of these swaps the system keeps the Control Strip (brightness,
            // volume, Siri) hidden although everything fits. Presenting the bar again, as at launch, brings it back.
            // Never while stepped aside or closed: that would put the panel over another app's bar.
            if barVisible && panel.mayRepresent {
                DispatchQueue.main.async { MainActor.assumeIsolated { SystemModal.reopen(self.bar, tray: self.tray) } }
            }
        }
        guard next != crew || placedFor != layout.cells else { return }
        placedFor = layout.cells
        if next.session != crew.session { cells = [:] }
        if next.main != crew.main { mainSince = now }
        let changed = next != crew
        crew = next
        let placed = CrewGrid.place(next.agents.map(\.id), waiting: Set(next.agents.filter { $0.activity == .waiting }.map(\.id)),
                                    previous: cells, cells: layout.cells)
        cells = placed.cells
        hiddenAgents = placed.hidden
        if changed {
            log("crew: main \(next.main), \(next.agents.count) sub-agents (slots \(next.agents.map(\.slot))), \(placed.hidden) as +N")
        }
        let trayTint = next.main != .idle ? Tint(CrewMember(id: "", activity: next.main, slot: 0, since: 0), isMain: true)
            : next.agents.first.map { Tint($0, isMain: false) } ?? .idle
        (tray.view as? NSButton)?.image = Clawd.image(tint: trayTint)
        animate()
    }

    /// Shows the pose for now and sets a one-shot timer for the next change. No timer when nothing
    /// will change (idle, Reduce Motion) or nobody can see it (bar hidden, displays asleep).
    /// Shows every Clawd's pose for now and sets one one-shot timer for the next change of any of them, at
    /// most 30 times a second. No timer when nothing will change (all idle, Reduce Motion) or nobody can see
    /// it (bar hidden, displays asleep).
    func animate() {
        let now = Date().timeIntervalSince1970
        animationTimer?.invalidate()
        animationTimer = nil
        let moving = barVisible && !screensAsleep && !reduceMotion
        let sprites = crewSprites(crew, cells: cells, mainSince: mainSince, now: now, moving: moving)
        crewView.main = sprites.main
        let soonest = sprites.next
        crewView.agents = sprites.agents
        crewView.overflow = hiddenAgents
        guard soonest.isFinite else { return }
        let timer = Timer(fire: Date(timeIntervalSince1970: max(soonest, now + 1.0 / 30)), interval: 0, repeats: false) { _ in
            MainActor.assumeIsolated { self.animate() }
        }
        timer.tolerance = 0.01
        RunLoop.main.add(timer, forMode: .common)
        animationTimer = timer
    }

    func flash(_ text: String, color: NSColor = .systemYellow, seconds: Double = 4) {
        message = (text, color, Date().timeIntervalSince1970 + seconds)
        refresh()
    }

    @objc func tapped(_ sender: NSButton) { press(SlashCommand.allCases[sender.tag]) }

    /// Gathers the facts for the decision. Asks the terminal for its tab only when allowed to.
    func context() -> PressContext {
        let front = NSWorkspace.shared.frontmostApplication
        let id = front?.bundleIdentifier
        let trusted = Accessibility.isTrusted
        var automation = Permission.unknown
        var processes: [TTYProcess]?
        if let id, let terminal = SupportedTerminal(rawValue: id), trusted {
            automation = Automation.status(id, ask: false)
            // Both views of "who is in front" must agree, else the tab counts as unknown.
            if automation == .granted, Accessibility.focusedAppPID() == front?.processIdentifier,
               let tty = Automation.focusedTTY(terminal) {
                processes = TTYProcesses.list(tty)
            }
        }
        // Desktop app: its menu, window and settings; the decision also needs both views of
        // "who is in front" to agree (`focusAgrees`).
        var desktop: DesktopFacts?
        if id == claudeDesktopBundleID, trusted, let pid = front?.processIdentifier {
            desktop = ClaudeDesktop.facts(pid: pid)
        }
        return PressContext(frontmostBundleID: id, accessibilityTrusted: trusted, automation: automation,
                            tabProcesses: processes, sessions: store.all(), secondsSinceUserKey: UserInput.secondsSinceKey,
                            isAlive: { processIsAlive($0) }, desktop: desktop)
    }

    func press(_ command: SlashCommand) {
        guard !sending else { return CommandLog.write(command, frontmost: nil, decision: "refused:busy-sending") }
        let ctx = context()
        let decision = gate.press(command, context: ctx, now: Date().timeIntervalSince1970)
        CommandLog.write(command, frontmost: ctx.frontmostBundleID, decision: decision.logText, detail: ctx.desktop?.notes ?? [])
        switch decision {
        case .refuse(let reason):
            explain(reason, context: ctx)
        case .send(let target):
            guard let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier else { return }
            flash("Sending \(command.text)…", color: .systemGreen, seconds: 2)
            run(keyPlan(for: command)[...], command: command, terminalPID: pid) { recheck($0, expected: target) }
        case .openModelMenu(let key):
            guard let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier else { return }
            run(desktopKeyPlan(key: key)[...], command: command, terminalPID: pid, sentText: "⌘⇧I sent", desktopFocus: true) {
                recheckDesktop($0, expectedKey: key)
            }
        }
    }

    /// Plays the key plan step by step; every `.verify` re-checks focus and, through `check`, the
    /// target (terminal tab and Claude state, or the desktop app's tab and window).
    func run(_ plan: ArraySlice<KeyStroke>, command: SlashCommand, terminalPID: pid_t, sentText: String? = nil,
             desktopFocus: Bool = false, check: @escaping (PressContext) -> Refusal?) {
        sending = true
        var rest = plan
        while let stroke = rest.popFirst() {
            switch stroke {
            case .pause(let seconds):
                DispatchQueue.main.asyncAfter(deadline: .now() + seconds) {
                    MainActor.assumeIsolated {
                        self.run(rest, command: command, terminalPID: terminalPID, sentText: sentText,
                                 desktopFocus: desktopFocus, check: check)
                    }
                }
                return
            case .verify:
                let ctx = context()
                // Desktop app: the system-wide AX focus query fails there; its own AXFrontmost is the
                // second view, checked inside `check` (DesktopFacts.focusAgrees).
                let pidOK = NSWorkspace.shared.frontmostApplication?.processIdentifier == terminalPID
                    && (desktopFocus || Accessibility.focusedAppPID() == terminalPID)
                if let problem = pidOK ? check(ctx) : .targetChanged {
                    sending = false
                    CommandLog.write(command, frontmost: ctx.frontmostBundleID, decision: "aborted:" + problem.rawValue,
                                     detail: ctx.desktop?.notes ?? [])
                    flash("Stopped: focus changed", color: .systemRed)
                    return
                }
            default:
                // Cheap per-key guard on top of the full checks.
                guard NSWorkspace.shared.frontmostApplication?.processIdentifier == terminalPID else {
                    sending = false
                    CommandLog.write(command, frontmost: NSWorkspace.shared.frontmostApplication?.bundleIdentifier,
                                     decision: "aborted:target-changed")
                    flash("Stopped: focus changed", color: .systemRed)
                    return
                }
                KeySender.post(stroke, to: terminalPID)
            }
        }
        sending = false
        CommandLog.write(command, frontmost: NSWorkspace.shared.frontmostApplication?.bundleIdentifier, decision: "sent")
        flash(sentText ?? "Sent \(command.text)", color: .systemGreen, seconds: 2)
    }

    func explain(_ reason: Refusal, context ctx: PressContext) {
        switch reason {
        case .notTerminal: flash("Not Terminal or Claude app")
        case .noAccessibility:
            if !askedAccessibility { askedAccessibility = true; Accessibility.request() }
            flash("Allow it in Accessibility", color: .systemRed, seconds: 6)
        case .noAutomation:
            guard let id = ctx.frontmostBundleID else { return }
            if ctx.automation == .notDetermined, !askingAutomation {
                askingAutomation = true
                DispatchQueue.global().async {
                    let result = Automation.status(id, ask: true)  // shows the system prompt
                    DispatchQueue.main.async {
                        MainActor.assumeIsolated {
                            self.askingAutomation = false
                            log("automation for \(id): \(result)")
                        }
                    }
                }
                flash("Allow terminal control", color: .systemRed, seconds: 6)
            } else {
                flash("Allow it in Automation", color: .systemRed, seconds: 6)
            }
        case .tabUnknown: flash("Can't read this tab")
        case .noClaude: flash("No Claude Code in this tab")
        case .busy: flash("Claude is busy")
        case .userTyping: flash("Typing… tap again")
        case .tooSoon: flash("Wait a moment")
        case .targetChanged: flash("Focus changed")
        case .notCodeTab: flash("Open the Code tab")
        case .notMainWindow: flash("Use the main Claude window")
        case .desktopUnknown: flash("Can't read the Claude app")
        case .axNotReady: flash("Quit and reopen TouchBarClaude", color: .systemRed, seconds: 6)
        case .focusUnknown: flash("Focus changed")
        case .menuUnreadable: flash("Can't read Claude's menu")
        case .configUnreadable: flash("Can't read Claude settings")
        case .customShortcuts: flash("App shortcuts were changed")
        case .noShortcutKey: flash("No ⌘⇧I in this layout")
        }
    }

    /// The Clawd in the Control Strip: brings the panel back in any app, until the next app switch.
    @objc func reopen() {
        let old = panel.state
        let action = panel.trayTapped()
        logPanel(from: old, action: action, front: NSWorkspace.shared.frontmostApplication?.bundleIdentifier, reason: "tray")
        perform(action)
    }

    /// Debounced: a burst of app switches ends in one decision, for the app that came to the front last.
    func frontSoon(_ id: String?, reason: String) {
        if debugLogging { log("front: \(id ?? "unknown") (\(reason))") }
        pendingFront?.cancel()
        let work = DispatchWorkItem { MainActor.assumeIsolated { self.applyFront(id, reason: reason) } }
        pendingFront = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.frontDebounce, execute: work)
    }

    func applyFront(_ id: String?, reason: String) {
        pendingFront = nil
        let old = panel.state
        let action = panel.frontChanged(id)
        if action != .none || debugLogging { logPanel(from: old, action: action, front: id, reason: reason) }
        perform(action)
    }

    /// The app's bundle id only with `--debug`; otherwise just whether it is a Claude app.
    func logPanel(from old: PanelState?, action: PanelAction, front: String?, reason: String) {
        let kind = front.map { panel.settings.isClaudeSurface($0) ? "claude app" : "other app" } ?? "unknown app"
        let app = debugLogging ? "\(kind) \(front ?? "-")" : kind
        log("panel: \(old?.rawValue ?? "start") -> \(panel.state.rawValue), \(action.rawValue) (\(app), \(reason))")
    }

    func perform(_ action: PanelAction) {
        switch action {
        case .none: return
        case .present:
            SystemModal.reopen(bar, tray: tray)
            barVisible = true  // the observation confirms or corrects this
        case .stepAside:
            SystemModal.dismissBar(bar)
            SystemModal.keepTray(tray)
            barVisible = false
        }
        updateRefreshRate()
        animate()
    }

    /// Four reads a second while the panel is up; once a second while it is not (only the Control Strip Clawd's
    /// colour needs them then).
    func updateRefreshRate() {
        let interval = panel.state == .shown ? 0.25 : 1.0
        guard timer?.timeInterval != interval else { return }
        timer?.invalidate()
        let next = Timer(timeInterval: interval, repeats: true) { _ in MainActor.assumeIsolated { self.refresh() } }
        next.tolerance = interval / 5
        RunLoop.main.add(next, forMode: .common)
        timer = next
    }

    func quit() {
        pendingFront?.cancel()
        timer?.invalidate()
        animationTimer?.invalidate()
        animationTimer = nil
        SystemModal.hide(bar, tray: tray)
        log("touch bar released; exiting")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { exit(0) }
    }
}

let arguments = Array(CommandLine.arguments.dropFirst())
if arguments.first == "--debug-bar" {
    guard arguments.count == 2, ["minimize", "dismiss", "reopen"].contains(arguments[1]) else {
        FileHandle.standardError.write(Data("usage: touchbar-claude --debug-bar minimize|dismiss|reopen\n".utf8))
        exit(2)
    }
    DistributedNotificationCenter.default().postNotificationName(debugBarNotification, object: arguments[1], userInfo: nil,
                                                                 deliverImmediately: true)
    exit(0)
}

if arguments.first == "--debug-front" {
    let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: ".-_"))
    guard arguments.count == 2, !arguments[1].isEmpty, arguments[1].count <= 255,
          arguments[1].unicodeScalars.allSatisfy(allowed.contains) else {
        FileHandle.standardError.write(Data("usage: touchbar-claude --debug-front <bundle id>\n".utf8))
        exit(2)
    }
    DistributedNotificationCenter.default().postNotificationName(debugFrontNotification, object: arguments[1], userInfo: nil,
                                                                 deliverImmediately: true)
    exit(0)
}

if arguments.first == "--debug-press" {
    guard arguments.count == 2, SlashCommand(rawValue: arguments[1]) != nil else {
        FileHandle.standardError.write(Data("usage: touchbar-claude --debug-press model\n".utf8))
        exit(2)
    }
    DistributedNotificationCenter.default().postNotificationName(debugPressNotification, object: arguments[1], userInfo: nil,
                                                                 deliverImmediately: true)
    exit(0)
}

// `--debug-tab /dev/ttysN`: what the buttons would conclude about that tty (no keys, no AppleScript).
if arguments.first == "--debug-tab", arguments.count == 2 {
    guard isValidTTY(arguments[1]), let processes = TTYProcesses.list(arguments[1]) else { print("tab: unreadable"); exit(1) }
    let store = StateStore(directory: StateStore.defaultDirectory())
    let session = foregroundClaudeSession(processes, sessions: store.all(), isAlive: processIsAlive)
    print("processes: \(processes.count), foreground claude-like: \(processes.filter { $0.looksLikeClaude && $0.processGroup == $0.foregroundGroup }.map(\.pid))")
    print("session: \(session.map { "pid \($0.pid ?? 0) phase \($0.phase.rawValue)" } ?? "none")")
    print("ctrl-c key code in current layout: \(KeySender.keyCode(for: "c").map(String.init) ?? "not found")")
    exit(0)
}

// `--contact-sheet DIR`: drawn by the same code as the bar. DIR/clawd-frames.png: every step of the working and
// waiting routines (main colour, 2x zoom, nearest neighbour, on Touch Bar black). DIR/bar-<n>.gif: the Clawd
// area and the usage strip with n sub-agents, 15 s at 20 fps, real timing and phases. The strip shows neutral
// demo numbers; with `--worst-case` the widest texts instead, to check that nothing is cut.
if arguments.first == "--contact-sheet", arguments.count == 2 || (arguments.count == 3 && arguments[2] == "--worst-case") {
    let worstCase = arguments.count == 3
    let dir = URL(fileURLWithPath: arguments[1], isDirectory: true)
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    guard let space = CGColorSpace(name: CGColorSpace.sRGB) else { exit(1) }
    func context(_ w: Int, _ h: Int) -> CGContext? {
        CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    }
    func describe(_ p: Pose) -> String {
        var parts: [String] = []
        if p.y > 0 { parts.append("y\(p.y)") }
        if p.x != 0 { parts.append("x\(p.x > 0 ? "+" : "")\(p.x)") }
        if p.body != .normal { parts.append("\(p.body)") }
        if p.legs != .down { parts.append("\(p.legs)") }
        if p.armL != .rest || p.armR != .rest { parts.append("\(p.armL)/\(p.armR)") }
        if p.eyes != .open { parts.append("\(p.eyes)") }
        if p.rot != 0 { parts.append("rot\(p.rot)") }
        if p.heart != 0 { parts.append("heart\(p.heart)") }
        return parts.isEmpty ? "rest" : parts.joined(separator: " ")
    }
    // Frame sheet.
    let scale: CGFloat = 2, zoom: CGFloat = 2, perRow = 11
    let cell = NSSize(width: Clawd.canvas.width * scale * zoom, height: Clawd.canvas.height * scale * zoom)
    let routines: [(String, Tint, [ClawdMotion.Step])] = [
        ("working", Tint(body: ClawdPalette.coral, cheek: ClawdPalette.coralCheek), ClawdMotion.working),
        ("waiting", Tint(body: ClawdPalette.yellow, cheek: ClawdPalette.yellowCheek), ClawdMotion.waiting),
    ]
    let gap: CGFloat = 14, caption: CGFloat = 24, labelWidth: CGFloat = 130
    let rows = routines.map { ($0.2.count + perRow - 1) / perRow }
    let sheet = NSSize(width: labelWidth + CGFloat(perRow) * (cell.width + gap) + gap,
                       height: CGFloat(rows.reduce(0, +)) * (cell.height + caption + gap) + CGFloat(routines.count + 1) * gap)
    guard let cg = context(Int(sheet.width), Int(sheet.height)) else { exit(1) }
    cg.translateBy(x: 0, y: sheet.height)
    cg.scaleBy(x: 1, y: -1)
    NSGraphicsContext.current = NSGraphicsContext(cgContext: cg, flipped: true)
    NSColor(white: 0.12, alpha: 1).setFill()
    NSRect(origin: .zero, size: sheet).fill()
    func text(_ s: String, at p: NSPoint, size: CGFloat, color: NSColor = .white) {
        NSAttributedString(string: s, attributes: [.font: NSFont.systemFont(ofSize: size, weight: .medium), .foregroundColor: color]).draw(at: p)
    }
    var y = gap
    for (name, tint, steps) in routines {
        text(name, at: NSPoint(x: gap, y: y + 10), size: 18)
        text(String(format: "%d steps, %.2f s", steps.count, steps.reduce(0) { $0 + $1.seconds }), at: NSPoint(x: gap, y: y + 36), size: 12,
             color: NSColor(white: 0.7, alpha: 1))
        for (i, step) in steps.enumerated() {
            let x = labelWidth + CGFloat(i % perRow) * (cell.width + gap)
            let top = y + CGFloat(i / perRow) * (cell.height + caption + gap)
            let rect = NSRect(x: x, y: top, width: cell.width, height: cell.height)
            NSColor.black.setFill()
            rect.fill()
            if let image = Clawd.render(tint: tint, pose: step.pose, size: Clawd.canvas, scale: scale) {
                cg.saveGState()
                cg.interpolationQuality = .none
                cg.translateBy(x: rect.minX, y: rect.maxY)
                cg.scaleBy(x: 1, y: -1)
                cg.draw(image, in: CGRect(origin: .zero, size: rect.size))
                cg.restoreGState()
            }
            text("\(i) \(describe(step.pose)) \(String(format: "%.2f", step.seconds))", at: NSPoint(x: x, y: top + cell.height + 3), size: 9,
                 color: NSColor(white: 0.75, alpha: 1))
        }
        y += CGFloat((steps.count + perRow - 1) / perRow) * (cell.height + caption + gap) + gap
    }
    let png = dir.appendingPathComponent("clawd-frames.png")
    if let image = cg.makeImage(), let out = CGImageDestinationCreateWithURL(png as CFURL, "public.png" as CFString, 1, nil) {
        CGImageDestinationAddImage(out, image, nil)
        print(CGImageDestinationFinalize(out) ? "wrote \(png.path)" : "failed \(png.path)")
    }

    // Bar previews: the real views, drawn at 2 device pixels per point on black.
    let start = 1_000_000.0
    let display = worstCase
        ? UsageDisplay(model: "Sonnet 5.5", effort: "medium", contextUsed: 200_000, contextSize: 200_000,
                       fiveHour: UsageWindow(usedPercent: 100, resetsAt: start + 4 * 3600 + 59 * 60 + 30),
                       sevenDay: UsageWindow(usedPercent: 39, resetsAt: start + 6 * 86400 + 23 * 3600 + 30),
                       project: "touchbar-claude")
        : UsageDisplay(model: "Opus 5.5", effort: "high", contextUsed: 84_000, contextSize: 200_000,
                       fiveHour: UsageWindow(usedPercent: 23, resetsAt: start + 2 * 3600 + 15 * 60 + 30),
                       sevenDay: UsageWindow(usedPercent: 41, resetsAt: start + 3 * 86400 + 4 * 3600 + 30),
                       project: "my-app")
    for count in [0, 1, 4, 8, 12, 14] {
        let step = BarLayout.steps[BarLayout.step(for: count)]
        let agents = (0..<count).map { CrewMember(id: "agent-\($0)", activity: $0 == 2 ? .waiting : .working, slot: $0, since: start - Double($0) * 1.3) }
        let crew = Crew(main: count == 0 ? .working : .working, agents: agents, session: "preview")
        let placed = CrewGrid.place(agents.map(\.id), waiting: Set(agents.filter { $0.activity == .waiting }.map(\.id)), previous: [:],
                                    cells: step.cells)
        let crewView = CrewView(frame: NSRect(x: 0, y: 0, width: step.clawdWidth, height: 30))
        crewView.layout = step
        crewView.overflow = placed.hidden
        let strip = UsageStripView(frame: NSRect(x: 0, y: 0, width: step.stripWidth, height: 30))
        strip.variant = step.strip
        strip.content = .init(display: display)
        strip.now = { start }
        let gapPt: CGFloat = 8
        let width = step.clawdWidth + gapPt + step.stripWidth
        let url = dir.appendingPathComponent("bar-\(count).gif")
        let fps = 20.0, seconds = 15.0
        let frames = Int(seconds * fps)
        guard let out = CGImageDestinationCreateWithURL(url as CFURL, "com.compuserve.gif" as CFString, frames, nil) else { continue }
        CGImageDestinationSetProperties(out, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
        for f in 0..<frames {
            let now = start + Double(f) / fps
            let sprites = crewSprites(crew, cells: placed.cells, mainSince: start, now: now, moving: true)
            crewView.main = sprites.main
            crewView.agents = sprites.agents
            guard let cg = context(Int(width * 2), 60) else { continue }
            cg.setFillColor(CGColor(gray: 0, alpha: 1))
            cg.fill(CGRect(x: 0, y: 0, width: width * 2, height: 60))
            cg.translateBy(x: 0, y: 60)
            cg.scaleBy(x: 2, y: -2)
            NSGraphicsContext.current = NSGraphicsContext(cgContext: cg, flipped: true)
            crewView.draw(crewView.bounds)
            cg.translateBy(x: step.clawdWidth + gapPt, y: 0)
            strip.draw(strip.bounds)
            guard let image = cg.makeImage() else { continue }
            CGImageDestinationAddImage(out, image, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 1 / fps,
                                                                                    kCGImagePropertyGIFUnclampedDelayTime: 1 / fps]] as CFDictionary)
        }
        print(CGImageDestinationFinalize(out) ? "wrote \(url.path) (\(frames) frames, \(placed.hidden) as +N)" : "failed \(url.path)")
    }
    exit(0)
}

let controller = Controller()
var signalSources: [DispatchSourceSignal] = []
for sig in [SIGINT, SIGTERM] {
    signal(sig, SIG_IGN)
    let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
    source.setEventHandler { MainActor.assumeIsolated { controller.quit() } }
    source.resume()
    signalSources.append(source)
}
let app = NSApplication.shared
app.setActivationPolicy(.accessory)  // no Dock icon, never steals focus
app.delegate = controller
app.run()
