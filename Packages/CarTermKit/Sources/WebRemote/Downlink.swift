import Foundation

/// What goes to one phone, and when (technical-design.md §21.3): a picture of the terminal and
/// then what it prints, as fast as the phone says it keeps up. What it cannot keep up with is
/// left out, and a new picture sent in its place.
public struct Downlink: Sendable {
    public struct Limits: Sendable {
        /// Sent and not yet confirmed; and waiting to be sent. At most: both shrink until what is
        /// sent waits no longer than `delay` on its way, or typing would be seen late while output
        /// pours.
        public var window = 128 << 10, queue = 128 << 10
        public var leastWindow = 8 << 10, delay = 0.35
        /// Bytes a second, on average.
        public var rate = 200_000.0
        public var interval = 1.0 / 30
        /// No output, or no new size, for this long: it has come to rest.
        public var quiet = 0.15
        /// While output keeps pouring, the screen this often.
        public var pictureEvery = 1.0
        public init() {}
    }
    public enum Step: Equatable, Sendable {
        /// Look again after so many seconds; nil: when something happens.
        case wait(Double?)
        case send(Data)
        /// Take a picture and say `began`. `brief`: only the screen; the history follows when
        /// the output has come to rest.
        case picture(brief: Bool)
    }
    /// Why the next thing to send is a picture.
    private enum Need { case first, flood, resized, history, failed }

    public var limits: Limits
    private var queue = Data()
    /// On their way, the oldest first.
    private var flying: [(bytes: Int, at: Double)] = []
    private var inFlight = 0
    private(set) var window: Int
    private var narrowedAt = -1.0
    /// There and back, when nothing waits.
    private var trip = Double.infinity
    private var need: Need? = .first
    private var generation = 0
    private var asked = false
    private var isBrief = false
    private var changed = 0.0, sent = -1.0, pictured = -1000.0
    private var credit: Double, creditAt = 0.0

    public init(limits: Limits = Limits()) { self.limits = limits; window = limits.window / 2; credit = Double(limits.window) }

    /// A picture is being taken: what the terminal prints after it comes with this number.
    public mutating func began() -> Int {
        generation += 1
        asked = true
        need = nil
        queue = Data()
        return generation
    }

    /// The picture, `bytes` long on its way. false: it is too old to be sent.
    public mutating func pictureReady(_ g: Int, bytes: Int, brief: Bool, now: Double) -> Bool {
        guard g == generation, asked else { return false }
        asked = false
        isBrief = brief
        fly(bytes, now)
        pictured = now
        refillCredit(now)
        credit -= Double(bytes)
        return true
    }
    public mutating func pictureFailed(_ g: Int, now: Double) {
        guard g == generation, asked else { return }
        asked = false
        need = .failed
        changed = now
    }

    public mutating func add(_ d: Data, _ g: Int, now: Double) {
        guard g == generation else { return }
        changed = now
        guard need == nil || need == .history else { return }
        queue.append(d)
        if queue.count > min(limits.queue, max(32 << 10, 2 * window)) { queue = Data(); need = .flood }
    }

    /// The terminal has another grid, or is another one.
    public mutating func resized(now: Double) {
        changed = now
        queue = Data()
        // Bytes of the picture that is being taken are of the old grid.
        generation += 1
        asked = false
        need = .resized
    }
    /// The main screen has come back and was never sent.
    public mutating func mainScreenMissing(now: Double) { if need == nil { need = .history; changed = now } }

    public mutating func confirmed(_ bytes: Int, now: Double) {
        var left = max(0, bytes)
        inFlight = max(0, inFlight - left)
        while left > 0, let f = flying.first {
            guard f.bytes <= left else { flying[0].bytes -= left; break }
            left -= f.bytes
            flying.removeFirst()
            let took = now - f.at
            trip = min(trip, took)
            if took > trip + limits.delay {
                // What was sent before the last change says nothing about it.
                guard f.at >= narrowedAt else { continue }
                window = max(limits.leastWindow, Int(Double(window) * (trip + limits.delay) / took))
                narrowedAt = now
            } else if took < trip + limits.delay / 2 {
                window = min(limits.window, window + f.bytes)
            }
        }
    }
    private mutating func fly(_ bytes: Int, _ now: Double) {
        inFlight += bytes
        flying.append((bytes, now))
    }

    public mutating func next(now: Double) -> Step {
        if asked { return .wait(nil) }
        let calm = changed + limits.quiet - now
        if need == nil, isBrief, queue.isEmpty { need = .history }
        switch need {
        case .first?: return .picture(brief: false)
        case .flood?:
            // Behind what is still on its way it would only be late.
            guard inFlight <= window / 2 else { return .wait(nil) }
            if calm <= 0 { return .picture(brief: false) }
            let due = pictured + limits.pictureEvery - now
            return due <= 0 ? .picture(brief: true) : .wait(min(calm, due))
        case .resized?, .failed?: return calm <= 0 ? .picture(brief: false) : .wait(calm)
        // A spinner never rests.
        case .history?: if calm <= 0 || now >= pictured + 5 * limits.pictureEvery { return .picture(brief: false) }
        case nil: break
        }
        guard !queue.isEmpty else { return .wait(need == .history ? calm : nil) }
        guard inFlight < window else { return .wait(nil) }
        refillCredit(now)
        let pause = max(sent + limits.interval - now, credit > 0 ? 0 : -credit / limits.rate + 0.001)
        guard pause <= 0.0005 else { return .wait(pause) }
        let d = Data(queue.prefix(window - inFlight))
        queue = Data(queue.dropFirst(d.count))
        sent = now
        fly(d.count, now)
        credit -= Double(d.count)
        return .send(d)
    }

    private mutating func refillCredit(_ now: Double) {
        credit = min(Double(limits.window), credit + max(0, now - creditAt) * limits.rate)
        creditAt = now
    }
}
