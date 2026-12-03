import Foundation

public enum HookHandler {
    /// Applies one hook payload to the store. Never throws: a hook must not affect Claude.
    /// Returns the parsed event and what happened, or nil when the input was ignored.
    @discardableResult
    public static func handle(_ input: Data, store: StateStore, now: Double, pid: Int32?,
                              isAlive: (Int32) -> Bool = processIsAlive) -> (event: HookEvent, transition: Transition)? {
        guard let event = HookEvent.parse(input), store.fileURL(for: event.sessionID) != nil else { return nil }
        // Read, decide and write under one lock: parallel sub-agents fire hooks at the same moment.
        let result = store.withLock {
            let result = transition(from: store.read(event.sessionID), on: event, now: now, pid: pid)
            switch result {
            case .set(let state): try? store.write(state)
            case .remove: store.remove(event.sessionID)
            case .none: break
            }
            return result
        }
        if event.name == "SessionStart" || event.name == "SessionEnd" {
            store.prune(now: now, isAlive: isAlive)
        }
        return (event, result)
    }
}
