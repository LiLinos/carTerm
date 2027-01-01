# carTerm

**English** | [简体中文](docs/README.zh-CN.md)

**An SSH and SFTP terminal for the Mac, for working on servers and running AI CLIs such as Claude Code and Codex.**

The terminal, the remote files and the list of servers are in one window. Apple Silicon only.

[**Download**](../../releases/latest) · [Guide](docs/guide.md) · [Changelog](CHANGELOG.md) (Chinese)

![The carTerm main window](docs/images/en/overview.png)

## Why carTerm

Windows has MobaXterm, with the terminal, the remote files and the server list in one window. I found nothing comparable for Apple Silicon Macs, so I wrote my own.

What I do every day is mostly connecting to servers and developing with AI CLIs, so carTerm is built around SSH and SFTP. It has no serial ports, RDP, VNC, Telnet or built-in X server.

## Working on servers

- **One login per server.** Its tabs, the Files panel and port forwards share a connection. carTerm runs the system's OpenSSH and reads `~/.ssh/config`, so jump hosts, proxies, ssh-agent and Tailscale SSH work, and there is nothing to install on the server.
- **The Files panel follows the terminal.** `cd` somewhere and the panel goes there too. Double-click a file to edit it in vim or a Mac app, drag files to upload or download. A large transfer that gets cut off can pick up where it stopped.
- **Tabs reconnect by themselves** after sleep or a change of network. Let a server that is always on be a service too, and the sessions it keeps go on even with the Mac shut down ([how](docs/guide.md#the-service-who-keeps-your-sessions)). tmux sessions on the server can be shown as carTerm tabs and split panes.
- **Open a server's localhost pages.** ⌘-click a `localhost` address the server printed, and carTerm forwards the port and opens it in your browser.

## Working with AI CLIs

- **Claude Code's status is on its tab**: an orange dot when it is waiting for you, green when it is done, red after an error. ⌘U goes to the tab that is waiting.
- **Paste a screenshot to a CLI on the server.** carTerm uploads the image first and then fills in its path there. Dragging a file in from the Finder works the same way.
- **AI tools can use the servers you are connected to.** Claude Code, Codex or Pi in a tab runs commands and edits files on them through [carTerm's interface](#connect-ai-tools). On hosts you tagged red, it has to ask you first.
- **A command line and scripts.** `carterm` opens, reads and types into tabs, runs commands and copies files, on any of your machines. In Lua you can add commands of your own, or have something done when something happens ([how](docs/guide.md#command-line-scripts-and-ai)).
- **Carry on from your phone.** See the Mac's tabs in the browser of an iPhone or iPad, answer the Claude Code that is waiting, run a few commands, or fix a line in a file. The phone connects through your own Tailscale network; tabs kept by a service on a server are there while the Mac is off. It is off by default; [how to set it up](docs/guide.md#on-a-phone-or-tablet).
- **It works without a Mac too.** Install carTerm on a Linux machine that is always on, and the browser of a phone, a tablet or any computer is a complete terminal ([how](docs/guide.md#on-linux-without-a-mac)). It can also be installed on Windows ([how](docs/guide.md#on-windows)).
- **Updates don't interrupt anything.** While a new version is installed, ssh sessions, an unsaved vim or a half-finished AI task in your tabs keep running. When you quit, carTerm asks whether they should stay; those that do come back with everything they printed.

## As an everyday terminal

![carTerm with every panel hidden](docs/images/en/plain.png)

With the panels hidden, only the terminal is left. It is drawn on the GPU by Ghostty's engine. Useful shortcuts:

| | |
|---|---|
| ⇧⌘P | Command palette: commands, hosts, tabs, folders |
| ⇧⌘↩ | Terminal only; panels then open over it |
| ⌘J | Pick a path, URL or commit ID on the screen by letter |
| ⇧⌘C | Copy the whole output of the last command |
| ⌘L | Put the selection, or the last output, into your AI agent's input |
| ⌘U | Go to the tab that waits for you |
| ⌘D / ⇧⌘D | Split right / down |

There is also a Git view, command history, sending commands to several tabs, a look of their own for some machines, Docker containers on this Mac, and settings as text files. The [guide](docs/guide.md) explains how to use them.

## Install

Requires **macOS 15 or later on Apple Silicon (M-series)**.

1. Download `carTerm-<version>.dmg` from [Releases](../../releases/latest), open it and drag **carTerm** into Applications.
2. carTerm is not notarized by Apple, so macOS blocks the first launch. Open it once and click "Done" at the warning, then go to **System Settings → Privacy & Security**, find carTerm near the bottom and click **Open Anyway**. Or run this in a terminal:

   ```sh
   xattr -dr com.apple.quarantine /Applications/CarTerm.app
   ```

Updates download in the background and are installed when you quit, or at once with **carTerm → Restart to Update**. You can turn them off in **Settings → General**.

## Connect AI tools

For Claude Code, once:

```sh
claude mcp add -s user carterm -- /Applications/CarTerm.app/Contents/MacOS/CarTerm --mcp
```

**Settings → Agent → Connect Agents…** does the same with one click, and has the configuration for Codex and Gemini CLI (Gemini CLI is untested); for Pi it is one click there too. It works for tools started in a tab of carTerm.

On a service on Linux or Windows, end the line above with `carterm mcp` instead; for Pi, run `carterm skill --install pi` once ([more](docs/guide.md#for-ai-tools)).

Their own `ssh`, `scp` and `rsync` can use carTerm's connections too, with `-F ~/.carterm/ssh_config`; the MCP server tells them so. Hosts you tagged red are left out.

## Build from source

Requires Xcode 26 or later and [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`).

```sh
make bootstrap   # check the tools and generate the Xcode project
make run         # build and launch
make test        # unit tests
make install     # build and install into /Applications
```

How it is designed: [technical design](docs/technical-design.md) (Chinese).

## License

GNU GPL v3 or later (GPL-3.0-or-later); see [LICENSE](LICENSE) and [NOTICE](NOTICE). You may use (including commercially), copy, modify and distribute it; when you distribute carTerm or a modified version, keep the copyright notices and provide the complete source under the same license.

Copyright 2026 Africar Li <lafricar@gmail.com>

Third-party components: see [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
