import Foundation

/// One tab on its way to one phone: the clock and the locks around `Downlink`. Output comes in
/// on the terminal's own thread and never waits for the phone.
public final class WebStream: @unchecked Sendable {
    public let number: UInt8
    private let lock = NSLock()
    private var link: Downlink
    private var stopped = false
    private var timer: DispatchWorkItem?
    private var due = Double.infinity
    private let queue: DispatchQueue
    private let send: @Sendable (WebFrame) -> Void
    private let picture: @Sendable (_ generation: Int, _ brief: Bool) -> Void

    /// `picture` is asked to take one and to answer with `ready` or `failed`.
    public init(number: UInt8, limits: Downlink.Limits = .init(), queue: DispatchQueue, send: @escaping @Sendable (WebFrame) -> Void,
                picture: @escaping @Sendable (_ generation: Int, _ brief: Bool) -> Void) {
        self.number = number
        link = Downlink(limits: limits)
        self.queue = queue
        self.send = send
        self.picture = picture
    }

    private static var now: Double { Double(DispatchTime.now().uptimeNanoseconds) / 1e9 }

    public func start() { change { _, _ in } }
    public func stop() { lock.withLock { stopped = true; timer?.cancel(); timer = nil } }

    public func output(_ d: Data, _ generation: Int) { change { $0.add(d, generation, now: $1) } }
    public func resized() { change { $0.resized(now: $1) } }
    public func mainScreenMissing() { change { $0.mainScreenMissing(now: $1) } }
    public func confirmed(_ bytes: Int) { change { $0.confirmed(bytes, now: $1) } }
    public func failed(_ generation: Int) { change { $0.pictureFailed(generation, now: $1) } }

    /// `first` goes out right before the picture.
    public func ready(_ generation: Int, _ d: Data, brief: Bool, first: Data) {
        let bytes = WebBytes.picture(number, d)
        lock.lock()
        let ok = !stopped && link.pictureReady(generation, bytes: bytes.count - 2, brief: brief, now: Self.now)
        // Under the lock: nothing that comes after the picture may overtake it.
        if ok { send(WebSocket.text(first)); send(WebSocket.binary(bytes, isPacked: bytes.first == 2)) }
        lock.unlock()
        change { _, _ in }
    }

    private func change(_ body: (inout Downlink, Double) -> Void) {
        let now = Self.now
        lock.lock()
        defer { lock.unlock() }
        guard !stopped else { return }
        body(&link, now)
        step(now)
    }

    /// With the lock held.
    private func step(_ now: Double) {
        switch link.next(now: now) {
        case .send(let d):
            send(WebSocket.binary(WebBytes.output(number, d)))
            step(now)
        case .picture(let brief):
            let g = link.began()
            picture(g, brief)
        case .wait(let seconds):
            guard let seconds else { return }
            // An earlier look is on its way already.
            let at = now + seconds
            if timer != nil, due <= at + 0.002, due > now { return }
            timer?.cancel()
            let w = DispatchWorkItem { [weak self] in self?.look() }
            timer = w
            due = at
            queue.asyncAfter(deadline: .now() + seconds, execute: w)
        }
    }

    private func look() {
        lock.lock()
        timer = nil
        due = .infinity
        lock.unlock()
        change { _, _ in }
    }
}
