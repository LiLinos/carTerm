# carTerm

**English** | [简体中文](docs/README.zh-CN.md)

A macOS terminal for working on servers: connect, type commands and manage files in one window.

![The carTerm main window](docs/images/en/01-overview.png)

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

![Right-click "+" to choose where the new tab opens](docs/images/en/06-new-tab-menu.png)

### Terminal

- Built on Ghostty's renderer: GPU drawing, true color, ligatures, solid input methods; tmux, vim, Claude Code and other full-screen programs look right.
- Output is highlighted by content: errors, warnings, successes, permissions, paths, IPs, dates and numbers stand out; text a program colored itself is left alone.
- Each line shows its time and line number on the left; toggle them with ⌥⌘L.
- Every terminal has its own search bar (⌘F); pasting several lines asks first, so nothing runs by accident.
- Dark and light themes follow the system.
- The interface is in English or Chinese; pick one in **Settings → Language**.

![Light theme](docs/images/en/10-overview-light.png)

### Split panes

Drag a tab to an edge of the terminal to split that side. Each pane has its own tab bar and tabs can be dragged between panes; ⌘D / ⇧⌘D split right or down.

![Settings on the left, a deploy script on the right](docs/images/en/02-split.png)

### Files panel

**It follows the terminal.** `cd` in the terminal and the panel moves to the same folder; switch tabs and come back, and the panel is where you left it. Files created or deleted in the terminal show up within about two seconds.

**Right-click for most things.** New, rename (F2), delete, permissions; compress, extract and calculate folder sizes right on the server; open a new terminal in any folder.

![The right-click menu](docs/images/en/03-files-menu.png)

**Find files.** ⌥⌘F searches a whole folder by name, unexpanded subfolders included; click any part of the path to jump there; sort by name, date or size, go back and forward with ⌘[ / ⌘], and bookmark folders you use often.

![Searching a folder by name](docs/images/en/04-files-search.png)

**Look at files.** Select and press Space for Quick Look: images, PDFs and text.

![Quick Look with Space](docs/images/en/05-quick-look.png)

**Edit files.** Double-click a text file to open it in vim or nano in a new tab, with line numbers, syntax highlighting and mouse support for that edit only (the server's configuration is untouched). Or edit remote files with Mac apps such as VS Code or Typora and have each save uploaded back; per extension, choose what opens by default.

![Open rules by extension](docs/images/en/09-settings-open-rules.png)

**Move files.** Drag to and from the Finder; ⌘C / ⌘V between two servers or between a server and this Mac; drop a file on the terminal to insert its path.

### Bottom panel

**Broadcast**: send a block of commands to the current tab, every tab in the window or every tab everywhere; save the ones you use as quick commands and double-click to send.

![Broadcast](docs/images/en/07-sender.png)

**History**: the current host's shell history, with a filter; double-click to put a command into the terminal, Return to run it.

![Command history](docs/images/en/08-history.png)

The bottom panel also holds transfers, a local shell and port forwarding: add `-L` / `-R` / `-D` forwards on an open connection without logging in again, and forward any port listening on the server to this Mac and open it in the browser with one click.

### Status bar and alerts

- The status bar shows the server's CPU, memory, network and disk use.
- A background tab that rings the bell, posts a notification or reports progress gets a mark.
- Reconnect with one click after a disconnect; port forwards come back on their own.

## Install

Requires **macOS 15 or later on Apple Silicon (M-series)**.

1. Download `carTerm-<version>.dmg` from [Releases](../../releases), open it and drag **carTerm** into Applications.
2. carTerm is not notarized by Apple, so macOS blocks the first launch. To allow it: open it once and click "Done" at the warning, then go to **System Settings → Privacy & Security**, find carTerm near the bottom and click **Open Anyway**. Or run this in a terminal:

   ```sh
   xattr -dr com.apple.quarantine /Applications/CarTerm.app
   ```

## Let AI tools use carTerm's connections

AI tools running in a carTerm local tab (such as Claude Code) can borrow carTerm's logged-in connections: run commands and read and write files on your servers, and open tabs or files in carTerm to show you. Nothing is installed on the servers. Add it once:

```sh
claude mcp add -s user carterm -- /Applications/CarTerm.app/Contents/MacOS/CarTerm --mcp
```

Or use **Settings → Connect Agents…** to add it to Claude Code with one click, or to copy the configuration for Codex or Gemini CLI. Commands the AI runs show up in the status bar; on hosts tagged red, carTerm asks you before it runs a command or changes a file.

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
