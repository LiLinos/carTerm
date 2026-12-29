import Foundation
import SSHControl

/// Which of its host's addresses a tab's connection takes (technical-design.md §5.12): chosen
/// before it starts, and through a jump host one after another until the connection is made.
@MainActor public final class RouteChoice {
    public let target: SSHTarget
    /// The host's addresses in order, and the one this connection takes.
    public private(set) var list: [HostAddress] = []
    public private(set) var index = 0
    /// Tried one after another: the Mac cannot see for itself which can be reached.
    public private(set) var inOrder = false
    /// The connection was made: its address stays.
    public var isSettled = false
    private var host: AddressChooser.Host?

    public init(target: SSHTarget) { self.target = target }

    /// Takes one of `alternates` or the host's own. false: what the host's own is could not be
    /// told; ssh finds out.
    public func choose(_ alternates: [HostAddress], config: () async -> SSHEffectiveConfig?,
                       firstReachable: ([HostAddress]) async -> Int? = { await AddressChooser.firstReachable($0) }) async -> Bool {
        HostRoutes.set(nil, for: target)
        isSettled = false
        guard let c = await config(), let host = AddressChooser.Host(c) else { return false }
        let list = AddressChooser.candidates(host, alternates: alternates)
        self.host = host
        self.list = list
        inOrder = host.indirect
        index = host.indirect ? 0 : await firstReachable(list) ?? 0
        take()
        return true
    }

    /// ssh gave up with `status`: another address is left to try, if `goOn` agrees.
    public func hasNext(after status: Int32?) -> Bool { inOrder && !isSettled && status == 255 && index + 1 < list.count }

    /// Takes the next one, after `output`, ssh's last words. false: another address would not help.
    public func goOn(after output: String) -> Bool {
        guard index + 1 < list.count, AddressChooser.worthNextAddress(output) else { return false }
        index += 1
        take()
        return true
    }

    private func take() {
        guard let host else { return }
        HostRoutes.set(AddressChooser.route(index, of: list, host: host, timeout: inOrder ? 5 : nil), for: target)
    }
}
