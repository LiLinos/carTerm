# S4 tmux 控制模式 实验报告

| | |
|---|---|
| 日期 | 2026-11-27 |
| 代码 | `Spikes/S4-tmux-cc/`：`probe.py`（本机运行的最小控制模式客户端，经 `ssh` 管道驱动 `tmux -C`）、`server/t.py`（在窗格里运行的辅助脚本）、`results/`（各次运行的原始输出） |
| 环境 | 作者服务器 debian_NAS，系统自带 tmux 3.3a，加载作者现有的 `~/.tmux.conf`（`default-terminal tmux-256color`、`mouse on`、`aggressive-resize on`、`window-size latest`、`history-limit 50000`；没有开 `extended-keys`、`focus-events`、`allow-passthrough`） |
| 结论 | **可行**。评估时的三处不确定（查询应答重复、每窗口尺寸、流量控制）都有了确定的做法；另有一处意外（见 §3）。真实 libghostty 窗格里 Claude Code 的显示与按键没有在本实验里验证，留到第一步交付时由作者验收 |

方案见技术方案 §15，这里只记测到了什么。

## 1. 服务器上做了什么

| 项 | 内容 |
|---|---|
| tmux | 独立服务器 `tmux -L carterm-test`，会话 `spike`，窗格里的 shell 为 `env HISTFILE=/dev/null bash --noprofile --norc`（不写命令历史）。没有碰作者现有的 tmux 会话 |
| 临时文件 | `/tmp/carterm-s4/t.py` |
| 清理 | 每次运行结束 `kill-server`，删除 `/tmp/carterm-s4` 与 socket `/tmp/tmux-1000/carterm-test`；最后核对：无残留进程、目录与 socket，作者原有的 tmux 会话仍在 |
| **遗留（待作者决定）** | 见 §3：Claude Code 在默认配置目录里生成了首次运行的文件 |

## 2. 结果

### 2.1 通道与基本协议

`ssh debian_NAS "tmux -L carterm-test -C new-session -s spike -x 100 -y 30 '<shell>'"`，标准输入输出为管道、没有伪终端：可用。接入后依次收到一个空的 `%begin`/`%end` 块、`%window-add @0`、`%sessions-changed`、`%session-changed $0 spike`。客户端信息：`3.3a | client-138836 | attached,focused,control-mode,UTF-8 | 终端类型 unknown`。窗格里 `TERM=tmux-256color`，`stty size` 为 `30 100`。`kill-server` 后收到 `%exit`，管道关闭，ssh 退出码 0。

### 2.2 `%output` 是否原样携带程序输出

窗格里的程序依次写出 14 种序列，`%output` 解码后逐一比对：OSC 7、OSC 133 A、OSC 133 D、`?2026h`、`?2026l`、OSC 9;4、24 位色 SGR、OSC 52、OSC 8、`DCS tmux;…` 透传包、`CSI > 1 u`、`CSI < u`、`CSI > 4;2 m`、UTF-8 中文，**全部原样**。

### 2.3 tmux 自己应答哪些查询

窗格里的程序逐个发查询、等 0.35 秒读应答；客户端什么都不答。

| 查询 | tmux 3.3a 的应答 |
|---|---|
| DA1 `CSI c` | `ESC[?1;2c` |
| DA2 `CSI > c` | `ESC[>84;0;0c` |
| DSR `CSI 5 n` | `ESC[0n` |
| 光标位置 `CSI 6 n` | `ESC[7;1R` |
| XTVERSION `CSI > q` | `ESC P >|tmux 3.3a ESC \` |
| `CSI 18 t` | `ESC[8;100;30t` |
| DA3、DECRQM `?2026` / `?2004` / `?1004`、kitty `CSI ? u`、OSC 10 / 11 / 4、XTGETTCAP、DECRQSS、`CSI 14 t`、OSC 52 读取、`CSI ? 4 m` | 无 |

这些查询同样出现在 `%output` 里，接在后面的终端会再答一次，所以要过滤（§15.3）。

### 2.4 按键

窗格里的程序在原始模式下记录收到的字节。

| 发送 | 程序收到 |
|---|---|
| `send-keys -H e4 b8 ad e6 96 87` | `中文` 的 6 个字节 |
| `-H` 的 `CSI 13;2u` | `ESC[13;2u` |
| `-H` 的 `ESC[H`；键名 Home、End、Up、F5、S-Up、C-Left、BSpace、Escape | `ESC[H`；`ESC[1~`、`ESC[4~`、`ESC[A`、`ESC[15~`、`ESC[1;2A`、`ESC[1;5D`、`0x7f`、`ESC` |
| 程序打开应用光标键后：键名 Up、Home；`-H` 的 `ESC O A` | `ESC O A`、`ESC[1~`；`ESC O A` |
| 旧写法 `send-keys 0x41 0x1b 0x5b 0x42` | `A ESC[B` |
| `-l 'lit;eral $x ~ #{pane_id} \\ end'` | 原样（不展开格式、不处理反斜杠） |
| `-H` 的括号粘贴 `ESC[200~ a CR b ESC[201~` | 原样 |
| `-H` 的焦点进入 `ESC[I`、SGR 鼠标按下 `ESC[<0;5;5M` | 原样 |

一条命令能带多少：`-l` 4000 / 16000 / 60000 / 250000 字节全部收到，耗时 6 / 10 / 28 / 104 ms；`-H` 1998 字节正常（36 ms），19998 字节报 `parse error: yacc stack overflow`、一个字节也没送达。

单键往返（发 `send-keys -H 78` 到收到 shell 回显的 `%output`，30 次）：中位数 12.6 ms，最小 10.3，最大 74.6。

### 2.5 尺寸与布局

| 操作 | 结果 |
|---|---|
| `refresh-client -C 120x40` | 窗口变 120x40，收到 `%layout-change @0 aafd,120x40,0,0,0 aafd,120x40,0,0,0 *` |
| `new-window -d` | `%window-add @1`、`%window-renamed @1 bash` |
| `refresh-client -C @1:90x25` | 返回成功，@1 仍是 120x40（不起作用） |
| `resize-window -t @1 -x 90 -y 25` | @1 变 90x25，`%layout-change`；@1 的 `window-size` 变为 `manual`，@0 与全局仍是 `latest` |
| 之后 `refresh-client -C 110x35` | @0 变 110x35，@1 保持 90x25 |
| `resize-window -t @0 -x 70 -y 20`（当前窗口） | @0 变 70x20，窗格里 `stty size` 为 `20 70` |
| `split-window -h` | `%window-pane-changed @0 %2`、`%layout-change @0 aa55,70x20,0,0{35x20,0,0,0,34x20,36,0,2} …` |
| `resize-pane -t %0 -x 20` | `%layout-change @0 7405,70x20,0,0{20x20,0,0,0,49x20,21,0,2} …` |
| `select-layout '7de5,70x20,0,0{40x20,0,0,0,29x20,41,0,2}'`（校验和自己算） | 成功；校验和写错时报 `invalid layout` |
| `split-window -v` | 布局 `…{20x20,0,0[20x10,0,0,0,20x9,0,11,3],49x20,21,0,2}`；`list-panes` 给出每个窗格的 `左,上 宽x高` |
| `select-pane`、`select-window` | `%window-pane-changed @0 %0`、`%session-window-changed $0 @1` |
| `rename-window`、`kill-pane`、`kill-window` | `%window-renamed @1 renamed`、`%layout-change`、`%unlinked-window-close @1` |

### 2.6 流量

| 场景 | 结果 |
|---|---|
| 20 万行（17.4 MB），直接 `ssh … python3 t.py flood` | 0.71 秒 |
| 同样的输出经控制模式 | 1.79 秒，线路上 18.9 MB（八进制转义与行头的开销约 8%） |
| `capture-pane -p -e -q -J`，2000 行 / 5 万行 | 0.17 MB、22 ms / 4.30 MB、453 ms |
| 不开 `pause-after`，40 万行输出期间客户端停读 8 秒 | 程序 2.28 秒写完（tmux 全部缓存），恢复后全部收到，连接保持 |
| `pause-after=1`，只有本客户端，停读 8 秒 | 没有 `%pause`；程序写完用了 11.3 秒（被 tmux 挡住）；35.2 MB 全部收到，改用 `%extended-output`（25982 行） |
| `pause-after=1`，另挂一个普通客户端（`ssh -tt … tmux attach`），停读 8 秒 | 收到 `%pause %0`；34.4 MB 里只到了 5.5 MB；`refresh-client -A '%0:continue'` 的应答块里带着 `%continue %0`；之后没有补发暂停期间的输出 |

另挂普通客户端时，窗口从 100x30 变成 80x23（那个客户端的大小）。

### 2.7 接入时能查到的状态

程序进入备用屏幕并打开鼠标（1000 + 1006）、括号粘贴、应用光标键、隐藏光标、滚动区 3–8 行、插入模式后：

`cursor_x=7 cursor_y=0 alternate_on=1 alternate_saved_x=0 alternate_saved_y=22 cursor_flag=0 insert_flag=1 keypad_cursor_flag=1 keypad_flag=1 wrap_flag=1 origin_flag=0 mouse_standard_flag=1 mouse_button_flag=0 mouse_any_flag=1 mouse_all_flag=0 mouse_utf8_flag=0 mouse_sgr_flag=1 scroll_region_upper=2 scroll_region_lower=7 pane_tabs=8,16,…,72 history_size=40`

- `mouse_any_flag=1` 是“开了任意一种鼠标模式”，具体模式看 `mouse_standard_flag` / `mouse_button_flag` / `mouse_all_flag`。
- `pane_bracket_paste` 为空：3.3a 查不到括号粘贴状态。
- `capture-pane -p -e -q -J` 取到备用屏幕的可见内容；加 `-a` 取到被存起来的普通屏幕，带颜色的一行为 `col     umn ESC[1m ESC[31m red ESC[0m ESC[39m ESC[49m 中文`（制表符已展开成空格）。`-N` 可用。
- 订阅 `refresh-client -B 's4:%*:#{pane_current_path} #{pane_current_command}'`：`cd /tmp && sleep 1.5` 后收到 `%subscription-changed s4 $0 @0 1 %0 : /tmp sleep`，结束后收到 `… : /tmp bash`。

### 2.8 Claude Code 启动时发出的序列

在窗格里启动 `claude`（2.1，100x30），记录前 10 秒的 2834 字节：

- 打开的模式：`CSI > 5 u`（kitty 键盘协议）、`CSI > 4;2 m`（modifyOtherKeys）、`?1004h`（焦点）、`?2004h`（括号粘贴）、`?2031h`（主题变化通知）、`?25l`。
- 查询：`CSI ?2026 $ p`（是否支持同步输出）、`CSI ? u`、`CSI > 0 q`（XTVERSION）、`CSI c`（4 次）、OSC 11（背景色，2 次），另有一个 `DCS tmux;` 透传包。
- 退出时关闭 `?1000/1002/1003/1006/1016`、`?1004`、`?2004`、`?2031`，`CSI < u`、`CSI > 4 m`。

对照 §2.3：`?2026`、`CSI ? u`、OSC 11 在 tmux 3.3a 里得不到应答。

## 3. 意外：Claude Code 用了默认配置目录

窗格里的 shell 不加载 rc 文件（为了不写命令历史），而作者在 `~/.bashrc` 第 115 行设置了 `CLAUDE_CONFIG_DIR`。于是这次启动的 Claude Code 没有用作者的配置，而是在默认位置按首次运行处理，停在选主题的引导页。我接着发的 Shift+Enter 测试按键里有回车，选中了第一项“Auto”。随后按两次 Ctrl+C 退出，没有登录、没有提交任何内容。

结果：
- Shift+Enter 的四种写法没有测成（按键落在了引导页上），这一项作废。§2.8 的启动序列不受影响。
- 服务器上多出这些文件，创建时间都在 17:55:30–17:55:47（本次运行）：`~/.claude.json`（425 字节）、`~/.claude/settings.json`（内容为 `{"theme":"auto"}`）、`~/.claude/backups/`（一个 84 字节的备份）、`~/.claude/cache/changelog.md`（1.4 MB）、`~/.claude/sessions/`（空目录）。`~/.claude/` 本身和 `~/.claude/downloads/` 是 11 月 23 日就有的，没有动。作者 `CLAUDE_CONFIG_DIR` 指向的真实配置没有被读写。

这些文件在作者的家目录里，没有擅自删除。清理命令（待作者同意）：

```sh
rm -f ~/.claude.json ~/.claude/settings.json
rm -rf ~/.claude/backups ~/.claude/cache ~/.claude/sessions
```

## 4. 对方案的影响（已写入 §15）

1. **查询**：过滤 tmux 会应答的 6 种，其余留给 libghostty 应答。Claude Code 因此能得到 `?2026` 和 OSC 11 的回答，预计用上同步输出，待第一步实测。
2. **每窗口尺寸**：3.3a 用 `resize-window`，不用 `refresh-client -C @窗口:…`。
3. **流量**：接入即开 `pause-after`；`%pause` 后 continue 并重新取画面；`%continue` 会出现在应答块里，解析器不能假定通知只在块外。
4. **按键**：`send-keys -H`，每条不超过 1000 字节。
5. **目录跟随**：用订阅，不用每秒探测。
6. **括号粘贴状态**在 3.3a 上查不到，接入后第一个提示符之前按未打开处理。

## 5. 没有验证的

- 真实 libghostty 窗格里 Claude Code 的显示、Shift+Enter、中文输入法。
- 3.3a 以外的 tmux 版本；控制客户端落后多久会被断开。
- 焦点事件是否重复（作者配置没开 `focus-events`）。

## 6. 补充：tmux 3.8（2026-11-27）

作者同意后在服务器上编译 tmux 3.8 到 `~/.local/opt/tmux-3.8`（`./configure --prefix=$HOME/.local/opt/tmux-3.8 && make -j3 && make install`；源码 SHA-256 `e79c699c7e949dccd0a4a125e17b8d1261e311b16979dbc8eb34542f3966d82e`，与 S3 时一致；构建目录 `/tmp/carterm-tmux-build` 编完即删）。不在 PATH 里，系统的 3.3a 不变。作者决定测完先留着。`probe.py` 用环境变量 `S4_TMUX` 指定可执行文件；原始输出为 `results/tmux38-run-1.txt` 至 `-4.txt`。

| 项目 | 3.3a | 3.8 |
|---|---|---|
| 接入时的通知 | `%window-add @0`、`%sessions-changed`、`%session-changed` | `%sessions-changed`、`%session-changed`、`%window-renamed`（没有 `%window-add`） |
| 关闭本会话的窗口 | `%unlinked-window-close` | `%window-close` |
| DA1、DA2、DSR 5、CPR、XTVERSION、`CSI 18 t` | 应答 | 应答（XTVERSION 为 `tmux 3.8`，`CSI 18 t` 为 `8;30;100`，行列顺序正确了） |
| DECRQM `?2026` / `?2004` / `?1004` | 无 | `?…;2$y` |
| OSC 10 / 11 | 无 | 应答；未报告颜色时为 `rgb:0000/0000/0000` |
| `CSI ?996 n` | 未测 | `?997;1n`（深色）；报告浅色背景后为 `?997;2n` |
| DECRQSS、`CSI 14 t` | 无 | `P0$r`、`4;960;1600` |
| DA3、`CSI ? u`、OSC 4、OSC 12、XTGETTCAP、OSC 52 读取、`CSI ? 4 m`、`CSI ? 6 n` | 无 | 无 |
| `refresh-client -C @窗口:宽x高` | 返回成功，不起作用 | 有效；`aggressive-resize on` 时非当前窗口等成为当前窗口才生效；不留 `window-size` 选项；`@窗口:` 清除；设了之后不受客户端总尺寸影响 |
| `refresh-client -r "%窗格:\033]10;rgb:…\033\\"` | 没有这个选项 | 之后 OSC 10 / 11 按报告的值回答（双引号里的 `\033`、直接发 ESC 字节、BEL 结尾三种写法都被接受） |
| 程序打开 `?1004` 后切换窗格 | 作者配置 `focus-events off`，未测 | tmux 自己发 `ESC[O`、`ESC[I` |
| `pane_bracket_paste` | 空 | 空 |
| `capture-pane -e` 里的制表符 | 展开成空格 | 保留 |
| `resize-pane` 后的 `%layout-change` | 一次 | 两次 |

