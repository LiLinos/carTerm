# carTerm guide

**English** | [简体中文](guide.zh-CN.md) | [Back to the README](../README.md)

Each panel has a shortcut: Files ⌃⌘E, Machines ⌃⌘S, the bottom panel ⌃⌘B; ⇧⌘↩ leaves only the terminal. The same buttons are in the top left and top right corners of the window. The layout is remembered.

## Connecting

- Use the hosts in `~/.ssh/config` as they are, add machines in carTerm (the **+** at the top right of the machine list → **Add Machine…**: host, user, port, key, jump hosts), or type `user@host:port` into the search box of the machine list on the right and press Return for a one-off connection.
- Public keys, passwords, ssh-agent, ProxyJump and Tailscale SSH all work.
- Passwords can be saved ahead of time in this Mac's keychain: when you add the machine, or in **Settings…** of a host from `~/.ssh/config`. They are then filled in when you connect, reconnect or pass through a jump host. A key is safer still: after a login with a password, **Sessions → Log In Without a Password…** adds this Mac's key to the server, since other programs that you run can ask the keychain for a password too.
- When one machine has several addresses (local network, Tailscale, a domain), list the others under “Alternates” in its **Settings…**, separated by spaces, each with a port if needed: they are tried in turn when the main one does not answer, and the host key is checked under the main one. “Language” on the Start page is what the server is told at login; a server that sets a default of its own (`/etc/default/locale` on Debian, for example) wins.
- `user@host` typed into the command palette connects too. carTerm can also open the `ssh://` links of web pages (**Settings → General**); it asks before connecting.
- Servers you can't reach directly can be reached through jump hosts or an HTTP / SOCKS proxy, or a proxy command such as Cloudflare Access; proxies and jump hosts work together, and a jump host can be a connection saved in carTerm.
- Docker containers on this Mac (OrbStack, Docker Desktop, colima) are in the list too: double-click to get in; stopped containers are started for you.
- Tabs can also be local terminals, and the Files panel then browses this Mac. Right-click a folder in the Finder and choose **Services → Open in carTerm**, or drop it on the Dock icon, for a tab in that folder.
- Tag hosts with a color, for example production in red: tabs take the color, so it is harder to mistake one machine for another. Every machine also has its own mark, a shape and a color, the same on its tabs and in the machine list.
- Click the mark on a tab for the menu of that machine: new tab, files, settings, what is still running, another machine. A right-click in the machine list shows the same and what concerns the machine itself: who keeps its tabs, its color tag, logging in without a password, server integration, deleting it. Every machine, this Mac included, has settings of its own: how to connect, colors and font, and what to run when a tab opens. They are all in **Settings → Machines**.
- The tab bar's "+" opens a new tab at the end; right-click it to choose this Mac, a host or a container. Double-click the current tab to rename it (in a tmux session this renames the tmux window too); right-click a tab to duplicate it or close the others.

![Right-click "+" to choose where the new tab opens](images/en/new-tab-menu.png)

### The service: who keeps your sessions

Your sessions are kept by carTerm's service. With this Mac alone the service is this Mac's, and its row in the machine list on the right is marked **Service**: windows on the Mac, phones and browsers are only screens, close any of them and the programs go on. When the Mac shuts down, all sessions end.

If they should not end with the Mac, let a Linux server that is always on be a service too: click the **+** at the top right of the machine list, pick that server under **Add a Service** and click **Deploy**. If you have [installed it there yourself](#on-linux-without-a-mac), the button is **Join**. From then on the machines of both are one list that can be changed on either side. Two with the same name and address are one machine; two with the same name and different addresses both stay, one of them with `@where-it-came-from` after its name. When the start command of a machine was changed elsewhere, or its red color was removed, this Mac asks before it follows. You can add more than one, and several Macs can use the same service.

From then on the machine list has groups. **Services** are all the services that are linked, this Mac among them, each with its delay; one that is offline has a hollow mark and says “offline”. Click a mark to see what that one keeps. Each service has a shape of its own, drawn the same on the Mac, on a phone and in a browser. To add another, use the same **+** at the top right of the list. A service that was added on a web page, or that this Mac no longer uses, is listed here as well: click its mark to **Join…** or choose **Remove Service…**, which is also how one that will never be back leaves the list. **Machines** are the rest. A small mark at the right says which service keeps the tabs of that machine, and a click on it changes that. Without a mark they are kept by the Mac that opens them, as in any terminal; right-click and choose **Who Keeps Its Tabs** to pick a service. The mark on a tab now is the mark of the service that keeps it, and the name of the machine is written before the title. Once a phone, a tablet or a browser is paired there is one more group, **Devices**, with a row for each, on whichever service it was paired; click one to remove it.

When a service is offline, only the tabs that it keeps turn grey, and the right end of the tab bar says which one it is. They reattach by themselves when it is back, with everything printed in the meantime; where logging in takes a password, click **Reconnect**. If you would rather not wait, click **Take Over on …** at the bottom of the tab: another service (or this Mac, if none fits) logs in there and goes on. The line says where the program is. In tmux, or held by that machine itself (see “Programs keep running when the connection drops” below), it is the same program that you get back; a tab that hangs on ssh alone logs in again.

**Another service for a tab.** Click the mark on the tab. Under **Move To**, the menu lists this Mac and every service, with a tick at the one that keeps the tab now; choose another and the tab moves there. A program in tmux, or held by that machine itself, goes on. A tab that hangs on ssh alone is opened again by the new service, in the same directory, and what was running does not come along, so carTerm asks first. A service's own terminals and this Mac's local tabs stay where they are, and their menus have no such section.

**Before you shut down a machine with a service**, click its mark and choose **Move Tabs…**. The sheet lists the tabs it keeps: for those on other machines choose this Mac or another service, or not to keep them; its own terminals end when it shuts down. If it was shut down before you got to that, those tabs turn grey and can be taken over as described above.

**Removing a service.** Click its mark and choose **Remove Service…**: it runs on its own from then on, linked to no other service. The sheet first asks where its tabs go. Its own terminals stay on it and are used only there from then on; those on other machines move to this Mac or to another service, or stay on it as well. The devices paired through it are removed with it unless you untick that. A service that was removed does not come back by itself: when you next connect to it, its popover says “It was removed and runs on its own now.”, and **Add It Again** lets it in again. For a service that this Mac does not use there is only one question, and the tabs it keeps stay on it.

**A computer without an ssh server**, such as one with Windows: [install carTerm on it](#on-windows) first. Then click the **+** at the top right of the Mac’s machine list and choose **Add a Service → Add by Address…**. If both are connected to Tailscale, that computer shows up there by itself; otherwise enter its address. The six digits come from carTerm on that computer: **Settings → Web Access → Pair a new device**. From then on it is among the services and keeps its own tabs.

What needs ssh is not available on such a machine: editing with sudo, rsync, logging in with a key. On Windows, the Git view, archives, searching for files, editing in the terminal and commands run by agents need [Git for Windows](https://git-scm.com/downloads/win); without it, a double-clicked text file opens in an app on the Mac and is uploaded when you save.

- From then on that server keeps the new sessions on itself and on the machines whose tabs it keeps: a dropped network, a closed lid or a Mac that is off changes nothing. When you open carTerm again, the tabs are back with their screen, their scrollback and everything printed in the meantime. Closing a tab or typing `exit` ends its programs as usual.
- Sessions that are open when you add it stay where they are until you close them. Terminals on this Mac itself are always kept by this Mac and end when it shuts down.
- **It logs in to your other machines for you**, with a new key made on that server. For each machine you tick, carTerm adds the public key to `~/.ssh/authorized_keys` there. Your private keys and the passwords in your keychain are not copied. Whoever can get into the machine with the service can get into these machines too, so never pick a shared one. Machines you don't tick are connected to and kept by this Mac as before. To change them later, click the mark of that service and choose **Machines It Can Log In To…**. Machines behind an HTTP or SOCKS proxy or a proxy command can only be reached by this Mac and cannot be ticked.
- **What is deployed** is all in `~/.carterm/` on that server: a program of about 8 MB, the key and how to log in, and with web access on about 3 MB for the web page. The list of machines is in `~/.config/carterm/`; private key files, proxies, port forwards and passwords stay on this Mac. No administrator rights are needed, and it is updated along with carTerm without interrupting what is running. This Mac downloads the program from GitHub (about 3 MB packed) and sends it there; if that fails, download it in a browser and choose the file.
- **What stays there after Remove.** Once the tabs left on it are closed, everything in `~/.carterm/` there is deleted; the list of machines stays, and the machines whose tabs it kept are kept by this Mac from then on. If the service was installed on that machine itself, or other Macs use it too, nothing changes there. The line with the public key (it ends in `carTerm on …`) stays on the machines you ticked. Its private key is gone by then; delete the line yourself if you like.
- **Programs keep running when the connection drops.** A machine that is no service can hold its programs too: turn this on under **Settings… → Start** of that machine. It is off by default. carTerm puts a small program of about 8 MB into `~/.carterm/` there, which holds the terminals. In tabs opened on that machine from then on, programs go on through a dropped network, a closed lid and a change of the service that keeps the tab, and the screen and scrollback are there when you are back. Closing a tab ends its terminal there; turning the switch off takes the program away once nothing runs there. The switch is there for Linux machines (x86-64 and ARM) reached by ssh, and only on the Mac.
- When the machine with the service cannot be reached, the bottom of the tab says so, and **Connect Directly** connects from this Mac for now.
- A terminal is shown in one place at a time. If you open it on another Mac, this one says that it is used elsewhere; Reconnect takes it back.
- Tabs that are still running without being open in the current window (including those started on other services, phones or browsers) appear under **Still Running** in that machine's menu; whenever external tabs exist on other services, a **Tabs / Machines** switcher also appears at the top of the right panel so you can bring any of them into the window with a click. Right-click a tab kept by another service and choose **Remove from This Window** to put it back in the background while keeping its programs running; closing the tab normally still ends it (⇧⌘T within 10 seconds restores it as it was).
- After the server with the service restarts, the service starts by itself; the programs that were running do not come back. A machine that gets it by ssh has to be Linux on x86-64 or ARM. Containers and tabs of the tmux integration are still connected to by this Mac.

## Terminal

- Built on Ghostty's renderer: GPU drawing, true color, ligatures and input methods; tmux, vim, Claude Code and other full-screen programs look right.
- Output is highlighted by content: errors, warnings, successes, permissions, paths, IPs, dates and numbers stand out; text a program colored itself is left alone.
- Triggers: when output matches a regular expression of yours, carTerm highlights it, posts a notification, marks the tab or rings the bell (**Settings → Terminal → Triggers**). A rule can be for all machines, for the ones you choose only, or for all but some. Colours that a program sets itself are left alone, and nothing is matched in full-screen programs such as vim or htop.
- Git: in a repository the file tree marks modified, added and untracked files, and the Files panel has a Git view with the branch, the changes and a history with coloured branch lines; a click shows a diff or a commit in a tab. Stage, commit, switch or create a branch, pull and push from there.
- Some machines can have a theme, font and size of their own — production in a light theme, say. Add a look under “A Different Look for Some Machines” in **Settings → Appearance**, or choose one under “Appearance” in the settings of the machine.
- Each line shows its time and line number on the left; toggle them with ⌃⌘L. Where the shell integration is on, commands and their output stand apart: a faint band on the command’s line (red if it failed) with the time it took and its exit code at the right, and a bracket down to the last line it printed. The line you are typing on is magenta.
- Tabs of this Mac are named after the program that runs in them, or the folder.
- ⌘-click a file path in the output to open it, as a double-click in the Files panel would: first by the apps you set per extension (**Settings → Files & Git → Open Rules by Extension…**); without one, text opens in the terminal editor, pictures, PDFs, audio, video and Office documents in the Mac's default app. `src/main.c:42` in a compiler error, `grep -n` output or a Python traceback goes to that line (terminal editors, VS Code, Xcode). A folder opens in the Files panel, archives and programs are selected there, a URL opens in the browser.
- The same without the mouse: ⌘J puts a letter on every path, URL, commit ID and address on the screen; the letter copies it, ⇧ and the letter opens it; ↑ selects whole lines instead. ⇧⌘C copies the whole output of the last command, also on hosts where nothing is installed.
- Click a command's number to select everything it printed. Scrolled up in a long output, the top line keeps showing which command it belongs to; click it to go there. ⌥⇧⌘↑ goes to the previous failed command. On servers this needs the integration below.
- ⌘-click a `http://localhost:…` address a server printed: carTerm forwards the port and opens the page in your browser.
- Quick Terminal (**Window → Quick Terminal**) slides down from the top of the screen; give it a shortcut in **Settings → Shortcuts** and it opens from any app.
- Closed a tab by mistake? ⇧⌘T within 10 seconds brings it back with its programs still running; later, it opens again in the same place.
- Every terminal has its own search bar (⌘F); pasting several lines asks first, so nothing runs by accident. A scroll bar appears at the right edge while you scroll, and can be dragged.
- Click a word of the command you are typing and the cursor goes there. On servers this needs the integration below.
- Hold ⌘ over a link a program made and the bottom left corner shows where it really leads; when its text names one site and it opens another, carTerm asks first.
- The cursor's shape and blinking, ligatures, the bell's sound and how much history a terminal keeps are in **Settings**.
- Swipe left or right with two fingers on the trackpad to switch tabs.
- Closing a window with programs running in it only puts it in the background: the programs, ssh connections and screens stay, and your phone or another computer's browser can still use them. With no other window open, click carTerm in the Dock and it comes back as it was; it is also under **Window → Still Running**. To end the programs too, hold ⌥ and choose **Close Window** (⌥⇧⌘W).
- Reopening carTerm brings back the windows, tabs and split panes you quit with; remote tabs reconnect on their own.
- Installing an update, or a crash, does not end what runs in your tabs. ssh sessions, an unsaved vim, a build, Claude Code go on, and are back in their tabs with their screen and scrollback when carTerm opens again.
- With programs running, ⌘Q asks. **Keep** lets them go on, and the next time you open carTerm their tabs are back with everything printed in the meantime; **End All** ends them. When every tab is at a prompt, carTerm just quits and leaves nothing behind. Logging out or shutting down ends them, except for sessions kept by a service on a server. While carTerm is not open, a dropped ssh connection is not reconnected and Claude Code has no carTerm tools; phones and browsers cannot connect either, unless you [turn that on](#on-a-phone-or-tablet).
- Dark and light themes follow the system.
- Settings as text files, if you like (**Settings → General**): `~/.config/carterm`, fit for your dotfiles repository. Edits and `git pull` take effect at once, and your comments stay ([reference](settings-file.md)).
- The settings have a page for each kind: General, Appearance, Terminal, Files & Git and Shortcuts, then Machines, Services, Web Access and Agent. If you don't know where something is, type a few letters into the search field at the top left; a click on a result takes you there.
- The interface is in English or Chinese; pick one in **Settings → General**.

![Light theme](images/en/overview-light.png)

## tmux

Attach to a tmux session on the server and each of its windows is a carTerm tab, with the window's panes laid out inside the tab. Scrolling, selecting and searching are the native ones, with no copy-mode. Lose the connection or quit carTerm and the session and its programs stay on the server; reconnect and the tabs come back with their screens and history.

![A tmux session: its windows are tabs, its panes share a tab](images/en/tmux.png)

- Three ways in: **Sessions → tmux Sessions…**; the name of a tmux session under **Settings… → Start** of that machine, after which connecting to it attaches every time; or type `tmux -CC attach` in the terminal, as in iTerm2.
- In a tmux tab, ⌘T opens a new tmux window and ⌘D / ⇧⌘D split off a pane; ⌃⌘ with the arrow keys moves between panes, and the lines between them can be dragged. The Files panel follows the current pane's folder.
- Closing a tab only puts that window away, and its programs keep running; closing the last one detaches and leaves you at the host's shell.
- Sessions attached when you quit carTerm are attached again at the next launch (while restoring windows and tabs is on).
- Tested with tmux 3.3a and 3.8.
- Claude Code in tmux shows its status on the tab as well (waiting for you, finished, error), with tmux 3.9, which had not been released as of December 2026. Both plain tmux and the integration work; what counts is the tmux on the machine the program runs on.

## Split panes

Drag a tab to an edge of the terminal to split that side. Each pane has its own tab bar and tabs can be dragged between panes; ⌘D / ⇧⌘D split right or down, ⌃⌘ with the arrow keys moves between panes, and ⇧⌘↩ gives the current panel the whole window and ⌥⌘↩ shows only the current pane. While the terminal has the whole window, Files, Sessions, History and the other panels open over it: its rows and columns stay as they are, and Esc puts the panel away.

For several projects at once, give each a workspace (Window → New Workspace…): each has its own splits and tabs, and ⌃⌘[ / ⌃⌘] switches between them as a whole, as does the name at the left end of the tab bar. A dot beside the name means that a program in another workspace is waiting for you. The one every window starts with is called default: tabs opened by Claude Code and other agents go there, not among those of your projects.

![Settings on the left, a deploy script on the right](images/en/split.png)

## Command palette and shortcuts

⇧⌘P opens the command palette: one search box for menu commands, open tabs, hosts, quick commands, bookmarks and recent folders; Return runs the selection. Commands you have used before come first.

![The command palette](images/en/palette.png)

Every shortcut can be changed. **Settings → Shortcuts** lists all menu commands and a few terminal actions: select one and record the new keys. If another command already uses them, carTerm asks first. The **Help** menu finds commands by name as well.

![Settings → Shortcuts](images/en/settings-shortcuts.png)

## Files panel

**It follows the terminal.** `cd` in the terminal and the panel moves to the same folder; switch tabs and come back, and the panel is where you left it. Files created or deleted in the terminal show up within about two seconds.

**Right-click menu.** New, rename (F2), delete, permissions; compress, extract and calculate folder sizes right on the server; open a new terminal in any folder.

![The right-click menu](images/en/files-menu.png)

**Find files.** ⇧⌘F searches a whole folder by name, unexpanded subfolders included; click any part of the path to jump there; sort by name, date or size, go back and forward with ⌘[ / ⌘]. Bookmark folders you use often; "Recent" at the bottom of the panel lists the folders you have lately been working in on any host, and a click connects to that host and goes there.

![Searching a folder by name](images/en/files-search.png)

**Look at files.** Select and press Space for Quick Look: images, PDFs and text.

![Quick Look with Space](images/en/quick-look.png)

**Edit files.** Double-click a text file to open it in vim or nano in a new tab, with line numbers, syntax highlighting and mouse support for that edit only (the server's configuration is untouched). Files that belong to root: **Edit with sudo**. Or edit remote files with Mac apps such as VS Code or Typora and have each save uploaded back; per extension, choose what opens by default.

![Open rules by extension](images/en/settings-open-rules.png)

**Move files.** Drag to and from the Finder; ⌘C / ⌘V between two servers or between a server and this Mac; drop a file on a server's terminal, or paste a screenshot there, and it is uploaded first, with its path on the server put on the command line. When the server has rsync, transfers use it: unchanged files are skipped and only the differences are sent; otherwise carTerm uses SFTP. “A connection of its own for transfers” in **Settings → Files & Git** makes downloads faster, though the terminal still slows down while the link is full; it needs a login without a password. A file of 4 MB or more cut off halfway is not sent again from the start: Retry, or the host reconnecting, continues from where it stopped. `rz` and `sz` work in the terminal, and there is a way to transfer through the terminal alone when the server has neither those nor SFTP.

## Bottom panel

**Broadcast**: send a block of commands to the current tab, every tab in the window or every tab everywhere; save the ones you use as quick commands and double-click to send.

![Broadcast](images/en/sender.png)

**History**: the current host's shell history, with a filter; double-click to put a command into the terminal, Return to run it.

![Command history](images/en/history.png)

**Port Forwarding** (⌃⌘5): the ports listening on the server and the forwards you set up, one line each. Type a port and press Return to forward it to this Mac, and Return again to open it in the browser; ⌘C copies the local address and ⌫ in the list stops it. ssh's own notation works too: `8080:db:5432`, `-R 9000:localhost:3000`, `-D 1080`. Forwards use the open connection, so there is no second login, and they come back after a reconnect. Right-click a line to edit it, start it on every connection, or delete it.

The bottom panel also holds transfers and a local shell.

## Status and alerts

- The right end of the tab bar shows the server's CPU and memory, orange above 90%; hover for load, network and disk. Running transfers and port forwards are shown there too.
- A command that ran longer than 30 seconds (adjustable) and finished while you were looking elsewhere posts a system notification saying whether it succeeded and how long it took; click it to go back to that tab.
- A background tab that rings the bell, posts a notification or reports progress gets a mark. Claude Code and other programs that report their status (OSC 7501) show it on their tab: an orange dot while waiting for you, green when finished, red after an error. ⌘U goes to the tab that waits for you, again to the next; ⇧⌘U goes back, including waiting tabs kept on other services that are not yet open in this window. When that tab is out of sight, the right end of the tab bar says which one it is and what it waits for; click it to go there.
- To show an AI something from a terminal, select it and press ⌘L. A small card opens next to it where you can add a comment, or not. ↩ (or ⌘L again) puts the text into the input of the Claude Code (or Codex, and so on) you used last, with the host, directory, command and exit code. It is not sent. With nothing selected, it is the last command's output.
- For several places at once, press ⇧↩ at each to keep it, then ⌘L and ↩ to hand them over together. Lines selected in a `git diff` come with their file and line number.
- After sleep or a lost network, server tabs reconnect on their own, tmux sessions and port forwards included. After other disconnects, one click reconnects.

## Command line, scripts and AI

### The `carterm` command

It works in every tab of carTerm, the same on a Mac, Linux and Windows. It sees and drives the tabs and machines of **all your services**, not only of the one you are at.

```sh
carterm tabs                                  # all tabs: id, what runs, folder, how long it has been silent
carterm open pc -- nvidia-smi -l 2            # a new tab on pc that runs this; prints its id
carterm read 3f2 --last                       # what the last command in that tab printed
carterm send 3f2 'make test' --enter          # type into it
carterm wait 3f2 --timeout 600                # until the command has ended
carterm run pc -- 'df -h | head -3'           # run it on pc; output and exit code are its own
carterm run pc --job train -- ./train.sh      # goes on when you disconnect; the same again waits on
carterm cp pc:~/out/loss.png .                # copy a file; either side may be machine:path
carterm ask "Deploy to production?" Deploy Later   # asks in the Mac's window and on your phone, prints the answer
```

- A tab is the beginning of its id, or part of its name. Without one, it is the tab you are in.
- `carterm help` lists the commands, `carterm help open` all options of one. Completion: put `source <(carterm completion zsh)` into your `.zshrc`; bash, fish and PowerShell have it too.
- A single word after `--` is a line for the shell and may have `|` and `&&` in it. Several words are a program and its arguments, passed on as they are, spaces and quotes included.
- After Ctrl-C has ended the command that `open` was given, the tab goes on with a shell. With `--wait`, `open` waits for its end, closes the tab, and has its exit code.
- For other terminals on a Mac, make a link: `sudo ln -s /Applications/CarTerm.app/Contents/Helpers/bin/carterm /usr/local/bin/carterm`.

**For programs.** Into a pipe it writes one line each, with tabs between the fields and no heading. With `--json`, `tabs`, `hosts`, `read`, `where`, `watch`, `jobs` and `script` have a fixed format; fields may be added, but do not change:

| Command | Fields |
|---|---|
| `tabs` | `id`, `name`, `title`, `service` (which one keeps it), `machine` (where it is), `host` (what it is logged in to; `null` on the service's own machine), `program` and `command` (what runs), `folder`, `at_prompt`, `state` (`working`, `waiting`, `done`, `error`, `attention`, `connecting`, `lost`, `ended`), `message`, `idle` (seconds without output), `full_screen`, `read_only` |
| `hosts` | `here` (this one); `machines`: `name`, `detail` (address), `red`, `connected`, `service` (its own) |
| `watch` | one per line: `event`, `tab`; `finished` also has `command`, `code`, `seconds` |
| `jobs` | `name`, `command`, `state`, `code`, `started` |

Exit codes: 0 done; 1 it did not work; 2 wrong usage; 3 the user said no or did not answer; 4 no such tab, machine or job; 124 the time was over; 255 the connection is lost. `run` and `open --wait` have those of the command.

### Scripts

Written in Lua, they add commands of your own to carTerm, or do something when something happens. Make one in **Settings → Scripts**, on the Mac or on the page. The files are in `~/.config/carterm/scripts/`, so your own editor will do as well.

```lua
local c = require "carterm"

-- One more command in the command palette; Settings → Shortcuts can give it a key
c.command("Start work", function()
  local t = c.open { host = "pc", cwd = "~/proj", run = "claude" }
  t:split { side = "right", run = "nvidia-smi -l 2" }
  c.open { host = "nas", run = "docker logs -f web" }
end)

-- A notification when a command that took more than ten minutes has ended
c.on("finished", function(tab, e)
  if e.seconds > 600 then c.notify(tab.name .. " has ended with " .. e.code) end
end)

-- A look at the disk every hour
c.every(3600, function()
  local r = c.run("nas", "df --output=pcent / | tail -1")
  if tonumber(r.out:match("%d+")) > 90 then c.notify("The disk of nas is nearly full") end
end)
```

- **A new or changed script runs once you have clicked Allow in Settings → Scripts.** What you save in the page's editor is allowed with that. Neither the command line nor an agent can do it for you.
- Scripts are the same on all your services, as the list of machines is. The service that keeps a tab handles its events, so each is answered once; `c.every` runs only where the file was last changed.
- The commands are in the Mac's command palette and in **View → Scripts**; on the page, behind the scroll next to the gear, and on a phone also in **⋯** of an open tab. `carterm script run "Start work"` does the same.
- To run one when certain text appears in the output, pick the command under “Script” in a rule of **Settings → Terminal → Triggers**. The line is the function's second argument.
- Errors name the file and the line. They are under “Output” in the settings, and in `carterm script log -f`.

| What there is | |
|---|---|
| `c.command(name, f)`, `c.on(event, f)`, `c.every(seconds, f)` | a command; an event: `opened`, `closed`, `connected`, `disconnected`, `finished`, `waiting`, `done`, `bell`, `directory`, `started`; by the clock |
| `c.open{host=, cwd=, run=, name=, focus=}`, `c.tabs()`, `c.tab(name)` | open, list and find tabs |
| `t:read()`, `t:send(text, keys)`, `t:wait()`, `t:split{}`, `t:rename()`, `t:select()`, `t:status()`, `t:info()`, `t:close()` | what a tab can do; its fields are those of `carterm tabs --json` |
| `c.run(machine, command, {cwd=, timeout=, job=})`, `c.hosts()`, `c.here()` | run a command; you get `code`, `out`, `err` |
| `c.read(file)`, `c.write(file, text)`, `c.list(folder)`, `c.show(file)` | a file is `machine:path` |
| `c.notify(text, title)`, `c.ask(question, {answers…})`, `c.sleep(seconds)`, `c.log(…)` | tell, ask, wait, write down |

For other languages there are the `carterm` command and the events of `carterm watch --json`.

### For AI tools

Claude Code, Codex, Pi and others that were started in a tab of carTerm can look at your other tabs, run commands and edit files on your machines, and ask you questions.

- **On a Mac:** **Settings → Agent → Connect Agents…** adds it with one click.
- **On Linux and Windows:** for Claude Code, run `claude mcp add -s user carterm -- carterm mcp` once (on Linux, write `~/.local/bin/carterm` if the command is not found); for Pi, `carterm skill --install pi`.

The rules are the same on every machine:

- On a machine tagged red, you are asked before a command runs or a file is written. Its tabs can only be looked at.
- You are asked each time something is to be typed into a tab (Claude Code asks you itself when it goes through MCP). Scripts, and `carterm send` when you type it, do not ask.
- A question appears in the Mac's window and on every open page at once, your phone included; the first answer counts. After two minutes without one, it is a no.

What agents are running is at the right end of the tab bar, and under the list of tabs on the page: click it to see the output, or to stop it.

Select something in a terminal on the page and “Give to Agent” appears below it. Like ⌘L, it puts the text with its machine and folder into the input of the agent that is running. It is not sent.

## On a phone or tablet

See this Mac's tabs in the browser of an iPhone or iPad, and type in them: answer Claude Code, look how far a training run is, or run a few commands on a server while you are away from the desk. The page only shows them and takes what you type. Tabs are kept by a [service](#the-service-who-keeps-your-sessions), so the machine that keeps a tab has to be on. For those kept by this Mac, the Mac has to be awake, with carTerm open unless you turn on a switch; for those given to a server, the Mac may be off. Both are described below.

<img src="images/en/phone.png" width="560" alt="Left: the list of tabs, those waiting for you first. Right: Claude Code waiting for an approval">

**Setting it up**

1. Install [Tailscale](https://tailscale.com/download) on the Mac and on the phone, with the same account. The phone reaches the Mac through your own Tailscale network; nothing is open to the internet.
2. On the Mac, open **Settings → Web Access** and tick “Let phones and browsers connect”. If an option in Tailscale is still off, the “Address” line says which, with a button that takes you there.
3. Scan the code with the phone's camera and open it in the browser. Tap Share, then “Add to Home Screen”, and open that icon from now on: it has no address bar or tab bar.
4. Click “Pair New Device” on the Mac, open the page from the icon and enter the 6 digits, or paste them. The icon and the browser are paired separately.

Remove a device you no longer use on the same page; it is disconnected at once, and with several services it gets in to none of them any more. Tailscale requests a certificate for the Mac's address, so the Mac's name in Tailscale appears in public certificate logs.

**Typing.** The row at the bottom has the keys a phone lacks: Escape, Tab, Control, Shift, arrows, Return. Tap ⌃ and then a letter for a Control combination. Hold the arrows key and drag to one side for that direction; it repeats until you let go. The keyboard button on the right opens a box to write in with the phone's own keyboard: Return begins a new line, so you can write several; the yellow button sends the text with Return, the small icon in the box types it without Return. What could not be sent because the connection dropped goes back into the box. While the tab shows tmux there is one more key, ⏏: it detaches from the tmux session and takes you back to the shell or to the list of agent-deck; what runs in the session goes on.

**An iPad with a keyboard.** Choose a tab and type straight into the terminal. Escape, Tab, the arrows and Ctrl+C go to the program, and input methods work. A hollow cursor means that nothing you type arrives; tap the terminal. If the keyboard has no Escape, press ⌃[. In the box at the bottom, Return sends and Shift+Return begins a new line.

**Viewing.** Looking from the phone changes nothing on the Mac: not the window's size, where it is scrolled to, or its current tab. Long lines are folded to the width of the phone or tablet; set the text size under **⋯**, or switch to the layout of the Mac there. Programs that set their screen by rows and columns, such as vim, htop and the list of agent-deck, are not folded but shown as on the Mac: enlarge them with two fingers and move about with one; only what this device shows changes. On an iPad the button at the top left puts the list of tabs away, so that the terminal has the whole screen; held upright, the list stays away until you ask for it, and goes when you have chosen a tab. While you read further up, the view stays still; back at the bottom, it shows the latest. Earlier lines come by themselves, up to 50,000; in tmux, back to the first line that tmux keeps (2,000 lines unless its `history-limit` says otherwise). Tap a web address to open it on the phone, hold it to copy it. The thumbnails in a conversation with Claude Code are shown too; tap one, or the underlined path of a picture, to see it large and spread two fingers to zoom, on servers as well.

**Claude Code and Pi.** Claude Code and Pi on this Mac or on a server, in tmux and agent-deck too, are set anew for the width of the device, as one page that goes back to the beginning of the conversation: your words and the replies in full, one line for each tool call. When Claude Code asks for an approval or a choice, tap the answer.

**Files.** Tap “Files” at the top of the list to see the directory of the current tab; when the tab moves to another directory, so does the list. It shows this Mac and connected servers: tap the host's name to choose another, or to show hidden files. Paths in a terminal or in a conversation with Claude Code open with a tap, `src/main.py:42` at line 42. Text has line numbers, Markdown is typeset (or shown as its source), pictures enlarge with two fingers, and a PDF is shown page by page. A very large log starts at its beginning; **⋯** takes you to the end, where new lines keep appearing.

Tap the pencil to change a file, and “Save” to write it back where it is, on the Mac or the server; nothing is kept on the phone. What you have not saved is kept on the Mac: after the screen was locked, the connection dropped or the system closed the page, open the file again and go on. Such files are also listed at the top. If the file has been changed elsewhere since you opened it, you are asked before it is overwritten. Files over 512 KB, files that are not UTF-8 and files on hosts tagged red can only be viewed.

**Git.** Tap “Git” at the top of the list for the branch, the changes and the history of the repository that the current directory is in. Tap a file for its diff, a commit to unfold it in place; **+** and **−** beside a file stage and unstage it, and holding it (a right click on a computer) also offers to discard its changes. Write a message and tap **Commit**; tap the branch to switch or make a new one; ↓ and ↑ beside it pull and push, in a tab. It is the git of that machine, with its own settings. On hosts tagged red you can only look.

**Ports.** Web pages that run on that machine can be seen here too, such as the development server that Claude Code has just started, or Jupyter. Tap “Ports” at the top of the list and then **Open**: it opens in a new tab of the browser, just as it would on that machine, and still reloads when the code changes. `localhost:5173` in a terminal, a conversation or a document opens with a tap. For one that is not listed, type its port, or `host:port`, in the box above. Only paired devices can see it, and it stays open until you tap **Stop**. Databases, sshd and others that are no web pages are only listed, and so is everything on hosts tagged red.

When carTerm was opened from the home screen, iOS shows the page in a window over carTerm; × at the top left takes you back. The button at the bottom right moves it to Safari, which has to be paired itself once. Programs that only speak HTTPS cannot be opened. A page that is written to call `localhost:8000` itself needs the proxy of its development server.

**Opening tabs here.** **+** at the top right of the list opens a local tab, and a tap on a host connects to it. Programs in these tabs run at the size of this device, so full-screen programs such as vim and htop fill it exactly; swiping scrolls in them and a tap is a click. They take no room in the Mac's windows. Back at the Mac, choose one under **Window → Still Running** to go on with it in the current window.

**Managing tabs.** Pull a tab up or down by the three lines at its left end to change the order, on this device only. Hold a tab for a menu: rename, duplicate (another tab on the same host in the same directory), reconnect, detach from the tmux session, close. In an open tab the same is under **⋯**, with **Settings…**. Closed the wrong one? For ten seconds **Reopen** at the bottom brings it back with the program in it.

**Settings.** The gear at the right end of the top row of the list opens the settings, with the same pages as on the Mac and a search at the top. The theme and the text size under **Appearance** are each device's own: by default the theme follows the light and dark mode of the device, and changing it here changes this device only; a theme chosen for a single machine is kept on this device as well. **Machines** and **Services** list each one; tap it to change it. **Web Access** has the paired devices and pairs another one. Tap **+** and choose **Add a Machine…**: only the address is needed, as in `user@host:port`. Hold a machine (on a computer, right-click it) for its menu: connect, files, who keeps its tabs, color tag, settings, delete. Wherever you change a machine, it changes everywhere. If the page was opened from this Mac's address, carTerm has to be open for this; machines tagged red can only be changed on the Mac. When you connect to a machine that asks for a password, the page asks once whether to do without it from then on; **Yes** adds the service's public key there.

**While carTerm is closed.** Off by default; turn on “Also reachable while carTerm is closed” in **Settings → Web Access**. When you then quit carTerm on the Mac, the programs in its tabs go on and phones, tablets and browsers stay connected: watch Claude Code, answer it, open tabs, connect to hosts, rename and close tabs as usual. When you open carTerm again, tabs opened, renamed or closed on a device are so on the Mac too. After a restart of the Mac, it can be reached about half a minute after you log in; carTerm need not be opened first. When you turn it on, macOS tells you once that a background item was added; turning it off removes the item (do so before you delete carTerm). A few things need carTerm open: passwords kept in the keychain (type them on the page instead), tabs of the tmux integration, triggers, and pairing a new device.

**With several services.** Every service gives out the page, and the phone connects to each of them: the tabs of all are in one list, the top row has the marks of the services, and the mark before a tab is that of the service that keeps it. Pair once and every service knows the device; the address and the icon on the Home Screen stay as they are. While the Mac is off the icon still opens, and shows the tabs kept by the other services, with their files, Git and ports.

The server needs Tailscale with the same account, and `sudo tailscale set --operator=$USER` run there once, which allows your user to serve web pages. If something is still missing, click the mark of that service on the Mac; its popover says what. After a restart of the server, the page starts by itself.

**Adding and removing services on the page.** Services can be linked without a Mac. Tap **Add a Machine or Service…**, the last row of the list, and choose **Add a Service…**. (Tapping the name of the service in the top row lists every service, with the same entry at the end.) Pick a computer under “Found in Tailscale” or enter its address, type the six digits that “Pair a new device” shows on that computer, and tap **Continue**. carTerm has to be installed on that computer, and the address is the one it has in Tailscale (`https://….ts.net`). Tap a service in the list to **Move Tabs…** or **Remove Service…**, with the same sheet as on the Mac; one that is offline can be removed too. The service that the page itself comes from is removed on the page of another service, or on the Mac.

When a service is offline, the top row says which one, and the tabs it keeps move down and turn grey; they reattach by themselves when it is back. If you would rather not wait, tap the button next to a tab and a service that is online takes it: **Take over** where the program is still running, **Open again** where it has to log in again. Hold a tab (right-click on a computer) for **Move to**, which gives it to another service at any time.

“Machines” in the lower part of the list is the same list as on the Mac; tap one to connect. The services are in it as well: tapping one opens a terminal of its own, and a grey one marked “Offline” is shut down, asleep or out of reach. A new tab is opened and kept by the service that this page came from, or by one that is online while that one is not; machines missing from the list are those it cannot reach. You can also tap a machine that it has no key for, and type the password in the terminal. A server's name appears in public certificate logs, as the Mac's does. PDF files from a service on a server can be read in full in a computer's browser; phones and tablets show the first page only, unless that server has `poppler-utils` (`sudo apt install poppler-utils`). HEIC pictures need Safari.

- Machines tagged red can only be viewed from the phone.
- While a phone is connected, the Mac does not go to sleep from being idle. To reach it after a long while too, turn on “Keep this Mac from going to sleep while it is plugged in” on the same page. A Mac with its lid closed cannot be reached.
- Tabs of the tmux integration show the current pane.
- In tabs opened on the Mac, swiping does not turn pages in full-screen programs such as vim and less; use the arrows key.
- Hosts whose startup command is `tmux -CC` still open in a window on the Mac.
- If access rules in Tailscale only allow port 443, allow the ports that you open under “Ports” as well.

## On another computer

Open the same address in a browser on Windows, Linux or another Mac for a complete terminal window, with tabs, splits, search, line numbers and the time each command took. The programs still run where they were; the other computer only needs Tailscale.

![Installed as an app: the tabs share one row with the window's buttons, two terminals side by side](images/en/desktop-web.png)

**Installing it.** Turn on Web Access as above. On the other computer, open the address from that page in Chrome or Edge, click “Install” at the right of the address bar, and open the app from now on; it is paired once. The first time, click the “︿” in its title bar: the tabs then share one row with the window's buttons. It works in an ordinary browser window too, except that the browser keeps a few keys such as Ctrl+W and Ctrl+T for itself.

**Tabs.** It opens with a terminal to type in, and next time with the tabs it had. The first time, the list at the left is open until you choose a tab in it; after that the button at the top left shows it, and a click on a tab opens it where you are. The gear at the top right is the settings; while the list is open it is at the top of the list. **+** starts a new terminal on the Mac, and a click on a host connects to it. Tabs marked “Mac” are in the Mac's own windows: **✕** only removes them from this one, and they go on there. **✕** closes the others; for ten seconds **Reopen** brings one back with the program in it. Right-click a tab to rename, duplicate or reconnect it, detach from its tmux session, set the text size, or show line numbers and times.

**Files.** Click the button at the top left and choose “Files”: the files in the directory of the current tab are then listed in a column of their own, beside the terminal. An open file is a tab and can stand next to a terminal. Just type to change it; Ctrl+S (⌘S on a Mac) saves, and a dot on the tab means that it is not saved yet. “Git” and “Ports” are at the top of the list too, and take the same column. Everything else is as described for the phone.

**Splits.** Pull a tab to one side of a terminal; that half lights up, and letting go splits it there. Let go in the middle of another terminal to move the tab there. Drag the line between two areas, or double-click it for equal halves. This computer remembers how its window is divided and which tabs are where; nothing changes on the Mac.

| Keys | |
|---|---|
| Ctrl+Shift+D, Ctrl+Shift+E | Split to the right, below |
| Ctrl+Shift+arrows | Go to the neighbouring area |
| Ctrl+Shift+F | Search; Return for the next, Shift+Return for the previous, Escape to close |
| Ctrl+Shift+B | List of tabs |
| Ctrl+Shift+1…9 | That tab |
| Ctrl+Tab, Ctrl+Shift+Tab | Next, previous tab (installed as an app) |
| Ctrl+Shift+T, Ctrl+Shift+W | New tab, close tab (installed as an app) |

Ctrl+C copies when text is selected and interrupts the program otherwise; Ctrl+V pastes, and asks first when several lines would run at once.

## On Linux, without a Mac

carTerm does not need a Mac: install it on a Linux machine that is always on. That machine is then the service and provides the web page, and phones, tablets and the browser of any computer show the same tabs. A Mac can [join it](#the-service-who-keeps-your-sessions) later.

```sh
curl -fsSL https://github.com/LiLinos/carTerm/releases/latest/download/install.sh | sh
```

It needs no administrator rights, downloads about 5 MB and runs on x86-64 and ARM. When it is done, the terminal shows the address, a QR code and 6 digits: open the address in a browser and enter the digits.

**Where to open it.** On that machine itself, open `http://localhost:7788` (if the port is taken it uses another one; the terminal shows which). Other devices reach it through Tailscale: use the same account on that machine and on your devices, and run `sudo tailscale set --operator=$USER` there once. From a computer without Tailscale, forward the port with `ssh -L 7788:localhost:7788 that-machine` and open `http://localhost:7788`.

**Adding machines.** Hosts in the `~/.ssh/config` of that machine are in the list already. Add others on the page with **Add a Machine…**, as described [above](#on-a-phone-or-tablet).

| Command | |
|---|---|
| `carterm` | Addresses, number of sessions, paired devices |
| `carterm pair` | Pairs a new device; the digits are good for 5 minutes |
| `carterm update` | Updates; what is running goes on |
| `carterm remove` | Stops it and takes it away; the machines and settings in `~/.config/carterm` stay |

`carterm` is in `~/.local/bin`. If the shell does not find it, write `~/.local/bin/carterm`.

- It starts with the computer, by a systemd service of your own user, or by a line in your crontab where there is none. Programs that were running before a restart do not come back.
- `carterm update` checks the signature and needs OpenSSH 8.1 or newer for it. On an older system, run the command above again; it does the same.
- The machines and settings are two text files that you can edit; see [Settings files](settings-file.md).
- To let Claude Code, Pi and others use carTerm, see [Command line, scripts and AI](#command-line-scripts-and-ai).
- Bringing a port such as a database's to your own computer takes the Mac's window; for web pages, use “Ports” at the top of the list.
- To link several machines with carTerm into one list, choose **Add a Machine or Service…** on the page, or do it from a Mac; see [The service](#the-service-who-keeps-your-sessions).

## On Windows

For 64-bit Windows 10 (1809 or later) and Windows 11. In PowerShell:

```powershell
irm https://github.com/LiLinos/carTerm/releases/latest/download/install.ps1 | iex
```

It needs no administrator rights and downloads about 12 MB. When it is done, the window opens and is paired already; from then on, open **carTerm** from the Start menu. The window is Chrome's; without Chrome it opens in your default browser. For tabs that share one row with the window's buttons, open `http://localhost:7788` in Chrome, click “Install” at the right of the address bar, and open that one from now on.

- Tabs have PowerShell. For cmd, Git Bash or WSL, right-click this computer in the list of machines, choose **Settings… → Startup**, and press **Choose** next to the command.
- The hosts of your `.ssh\config` are in the list already. You log in to a machine once; its tabs, files and ports share that connection. Keys in ssh-agent and 1Password work too.
- It runs in the background once you have logged in to Windows, so that phones can connect at any time. To stop that, turn it off in **Task Manager → Startup apps**; phones can then connect only after you have opened carTerm once.
- Phones and other computers come in through Tailscale, installed on Windows. While the computer sleeps, it cannot be reached; logging out or restarting Windows ends the programs that are running.
- The Git view, and commands run on this computer by `carterm run` or by agents, need [Git for Windows](https://git-scm.com/downloads/win).
- PowerShell does not report where a command begins and ends, so `finished` in scripts and in `carterm watch` stays silent there.
- If you have a Mac too, it can [join this computer](#the-service-who-keeps-your-sessions) without an ssh server on Windows.
- The rest is as [on Linux](#on-linux-without-a-mac); use the `carterm` command in a new PowerShell window. To take carTerm away, run `carterm remove` or uninstall it in **Settings → Apps → Installed apps**; the machines and settings in `.config\carterm` of your user folder stay.

**If it is in WSL2** (installed by 0.18), it goes on working, and the command above updates that one. To change to the one described here, run `carterm remove` in WSL first, then the command above.

## Server integration (optional)

By default carTerm writes nothing to your servers. For instant directory following, jumping between commands, commands set apart from their output, and the last command's exit code and duration, turn it on in **Sessions → Server Integration…**: carTerm adds a small piece of shell configuration on the server, backs up what it changes, and can remove it all with one click.
