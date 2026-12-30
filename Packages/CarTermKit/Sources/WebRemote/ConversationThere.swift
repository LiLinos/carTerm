import Foundation

/// A conversation with Claude Code on a server (technical-design.md §21.13). The file is there, and
/// most of it are results of tools and pictures: a script finds it and sends the lines that say
/// something; what they say is found out here, as for a file of this Mac.
extension Conversation {
    /// What the script ends with when the program is not Claude Code.
    public static let noneStatus: Int32 = 7

    /// Its answer: the session, and the part of it.
    public static func there(_ output: String) -> (id: String, piece: Piece)? {
        let lines = output.utf8.split(separator: 10)
        guard let head = lines.first.map({ String(decoding: $0, as: UTF8.self).split(separator: " ") }), head.count == 3, UUID(uuidString: String(head[0])) != nil,
              let from = Int(head[1]), let to = Int(head[2]), 0 <= from, from <= to else { return nil }
        var told = Told()
        for l in lines.dropFirst().reversed() { autoreleasepool { told.add(Line(Data(l))) } }
        return (String(head[0]), Piece(from: from, to: to, items: told.items.reversed()))
    }

    /// A shell function `said`, given a process: finds the session that it or one below it runs, and
    /// of that prints the end, what comes before a place, or all there is after one, as `read` does.
    /// Plain sh and awk: it runs on any server, and there writes nothing. `PastPlace` goes in.
    public static let script = #"""
        LC_ALL=C; export LC_ALL
        said() {
          if [ -d /proc/self ]; then
            all=$(cat /proc/[0-9]*/stat 2>/dev/null | sed 's/^\([0-9]*\) (.*) [^ ]* \([0-9]*\) .*/\1 \2/')
          else all=$(ps -axo pid=,ppid=); fi
          for p in $(printf '%s\n' "$all" | awk -v r="$1" '{ k[$2] = k[$2] " " $1 }
            END { q[n = 1] = r; for (i = 1; i <= n && i <= 200; i++) { print q[i]; m = split(k[q[i]], c, " "); for (j = 1; j <= m; j++) q[++n] = c[j] } }'); do
            d=${CLAUDE_CONFIG_DIR:-$HOME/.claude}
            if [ ! -r "$d/sessions/$p.json" ]; then
              d=$({ tr '\000' '\n' <"/proc/$p/environ"; } 2>/dev/null | sed -n 's/^CLAUDE_CONFIG_DIR=//p')
              [ -n "$d" ] && [ -r "$d/sessions/$p.json" ] || continue
            fi
            id=$(sed -n 's/.*"sessionId" *: *"\([0-9A-Fa-f-]*\)".*/\1/p' "$d/sessions/$p.json" | head -n 1)
            [ -n "$id" ] || continue
            f=$(ls -t "$d"/projects/*/"$id.jsonl" 2>/dev/null | head -n 1)
            [ -r "$f" ] && { part; return; }
          done
          return \#(noneStatus)
        }
        part() {
          size=$(($(wc -c <"$f"))); end=@before@; after=@after@
          [ "$end" -ge 0 ] && [ "$end" -le "$size" ] || end=$size
          [ "$end" -ne "$after" ] || { echo "$id $end $end"; return 0; }
          # The last line may still be being written.
          cut=0; [ "$end" -eq 0 ] || [ $(tail -c +"$end" "$f" | head -c 1 | wc -l) -eq 1 ] || cut=1
          if [ "$after" -ge 0 ] && [ "$after" -lt "$end" ] && [ $((end - after)) -le \#(most) ]; then
            lines "$after" 1 0; [ $? -eq 9 ] || return 0
          fi
          w=262144
          while :; do
            from=$((end - w)); last=0
            if [ "$from" -le 0 ]; then from=0; last=1; elif [ "$w" -ge \#(most) ]; then last=1; fi
            lines "$from" 0 $last; [ $? -eq 9 ] || return 0
            w=$((w * 4))
          done
        }
        # What is said from a place on: all of it, or enough for one answer. 9: too much, too little.
        lines() {
          skip=0; [ "$2" -eq 1 ] || [ "$1" -eq 0 ] || skip=1
          tail -c +$(($1 - skip + 1)) "$f" 2>/dev/null | head -c $((end - $1 + skip)) | awk -v id="$id" -v at=$(($1 - skip)) -v skip=$skip -v cut=$cut -v whole="$2" -v last="$3" '
            function has(s) { return index(t, s) > 0 }
            function says() {
              if (has("\"type\":\"tool_result\"") && !has("\"toolUseResult\":{\"questions\":[") || has("\"isSidechain\":true")) return 0
              if (has("\"type\":\"thinking\"") && !has("\"type\":\"text\"") && !has("\"type\":\"tool_use\"")) return 0
              return has("\"type\":\"assistant\"") || has("\"type\":\"user\"") || has("\"queued_command\"") || has("\"compact_boundary\"") || has("\"local_command\"")
            }
            function add(s) {
              t = s; s = length(t) + 1
              if (skip) { skip = 0; at += s; begin = at; return }
              if (says()) {
                # Pictures, and files being written: nothing that is shown.
                if (s > 20000 && has("\"type\":\"base64\"")) gsub(/"data":"[A-Za-z0-9+\/=]*"/, "\"data\":\"\"", t)
                if (s > 20000 && has("\"type\":\"tool_use\"")) gsub(/"(content|new_string|old_string)":"([^"\\]|\\.)*"/, "\"x\":\"\"", t)
                l[++n] = t; o[n] = at; sum += length(t)
              }
              at += s
            }
            BEGIN { begin = at }
            NR > 1 { add(kept) }
            { kept = $0 }
            END {
              if (NR && !cut) add(kept)
              if (whole ? sum > 2000000 : !last && n < 60 && sum < 120000) exit 9
              k = whole ? 1 : n
              if (!whole) for (sum = length(l[n]); k > 1 && n - k < 149 && sum + length(l[k - 1]) <= 200000; k--) sum += length(l[k - 1])
              print id, (k > 1 ? o[k] : begin), at
              for (; k <= n; k++) if (k) print l[k]
            }'
        }

        """#
}

/// What a device has of what was there before a tab's screen, and what it wants (§21.13): of a
/// conversation what comes before or after a place, of tmux's rows as `TmuxRows.script` says.
public struct PastPlace: Equatable, Sendable {
    public var before, after, seen, have: Int?
    public init(before: Int? = nil, after: Int? = nil, seen: Int? = nil, have: Int? = nil) { self.before = before; self.after = after; self.seen = seen; self.have = have }

    /// The scripts have words where the numbers go, so that a service has them whole and does the
    /// same (`ServiceKit`). -1: none.
    public func put(in script: String) -> String {
        [("@before@", before), ("@after@", after), ("@seen@", seen), ("@have@", have)].reduce(script) { $0.replacingOccurrences(of: $1.0, with: "\($1.1.map { max(0, $0) } ?? -1)") }
    }
}
