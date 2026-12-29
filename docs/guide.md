# carTerm guide

**English** | [简体中文](guide.zh-CN.md) | [Back to the README](../README.md)

Each panel has a shortcut: Files ⌃⌘E, Sessions ⌃⌘S, the bottom panel ⌃⌘B; ⇧⌘↩ leaves only the terminal. The same buttons are in the top left and top right corners of the window. The layout is remembered.

## Connecting

- Use the hosts in `~/.ssh/config` as they are, create connections in carTerm (host, user, port, key, jump hosts), or type `user@host:port` into the session list's search box and press Return for a one-off connection.
- Public keys, passwords, ssh-agent, ProxyJump and Tailscale SSH all work.
- Passwords can be saved ahead of time in this Mac's keychain: in the connection itself, or in **Session Settings…** for hosts from `~/.ssh/config`. They are then filled in when you connect, reconnect or pass through a jump host. A key is safer still: after a login with a password, **Sessions → Log In Without a Password…** adds this Mac's key to the server, since other programs that you run can ask the keychain for a password too.
- When one machine has several addresses (local network, Tailscale, a domain), list the others under “Alternate addresses” in **Session Settings…**, separated by spaces, each with a port if needed: they are tried in turn when the main one does not answer, and the host key is checked under the main one. “Remote LANG” there is the language told to the server at login; a server that sets a default of its own (`/etc/default/locale` on Debian, for example) wins.
- `user@host` typed into the command palette connects too. carTerm can also open the `ssh://` links of web pages (**Settings → General**); it asks before connecting.
- Servers you can't reach directly can be reached through jump hosts or an HTTP / SOCKS proxy, or a proxy command such as Cloudflare Access; proxies and jump hosts work together, and a jump host can be a connection saved in carTerm.
- Docker containers on this Mac (OrbStack, Docker Desktop, colima) are in the list too: double-click to get in; stopped containers are started for you.
- Tabs can also be local terminals, and the Files panel then browses this Mac. Right-click a folder in the Finder and choose **Services → Open in carTerm**, or drop it on the Dock icon, for a tab in that folder.
- Tag hosts with a color, for example production in red: tabs take the color, so it is harder to mistake one machine for another. Every host also has its own mark, a shape and a color, the same on its tabs and in the list of sessions.
- The tab bar's "+" opens a new tab at the end; right-click it to choose this Mac, a host or a container. Double-click the current tab to rename it (in a tmux session this renames the tmux window too); right-click a tab to duplicate it or close the others.

![Right-click "+" to choose where the new tab opens](images/en/new-tab-menu.png)

### Programs that go on when the connection drops

A training run, a build or Claude Code on a server usually needs tmux to survive a dropped connection or a closed lid. carTerm can take care of that itself: right-click the host, choose **Session Settings…** and tick “Keep programs running when the connection drops”. It is off by default.

- In tabs you open on that server from then on, programs go on when the network drops, the Mac sleeps or you quit carTerm. When it is connected again, the same tabs come back with their screen, their scrollback and everything printed in the meantime.
- Closing a tab or typing `exit` ends its programs as usual.
- The first time, carTerm asks and then puts a program of about 6 MB into `~/.carterm/` on the server; no administrator rights are needed. When you switch this off, you can have it deleted too. It is updated along with carTerm, without interrupting what is running.
- A terminal is shown in one place at a time. If you open it on another Mac, this one says that it is used elsewhere; Reconnect takes it back.
- To see what is still running there, right-click the host and look under **Still Running on the Server**.
- Programs do not come back after the server restarts. It works on Linux with x86-64 or ARM; not yet in containers, on servers that are Macs, or in tabs of the tmux integration.

## Terminal

- Built on Ghostty's renderer: GPU drawing, true color, ligatures and input methods; tmux, vim, Claude Code and other full-screen programs look right.
- Output is highlighted by content: errors, warnings, successes, permissions, paths, IPs, dates and numbers stand out; text a program colored itself is left alone.
- Triggers: when output matches a regular expression of yours, carTerm highlights it, posts a notification, marks the tab or rings the bell (**Settings → Profiles → Triggers…**). Colours that a program sets itself are left alone, and nothing is matched in full-screen programs such as vim or htop.
- Git: in a repository the file tree marks modified, added and untracked files, and the Files panel has a Git view with the branch, the changes and a history with coloured branch lines; a click shows a diff or a commit in a tab. Stage, commit, switch or create a branch, pull and push from there.
- Profiles: a theme, font and size of their own, and their own triggers, for the hosts you assign — production in a light theme, say (**Settings → Profiles**).
- Each line shows its time and line number on the left; toggle them with ⌃⌘L. Where the shell integration is on, commands and their output stand apart: a faint band on the command’s line (red if it failed) with the time it took and its exit code at the right, and a bracket down to the last line it printed. The line you are typing on is magenta.
- Tabs of this Mac are named after the program that runs in them, or the folder.
- ⌘-click a file path in the output to open it, as a double-click in the Files panel would: first by the apps you set per extension (**Settings → Files → Open Rules by Extension…**); without one, text opens in the terminal editor, pictures, PDFs, audio, video and Office documents in the Mac's default app. `src/main.c:42` in a compiler error, `grep -n` output or a Python traceback goes to that line (terminal editors, VS Code, Xcode). A folder opens in the Files panel, archives and programs are selected there, a URL opens in the browser.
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
- Closing a window with programs running in it only puts it in the background: the programs, ssh connections and screens stay, and your phone or another computer's browser can still use them. With no other window open, click carTerm in the Dock and it comes back as it was; it is also under **Window → Background Windows**. To end the programs too, hold ⌥ and choose **Close Window** (⌥⇧⌘W).
- Reopening carTerm brings back the windows, tabs and split panes you quit with; remote tabs reconnect on their own.
- Installing an update, or a crash, does not end what runs in your tabs. ssh sessions, an unsaved vim, a build, Claude Code go on, and are back in their tabs with their screen and scrollback when carTerm opens again. Quitting with ⌘Q still ends them.
- To keep them after ⌘Q as well, turn on **Settings ▸ General ▸ Quitting can leave running programs in the background**. With programs running, ⌘Q then asks; choose Leave Running and they go on. The next time you open carTerm, their tabs are back with everything printed in the meantime, each line with the time it was printed. When every tab is at a prompt, carTerm just quits and leaves nothing behind. Logging out or shutting down ends them. While carTerm is not open, a dropped ssh connection is not reconnected and Claude Code has no carTerm tools; phones and browsers cannot connect either, unless you [turn that on](#on-a-phone-or-tablet).
- Dark and light themes follow the system.
- Settings as text files, if you like (**Settings → General**): `~/.config/carterm`, fit for your dotfiles repository. Edits and `git pull` take effect at once, and your comments stay ([reference](settings-file.md)).
- The interface is in English or Chinese; pick one in **Settings → General**.

![Light theme](images/en/overview-light.png)

## tmux

Attach to a tmux session on the server and each of its windows is a carTerm tab, with the window's panes laid out inside the tab. Scrolling, selecting and searching are the native ones, with no copy-mode. Lose the connection or quit carTerm and the session and its programs stay on the server; reconnect and the tabs come back with their screens and history.

![A tmux session: its windows are tabs, its panes share a tab](images/en/tmux.png)

- Three ways in: **Sessions → tmux Sessions…**; the "Connect through tmux integration" checkbox in **Session Settings…**, after which connecting to that host attaches every time; or type `tmux -CC attach` in the terminal, as in iTerm2.
- In a tmux tab, ⌘T opens a new tmux window and ⌘D / ⇧⌘D split off a pane; ⌃⌘ with the arrow keys moves between panes, and the lines between them can be dragged. The Files panel follows the current pane's folder.
- Closing a tab only puts that window away, and its programs keep running; closing the last one detaches and leaves you at the host's shell.
- Sessions attached when you quit carTerm are attached again at the next launch (while restoring windows and tabs is on).
- Tested with tmux 3.3a and 3.8.
- Claude Code in tmux shows its status on the tab as well (waiting for you, finished, error), with tmux 3.9, which had not been released as of December 2026. Both plain tmux and the integration work; what counts is the tmux on the machine the program runs on.

## Split panes

Drag a tab to an edge of the terminal to split that side. Each pane has its own tab bar and tabs can be dragged between panes; ⌘D / ⇧⌘D split right or down, ⌃⌘ with the arrow keys moves between panes, and ⇧⌘↩ gives the current panel the whole window and ⌥⌘↩ shows only the current pane. While the terminal has the whole window, Files, Sessions, History and the other panels open over it: its rows and columns stay as they are, and Esc puts the panel away.

For several projects at once, give each a workspace (Window → New Workspace…): each has its own splits and tabs, and ⌃⌘[ / ⌃⌘] switches between them as a whole, as does the name at the left end of the tab bar. A dot beside the name means that a program in another workspace is waiting for you.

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

**Move files.** Drag to and from the Finder; ⌘C / ⌘V between two servers or between a server and this Mac; drop a file on a server's terminal, or paste a screenshot there, and it is uploaded first, with its path on the server put on the command line. When the server has rsync, transfers use it: unchanged files are skipped and only the differences are sent; otherwise carTerm uses SFTP. “A connection of its own for transfers” in **Settings → Files** makes downloads faster, though the terminal still slows down while the link is full; it needs a login without a password. A file of 4 MB or more cut off halfway is not sent again from the start: Retry, or the host reconnecting, continues from where it stopped. `rz` and `sz` work in the terminal, and there is a way to transfer through the terminal alone when the server has neither those nor SFTP.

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
- A background tab that rings the bell, posts a notification or reports progress gets a mark. Claude Code and other programs that report their status (OSC 7501) show it on their tab: an orange dot while waiting for you, green when finished, red after an error. ⌘U goes to the tab that waits for you, again to the next; ⇧⌘U goes back. When that tab is out of sight, the right end of the tab bar says which one it is and what it waits for; click it to go there.
- To show an AI something from a terminal, select it and press ⌘L. A small card opens next to it where you can add a comment, or not. ↩ (or ⌘L again) puts the text into the input of the Claude Code (or Codex, and so on) you used last, with the host, directory, command and exit code. It is not sent. With nothing selected, it is the last command's output.
- For several places at once, press ⇧↩ at each to keep it, then ⌘L and ↩ to hand them over together. Lines selected in a `git diff` come with their file and line number.
- After sleep or a lost network, server tabs reconnect on their own, tmux sessions and port forwards included. After other disconnects, one click reconnects.

## On a phone or tablet

See this Mac's tabs in the browser of an iPhone or iPad, and type in them: answer Claude Code, look how far a training run is, or run a few commands on a server while you are away from the desk. The programs stay on the Mac and the page only shows them and takes what you type, so the Mac has to be awake, with carTerm open unless you turn on a switch. Linux servers can also be reached directly, without the Mac. Both are described below.

<img src="images/en/phone.png" width="560" alt="Left: the list of tabs, those waiting for you first. Right: Claude Code waiting for an approval">

**Setting it up**

1. Install [Tailscale](https://tailscale.com/download) on the Mac and on the phone, with the same account. The phone reaches the Mac through your own Tailscale network; nothing is open to the internet.
2. On the Mac, open **Settings → Web Access** and tick “Let phones and browsers connect”. If an option in Tailscale is still off, the “Address” line says which, with a button that takes you there.
3. Scan the code with the phone's camera and open it in the browser. Tap Share, then “Add to Home Screen”, and open that icon from now on: it has no address bar or tab bar.
4. Click “Pair New Device” on the Mac, open the page from the icon and enter the 6 digits. The icon and the browser are paired separately.

Remove a device you no longer use on the same page; it is disconnected at once. Tailscale requests a certificate for the Mac's address, so the Mac's name in Tailscale appears in public certificate logs.

**Typing.** The row at the bottom has the keys a phone lacks: Escape, Tab, Control, Shift, arrows, Return. Tap ⌃ and then a letter for a Control combination. Hold the arrows key and drag to one side for that direction; it repeats until you let go. The keyboard button on the right opens a box to write in with the phone's own keyboard: Return begins a new line, so you can write several; the yellow button sends the text with Return, the small icon in the box types it without Return. What could not be sent because the connection dropped goes back into the box. While the tab shows tmux there is one more key, ⏏: it detaches from the tmux session and takes you back to the shell or to the list of agent-deck; what runs in the session goes on.

**An iPad with a keyboard.** Choose a tab and type straight into the terminal. Escape, Tab, the arrows and Ctrl+C go to the program, and input methods work. A hollow cursor means that nothing you type arrives; tap the terminal. If the keyboard has no Escape, press ⌃[. In the box at the bottom, Return sends and Shift+Return begins a new line.

**Viewing.** Looking from the phone changes nothing on the Mac: not the window's size, where it is scrolled to, or its current tab. Long lines are folded to the width of the phone or tablet; set the text size under **⋯**, or switch to the layout of the Mac there. Programs that set their screen by rows and columns, such as vim, htop and the list of agent-deck, are not folded but shown as on the Mac: enlarge them with two fingers and move about with one; only what this device shows changes. On an iPad the button at the top left puts the list of tabs away, so that the terminal has the whole screen; held upright, the list stays away until you ask for it, and goes when you have chosen a tab. While you read further up, the view stays still; back at the bottom, it shows the latest. Earlier lines come by themselves, up to 50,000; in tmux, back to the first line that tmux keeps (2,000 lines unless its `history-limit` says otherwise). Tap a web address to open it on the phone, hold it to copy it. The thumbnails in a conversation with Claude Code are shown too; tap one, or the underlined path of a picture, to see it large and spread two fingers to zoom, on servers as well.

**Claude Code.** Claude Code on this Mac or on a server, in tmux and agent-deck too, is set anew for the width of the device, as one page that goes back to the beginning of the conversation: your words and Claude's replies in full, one line for each tool call. When it asks for an approval or a choice, tap the answer.

**Files.** Tap “Files” at the top of the list to see the directory of the current tab; when the tab moves to another directory, so does the list. It shows this Mac and connected servers: tap the host's name to choose another, or to show hidden files. Paths in a terminal or in a conversation with Claude Code open with a tap, `src/main.py:42` at line 42. Text has line numbers, Markdown is typeset (or shown as its source), pictures enlarge with two fingers, and a PDF is shown page by page. A very large log starts at its beginning; **⋯** takes you to the end, where new lines keep appearing.

Tap the pencil to change a file, and “Save” to write it back where it is, on the Mac or the server; nothing is kept on the phone. What you have not saved is kept on the Mac: after the screen was locked, the connection dropped or the system closed the page, open the file again and go on. Such files are also listed at the top. If the file has been changed elsewhere since you opened it, you are asked before it is overwritten. Files over 512 KB, files that are not UTF-8 and files on hosts tagged red can only be viewed.

**Opening tabs here.** **+** at the top right of the list opens a local tab, and a tap on a host connects to it. These tabs are listed under “Opened on a device”, and their programs run at the size of this device, so full-screen programs such as vim and htop fill it exactly; swiping scrolls in them and a tap is a click. They take no room in the Mac's windows. Back at the Mac, choose one under **Window → Tabs Opened on Devices** to go on with it in the current window.

**Managing tabs.** Pull a tab up or down by the three lines at its left end to change the order, on this device only. Hold a tab for a menu: rename, duplicate (another tab on the same host in the same directory), reconnect, detach from the tmux session, close. In an open tab the same is under **⋯**.

**While carTerm is closed.** Off by default; turn on “Also reachable while carTerm is closed” in **Settings → Web Access**. When you then quit carTerm on the Mac, the programs in its tabs go on and phones, tablets and browsers stay connected: watch Claude Code, answer it, open tabs, connect to hosts, rename and close tabs as usual. When you open carTerm again, tabs opened, renamed or closed on a device are so on the Mac too. After a restart of the Mac, it can be reached about half a minute after you log in; carTerm need not be opened first. The switch also turns on “Quitting can leave running programs in the background”, and macOS tells you once that a background item was added; turning it off removes the item (do so before you delete carTerm). A few things need carTerm open: passwords kept in the keychain (type them on the page instead), tabs of the tmux integration, triggers, and pairing a new device.

**Connecting to a server directly.** Normally everything on the phone goes through the Mac. To let it reach a Linux server by itself, also while the Mac is off:

1. Install Tailscale on that server with the same account, and run `sudo tailscale set --operator=$USER` there once, which allows your user to serve web pages.
2. On the Mac, right-click the host, choose **Session Settings…** and tick “Let phones and browsers connect to this server directly”. It is off by default. If something is still missing, carTerm says what.
3. On the phone, tablet or other computer, tap the name of the machine at the top left and choose the server.

Paired devices need no second pairing and use the same icon; the page opens on the machine you chose last. Each machine has its own tabs and files. Tabs opened on the server do not appear on the Mac by themselves: right-click the host there and look under **Still Running on the Server** to go on with one. When you remove a device on the Mac, the server stops letting it in as soon as the Mac connects to that server again.

So that it starts again after the server restarts, carTerm adds one line to your crontab there. It is shown to you before you turn the switch on and removed when you turn it off. As with the Mac, the server's name appears in public certificate logs. Servers without Tailscale are reached through the Mac as before. PDF files and HEIC pictures on the server cannot be shown this way, only through the Mac.

- Hosts tagged red can only be viewed from the phone, and not be connected to directly.
- While a phone is connected, the Mac does not go to sleep from being idle. To reach it after a long while too, turn on “Keep this Mac from going to sleep while it is plugged in” on the same page. A Mac with its lid closed cannot be reached.
- Tabs of the tmux integration show the current pane.
- In tabs opened on the Mac, swiping does not turn pages in full-screen programs such as vim and less; use the arrows key.
- Hosts whose startup command is `tmux -CC` still open in a window on the Mac.

## On another computer

Open the same address in a browser on Windows, Linux or another Mac for a complete terminal window, with tabs, splits, search, line numbers and the time each command took. The programs still run on this Mac; the other computer only needs Tailscale.

![Installed as an app: the tabs share one row with the window's buttons, two terminals side by side](images/en/desktop-web.png)

**Installing it.** Turn on Web Access as above. On the other computer, open the address from that page in Chrome or Edge, click “Install” at the right of the address bar, and open the app from now on; it is paired once. The first time, click the “︿” in its title bar: the tabs then share one row with the window's buttons. It works in an ordinary browser window too, except that the browser keeps a few keys such as Ctrl+W and Ctrl+T for itself.

**Tabs.** The button at the top left shows the list; click a tab to open it where you are. **+** starts a new terminal on the Mac, and a click on a host connects to it. Tabs marked “Mac” are in the Mac's own windows: **✕** only takes them out of this one, and they go on there. **✕** closes the others, and asks first if a program is running. Right-click a tab to rename, duplicate or reconnect it, detach from its tmux session, set the text size, or show line numbers and times.

**Files.** Click the button at the top left and choose “Files”: the files in the directory of the current tab are then listed in a column of their own, beside the terminal. An open file is a tab and can stand next to a terminal. Just type to change it; Ctrl+S (⌘S on a Mac) saves, and a dot on the tab means that it is not saved yet. Everything else is as described for the phone.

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

Ctrl+C copies when text is selected and interrupts the program otherwise; Ctrl+V pastes.

## Server integration (optional)

By default carTerm writes nothing to your servers. For instant directory following, jumping between commands, commands set apart from their output, and the last command's exit code and duration, turn it on in **Sessions → Server Integration…**: carTerm adds a small piece of shell configuration on the server, backs up what it changes, and can remove it all with one click.
