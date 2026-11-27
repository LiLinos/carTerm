import Foundation

/// Two-finger horizontal swipes on a trackpad, told apart from scrolling, to switch tabs
/// (technical-design.md §13 双指左右滑动切换标签). Scrolling always wins: a gesture is a swipe
/// only if it is clearly horizontal from its start, and a gesture decided as scrolling never
/// becomes one. A swipe is followed as it goes (the content moves with the fingers); where it
/// ends is decided when the fingers lift.
public struct SwipeRecognizer: Sendable {
    public enum Phase: Sendable {
        case began, changed, ended, cancelled
        /// Momentum after the fingers left.
        case momentum
        /// A wheel without phases, or the fingers merely resting: not ours.
        case other
    }

    public enum Action: Equatable, Sendable {
        /// Hand the event on (terminal, panels).
        case pass
        /// Swallow it (part of a swipe, or its momentum).
        case consume
        /// A swipe starts: the fingers have travelled this far (right positive).
        case began(Double)
        case moved(Double)
        /// The fingers lifted: how far they travelled and how fast at the end (pt/s).
        case ended(total: Double, velocity: Double)
        /// The system called the gesture off: back to where it was.
        case cancelled
    }

    /// Movement before deciding, and how much more horizontal than vertical a swipe must be.
    public static let decideAfter = 8.0
    public static let horizontalRatio = 2.0
    /// A swipe goes through past this share of the width, or when flicked at this speed.
    public static let commitShare = 0.3
    public static let flickSpeed = 400.0
    /// Speed is measured over the last moments of the swipe.
    static let speedWindow = 0.08

    private enum State: Sendable {
        case idle
        case deciding(dx: Double, dy: Double)
        case swiping(total: Double)
        case scrolling
        /// The swipe ended; its momentum is swallowed too.
        case afterSwipe
    }

    private var state = State.idle
    private var recent: [(time: Double, dx: Double)] = []

    public init() {}

    /// `dx`: the fingers' horizontal movement (right positive), `dy` vertical; `time` in seconds.
    public mutating func feed(_ phase: Phase, dx: Double, dy: Double, time: Double = 0) -> Action {
        switch phase {
        case .other:
            return .pass
        case .momentum:
            if case .afterSwipe = state { return .consume }
            return .pass
        case .ended, .cancelled:
            if case .swiping(let total) = state {
                state = .afterSwipe
                if phase == .cancelled { return .cancelled }
                return .ended(total: total, velocity: velocity(at: time))
            }
            state = .idle
            return .pass
        case .began:
            state = .deciding(dx: 0, dy: 0)
            recent = []
            return step(dx: dx, dy: dy, time: time)
        case .changed:
            return step(dx: dx, dy: dy, time: time)
        }
    }

    private mutating func step(dx: Double, dy: Double, time: Double) -> Action {
        switch state {
        case .deciding(let x, let y):
            let nx = x + dx, ny = y + dy
            guard max(abs(nx), abs(ny)) >= Self.decideAfter else {
                state = .deciding(dx: nx, dy: ny)
                return .pass
            }
            guard abs(nx) >= Self.horizontalRatio * abs(ny) else { state = .scrolling; return .pass }
            state = .swiping(total: nx)
            recent = [(time, nx)]
            return .began(nx)
        case .swiping(let total):
            state = .swiping(total: total + dx)
            recent.append((time, dx))
            recent.removeAll { time - $0.time > Self.speedWindow }
            return .moved(total + dx)
        case .scrolling, .idle, .afterSwipe:
            return .pass
        }
    }

    /// Fingers' speed over the last moments (pt/s); 0 when they had stopped.
    private func velocity(at time: Double) -> Double {
        let r = recent.filter { time - $0.time <= Self.speedWindow }
        guard let first = r.first, r.count > 1 else { return 0 }
        let span = max(time - first.time, 0.016)
        return r.dropFirst().reduce(0) { $0 + $1.dx } / span
    }

    /// Where a finished swipe goes: -1 the tab on the left (fingers moved right), +1 the one on
    /// the right, 0 back to the current tab.
    public static func outcome(total: Double, velocity: Double, width: Double) -> Int {
        guard total != 0 else { return 0 }
        let flick = abs(velocity) >= flickSpeed && (velocity > 0) == (total > 0) && abs(total) >= decideAfter * 2
        guard abs(total) >= width * commitShare || flick else { return 0 }
        return total > 0 ? -1 : 1
    }

    /// Past the first or last tab the content moves only a little, harder the further it goes.
    public static func rubberBand(_ x: Double, limit: Double = 70) -> Double {
        let a = abs(x)
        return (x < 0 ? -1 : 1) * limit * (1 - 1 / (a / limit * 0.6 + 1))
    }
}
