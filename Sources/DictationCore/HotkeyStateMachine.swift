import Foundation

/// Decides what the dictation key means. Hold it to dictate and release to finish; tap it twice
/// to keep dictating hands-free until the next press. A single short tap records nothing.
public struct HotkeyStateMachine {
    public enum State: Equatable {
        case idle
        /// Key down, recording.
        case holding(since: TimeInterval)
        /// Released after a short tap, still recording: a second tap locks, otherwise it is dropped.
        case tapPending(since: TimeInterval)
        /// Hands-free: recording until the next press.
        case locked
    }

    public enum Action: Equatable {
        case none
        case start
        /// Stop recording and transcribe.
        case finish
        /// Stop recording and throw the audio away.
        case cancel
        /// Still recording; the caller should call `expire` after `doubleTapWindow`.
        case awaitSecondTap
        case lock
    }

    public private(set) var state: State = .idle
    /// A press shorter than this is a tap, not a dictation.
    public var tapThreshold: TimeInterval = 0.3
    /// How long after a tap the second one still counts.
    public var doubleTapWindow: TimeInterval = 0.5

    public init() {}

    public var isRecording: Bool { state != .idle }

    public mutating func keyDown(at time: TimeInterval) -> Action {
        switch state {
        case .idle:
            state = .holding(since: time)
            return .start
        case .tapPending:
            state = .locked
            return .lock
        case .locked:
            state = .idle
            return .finish
        case .holding:
            return .none  // key repeat
        }
    }

    public mutating func keyUp(at time: TimeInterval) -> Action {
        guard case let .holding(since) = state else { return .none }
        if time - since < tapThreshold {
            state = .tapPending(since: time)
            return .awaitSecondTap
        }
        state = .idle
        return .finish
    }

    /// The double-tap window ran out.
    public mutating func expire(at time: TimeInterval) -> Action {
        guard case let .tapPending(since) = state, time - since >= doubleTapWindow else { return .none }
        state = .idle
        return .cancel
    }

    /// Another key was pressed. While the dictation key is held, that makes it a keyboard
    /// shortcut (⌥E, ⌘C), not a dictation. Hands-free, only Escape cancels.
    public mutating func otherKey(isEscape: Bool) -> Action {
        switch state {
        case .idle: return .none
        case .locked where !isEscape: return .none
        default:
            state = .idle
            return .cancel
        }
    }

    /// Starts or finishes hands-free dictation from the menu.
    public mutating func toggleLocked() -> Action {
        if state == .idle {
            state = .locked
            return .start
        }
        state = .idle
        return .finish
    }

    public mutating func reset() { state = .idle }
}
