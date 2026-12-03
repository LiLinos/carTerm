import Foundation
import SSHControl

/// Opening a remote file in the user's editor (author: double-click = edit, in a new tab).
public enum RemoteEditor {
    /// Remote command for an editor tab. Runs the user's login shell interactively so
    /// `$VISUAL`/`$EDITOR` from ~/.profile or ~/.bashrc apply, falling back to vim; the path
    /// is passed as an argument, never spliced into shell code.
    /// `readOnly`: vim/neovim get `-R`, nano `-v` (showing a file, technical-design.md §14.2).
    /// `line`: editors that take `+N` start there (⌘-click on `file:42`, §13 ⌘ 点击路径).
    /// `sudo`: through `sudoedit`, the user's editor on a copy root writes back (§6.4 用 sudo 编辑).
    public static func command(for path: String, conveniences: Bool = true, readOnly: Bool = false, line: Int? = nil,
                               sudo: Bool = false) -> String {
        // The login shell (interactive, so its rc files run) supplies $VISUAL/$EDITOR; /bin/sh
        // then runs a POSIX script, so editor commands with arguments split the same
        // everywhere. The login shell may be fish or csh (§5.1): it gets the arguments as
        // environment variables (fish has no "$1") and sees only portable quoting.
        let q = SSHCommandLine.shellQuote
        let inner = "exec /bin/sh -c " + SSHCommandLine.portableQuote(editorScript)
            + #" carterm "$CARTERM_EDIT_1" "$CARTERM_EDIT_2" "$CARTERM_EDIT_3" "$CARTERM_EDIT_4""#
        let outer = "exec env CARTERM_EDIT_1=" + q(path) + " CARTERM_EDIT_2=" + (sudo ? "sudo" : readOnly ? "ro" : "rw")
            + " CARTERM_EDIT_3=" + (conveniences ? "extras" : "plain") + " CARTERM_EDIT_4=\(max(0, line ?? 0))"
            + #" "${SHELL:-/bin/sh}" -lic "# + q(inner)
        return SSHCommandLine.shCommand(outer)
    }

    /// Editors known to take `+LINE` before the file.
    static let lineEditors = "vi|vim|nvim|view|nano|rnano|pico|emacs|micro|kak|mg|ne|jed|joe"


    /// vim/neovim options passed with `--cmd`: they run before the user's vimrc, so anything
    /// the vimrc sets wins. `silent!` keeps vim.tiny quiet about features it lacks.
    public static let vimSettings = [
        "set nocompatible", "syntax on", "filetype plugin indent on",
        "set number ruler showcmd showmatch laststatus=2 wildmenu",
        "set incsearch hlsearch ignorecase smartcase autoindent backspace=indent,eol,start scrolloff=3",
        "set mouse=a", "set fileencodings=ucs-bom,utf-8,gb18030,latin1",
    ].map { "silent! " + $0 }.joined(separator: " | ")

    /// nano options the temporary rcfile turns on (only those this nano knows).
    public static let nanoOptions = ["linenumbers", "mouse", "autoindent", "constantshow", "indicator", "softwrap"]

    /// POSIX sh, run as `sh -c SCRIPT carterm FILE` (technical-design.md §13 编辑器临时设置).
    /// Writes nothing for vim; for nano a 0700 temp dir that the traps remove.
    static var editorScript: String {
        """
        f=$1
        ro=$2
        extras=${3:-extras}
        line=${4:-0}
        # Start in the file's directory: the files panel follows this tab (§6.4), and vim's
        # relative paths then mean what the user expects.
        case $f in /*) cd -- "${f%/*}/" >/dev/null 2>&1 ;; esac
        ed=${VISUAL:-$EDITOR}
        if [ -z "$ed" ]; then
          for c in vim nvim nano vi; do
            if command -v "$c" >/dev/null 2>&1; then ed=$c; break; fi
          done
        fi
        [ -n "$ed" ] || ed=vi
        # A whole path that runs (even with spaces) is the editor; otherwise shell words,
        # quotes included, as git reads $EDITOR: EDITOR="code --wait", "vim -p".
        if [ -x "$ed" ]; then set -- "$ed"; else eval "set -- $ed"; fi
        [ $# -gt 0 ] || set -- vi
        bin=$1; shift
        d=
        # The editor's words, then the file. With sudo, sudoedit runs them on its own copy:
        # they go into a small script for SUDO_EDITOR (which sudo splits at spaces), removed
        # with the temp dir when this ends. Without, they run here.
        go() {
          if [ "$ro" = sudo ]; then
            if [ -z "$d" ]; then
              t=${TMPDIR:-/tmp}; case $t in *' '*) t=/tmp ;; esac
              d=$(mktemp -d "$t/carterm-edit.XXXXXX") || exit 1
              trap 'rm -rf "$d"' EXIT; trap 'exit 129' HUP; trap 'exit 143' TERM
            fi
            {
              printf '#!/bin/sh\nexec'
              for a in "$@"; do printf " '%s'" "$(printf '%s' "$a" | sed "s/'/'\\\\\\\\''/g")"; done
              printf ' "$@"\n'
            } > "$d/edit"
            chmod 700 "$d/edit"
            SUDO_EDITOR="$d/edit" sudoedit -- "$f"
            exit $?
          fi
          # A temp dir is removed by the trap: the editor must not replace this shell.
          if [ -n "$d" ]; then "$@" "$f"; exit $?; fi
          exec "$@" "$f"
        }
        case $line in ''|*[!0-9]*) line=0 ;; esac
        if [ "$line" -gt 0 ]; then
          case ${bin##*/} in
            \(lineEditors)) set -- "$@" "+$line" ;;
            code|code-insiders|codium|cursor|windsurf) [ "$ro" = sudo ] || exec "$bin" "$@" -g "$f:$line" ;;
            subl|zed|zeditor) [ "$ro" = sudo ] || exec "$bin" "$@" "$f:$line" ;;
            mate) [ "$ro" = sudo ] || exec "$bin" "$@" -l "$line" "$f" ;;
          esac
        fi
        # Plain and writable: nothing below changes how the editor starts, and asking a
        # graphical editor's command for --version is slow.
        [ "$extras" = extras ] || [ "$ro" = ro ] || go "$bin" "$@"
        case ${bin##*/} in
          nano|rnano)
            [ "$ro" = ro ] && set -- -v "$@"
            [ "$extras" = extras ] || go "$bin" "$@" --
            h=$("$bin" --help 2>&1)
            case $h in
              *--rcfile*)
                tmp=${TMPDIR:-/tmp}
                find "$tmp" -maxdepth 1 -name 'carterm-edit.*' -user "$(id -u)" -mmin +1440 -exec rm -rf {} + 2>/dev/null
                d=$(mktemp -d "$tmp/carterm-edit.XXXXXX") || { d=; go "$bin" "$@" --; }
                trap 'rm -rf "$d"' EXIT
                trap 'exit 129' HUP
                trap 'exit 143' TERM
                {
                  echo '# carTerm: temporary settings for this editing session, removed when nano exits'
                  for o in \(nanoOptions.joined(separator: " ")); do
                    case $h in *"--$o"*) echo "set $o" ;; esac
                  done
                  cat /etc/nanorc 2>/dev/null
                  x=${XDG_CONFIG_HOME:-$HOME/.config}/nano/nanorc
                  if [ -f "$HOME/.nanorc" ]; then cat "$HOME/.nanorc"; elif [ -f "$x" ]; then cat "$x"; fi
                } > "$d/nanorc"
                if ! grep -q '^[[:space:]]*include' "$d/nanorc" && ls /usr/share/nano/*.nanorc >/dev/null 2>&1; then
                  echo 'include "/usr/share/nano/*.nanorc"' >> "$d/nanorc"
                fi
                go "$bin" --rcfile="$d/nanorc" "$@" --
                ;;
            esac
            ;;
          *)
            case $("$bin" --version 2>/dev/null | head -n 1) in
              "VIM - Vi IMproved"*|NVIM*)
                [ "$ro" = ro ] && set -- -R "$@"
                [ "$extras" = extras ] || go "$bin" "$@" --
                go "$bin" --cmd \(SSHCommandLine.shellQuote(vimSettings)) "$@" -- ;;
            esac
            ;;
        esac
        go "$bin" "$@"
        """
    }

    /// Same, for a local tab: the same script without the temporary settings, so the user's
    /// `$VISUAL`/`$EDITOR` is read and split the same way (`code --wait` works). libghostty
    /// already wraps commands in `exec -l`, so this one must not start with `exec` (S1 finding).
    public static func localCommand(for path: String, line: Int? = nil) -> String {
        let inner = "exec /bin/sh -c " + SSHCommandLine.shellQuote(editorScript) + #" carterm "$1" "$2" "$3" "$4""#
        return #""${SHELL:-/bin/sh}" -lic "# + SSHCommandLine.shellQuote(inner) + " carterm "
            + SSHCommandLine.shellQuote(path) + " rw plain \(max(0, line ?? 0))"
    }

    /// `$PAGER` (default less) on a file, split like the editor (`less -R` works): a local
    /// file shown read-only (MCP `open_file`, §14.2).
    public static func localPagerCommand(for path: String) -> String {
        let script = #"f=$1; p=${PAGER:-less}; if [ -x "$p" ]; then set -- "$p"; else eval "set -- $p"; fi; "#
            + #"[ $# -gt 0 ] || set -- less; exec "$@" "$f""#
        return "/bin/sh -c " + SSHCommandLine.shellQuote(script) + " carterm " + SSHCommandLine.shellQuote(path)
    }

    /// `mv` on the server, for moves SFTP rename cannot do (across filesystems, e.g. into a
    /// symlinked directory on another disk — M4 finding).
    public static func moveCommand(from: String, to: String) -> String {
        "mv -- \(SSHCommandLine.shellQuote(from)) \(SSHCommandLine.shellQuote(to))"
    }
}
