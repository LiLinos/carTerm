# 设置文件 · Settings files

**设置 → 通用 → 设置文件** 打开后，carTerm 的设置保存在两个文本文件里，可以放进 git，换台 Mac 直接用。
Turn on **Settings → General → Settings files** and carTerm keeps its settings in two text files, for a git repository and your other Macs.

| 文件 File | 内容 What is in it |
|---|---|
| `~/.config/carterm/settings.json` | 外观、终端、快捷键、触发器、某些机器的外观、快捷命令 · looks, terminal, shortcuts, triggers, looks for some machines, quick commands |
| `~/.config/carterm/hosts.json` | 连接、每台主机的设置和收藏 · connections, settings and bookmarks of each host |

分成两个，是因为 dotfiles 仓库常常是公开的：`hosts.json` 里有主机地址和用户名，可以不放进去。密码不在这里：存下的密码在这台 Mac 的登录钥匙串里。
Two files, because dotfiles are often public: `hosts.json` has addresses and user names and can stay out. Passwords are not in them: the ones you keep are in this Mac's login keychain.

- **两边改都立刻生效。** 在设置窗口里改一项，文件里只动那一行，你写的注释和顺序都保留；直接改文件、`git pull`，carTerm 马上跟着变。
  **Either side can change them.** A change in the settings window touches only its line and keeps your comments and order; an edit or a `git pull` takes effect at once.
- **只写和默认不同的。** 没写的就是默认值。
  **Only what differs from the default is written.**
- **换台 Mac**：把文件（或指向它们的符号链接）放好再打开 carTerm，它会自己用上。那台 Mac 原来有的连接、快捷命令不会丢，会一起写进文件；同一项两边都有时以文件为准。
  **On another Mac**: put the files there (or links to them) and open carTerm; it finds them. Connections and quick commands that Mac already had are kept and written to the files; where both have a value, the file's counts.
- **写错了不要紧**：设置窗口和标签栏右端会说明哪个文件第几行有问题，改好之前 carTerm 用原来的设置，也不动这个文件。
  **Mistakes are safe**: the settings window and the right end of the tab bar name the file and the line; until it is right carTerm keeps the settings it had and leaves the file alone.
- 可以写 `//` 和 `/* */` 注释，最后一项后面可以有逗号。
  `//` and `/* */` comments and a trailing comma are fine.

不在文件里的，跟着每台 Mac 走：语言、窗口和面板的大小、最近的目录、自动更新，以及**本机终端里的 agent 能不能操作服务器、要不要先问你，哪些链接不再询问就打开**（否则程序可以自己改文件给自己放行）。
Not in the files, as they belong to each Mac: language, window and panel sizes, recent folders, automatic updates, and **whether agents in this Mac's terminals may act on servers and must ask first, and which links open without asking** (a program could otherwise grant itself that).

## settings.json

```jsonc
{
  "theme": "carterm-dark",
  "fontSize": 14,
  "shortcuts": { "quickPick": "cmd+e" },
  "quickCommands": [
    { "name": "磁盘占用", "command": "df -h" }
  ]
}
```

| 名字 Name | 默认 Default | 说明 Meaning |
|---|---|---|
| `theme` | `"carterm"` | 配色：`carterm`（跟随系统）、`carterm-dark`、`carterm-light`，`default`（Ghostty Default）、`solarized-dark`、`solarized-light`、`dracula`、`gruvbox-dark` · colour theme; `carterm` follows the system |
| `font` | JetBrains Mono | 字体名 · font family |
| `chineseFont` | `"Songti SC"` | 中文字体；`""` 由系统选 · font for Chinese; `""`: the system's choice |
| `fontSize` | `13` | 6–72 |
| `ligatures` | `true` | 连字：`->`、`!=` 连成一个符号 · signs like `->` and `!=` drawn as one |
| `cursorShape` | `"block"` | 光标：`block`、`bar`、`underline` · shape of the cursor |
| `cursorBlink` | `true` | 光标闪烁 · blinking cursor |
| `outputHighlighting` | `true` | 按内容给输出着色 · colour output by its content |
| `highlightFullScreen` | `true` | 全屏程序里也着色 · in full-screen programs too |
| `showLineGutter` | `true` | 行号和时间 · time and line number of each line |
| `showServerLoad` | `true` | 标签栏右端显示服务器负载 · server load at the right end of the tab bar |
| `optionAsAlt` | `false` | Option 当作 Alt：`true`、`"left"`、`"right"` · Option key sends Alt |
| `copyOnSelect` | `true` | 选中即拷贝 · selecting copies |
| `rightClickPaste` | `true` | 右键粘贴 · right click pastes |
| `pasteProtection` | `"unsafe"` | 粘贴多行前确认：`unsafe` 可能直接执行时、`multiline` 总是、`off` 从不 · ask before pasting several lines: when they could run at once, always, never |
| `swipeBetweenTabs` | `true` | 双指左右滑动切换标签页 · swipe to switch tabs |
| `horizontalScrollToMouseApps` | `false` | 横向滑动交给开启鼠标的程序 · sideways scrolling goes to programs that use the mouse |
| `bellSound` | `true` | 程序响铃时发出提示音 · a sound when a program rings the bell |
| `historyMB` | `50` | 每个终端保留多少历史（MB，1–1000；50 约 4 万行），之后打开的终端生效 · history of each terminal, for those opened from now on; 50 MB are some 40,000 rows |
| `closeTabOnCleanExit` | `true` | `exit` 后自动关闭标签页 · close the tab after `exit` |
| `confirmCloseRunning` | `true` | 有程序在跑时，退出前先确认 · ask before quitting while programs run |
| `restoreWorkspace` | `true` | 启动时恢复窗口和标签页 · reopen windows and tabs |
| `openLocalOnLaunch` | `true` | 新窗口先开一个本机终端 · new windows start with a local terminal |
| `notifyLongCommands` | `true` | 长命令结束时通知 · notify when a long command ends |
| `longCommandSeconds` | `30` | 多长算长命令（秒） · how long is long, in seconds |
| `stopStartedContainers` | `false` | 关闭最后一个标签页时停止由 carTerm 启动的容器 · stop containers carTerm started with their last tab |
| `downloadDirectory` | `"~/Downloads"` | 下载到哪里 · where downloads go |
| `openRules` | `[]` | 按后缀打开：`{ "suffix": "md", "open": "/Applications/Typora.app", "syncBack": true }`；`open` 也可以是 `"editor"`、`"default"` · how files open by suffix |
| `previewMaxMB` | `50` | 远程文件预览上限（MB） · largest remote file to preview |
| `editorConveniences` | `true` | 打开远程文件时的临时 vim、nano 设置 · temporary vim and nano settings for remote files |
| `gitMarks` | `true` | 目录树里标出 git 状态 · git marks in the file tree |
| `useRsync` | `true` | 服务器有 rsync 时用它传输 · transfer with rsync where the server has it |
| `separateTransferConnection` | `false` | 传输用单独的连接 · transfers get a connection of their own |
| `shortcuts` | `{}` | 改过的快捷键：命令名 → `"ctrl+opt+shift+cmd+k"`，`""` 是不要快捷键。命令名在设置窗口里改一次就能看到 · changed shortcuts; change one in the settings window to see its name |
| `triggers` | | 触发器：`name`、`pattern`（正则）、`ignoreCase`、`instant`、`enabled`、`foreground` / `background`（`red` `orange` `yellow` `green` `blue` `magenta` `cyan`）、`notify`（`whenAway` / `always`）、`markTab`、`bell`；`only` / `except`：只用于、不用于哪几台，`["web-01"]` · the machines it is for, or not for |
| `profiles` | `[]` | 某些机器的外观：`name`、`theme`、`font`、`fontSize`，由 hosts.json 里的 `profile` 选用 · looks for some machines, chosen with `profile` in hosts.json |
| `quickCommands` | `[]` | 快捷命令：`name`、`command`、`pressReturn`（默认 `true`） · quick commands |

## hosts.json

```jsonc
{
  "web-01": {
    "hostName": "10.0.1.31",
    "user": "deploy",
    "color": "red",
    "forwards": ["-L 5432:localhost:5432"],
    "bookmarks": ["/srv/shop"]
  }
}
```

每台主机一项。有 `hostName` 的是在 carTerm 里新建的连接；没有的是 `~/.ssh/config` 里的别名，这里只放它在 carTerm 里的设置。容器写作 `docker:名字`，这台 Mac 写作 `this Mac`。
One entry for each host. With `hostName` it is a connection made in carTerm; without, an alias of `~/.ssh/config` and only its settings here. Containers are `docker:name`, this Mac is `this Mac`.

| 名字 Name | 说明 Meaning |
|---|---|
| `hostName` `user` `port` `identityFile` `proxyJump` | 同 ssh 配置；通过网址添加的电脑，`hostName` 是那个网址，另有它的编号 `service` · as in ssh's config; for a computer added by its address, `hostName` is that address and `service` its id |
| `proxy` | `{ "kind": "socks5", "value": "127.0.0.1:7890" }`；`kind`：`http`、`socks5`、`socks4`、`command` |
| `color` | `red`（生产机，程序操作前先问 · production: programs must ask first）、`orange`、`yellow`、`green`、`blue`、`purple` |
| `profile` | 用哪一套外观：settings.json 里 `profiles` 的名字 · its look: a name among the `profiles` of settings.json |
| `tmuxSession` | tmux 集成的会话名 · session for tmux integration |
| `remoteCommand` | 连接后运行的命令 · command to run |
| `remoteLang` | 默认 `"C.UTF-8"`；`""` 不设置 · `""`: not set |
| `keepsPrograms` | `true`：断线后程序继续运行 · `true`: programs keep running when the connection drops |
| `alternates` | 备用地址 · other addresses of the same machine |
| `forwards` | 端口转发，写法同 ssh：`"-L 5432:localhost:5432"`、`"-D 1080"`；连接后自动开启：`{ "forward": "-L …", "autoStart": true }` · port forwards as for ssh |
| `bookmarks` | 收藏的目录：路径，或 `{ "name": …, "path": … }` · bookmarked folders |
| `from` `keeper` `serviceId` | carTerm 自己写的，只在 Linux、Windows 那边的文件里有：这台机器的地址归哪台电脑的 `~/.ssh/config` 管，它的标签页由哪个后台保管，它上面运行着哪个后台 · written by carTerm, only in the files on Linux and Windows: the computer whose `~/.ssh/config` has this machine's address, the service that keeps its tabs, the service that runs on it |

## Linux、Windows

Linux、Windows 上的后台也用这两个文件，格式一样，直接改也立刻生效：Linux 上在 `~/.config/carterm/`，Windows 上在用户文件夹的 `.config\carterm`。几个后台连在一起时，机器列表各台保持一致，在哪里改都行。只用到下面这些，其余的原样留着：
The service on Linux and Windows has the same two files, and an edit takes effect at once there too: in `~/.config/carterm/`, on Windows in `.config\carterm` of the user's folder. Services that are linked keep the list of machines alike, wherever it is changed. Only these are used, and everything else is left as it is:

- `settings.json`：`name`（这台机器叫什么，默认是主机名 · what this machine is called; its host name by default）。网页的配色归各台设备，不在这里 · each device has its own colours for the web page, and they are not here。
- `hosts.json`：`hostName`、`user`、`port`、`identityFile`、`proxyJump`、`alternates`、`color`、`tmuxSession`、`remoteCommand`、`remoteLang`、`keepsPrograms`。有 `proxy` 的机器只有 Mac 够得着 · machines with a `proxy` can only be reached from the Mac。
