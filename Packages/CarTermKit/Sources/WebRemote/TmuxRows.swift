import Foundation

/// What has gone off the top of a tmux pane, for a device that looks at it (technical-design.md
/// §21.13): tmux has the whole screen, so the terminal it is shown in keeps nothing of it.
public struct TmuxRows: Encodable, Equatable, Sendable {
    public var pane: String
    /// How many rows tmux had when this was taken, and rows of its status line under the pane.
    public var to: Int, under: Int
    /// There is nothing before these.
    public var end: Bool
    /// Not what comes after or before what was `seen`, but the last rows: too much has come since.
    public var fresh: Bool
    /// As the pane shows it, a line that goes on in the next row as one.
    public var text: String

    /// Ends the script where there is nothing to say: a full-screen program, several panes.
    public static let noneStatus: Int32 = 7

    /// A shell function `rows`, given a pane: the last rows; what has come since tmux had `seen`
    /// of them; or, with `have` of those already shown, what comes before them. One of these
    /// comes along, to tell whether it fits: the oldest go a tenth at a time, uncounted.
    public static func script(seen: Int? = nil, have: Int? = nil) -> String {
        #"""
        rows() {
          # Written to in between: once more.
          for try in 1 2 3; do rows_ "$1" $try; r=$?; [ $r -eq 9 ] || return $r; done
        }
        rows_() {
          try=$2
          set -- "$1" $(tmux display-message -p -t "$1" '#{history_size} #{history_limit} #{alternate_on} #{window_panes} #{window_zoomed_flag} #{status-position} #{status}' 2>/dev/null)
          [ $# -eq 8 ] && [ "$4" = 0 ] || return \#(noneStatus)
          [ "$5" = 1 ] || [ "$6" = 1 ] || return \#(noneStatus)
          case $8 in off) under=0 ;; on) under=1 ;; *) under=$8 ;; esac
          [ "$under" = 0 ] || [ "$7" = bottom ] || return \#(noneStatus)
          had=$2; seen=\#(seen.map { max(0, $0) } ?? -1); have=\#(have.map { max(0, $0) } ?? 0); fresh=1; s=1000; e=1
          if [ "$seen" -ge 0 ]; then
            new=$((had - seen)); [ $new -ge 0 ] || new=$((new + $3 / 10))
            if [ $new -ge 0 ] && [ $new -le 3000 ]; then
              fresh=0
              if [ "$have" -gt 0 ]; then e=$((have + new)); s=$((e + 2000)); elif [ $new -gt 0 ]; then s=$((new + 1)); else s=0; fi
            fi
          fi
          end=0
          if [ $s -ge "$had" ]; then s=$had; end=1; fi
          if [ $s -lt $e ]; then text=.; else
            text=$(tmux -u display-message -p -t "$1" '#{history_size}' \; capture-pane -p -e -J -q -t "$1" -S -$s -E -$e 2>/dev/null; echo .)
            [ "${text%%[!0-9]*}" = "$had" ] || [ $try -eq 3 ] || return 9
            text=${text#*"
        "}
          fi
          echo "tmux $1 $had $under $end $fresh"
          printf %s "${text%.}"
          return 0
        }

        """#
    }

    /// The same for a tmux on this Mac: `client`, one of it; `command`, what reaches it.
    public static func here(client pid: Int32, command: [String], seen: Int? = nil, have: Int? = nil) -> String {
        "tmux() { \(command.map { "'" + $0.replacingOccurrences(of: "'", with: "'\\''") + "'" }.joined(separator: " ")) \"$@\"; }\n" + script(seen: seen, have: have)
            + "p=$(tmux list-clients -F '#{client_pid} #{pane_id}' 2>/dev/null | sed -n 's/^\(pid) //p')\n[ -n \"$p\" ] || exit \(noneStatus)\nrows \"$p\""
    }

    public init?(_ output: String) {
        let parts = output.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false), h = parts[0].split(separator: " ")
        guard h.count == 6, h[0] == "tmux", h[1].hasPrefix("%"), let to = Int(h[2]), let under = Int(h[3]) else { return nil }
        (pane, self.to, self.under, end, fresh) = (String(h[1]), to, under, h[4] == "1", h[5] == "1")
        text = parts.count > 1 ? String(parts[1]) : ""
        if text.hasSuffix("\n") { text.removeLast() }
    }
}
