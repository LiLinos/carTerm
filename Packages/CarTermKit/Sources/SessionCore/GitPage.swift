import SSHControl

/// What a device's page is answered about a git repository (technical-design.md §22.12): one
/// script on the machine that has it, run by carTerm and by the service (`kit.json`). What git
/// says is read by the page itself (`git.js`).
public enum GitPage {
    /// They only look; they change the repository; they are for a tab of their own.
    public static let looks: Set = ["look", "commit", "branches"]
    public static let changes: Set = ["stage", "unstage", "discard", "clean", "save", "checkout", "track", "create"]
    public static let shows: Set = ["diff", "show", "pull", "push", "fetch"]

    /// `sh -c script sh <one of them> <folder> …`. Its status is git's, or 3: there is no
    /// repository, 4: git does not trust it, 127: there is no git, 143: it took too long.
    public static let script = #"""
        op=$1 d=$2; shift 2
        g=$(command -v git)
        case $(uname) in Darwin)
          # The PATH of ssh's commands has no Homebrew; and Apple's git without the developer tools only asks for them.
          for x in /opt/homebrew/bin /usr/local/bin /opt/local/bin; do case $g in ''|/usr/bin/git) [ -x $x/git ] && g=$x/git;; esac; done
          [ "$g" = /usr/bin/git ] && ! xcode-select -p >/dev/null 2>&1 && g=
        esac
        [ -n "$g" ] || exit 127
        t=5
        # In a subshell of its own, whose place it takes.
        p() { exec env GIT_TERMINAL_PROMPT=0 "$g" --no-pager --no-optional-locks --literal-pathspecs -c core.fsmonitor=false -c core.quotepath=off -C "$d" "$@"; }
        # No longer than that many seconds, and nothing of it left behind.
        q() {
          p "$@" & j=$!
          (trap 'kill $k; exit' TERM; sleep $t & k=$!; wait $k; kill $j) >/dev/null 2>&1 & w=$!
          wait $j; s=$?
          kill $w 2>/dev/null; wait $w 2>/dev/null
          return $s
        }
        see() {
          b=$(date +%s)
          LESS="-c~ ${LESS-R}" "$g" -C "$d" "$@"
          [ $(($(date +%s) - b)) -gt 0 ] || { printf '\n\033[2m%s\033[0m' "$hint"; read -r _; }
        }
        case $op in
        look)
          seen=$1 n=$2 all=$3
          r=$(q rev-parse --show-toplevel 2>/dev/null); s=$?
          case $s in 0) ;; 143) exit 143;; *)
            r=$(LC_ALL=C p rev-parse --show-toplevel 2>&1)
            case $r in *'dubious ownership'*) printf %s "$r"; exit 4;; esac
            exit 3;;
          esac
          d=$r
          # Git for Windows says C:/x, or //server/x; the page has /C:/x and /server/x.
          case $r in ?:/*) r=/$r;; //*) r=${r#/};; esac
          u=$(p rev-parse --abbrev-ref '@{upstream}' 2>/dev/null) || u=
          v="$({ (p symbolic-ref -q HEAD); (p show-ref --head); } 2>/dev/null | cksum) $n $all $u $r"
          printf '%s\0%s\0' "$r" "$v"
          q status --porcelain=v2 --branch -z --untracked-files=normal 2>/dev/null || exit
          [ "$v" = "$seen" ] && exit 0
          printf '\035\0'
          q log --date-order -n $((n + 1)) --format='%H%x00%P%x00%D%x00%an%x00%at%x00%s%x1e' HEAD --branches ${all:+--remotes} ${u:+'@{upstream}'} -- 2>/dev/null
          [ $? -ne 143 ] || exit 143
          exit 0;;
        commit)
          case $1 in *[!0-9a-f]*|'') exit 2;; esac
          set -- --no-color --format='%an%x00%ae%x00%at%x00%B%x1e' --name-status -M "$1"
          # Git before 2.31 does not know that: of a merge it then says no files.
          q show --diff-merges=first-parent "$@" -- 2>/dev/null || q show "$@" -- 2>/dev/null
          exit;;
        branches) q for-each-ref '--format=%(HEAD)%00%(refname)' refs/heads refs/remotes 2>/dev/null; exit;;
        diff)
          hint=$1
          case $2 in staged) see diff --cached -- "$3";; new) see diff --no-index -- /dev/null "$3";; *) see diff -- "$3";; esac
          exit;;
        show) hint=$1; see show "$2" --; exit;;
        pull|push|fetch)
          good=$1 bad=$2; shift 2
          printf '\033[2m$ git %s\033[0m\n' "$op${*:+ $*}"
          "$g" -C "$d" $op "$@"; s=$?
          if [ $s -eq 0 ]; then printf '\n\033[2m%s\033[0m' "$good"; else printf '\n\033[31m%s (%s)\033[0m' "$bad" $s; fi
          read -r _
          exit;;
        esac
        # What changes it: hooks may run, and a checkout may be large. Files are meant by their names alone.
        exec 2>&1
        t=60
        case $op in stage|unstage) ;; *) [ $# -gt 0 ] && [ -n "$1" ] || exit 2;; esac
        case $op,$1 in checkout,-*|track,-*|create,-*) exit 2;; esac
        case $op in
        stage) [ $# -gt 0 ] || set -- .; q add -A -- "$@";;
        unstage) if [ $# -gt 0 ]; then q reset -q -- "$@"; else q reset -q; fi;;
        discard) q checkout -- "$@";;
        clean) q clean -f -d -q -- "$@";;
        save) q commit -q -m "$1";;
        checkout) q checkout -q "$1" --;;
        track) q checkout -q --track "$1";;
        create) q checkout -q -b "$1";;
        *) exit 2;;
        esac
        """#

    /// For `/bin/sh`, on this machine.
    public static func arguments(_ what: String, in folder: String, _ more: [String]) -> [String] { ["-c", script, "sh", what, folder] + more }
    /// For the login shell of another one, whichever that is.
    public static func command(_ what: String, in folder: String, _ more: [String]) -> String {
        "exec /bin/sh " + arguments(what, in: folder, more).map(SSHCommandLine.portableQuote).joined(separator: " ")
    }
}
