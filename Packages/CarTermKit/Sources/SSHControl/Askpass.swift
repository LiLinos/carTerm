import Darwin
import Foundation

/// A kept password is given when ssh asks for it (technical-design.md §5.4). ssh runs a
/// program of the user's choice for its questions (`SSH_ASKPASS`): for connections with a
/// kept password that is this app's own binary, with the whole question as its argument, and
/// what it prints is the answer. Everything else ssh may ask then (whether to trust a new
/// host, a key's passphrase, a second factor, the password again after the kept one was
/// refused) it asks on the terminal, as ssh does by itself.
public enum Askpass {
    /// In the environment of that ssh: which questions have an answer. No password in it.
    public static let variable = "CARTERM_ASKPASS"

    /// One connection on the way, itself or a jump host.
    public struct Login: Codable, Equatable, Sendable {
        /// `user@host` as ssh writes it in its questions (`SSHEffectiveConfig.account`).
        public var account: String
        /// The connection's name: where its password is kept.
        public var name: String
        public init(account: String, name: String) { self.account = account; self.name = name }
    }

    struct Request: Codable {
        var logins: [Login]
        /// Accounts already answered for in this launch, one a line: a refused password is
        /// not given a second time.
        var answered: String
        var keychain: String?
    }

    /// The logins on the way to `target` whose password is kept (`kept`: every connection
    /// that has one): its jump hosts', then its own. Where ssh would name two of them alike
    /// (`root@10.0.0.7` on two ports) its question does not say which one asks: neither.
    public static func logins(to target: SSHTarget, kept: [SSHTarget], isolation: isolated (any Actor)? = #isolation,
                              config: (SSHTarget) async -> SSHEffectiveConfig?) async -> [Login] {
        guard !kept.isEmpty, let own = await config(target) else { return [] }
        var way = [own], first = own
        // ssh hands its own `-F` on to the jump hosts' (self-tests have a config of their own).
        let file = target.options.firstIndex(of: "-F").map { Array(target.options[$0...].prefix(2)) } ?? []
        // The first jump host may have one of its own in ~/.ssh/config. At most 16: a circle.
        while !first.jumps.isEmpty, way.count < 16 {
            var hops: [SSHEffectiveConfig] = []
            for h in first.jumps {
                guard let t = try? SSHTarget(h.host, options: file + h.arguments), let c = await config(t) else { return [] }
                hops.append(c)
            }
            way = hops + way
            first = hops[0]
        }
        var out: [Login] = [], others: [(name: String, config: SSHEffectiveConfig)] = []
        // A jump host is known by where it leads, whatever this connection calls it.
        if way.count > 1 { for k in kept { if let c = await config(k) { others.append((k.value, c)) } } }
        for (i, c) in way.enumerated() {
            guard let account = c.account, way.filter({ $0.account == account }).count == 1 else { continue }
            let isOwn = i == way.count - 1
            let name = isOwn ? kept.first { $0 == target }?.value : others.first { $0.config.account == account && $0.config.port == c.port }?.name
            if let name { out.append(Login(account: account, name: name)) }
        }
        return out
    }

    /// For the ssh that connects. `answered`: a file of this launch, made when needed.
    public static func environment(for logins: [Login], answered: String, store: PasswordStore, program: String) -> [String: String] {
        guard !logins.isEmpty, let d = try? JSONEncoder().encode(Request(logins: logins, answered: answered, keychain: store.keychain)) else { return [:] }
        return ["SSH_ASKPASS": program, "SSH_ASKPASS_REQUIRE": "force", variable: String(decoding: d, as: UTF8.self)]
    }

    /// Whose password this asks for; nil for any other question. ssh puts the account there
    /// itself: `user@host's password: `, or before what a server wants asked,
    /// `(user@host) Password: `. The whole of it counts, not its last line: a jump host could
    /// put the next one's question under its own.
    static func account(in question: String) -> String? {
        guard !question.contains(where: \.isNewline) else { return nil }
        if question.hasPrefix("("), let end = question.range(of: ") ") {
            return KeyLogin.isPasswordPrompt(String(question[end.upperBound...])) ? String(question[question.index(after: question.startIndex)..<end.lowerBound]) : nil
        }
        let tail = "'s password: "
        return question.hasSuffix(tail) ? String(question.dropLast(tail.count)) : nil
    }

    /// ssh cuts long ones in the first kind of question (`%.30s@%.128s`).
    static func isSame(_ asked: String, _ account: String) -> Bool {
        guard asked != account, let at = account.lastIndex(of: "@") else { return asked == account }
        return asked == account[..<at].prefix(30) + "@" + account[account.index(after: at)...].prefix(128)
    }

    /// Started by ssh as its askpass: answers, and gives the exit status. nil: started as
    /// anything else.
    public static func answerIfAsked(_ arguments: [String] = CommandLine.arguments,
                                     _ environment: [String: String] = ProcessInfo.processInfo.environment) -> Int32? {
        guard arguments.count == 2, !arguments[1].hasPrefix("-"), let text = environment[variable] else { return nil }
        let question = arguments[1]
        // Written by another version (updated while ssh was at it): still ssh asking, never a
        // reason to open windows.
        guard let r = try? JSONDecoder().decode(Request.self, from: Data(text.utf8)) else { return ask(question) }
        // Only something to say (touch the security key): until ssh ends this process.
        if environment["SSH_ASKPASS_PROMPT"] == "none" { say(question + "\n"); while true { pause() } }
        switch answer(question, r) {
        case .kept(let p): print(p); return 0
        case .refused: say(L("carTerm：钥匙串里存的密码没有通过。") + "\n")
        case .none: break
        }
        return ask(question)
    }

    enum Answer: Equatable { case kept(String), refused, none }

    static func answer(_ question: String, _ r: Request) -> Answer {
        guard let account = account(in: question), let login = r.logins.first(where: { isSame(account, $0.account) }) else { return .none }
        let done = (try? String(contentsOfFile: r.answered, encoding: .utf8)) ?? ""
        guard !done.split(separator: "\n").contains(where: { $0 == login.account }) else { return .refused }
        guard let p = PasswordStore(keychain: r.keychain).password(for: login.name) else { return .none }
        try? (done + login.account + "\n").write(toFile: r.answered, atomically: false, encoding: .utf8)
        return .kept(p)
    }

    private static func say(_ s: String) {
        let tty = open("/dev/tty", O_WRONLY | O_NOCTTY)
        guard tty >= 0 else { return }
        _ = s.withCString { write(tty, $0, strlen($0)) }
        close(tty)
    }

    /// With the function ssh uses, and at the beginning of the line, like it. What is typed
    /// shows only where it is no secret.
    private static func ask(_ question: String) -> Int32 {
        let shows = question.contains("(yes/no") || question.hasPrefix("Please type 'yes'")
        var answer = [CChar](repeating: 0, count: 1024)
        say("\r")
        guard readpassphrase(question, &answer, answer.count, (shows ? RPP_ECHO_ON : RPP_ECHO_OFF) | RPP_REQUIRE_TTY) != nil else { return 1 }
        puts(answer)
        memset_s(&answer, answer.count, 0, answer.count)
        return 0
    }
}
