// When the panel is on the Touch Bar. It belongs to the apps Claude Code runs in; in any other app it steps
// aside so that app's own Touch Bar comes back, and returns by itself when a Claude app is in front again.
// Everything here is pure: the app feeds in the front app's bundle id and the bar's visibility and carries
// out the returned action.
import Foundation

/// The apps the panel shows in: the Claude desktop app and the supported terminals.
public let claudeSurfaceBundleIDs: Set<String> = Set([claudeDesktopBundleID] + SupportedTerminal.allCases.map(\.rawValue))

public struct PanelSettings: Equatable, Sendable {
    /// The old behaviour: the panel stays up in every app (`--always-show`, or the `AlwaysShow` default).
    public var alwaysShow: Bool
    /// More apps to show in, for example another terminal (the `ShowInApps` default).
    public var extraApps: Set<String>

    public init(alwaysShow: Bool = false, extraApps: Set<String> = []) {
        self.alwaysShow = alwaysShow
        self.extraApps = extraApps
    }

    /// `arguments`: the launch arguments; the other two: the user defaults `AlwaysShow` and `ShowInApps`.
    public init(arguments: [String], alwaysShowDefault: Bool, showInAppsDefault: [String]?) {
        let extra = (showInAppsDefault ?? []).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        self.init(alwaysShow: alwaysShowDefault || arguments.contains("--always-show"), extraApps: Set(extra))
    }

    public func isClaudeSurface(_ bundleID: String) -> Bool {
        claudeSurfaceBundleIDs.contains(bundleID) || extraApps.contains(bundleID)
    }
}

public enum PanelState: String, Equatable, Sendable {
    /// Presented (it may still be minimised; the bar's visibility does not change this state).
    case shown
    /// Dismissed on purpose because another app came to the front. Only the Clawd in the Control Strip stays.
    case steppedAside = "stepped-aside"
    /// Hidden by the close box (or by the system) while it should have been shown.
    case closed
}

public enum PanelAction: String, Equatable, Sendable {
    case none
    /// Present the bar again (the tray item is already registered).
    case present
    /// Dismiss the bar, keep the Clawd in the Control Strip.
    case stepAside = "step-aside"
}

/// The decision for a new front app. `front` nil (unknown) or our own app changes nothing.
public func panelAction(front: String?, ownBundleID: String?, settings: PanelSettings, state: PanelState) -> PanelAction {
    if settings.alwaysShow { return .none }  // old behaviour: only the close box and the Clawd in the Control Strip
    guard let front, !front.isEmpty, front != ownBundleID else { return .none }
    if settings.isClaudeSurface(front) { return state == .shown ? .none : .present }
    // Closed too: dismissing a hidden bar is harmless, and a "visible" that arrives late cannot keep it up.
    return state == .steppedAside ? .none : .stepAside
}

/// The panel's state machine. The app calls `launch` once, then `frontChanged` for every (debounced) app
/// activation and wake, `trayTapped` for a tap on the Clawd in the Control Strip, and `barVisibility` from its
/// observation of the bar. Stepping aside sets the state before the bar is dismissed, so the "hidden" that
/// follows is not mistaken for the close box.
public struct PanelPresence: Equatable, Sendable {
    public private(set) var state: PanelState
    public let settings: PanelSettings
    public let ownBundleID: String?

    public init(settings: PanelSettings, ownBundleID: String?, state: PanelState = .steppedAside) {
        self.settings = settings
        self.ownBundleID = ownBundleID
        self.state = state
    }

    /// At launch nothing is on the bar yet. Shows unless another app is known to be in front.
    public mutating func launch(front: String?) -> PanelAction {
        let other = !settings.alwaysShow && front.map { !$0.isEmpty && $0 != ownBundleID && !settings.isClaudeSurface($0) } == true
        state = other ? .steppedAside : .shown
        return other ? .stepAside : .present
    }

    public mutating func frontChanged(_ front: String?) -> PanelAction {
        let action = panelAction(front: front, ownBundleID: ownBundleID, settings: settings, state: state)
        switch action {
        case .present: state = .shown
        case .stepAside: state = .steppedAside
        case .none: break
        }
        return action
    }

    /// The Clawd in the Control Strip always brings the panel back, in any app, until the next app switch.
    public mutating func trayTapped() -> PanelAction {
        state = .shown
        return .present
    }

    /// The bar's `isVisible` as it is now. Returns true when the state changed.
    @discardableResult
    public mutating func barVisibility(_ visible: Bool) -> Bool {
        let old = state
        if visible {
            state = .shown
        } else if state == .shown {
            state = .closed
        }
        return state != old
    }

    /// Whether a layout change may present the bar again (the Control Strip workaround).
    public var mayRepresent: Bool { state == .shown }
}
