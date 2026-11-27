import Foundation

/// Two-finger horizontal swipes on a trackpad, told apart from scrolling, to switch tabs
/// (technical-design.md §13 双指左右滑动切换标签). Scrolling always wins: a gesture is a swipe
/// only if it is clearly horizontal from its start, and a gesture decided as scrolling never
/// becomes one.
public struct SwipeRecognizer: Sendable {
    public enum Phase: Sendable {
        case began, changed, ended
        /// Momentum after the fingers left.
        case momentum
        /// A wheel without phases, or the fingers merely resting: not ours.
        case other
    }

    public enum Action: Equatable, Sendable {
        /// Hand the event on (terminal, panels).
        case pass
        /// Swallow it (part of a swipe).
        case consume
        /// Swallow it and move by this many tabs (-1 left, +1 right).
        case swipe(Int)
    }

    /// Movement before deciding, and how much more horizontal than vertical a swipe must be.
    public static let decideAfter = 8.0
    public static let horizontalRatio = 2.0
    /// Horizontal travel that switches.
    public static let threshold = 60.0

    private enum State: Sendable {
        case idle
        case deciding(dx: Double, dy: Double)
        case swiping(total: Double, fired: Bool)
        case scrolling
        /// The swipe ended; its momentum is swallowed too.
        case afterSwipe
    }

    private var state = State.idle

    public init() {}

    /// `dx`: the fingers' horizontal movement (right positive), `dy` vertical.
    public mutating func feed(_ phase: Phase, dx: Double, dy: Double) -> Action {
        switch phase {
        case .other:
            return .pass
        case .momentum:
            if case .afterSwipe = state { return .consume }
            return .pass
        case .ended:
            if case .swiping = state { state = .afterSwipe; return .consume }
            state = .idle
            return .pass
        case .began:
            state = .deciding(dx: 0, dy: 0)
            return step(dx: dx, dy: dy)
        case .changed:
            return step(dx: dx, dy: dy)
        }
    }

    private mutating func step(dx: Double, dy: Double) -> Action {
        switch state {
        case .deciding(let x, let y):
            let nx = x + dx, ny = y + dy
            guard max(abs(nx), abs(ny)) >= Self.decideAfter else {
                state = .deciding(dx: nx, dy: ny)
                return .pass
            }
            if abs(nx) >= Self.horizontalRatio * abs(ny) {
                state = .swiping(total: nx, fired: false)
                return fireIfFar()
            }
            state = .scrolling
            return .pass
        case .swiping(let total, let fired):
            state = .swiping(total: total + dx, fired: fired)
            return fireIfFar()
        case .scrolling, .idle, .afterSwipe:
            return .pass
        }
    }

    private mutating func fireIfFar() -> Action {
        guard case .swiping(let total, let fired) = state else { return .pass }
        guard !fired, abs(total) >= Self.threshold else { return .consume }
        state = .swiping(total: total, fired: true)
        // Fingers to the right bring the tab on the left.
        return .swipe(total > 0 ? -1 : 1)
    }
}
