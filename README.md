# carTerm

**English** | [简体中文](docs/README.zh-CN.md)

A macOS terminal for working on servers: a clean terminal when all you want is to type commands, with files, hosts and command history one shortcut away.

![carTerm with every panel hidden](docs/images/en/plain.png)

With the panels hidden it looks like this: tabs, split panes and Ghostty's renderer, the same for this Mac and for servers. The layout is remembered, so panels you hid before quitting are still hidden the next time you open carTerm.

Each panel has a shortcut: Files ⌃⌘E, Sessions ⌃⌘S, the bottom panel ⌃⌘B. With Files and Sessions open:

![The carTerm main window](docs/images/en/overview.png)

`cd` in the terminal and the Files panel on the left follows to the same folder; double-click a file to edit it in place, drag files in and out to upload and download. Connections use the system's own OpenSSH, so all tabs and the Files panel for one server share a single login, and nothing needs to be installed on the server.

> Files on the left, a terminal in the middle, panels underneath, a status bar across the bottom… somewhere along the way it started to look a lot like VS Code. Every bit of cleverness converges on VS Code in the end.

## Features

### Connecting

- Use the hosts in `~/.ssh/config` as they are, create connections in carTerm (host, user, port, key, jump hosts), or type `user@host:port` into the session list's search box and press Return for a one-off connection.
- Public keys, passwords, ssh-agent, ProxyJump and Tailscale SSH all work.
- Servers you can't reach directly can be reached through jump hosts or an HTTP / SOCKS proxy, or a proxy command such as Cloudflare Access; proxies and jump hosts work together, and a jump host can be a connection saved in carTerm.
- Docker containers on this Mac (OrbStack, Docker Desktop, colima) are in the list too: double-click to get in; stopped containers are started for you.
- Tabs can also be local terminals, and the Files panel then browses this Mac.
- Tag hosts with a color, for example production in red: tabs and the status bar take the color, so you always know which machine you are on.
- The tab bar's "+" opens a new tab at the end; right-click it to choose this Mac, a host or a container.

![Right-click "+" to choose where the new tab opens](docs/images/en/new-tab-menu.png)

### Terminal

- Built on Ghostty's renderer: GPU drawing, true color, ligatures, solid input methods; tmux, vim, Claude Code and other full-screen programs look right.
- Output is highlighted by content: errors, warnings, successes, permissions, paths, IPs, dates and numbers stand out; text a program colored itself is left alone.
- Triggers: when output matches a regular expression of yours, carTerm highlights it, posts a notification, marks the tab or rings the bell (**Settings → Profiles → Triggers…**).
- Git at a glance: in a repository the file tree marks modified, added and untracked files, and the Files panel has a Git view with the branch, the changes and a history with coloured branch lines; a click shows a diff or a commit in a tab. Stage, commit, switch or create a branch, pull and push from there.
- Profiles: a theme, font and size of their own, and their own triggers, for the hosts you assign — production in a light theme, say (**Settings → Profiles**).
- Each line shows its time and line number on the left; toggle them with ⌃⌘L.
- ⌘-click a file path in the output to open it: `src/main.c:42` in a compiler error, `grep -n` output or a Python traceback opens in the editor at that line; a folder opens in the Files panel, a URL in the browser.
- The same without the mouse: ⌘J puts a letter on every path, URL, commit ID and address on the screen; the letter copies it, ⇧ and the letter opens it. ⇧⌘C copies the whole output of the last command, also on hosts where nothing is installed.
- Every terminal has its own search bar (⌘F); pasting several lines asks first, so nothing runs by accident.
- Swipe left or right with two fingers on the trackpad to switch tabs.
- Reopening carTerm brings back the windows, tabs and split panes you quit with; remote tabs reconnect on their own.
- Programs outlive the app: installing an update, or a crash, does not end what runs in your tabs. ssh sessions, an unsaved vim, a build, Claude Code go on, and are back in their tabs with their screen and scrollback when carTerm opens again. Quitting with ⌘Q still ends them.
- Dark and light themes follow the system.
- Settings as text files, if you like (**Settings → General**): `~/.config/carterm`, fit for your dotfiles repository. Edits and `git pull` take effect at once, and your comments stay ([reference](docs/settings-file.md)).
- The interface is in English or Chinese; pick one in **Settings → General**.

![Light theme](docs/images/en/overview-light.png)

### tmux

Attach to a tmux session on the server and each of its windows is a carTerm tab, with the window's panes laid out inside the tab. Scrolling, selecting and searching are the native ones, with no copy-mode. Lose the connection or quit carTerm and the session and its programs stay on the server; reconnect and the tabs come back with their screens and history.

![A tmux session: its windows are tabs, its panes share a tab](docs/images/en/tmux.png)

- Three ways in: **Sessions → tmux Sessions…**; the "Connect through tmux integration" checkbox in **Session Settings…**, after which connecting to that host attaches every time; or type `tmux -CC attach` in the terminal, as in iTerm2.
- In a tmux tab, ⌘T opens a new tmux window and ⌘D / ⇧⌘D split off a pane; ⌃⌘ with the arrow keys moves between panes, and the lines between them can be dragged. The Files panel follows the current pane's folder.
- Closing a tab only puts that window away, and its programs keep running; closing the last one detaches and leaves you at the host's shell.
- Sessions attached when you quit carTerm are attached again at the next launch (while restoring windows and tabs is on).
- Tested with tmux 3.3a and 3.8.

### Split panes

Drag a tab to an edge of the terminal to split that side. Each pane has its own tab bar and tabs can be dragged between panes; ⌘D / ⇧⌘D split right or down, ⌃⌘ with the arrow keys moves between panes, and ⇧⌘↩ gives the current panel the whole window and ⌥⌘↩ shows only the current pane. While the terminal has the whole window, Files, Sessions, History and the other panels open over it: its rows and columns stay as they are, and Esc puts the panel away.

![Settings on the left, a deploy script on the right](docs/images/en/split.png)

### Command palette and shortcuts

⇧⌘P opens the command palette: one search box for menu commands, open tabs, hosts, quick commands, bookmarks and recent folders; Return runs the selection. Commands you have used before come first.

![The command palette](docs/images/en/palette.png)

Every shortcut can be changed. **Settings → Shortcuts** lists all menu commands and a few terminal actions: select one and record the new keys. If another command already uses them, carTerm asks first.

![Settings → Shortcuts](docs/images/en/settings-shortcuts.png)

### Files panel

**It follows the terminal.** `cd` in the terminal and the panel moves to the same folder; switch tabs and come back, and the panel is where you left it. Files created or deleted in the terminal show up within about two seconds.

**Right-click for most things.** New, rename (F2), delete, permissions; compress, extract and calculate folder sizes right on the server; open a new terminal in any folder.

![The right-click menu](docs/images/en/files-menu.png)

**Find files.** ⇧⌘F searches a whole folder by name, unexpanded subfolders included; click any part of the path to jump there; sort by name, date or size, go back and forward with ⌘[ / ⌘]. Bookmark folders you use often; "Recent" at the bottom of the panel lists the folders you have lately been working in on any host, and a click connects to that host and goes there.

![Searching a folder by name](docs/images/en/files-search.png)

**Look at files.** Select and press Space for Quick Look: images, PDFs and text.

![Quick Look with Space](docs/images/en/quick-look.png)

**Edit files.** Double-click a text file to open it in vim or nano in a new tab, with line numbers, syntax highlighting and mouse support for that edit only (the server's configuration is untouched). Or edit remote files with Mac apps such as VS Code or Typora and have each save uploaded back; per extension, choose what opens by default.

![Open rules by extension](docs/images/en/settings-open-rules.png)

**Move files.** Drag to and from the Finder; ⌘C / ⌘V between two servers or between a server and this Mac; drop a file on the terminal to insert its path. When the server has rsync, transfers use it: unchanged files are skipped and only the differences are sent; otherwise carTerm uses SFTP. A file of 4 MB or more cut off halfway is not sent again from the start: Retry, or the host reconnecting, continues from where it stopped.

### Bottom panel

**Broadcast**: send a block of commands to the current tab, every tab in the window or every tab everywhere; save the ones you use as quick commands and double-click to send.

![Broadcast](docs/images/en/sender.png)

**History**: the current host's shell history, with a filter; double-click to put a command into the terminal, Return to run it.

![Command history](docs/images/en/history.png)

The bottom panel also holds transfers, a local shell and port forwarding: add `-L` / `-R` / `-D` forwards on an open connection without logging in again, and forward any port listening on the server to this Mac and open it in the browser with one click.

### Status bar and alerts

- The status bar shows the server's CPU, memory, network and disk use.
- A command that ran longer than 30 seconds (adjustable) and finished while you were looking elsewhere posts a system notification saying whether it succeeded and how long it took; click it to go back to that tab.
- A background tab that rings the bell, posts a notification or reports progress gets a mark. Claude Code and other programs that report their status (OSC 7501) show it on their tab: an orange dot while waiting for you, green when finished, red after an error.
- Reconnect with one click after a disconnect; port forwards come back on their own.

## Install

Requires **macOS 15 or later on Apple Silicon (M-series)**.

1. Download `carTerm-<version>.dmg` from [Releases](../../releases), open it and drag **carTerm** into Applications.
2. carTerm is not notarized by Apple, so macOS blocks the first launch. To allow it: open it once and click "Done" at the warning, then go to **System Settings → Privacy & Security**, find carTerm near the bottom and click **Open Anyway**. Or run this in a terminal:

   ```sh
   xattr -dr com.apple.quarantine /Applications/CarTerm.app
   ```

carTerm keeps itself up to date: once a day it asks GitHub for a new version, downloads only what changed, and installs it when you quit. It never restarts by itself; once a version is ready, **carTerm → Restart to Update** puts it in place at once, and the programs in your tabs keep running. You can turn this off in **Settings → General**, and **carTerm → Check for Updates…** checks right away. Builds you make yourself do not update.

## Let AI tools use carTerm's connections

AI tools running in a carTerm local tab (such as Claude Code) can borrow carTerm's logged-in connections: run commands and read and write files on your servers, and open tabs or files in carTerm to show you. Nothing is installed on the servers. Add it once:

```sh
claude mcp add -s user carterm -- /Applications/CarTerm.app/Contents/MacOS/CarTerm --mcp
```

Or use **Settings → Local Programs → Connect Agents…** to add it to Claude Code with one click, or to copy the configuration for Codex or Gemini CLI. Commands the AI runs show up in the status bar; on hosts tagged red, carTerm asks you before it runs a command or changes a file.

## Server integration (optional)

By default carTerm writes nothing to your servers. For instant directory following, jumping between commands, and the last command's exit code and duration, turn it on in **Sessions → Server Integration…**: carTerm adds a small piece of shell configuration on the server, backs up what it changes, and can remove it all with one click.

## Build from source

Requires Xcode 26 or later and [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`).

```sh
make bootstrap   # check the tools and generate the Xcode project
make run         # build and launch
make test        # unit tests
make install     # build and install into /Applications
```

## Documents

- [Changelog](CHANGELOG.md) (Chinese)
- [Technical design](docs/technical-design.md) (Chinese)

## License

GNU GPL v3 or later (GPL-3.0-or-later); see [LICENSE](LICENSE) and [NOTICE](NOTICE). You may use (including commercially), copy, modify and distribute it; when you distribute carTerm or a modified version, keep the copyright notices and provide the complete source under the same license.

Copyright 2026 Africar Li <lafricar@gmail.com>

Third-party components: see [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
