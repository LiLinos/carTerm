# carTerm

**English** | [简体中文](docs/README.zh-CN.md)

**A native Mac terminal for SSH, SFTP and AI coding CLIs.**

Your servers, their files and your terminals in one window, on Apple Silicon.

[**Download**](../../releases/latest) · [Guide](docs/guide.md) · [Changelog](CHANGELOG.md) (Chinese)

![The carTerm main window](docs/images/en/overview.png)

## Why carTerm

On Windows, MobaXterm keeps the terminal, the remote files and the list of servers in one window. I wanted that on an Apple Silicon Mac and found nothing that did it well, so I built carTerm around what I do every day: connect to servers, and develop there with AI CLIs such as Claude Code and Codex.

That sets its scope. carTerm does SSH and SFTP, and aims to do them thoroughly. Serial ports, RDP, VNC, Telnet and a built-in X server are not included.

## Working on servers

- **Log in once.** Tabs, files and port forwards for a server share one connection. carTerm uses the system's own OpenSSH and reads the hosts in `~/.ssh/config`; jump hosts, proxies, ssh-agent and Tailscale SSH work. Nothing has to be installed on the server.
- **Files follow the terminal.** `cd`, and the Files panel is in the same folder. Double-click to edit in vim or in a Mac app, drag to transfer; large transfers that break off continue where they stopped.
- **Connections come back.** After sleep or a change of network, tabs reconnect on their own. tmux sessions appear as native tabs and split panes.
- **Ports in one click.** ⌘-click a `localhost` address a server printed: carTerm forwards the port and opens the page in your browser.

## Working with AI CLIs

- **See who needs you.** Claude Code's tab shows an orange dot while it waits for your answer, green when it is done, red after an error. ⌘U takes you there.
- **Paste a screenshot to a CLI on the server.** carTerm uploads it and types in its path; files dragged from the Finder work the same way.
- **Lend it your connections.** Claude Code or Codex in a local tab can run commands and edit files on your servers through [carTerm's MCP server](#connect-ai-tools). On hosts you tagged red, it asks you first.
- **Update without stopping work.** Installing a new version leaves the programs in your tabs running: ssh sessions, an unsaved vim, an agent halfway through its task.

## A terminal first

![carTerm with every panel hidden](docs/images/en/plain.png)

Hide the panels and it is a plain, fast terminal, drawn by Ghostty's engine on the GPU. The rest is on the keyboard:

| | |
|---|---|
| ⇧⌘P | Command palette: commands, hosts, tabs, folders |
| ⇧⌘↩ | Terminal only; panels then open over it |
| ⌘J | Pick a path, URL or commit ID on the screen by letter |
| ⇧⌘C | Copy the whole output of the last command |
| ⌘U | Go to the tab that waits for you |
| ⌘D / ⇧⌘D | Split right / down |

Also there: a Git view, command history, broadcasting commands to several tabs, profiles per host, Docker containers on this Mac, and settings as text files. The [guide](docs/guide.md) covers all of it.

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

**Settings → Local Programs → Connect Agents…** does the same with one click, and has the configuration for Codex and Gemini CLI (Gemini CLI is untested). It works for tools started in a carTerm local tab.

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
