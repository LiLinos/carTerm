# S1 终端嵌入 实验报告

| | |
|---|---|
| 日期 | 2026-11-23 |
| 代码 | `Spikes/S1-terminal/`（XcodeGen 单窗口 app，`make -C Spikes/S1-terminal run`） |
| 结论 | **通过**。C4（tmux 内 TrueColor）未达预期，原因已定位为服务器 tmux 配置，与终端无关 |

## 1. 环境与版本

| 项 | 版本 |
|---|---|
| macOS | 27.2.1（arm64） |
| Xcode / Swift | Xcode 27.2（27B52）/ Swift 6.4.2（Xcode 自带；初版误记为 6.2，那是 PATH 中 swiftly 的版本，S2 时更正），Swift 6 语言模式 |
| OpenSSH（本机） | OpenSSH_10.5p1, LibreSSL 3.3.6 |
| libghostty | `Lakr233/libghostty-spm` tag `2.2.2026112201`（commit `897b6df`），`exactVersion` 固定；内含上游 ghostty `5ebe501a`，`ghostty_info()` 报告 `1.4.1-HEAD+5ebe501a6`，ReleaseFast |
| XCFramework 校验和 | `219749b57f4677c8a6bc6b18f3a9684a92fb7a35a0509dd32e6caff4b9e78450`（与 Package.swift 一致，已手工复核） |
| 服务器 | Debian 12.15 x86_64，bash 5.2.15，tmux 3.3a，OpenSSH 9.2p1，Claude Code 2.1.330 |

## 2. 做了什么

- `GhosttyRuntime`：`ghostty_init` → 生成 `~/Library/Application Support/carTerm/ghostty.conf`（§4.4 内容）→ `ghostty_app_new`。`wakeup_cb` 只向主队列投递一次 `ghostty_app_tick`；`action_cb` 只拷贝参数并分发；剪贴板读/确认/写回调按新签名实现。
- `TerminalSurfaceView`：从上游 `SurfaceView_AppKit.swift` 移植键盘、IME、鼠标、尺寸/缩放/换屏/遮挡处理，保留 MIT 声明；去掉分屏、Inspector、搜索、Quick Look、无障碍、服务菜单、拖拽。
- surface 以 exec 后端运行 §5.1 的 ssh 命令（ControlMaster=auto，ControlPath=`~/.carterm/cm/%C`）。
- 事件（PWD、标题、剪贴板、子进程退出等）写入 `~/Library/Logs/carTerm/S1-events.log`。
- 整个程序未额外添加链接参数：GhosttyKit 产品自带 `c++`、`Carbon`，其余框架由静态库自动链接。

## 3. 通过标准逐项结果

| 编号 | 项 | 结果 | 备注 |
|---|---|---|---|
| A1 | 自动连接、标题 | ✅ | 公钥认证，标题 `linos@debNAS: ~` |
| A2 | 基本输入、控制键 | ✅ | |
| A3 | 缩放窗口 | ✅ | |
| A4 | Retina 清晰、中文字形 | ✅ | content scale 2.0，按像素 `set_size` |
| A5 | TrueColor（裸 shell） | ✅ | |
| A6 | 复制粘贴、字号 | ✅ | 均走 libghostty 默认键绑定 |
| B1–B8 | §4.3 IME 用例 | ✅ 全部通过 | 包括 tmux 分屏内候选窗位置、Claude Code 输入框中英混排 |
| C1 | tmux 内 vim | ✅ | |
| C2 | tmux 内 Claude Code | ✅ | 撕裂对比留给 S3 |
| C3 | tmux 内 OSC 52 复制 | ✅ | 另有自动测试：服务器向 pty 写 OSC 52，本机剪贴板收到 `carTerm OSC52 测试 ✓` |
| C4 | tmux 内 TrueColor | ⚠️ 渐变不连续 | 见 §4.5，tmux 未启用 RGB 特性，属服务器配置问题 |
| D1 | 退出 | ✅ | `exit` 后显示 libghostty 自带的退出提示，按键关闭 |

附带（为 S3 预探）：向 pty 写 `OSC 7 file://localhost/tmp/%E4%B8%AD%E6%96%87%20dir` 触发 `GHOSTTY_ACTION_PWD`，值为 `/tmp/中文 dir`；host 为 `debNAS` 的 OSC 7 被丢弃，无事件。与 §7.2 一致。

## 4. 遇到的问题与实测差异

### 4.1 `command` 在 macOS 上不经 `/bin/sh -c`（与文档 §4.1、§5.1 不符）

`src/termio/Exec.zig` 在 macOS 上把 shell 形式的命令包装为：

```
/usr/bin/login -flp $USER /bin/bash --noprofile --norc -c "exec -l <command>"
```

后果：
- §5.1 命令行开头的 `exec` 变成 `exec -l exec /usr/bin/ssh …`，进程立即退出（实测 49 ms，退出码 0）。已去掉 `exec`。
- `<command>` 中只有第一条简单命令会执行（bash 的 `exec` 替换进程后，`;` 之后的部分永不执行）。命令必须是单条命令；需要组合逻辑时用 `/bin/sh -c '…'` 包一层。
- ssh 的 argv[0] 带 `-` 前缀（`exec -l`），对 ssh 无影响。
- 经过 `login(1)`：会写登录记录；`~/.hushlogin` 存在时加 `-q`。实测窗口里未见多余输出。

### 4.2 子进程继承 app 的全部环境

libghostty 把 app 进程的环境原样传给子进程，再加上 `TERM`、`COLORTERM=truecolor`、`TERM_PROGRAM=ghostty`、`GHOSTTY_*`。ssh 按系统 `ssh_config.d/100-macos.conf` 的 `SendEnv LANG LC_*` 转发：
- 从其他终端用 `open` 启动 app 时，调用者的环境也会被继承。实测 `LC_TERMINAL=iTerm2` 被转发到服务器，会误导远端程序。spike 里已 `unsetenv("LC_TERMINAL")` 和 `LC_TERMINAL_VERSION`。
- M1 应显式构造子进程环境，而不是依赖继承。

### 4.3 LANG 回退值可能在服务器上无效

从 Finder 启动时没有 `LANG`。按上游的做法由系统区域推导，本机得到 `en_CN.UTF-8`（`AppleLocale=en_CN`），而服务器只有 `en_AU.UTF-8`、`C.utf8`，`locale` 会报 `Cannot set LC_CTYPE`。Terminal.app 与上游 Ghostty 行为相同。建议 M1 增加会话级"远端 LANG"设置，默认沿用本机推导值，doctor 脚本检测远端是否存在该 locale。

### 4.4 API 与文档的差异（以 `ghostty.h` @ 5ebe501a + spm 补丁为准）

| 项 | 文档 | 实际 |
|---|---|---|
| surface config | 列出 command/env/scale 等 | 新增 `backend`（`EXEC` / `HOST_MANAGED`，后者为 spm 补丁 0002）、`receive_userdata`/`receive_buffer`/`receive_resize`、显式的 `wait_after_command`；设置 `command` 时 libghostty 仍自动开启 wait-after-command |
| 剪贴板回调 | 未写签名 | `read_clipboard_cb(ud, loc, state, mimes[], mimes_len, list)` 返回 `ghostty_clipboard_read_result_e`；`write_clipboard_cb` 传 `ghostty_clipboard_content_s[]`（mime+data+len）；确认回调传 `ghostty_clipboard_confirm_s`；完成用 `ghostty_surface_complete_clipboard_request(surface, &complete, state)`。三个回调的 userdata 都是 **surface** 的 userdata |
| `GHOSTTY_ACTION_RENDER` | 处理（请求重绘） | 上游 macOS app 不处理，返回 false；Metal 层由 libghostty 渲染线程直接绘制。S1 同样返回 false，显示正常 |
| `action_cb` 线程 | 主线程 | 实测全部在主线程（代码里有离线程告警，未触发） |
| §4.3 IME 流程 | 6 步 | 上游现行实现多两处细节：组合期间 IME 提交的文本用"无物理键的 key 事件"发送（`keycode=0`），并对方向键做"提交后重放"；组合中的单个 C0 控制字符一律丢弃。`keyDown` 外的 `insertText` 同样走 key 事件，不走 `ghostty_surface_text` |
| spm 额外 API | — | `ghostty_surface_set_smooth_scroll`、`_smooth_scroll(_by)`、`_selection_viewport`、`_write_buffer(_replay)`、`_process_exit`，MVP 不使用 |

### 4.5 C4：tmux 3.3a 未启用 RGB

在服务器上用临时 tmux socket 探测（只用命令行参数，不改任何文件，用后删除 socket）：

| 配置 | `client_termfeatures` |
|---|---|
| 作者现有 `~/.tmux.conf` | `bpaste,ccolour,clipboard,cstyle,focus,title` |
| 现有配置 + 命令行 `set -as terminal-features ",xterm-256color:RGB"` | `bpaste,ccolour,clipboard,cstyle,focus,RGB,title` |

tmux 3.3a 不认识 Ghostty（`TERM=xterm-256color` 的 terminfo 也没有 `Tc`/`RGB`），缺 RGB 时把 24 位色降为 256 色，所以渐变出现断层。§8.3 基线配置的 `RGB` 正是为此。外层终端（裸 shell，A5）TrueColor 正常。

### 4.6 构建与启动

- Swift 6 语言模式下，C 回调把裸指针捕获进 `MainActor.assumeIsolated` 闭包会触发 region isolation 报错。用 `nonisolated(unsafe) let` 重新绑定后解决（回调都在主线程触发）。M1 的 `TerminalEngine` 沿用此写法。
- `open --stdout/--stderr` 启动报 LaunchServices `-10810`；app 写 `~/Documents` 下的文件会被 TCC 拦截。事件日志因此放在 `~/Library/Logs/carTerm/`。
- Xcode 27.2 每次构建都打印 CoreSimulator 版本过旧的提示，与 macOS 构建无关。

## 5. 对方案的修改建议

1. §4.1、§5.1：改写 `command` 的语义说明，去掉命令行开头的 `exec`，注明"只能是单条命令"。（已更新文档）
2. §5.1：增加"子进程环境"小节：显式构造环境，至少去掉 `LC_TERMINAL*`；`LANG` 做成会话级设置。（已更新文档，具体策略 M1 实现）
3. §4.1：补全剪贴板回调签名与 surface config 新字段；`RENDER` 从处理表中移除。（已更新文档）
4. §4.3：按上游现行实现补充 IME 细节。（已更新文档）
5. §8.3：C4 证实基线配置中的 `RGB` 是 tmux 3.3a 下 TrueColor 的必要条件。是否把基线配置写入作者的 `~/.tmux.conf` 由作者决定，S3 会在临时配置下对比观感。
6. 方式 A（libghostty-spm）在 S1 范围内没有发现 R10 所担心的 exec 后端行为改变，M0–M3 继续使用。
