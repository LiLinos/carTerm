import Foundation

/// A conversation with Claude Code or Pi on a server (technical-design.md §21.13). The file is there, and
/// most of it are results of tools and pictures: a script finds it and sends the lines that say
/// something; what they say is found out here, as for a file of this Mac.
extension Conversation {
    /// What the script ends with when the program is neither.
    public static let noneStatus: Int32 = 7

    /// Its answer: the session, and the part of it; of Pi whether it may be another one, and where
    /// it runs.
    public static func there(_ output: String) -> (id: String, maybe: Bool, piece: Piece)? {
        let lines = output.utf8.split(separator: 10)
        guard let head = lines.first.map({ String(decoding: $0, as: UTF8.self).split(separator: " ", maxSplits: 4).map(String.init) }), let id = head.first, isSession(id),
              head.count == (id.hasPrefix(pi) ? 5 : 3), let from = Int(head[1]), let to = Int(head[2]), 0 <= from, from <= to else { return nil }
        var told = Told()
        for l in lines.dropFirst().reversed() {
            autoreleasepool {
                var l = Line(Data(l), head.count == 5 ? head[4] : nil)
                // What Pi has left is left out there, and so are the lines between.
                l.at = nil
                told.add(l)
            }
        }
        return (id, head.count == 5 && head[3] != "sure", Piece(from: from, to: to, items: told.items.reversed()))
    }

    /// A shell function `said`, given a process: finds the session that it or one below it runs, and
    /// of that prints the end, what comes before a place, or all there is after one, as `read` does.
    /// Plain sh and awk: it runs on any server, and there writes nothing. `PastPlace` goes in.
    public static let script = #"""
        LC_ALL=C; export LC_ALL; more=
        said() {
          if [ -d /proc/self ]; then
            all=$(cat /proc/[0-9]*/stat 2>/dev/null | sed 's/^\([0-9]*\) (\(.*\)) [^ ]* \([0-9]*\) .*/\1 \3 \2/')
          else all=$(ps -axo pid=,ppid=,args=); fi
          for p in $(printf '%s\n' "$all" | awk -v r="$1" '{ k[$2] = k[$2] " " $1; if ($3 == "pi") pi[$1] = 1 }
            END { q[n = 1] = r; for (i = 1; i <= n && i <= 200; i++) { print (q[i] in pi ? "pi" : "") q[i]; m = split(k[q[i]], c, " "); for (j = 1; j <= m; j++) q[++n] = c[j] } }'); do
            case $p in pi*) pi "${p#pi}" && return; continue ;; esac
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
        # The session of Pi: the folder goes by where it runs, and it has written to its own file since
        # it began, told in minutes here; `ofPi`.
        pi() {
          d=
          if [ -d /proc/self ]; then
            w=$(readlink "/proc/$1/cwd")
            d=$({ tr '\000' '\n' <"/proc/$1/environ"; } 2>/dev/null | sed -n 's/^PI_CODING_AGENT_DIR=//p')
            m=$(sed 's/.*) //' "/proc/$1/stat" | awk -v h="$(getconf CLK_TCK 2>/dev/null || echo 100)" '{ getline u <"/proc/uptime"; print int((u - $20 / h) / 60) + 1 }')
          else
            w=$(lsof -w -a -p "$1" -d cwd -Fn 2>/dev/null | sed -n 's/^n//p')
            m=$(ps -o etime= -p "$1" | awk -F '[-:]' '{ print (NF > 3 ? $(NF - 3) * 1440 : 0) + (NF > 2 ? $(NF - 2) * 60 : 0) + $(NF - 1) + 1 }')
          fi
          [ -n "$w" ] && [ -n "$m" ] || return 1
          d=${d:-${PI_CODING_AGENT_DIR:-$HOME/.pi/agent}}/sessions/--$(printf %s "${w#/}" | tr '/:\\' '---')--
          own=$(($(find "$d" -name '*.jsonl' -mmin "-$m" 2>/dev/null | wc -l)))
          more=" sure $w"; [ "$own" -eq 1 ] || more=" maybe $w"; [ "$own" -gt 0 ] || own=1
          for f in $(ls -t "$d" 2>/dev/null | grep '^[A-Za-z0-9._-]*\.jsonl$' | head -n "$own"); do
            id=${f%.jsonl}; id=pi:${id#*_}
            case " @not@ " in *" $id "*) continue ;; esac
            f=$d/$f; [ -r "$f" ] && { part; return; }
          done
          return 1
        }
        part() {
          size=$(($(wc -c <"$f"))); end=@before@; after=@after@
          [ "$end" -ge 0 ] && [ "$end" -le "$size" ] || end=$size
          [ "$end" -ne "$after" ] || { echo "$id $end $end$more"; return 0; }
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
          tail -c +$(($1 - skip + 1)) "$f" 2>/dev/null | head -c $((end - $1 + skip)) | awk -v id="$id" -v more="$more" -v at=$(($1 - skip)) -v skip=$skip -v cut=$cut -v whole="$2" -v last="$3" '
            function has(s) { return index(t, s) > 0 }
            function says() {
              if (has("\"type\":\"tool_result\"") && !has("\"toolUseResult\":{\"questions\":[") || has("\"isSidechain\":true")) return 0
              if (has("\"type\":\"thinking\"") && !has("\"type\":\"text\"") && !has("\"type\":\"tool_use\"")) return 0
              return has("\"type\":\"assistant\"") || has("\"type\":\"user\"") || has("\"queued_command\"") || has("\"compact_boundary\"") || has("\"local_command\"")
            }
            # Of Pi, and which line goes on from which: 684e4837 is a name, no number.
            function its(h) {
              h = substr(t, 1, 400); pl[++pn] = ""; po[pn] = at
              if (!match(h, /"id":"[^"]*","parentId":(null|"[^"]*")/)) { h = t; if (!match(h, /"id":"[^"]*","parentId":(null|"[^"]*")/)) return 0 }
              split(substr(h, RSTART, RLENGTH), w, "\""); pi[pn] = w[4] ""; pp[pn] = w[8] ""
              if (h ~ /"message":\{"role":"(toolResult|system)"/) return 0
              if (h ~ /"message":\{"role":"assistant"/ && !has("\"type\":\"text\"") && !has("\"type\":\"toolCall\"") && !has("\"stopReason\":\"error\"")) return 0
              if (h !~ /^\{"type":"(message|compaction|custom_message)"/) return 0
              if (length(t) > 20000) gsub(/"(data|thinking|thinkingSignature|textSignature|summary|newText|oldText)":"([^"\\]|\\.)*"/, "\"x\":\"\"", t)
              if (length(t) > 20000 && has("\"type\":\"toolCall\"")) gsub(/"content":"([^"\\]|\\.)*"/, "\"x\":\"\"", t)
              pl[pn] = t; n++; sum += length(t)
              return 0
            }
            # Back from the last line; each begins where the one that it goes on from has ended. Where
            # the first one does is not known here, unless this is the beginning: it is left.
            function chain(i, want, last) {
              for (i = pn; i > 0; i--) if (i == pn || !(i in pi) || pi[i] == want) {
                if (last) po[last] = po[i + 1]
                last = i; if (i in pi) want = pp[i]; on[i] = 1
              }
              n = 0
              for (i = whole || !begin ? 1 : last + 1; i <= pn; i++) if ((i in on) && pl[i] != "") { l[++n] = pl[i]; o[n] = po[i] }
            }
            function add(s) {
              t = s; s = length(t) + 1
              if (skip) { skip = 0; at += s; begin = at; return }
              if (more != "") { its(); at += s; return }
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
              if (more != "") chain()
              if (whole ? sum > 2000000 : !last && (!n || n < 60 && sum < 120000)) exit 9
              k = whole ? 1 : n
              if (!whole) for (sum = length(l[n]); k > 1 && n - k < 149 && sum + length(l[k - 1]) <= 200000; k--) sum += length(l[k - 1])
              print id, (k > 1 || k && more != "" && !whole && begin ? o[k] : begin), at more
              for (; k <= n; k++) if (k) print l[k]
            }'
        }

        """#
}

/// What a device has of what was there before a tab's screen, and what it wants (§21.13): of a
/// conversation what comes before or after a place, of tmux's rows as `TmuxRows.script` says.
public struct PastPlace: Equatable, Sendable {
    public var before, after, seen, have: Int?
    /// Sessions of Pi that it has found to be another's.
    public var not: [String]
    public init(before: Int? = nil, after: Int? = nil, seen: Int? = nil, have: Int? = nil, not: [String] = []) {
        self.before = before; self.after = after; self.seen = seen; self.have = have
        self.not = not.filter(Conversation.isSession)
    }

    /// The scripts have words where the numbers go, so that a service has them whole and does the
    /// same (`ServiceKit`). -1: none.
    public func put(in script: String) -> String {
        [("@before@", before), ("@after@", after), ("@seen@", seen), ("@have@", have)].reduce(script.replacingOccurrences(of: "@not@", with: not.joined(separator: " "))) { $0.replacingOccurrences(of: $1.0, with: "\($1.1.map { max(0, $0) } ?? -1)") }
    }
}
