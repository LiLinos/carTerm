import Foundation
import SSHControl

/// Programs that a server keeps when the connection drops (technical-design.md §23.7):
/// `carterm-service` on the server, and what is said to it: over ssh, or by the address of its
/// page (§23.13).
public enum ServerService {
    /// One of its commands.
    public struct Said: Equatable, Sendable {
        public var words: [String]
        /// What ssh runs for that, for `sh`.
        var script: String
        init(_ words: [String], before: String = "", script: String? = nil) {
            self.words = words
            self.script = script ?? before + "exec \(program) " + words.map(SSHCommandLine.shellQuoteIfNeeded).joined(separator: " ")
        }
        /// As a remote command.
        public var line: String { sh(script) }
        public func invocation(on t: SSHTarget, controlPath: String) -> Invocation {
            t.page?.at(words) ?? SSHCommandLine.exec(t, controlPath: controlPath, command: line)
        }
    }

    /// Status of an ssh session whose terminal another one shows now (`shell.rs`).
    public static let takenStatus: Int32 = 253

    /// A self-test's home folder on a real server: nothing of its is put into the user's own. Its
    /// `bin` comes first: a stand-in for `crontab`.
    nonisolated(unsafe) public static var homeForTests: String?
    private static func sh(_ script: String) -> String {
        // A test's second machine on the same server says by its environment that it has a home of its own.
        SSHCommandLine.shCommand((homeForTests.map { "[ -n \"$CARTERM_TEST_OWN_HOME\" ] || export HOME=\(SSHCommandLine.shellQuote($0)); PATH=\"$HOME/bin:$PATH\"; " } ?? "") + script)
    }

    static let program = #""$HOME/.carterm/bin/carterm-service""#
    /// What sshd says to whoever logs in is left out when it is given a command.
    private static let loginShell = #"[ -e "$HOME/.hushlogin" ] || cat /run/motd.dynamic /etc/motd 2>/dev/null; exec "${SHELL:-/bin/sh}" -l"#

    /// What a tab's ssh runs in place of the login shell, or of `command`. Where the program is
    /// missing or does not run: what it would have run, as if it were not there. `again`: the
    /// tab has been there before. `to`: a machine that it goes on to (§23.11); without the
    /// program there is no way, which is as if there were no connection.
    /// `folder`: where it begins; over ssh a command does that (`ShellStart`).
    public static func shell(id: String, again: Bool, in folder: String? = nil, to machine: String? = nil, command: String? = nil) -> Said {
        let words = ["shell", id] + (again ? ["again"] : []) + (folder.map { ["in", $0] } ?? []) + (machine.map { ["to", $0] } ?? []) + (command.map { ["run", $0] } ?? [])
        let q = SSHCommandLine.shellQuote
        // Its own process is not one of the tab's (§7.1): those it marks itself.
        return Said(words, script: "if \(program) --build >/dev/null 2>&1; then unset \(SSHCommandLine.sessionMarkerVariable); \(Said(words).script); fi; "
            + (machine != nil ? "echo 'carterm-service: not here' >&2; exit 255" : command.map { #"exec "${SHELL:-/bin/sh}" -c "# + q($0) } ?? loginShell))
    }

    // MARK: Putting it there

    /// How things stand on a server, as `probe` says.
    public struct Found: Equatable, Sendable {
        public var system = "", machine = "", build = "", version = "", shell = ""
        /// Which page for devices it has.
        public var page = ""
        /// It ends all of a user's programs when the last session is over: but not those that the
        /// user's own systemd runs, if that is allowed to go on.
        public var endsAll = false, hasOwn = false, goesOn = false
        public var terminals: [Terminal] = []
        /// When the service that runs was started.
        public var since: Date?
        /// Whoever puts the program there now is the one that has it put there: there is none, or
        /// one of 0.16, which only a Mac could put anywhere and which did not write down who.
        public var wasPut: Bool { build.isEmpty || ServerService.isNewer("0.17", than: version) }
        public init() {}
    }

    /// One that a server keeps.
    public struct Terminal: Codable, Equatable, Sendable {
        public var id: String
        public var title: String
        public var program: String
        public var directory: String
        public var started: Double
        /// A session shows it now.
        public var shown: Bool
        public var ended: Bool
        /// The machine it is on; nil: that server itself.
        public var host: String?
        /// blocked, error, done, working, attention.
        public var state: String?
        /// Canonical key: blocked, permission, question, auth, error, done, working.
        public var words: String?
        public var detail: String?
        public var progress: Int?
        /// Seconds since 1970 when it entered the current blocked state.
        public var waitingSince: Double?
        public var named: Bool?
        public var readOnly: Bool?
        public var hangs: String?
        public var times: Int?

        public init(id: String, title: String = "", program: String = "", directory: String = "", started: Double = 0,
                    shown: Bool = false, ended: Bool = false, host: String? = nil, state: String? = nil, words: String? = nil,
                    detail: String? = nil, progress: Int? = nil, waitingSince: Double? = nil, named: Bool? = nil,
                    readOnly: Bool? = nil, hangs: String? = nil, times: Int? = nil) {
            self.id = id; self.title = title; self.program = program; self.directory = directory; self.started = started
            self.shown = shown; self.ended = ended; self.host = host; self.state = state; self.words = words
            self.detail = detail; self.progress = progress; self.waitingSince = waitingSince; self.named = named
            self.readOnly = readOnly; self.hangs = hangs; self.times = times
        }

        private enum CodingKeys: String, CodingKey {
            case id, title, program, directory, started, shown, ended, host
            case state, words, detail, progress, waitingSince, named, readOnly, hangs, times
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try c.decode(String.self, forKey: .id)
            title = (try? c.decodeIfPresent(String.self, forKey: .title)) ?? ""
            program = (try? c.decodeIfPresent(String.self, forKey: .program)) ?? ""
            directory = (try? c.decodeIfPresent(String.self, forKey: .directory)) ?? ""
            started = (try? c.decodeIfPresent(Double.self, forKey: .started)) ?? 0
            shown = (try? c.decodeIfPresent(Bool.self, forKey: .shown)) ?? false
            ended = (try? c.decodeIfPresent(Bool.self, forKey: .ended)) ?? false
            host = try? c.decodeIfPresent(String.self, forKey: .host)
            state = try? c.decodeIfPresent(String.self, forKey: .state)
            words = try? c.decodeIfPresent(String.self, forKey: .words)
            detail = try? c.decodeIfPresent(String.self, forKey: .detail)
            progress = try? c.decodeIfPresent(Int.self, forKey: .progress)
            waitingSince = try? c.decodeIfPresent(Double.self, forKey: .waitingSince)
            named = try? c.decodeIfPresent(Bool.self, forKey: .named)
            readOnly = try? c.decodeIfPresent(Bool.self, forKey: .readOnly)
            hangs = try? c.decodeIfPresent(String.self, forKey: .hangs)
            times = try? c.decodeIfPresent(Int.self, forKey: .times)
        }
    }

    private struct LossyTerminal: Decodable {
        var value: Terminal?
        init(from decoder: Decoder) throws { value = try? Terminal(from: decoder) }
    }

    /// Decodes a JSON array of terminals, skipping any single malformed element (§25.2).
    public static func parseTerminals(_ json: String) -> [Terminal]? {
        guard let raw = try? JSONDecoder().decode([LossyTerminal].self, from: Data(json.utf8)) else { return nil }
        return raw.compactMap(\.value)
    }

    public static var probe: Said { Said(["probe"], script: """
        echo "system $(uname -s)"; echo "machine $(uname -m)"; echo "shell $SHELL"
        echo "build $(\(program) --build 2>/dev/null)"; echo "version $(cat "$HOME/.carterm/bin/version" 2>/dev/null)"
        echo "page $(cat "$HOME/.carterm/page/version" 2>/dev/null)"
        echo "ends $(busctl get-property org.freedesktop.login1 /org/freedesktop/login1 org.freedesktop.login1.Manager KillUserProcesses 2>/dev/null)"
        echo "own $(systemctl --user show-environment >/dev/null 2>&1 && echo yes)"
        echo "on $([ -e "$HOME/.config/systemd/user/carterm.service" ] && [ -e "/var/lib/systemd/linger/$(id -un)" ] && echo yes)"
        echo "since $(stat -c %Y "$HOME/.carterm/$(cat /proc/sys/kernel/hostname)/service" 2>/dev/null)"
        echo "terminals $(\(program) list 2>/dev/null)"
        """) }

    public static func parse(_ out: String) -> Found? {
        var f = Found()
        for line in out.split(separator: "\n") {
            let (k, v) = line.firstIndex(of: " ").map { (String(line[..<$0]), String(line[line.index(after: $0)...])) } ?? (String(line), "")
            switch k {
            case "system": f.system = v
            case "machine": f.machine = v
            case "shell": f.shell = v
            case "build": f.build = v
            case "version": f.version = v
            case "page": f.page = v
            case "ends": f.endsAll = v == "b true"
            case "own": f.hasOwn = v == "yes"
            case "on": f.goesOn = v == "yes"
            case "since": f.since = Double(v).map(Date.init(timeIntervalSince1970:))
            case "terminals": f.terminals = parseTerminals(v) ?? []
            default: break
            }
        }
        return f.system.isEmpty ? nil : f
    }

    public enum Plan: Equatable, Sendable {
        case ready
        /// The program for this kind of machine (`ServerFiles`).
        case install(String)
        case unsupported(String)
    }

    /// `build`, `version`: of the one that this carTerm goes with.
    public static func plan(_ f: Found, build: String, version: String) -> Plan {
        // It is reached by its page: it was installed there, and is updated there.
        if ["linux", "macos", "windows"].contains(f.system) { return .ready }
        guard f.system == "Linux" else { return .unsupported(L("这台服务器是 \(f.system)，目前只支持 Linux。")) }
        // Another Mac with a newer carTerm has been here: its stays.
        if f.build == build || !f.build.isEmpty && isNewer(f.version, than: version) { return .ready }
        switch f.machine {
        case "x86_64", "amd64": return .install("x86_64")
        case "aarch64", "arm64": return .install("aarch64")
        default: return .unsupported(L("这台服务器的处理器是 \(f.machine)，目前只支持 x86-64 和 ARM64。"))
        }
    }

    public static func isNewer(_ a: String, than b: String) -> Bool { a.compare(b, options: .numeric) == .orderedDescending }

    /// Reads the packed program from its input. Says why when it does not work. `by`: this Mac's
    /// id, when it is the one that has the service put there.
    public static func install(build: String, version: String, by mac: String? = nil) -> String {
        sh("""
            umask 077; d="$HOME/.carterm/bin"; mkdir -p "$d" && chmod 700 "$HOME/.carterm" "$d" || exit 1
            n="$d/new"; gzip -dc > "$n" && chmod 700 "$n" || exit 1
            if [ "$("$n" --build)" != \(SSHCommandLine.shellQuote(build)) ]; then echo "it does not run here" >&2; exit 1; fi
            mv -f "$n" "$d/carterm-service" && printf '%s\\n' \(SSHCommandLine.shellQuote(version)) > "$d/version" || exit 1
            \(mac.map { #""$d/carterm-service" by \#(SSHCommandLine.shellQuote($0)) || :"# } ?? ":")
            exec "$d/carterm-service" update
            """)
    }

    public static func end(_ ids: [String]) -> Said { Said(["end"] + ids) }
    /// Standing stream of terminals and lightweight status over ssh (`shell.rs`).
    public static var watch: Said { Said(["watch"]) }
    /// Syncs a tab's user-given name to the service; empty clears it back to automatic.
    public static func rename(_ id: String, to name: String) -> Said { Said(["rename", id, name]) }
    /// Clears attention and finished notices for a tab on its service.
    public static func seen(_ id: String) -> Said { Said(["seen", id]) }
    /// Clears Mac-exclusive size lock on a server-kept tab when detached from this Mac (§25.1).
    public static func loosen(_ id: String) -> Said { Said(["loosen", id]) }

    // MARK: Its machines and settings (§23.12)

    /// A Mac that uses it: by an id of its own, whatever its name.
    public struct Mac: Sendable {
        public var id: String, name: String
        public init(id: String, name: String) { (self.id, self.name) = (id, name) }
        var said: [String] { ["as", id, name] }
    }
    /// Its files, and what else there is to know of it (`Kept`). `mac` uses it from now on; nil:
    /// only a look.
    public static func settings(as mac: Mac?) -> Said { Said(["settings"] + (mac?.said ?? [])) }
    /// Reads what they are to be (`New`); says how they are then.
    public static func putSettings(as mac: Mac) -> Said { Said(["settings", "put"] + mac.said) }
    /// That Mac does not use it any more; says what is left there (`Left`).
    public static func leave(_ mac: Mac) -> Said { Said(["leave", mac.id]) }
    public enum Left: String, Sendable {
        /// Others use it as well. It was only this Mac's: programs run there still; nothing.
        case shared, kept, gone
        public init?(said: String) { self.init(rawValue: said.split(whereSeparator: \.isNewline).last.map(String.init) ?? "") }
    }

    public struct Kept: Decodable, Sendable {
        public struct File: Decodable, Sendable { public var mark: String, text: String }
        /// What it calls itself, and who logs in from there where an entry names nobody.
        public var name: String, user: String
        public var hosts: File, settings: File
        /// The machines of its own ~/.ssh/config: `hostName`, `user`, `port`, `proxyJump`.
        public var aliases: [String: Alias]
        public struct Alias: Codable, Sendable { public var hostName: String, user: String?, port: Int?, proxyJump: String? }
        /// Its public key.
        public var key: String
        /// Files that were others already than `seen` says.
        public var refused: [String]
        /// The Mac that has put it there, by its id; nil: it was installed there.
        public var by: String?
        /// The names of those that use it, by their ids.
        public var macs: [String: String]?
        public func isOnly(_ mac: Mac) -> Bool { by == mac.id && others(than: mac) == 0 }
        public func others(than mac: Mac) -> Int { macs?.keys.count { $0 != mac.id } ?? 0 }
        public init?(_ out: String) {
            guard let l = out.split(whereSeparator: \.isNewline).last, let k = try? JSONDecoder().decode(Kept.self, from: Data(l.utf8)) else { return nil }
            self = k
        }
    }
    public struct New: Encodable, Sendable {
        /// The texts of the files; nil: as they are.
        public var hosts: String?, settings: String?
        /// The marks of those that they were made from.
        public var seen: [String: String] = [:]
        /// Lines of `known_hosts`.
        public var known: [String] = []
        public init() {}
    }

    /// Whether it gets into that one by itself.
    public static func tries(_ machine: String) -> Said { Said(["to", machine, "try"]) }

    // MARK: The page for devices

    /// Reads the page's files, a packed archive of `web` and `fonts`.
    public static func putPage(version: String) -> String {
        sh("""
            umask 077; p="$HOME/.carterm/page"; rm -rf "$p.new"; mkdir -p "$p.new" && gzip -dc | tar -xf - -C "$p.new" || exit 1
            printf '%s\\n' \(SSHCommandLine.shellQuote(version)) > "$p.new/version" && rm -rf "$p" && mv "$p.new" "$p"
            """)
    }
    /// Reads which Macs give a page out too (`WebMachines`). Says how devices get there (`WebWay`). `lang`:
    /// for its terminals, where the server sets none.
    public static func pageOn(lang: String?) -> Said {
        Said(["page", "on"], before: lang.map { "export LANG=\"${LANG:-\"\(SSHCommandLine.shellQuote($0))\"}\"; " } ?? "")
    }
    public static var pageOff: Said { Said(["page", "off"]) }
    /// The rest say how things stand after that, as `pageOn` does.
    public static var page: Said { Said(["page"]) }
    /// The digits that pair a device; nil: no longer.
    public static func pageCode(_ digits: String?) -> Said { Said(["page", "code"] + (digits.map { [$0] } ?? [])) }
    /// Devices are not offered the page of that Mac there any more.
    public static func page(without mac: Mac) -> Said { Said(["page", "without", mac.id]) }
    public static func pageDrop(_ device: UUID) -> Said { Said(["page", "drop", device.uuidString]) }

    /// The network of services (§23.14): who is in it there, and which one that service is.
    public static var link: Said { Said(["link"]) }
    /// Another service has let that one in: the records on the input, as `LinkedNet.records` has them.
    public static var linkJoin: Said { Said(["link", "join"]) }
    /// That one lets another in, which says who it is on the input (`LinkedAsk.admit`); the
    /// answer has the records.
    public static var linkAdmit: Said { Said(["link", "admit"]) }
    /// That one hears what another service has of the network's machines, on the input, and
    /// says what it has itself (`SharedMachines.Answer`).
    public static var linkMachines: Said { Said(["link", "machines"]) }
    /// That one takes a tab over: what is known of it on the input (`LinkedAsk.take`).
    public static var linkTake: Said { Said(["link", "take"]) }

    /// Ends all that it keeps, and takes away all that is there of it.
    public static var remove: Said { Said(["remove"]) }
}
