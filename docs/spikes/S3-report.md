# S3 目录跟随 实验报告

| | |
|---|---|
| 日期 | 2026-11-23 |
| 代码 | `Spikes/S3-osc7/`（服务器测试文件 `server/`、tmux 驱动脚本 `drive-tmux.sh`、原始结果 `results/`）；S1 app 新增 `-input` 参数（libghostty `initial_input`），用于向裸 shell 自动输入命令 |
| 结论 | **通过**。裸 shell、tmux 3.3a、tmux 3.8 下 `cd`、切换 pane/窗口均触发 PWD 事件，中文路径正确；Claude Code 在两个 tmux 版本下的作者验收均通过 |

## 1. 环境与服务器改动

| 项 | 内容 |
|---|---|
| tmux 3.3a | 系统自带 `/usr/bin/tmux` |
| tmux 3.8 | 源码 `tmux-3.8.tar.gz`（SHA-256 `e79c699c…66d82e`，服务器与本机下载一致）编译到 `~/.local/opt/tmux-3.8`，不在 PATH 中；编译依赖由作者 `sudo apt install pkg-config bison libevent-dev libncurses-dev` |
| 测试文件 | `~/.config/carterm/{osc7.bash,test-bashrc,tmux-test.conf,tmux-test-38.conf}`，内容同仓库 `Spikes/S3-osc7/server/`，经 S2 的 `s2sftp` 上传并核对校验和 |
| 未改动 | `~/.bashrc`、`~/.tmux.conf`、系统 tmux、PATH。测试 shell 通过 `bash --rcfile test-bashrc` 加载片段；tmux 用 `-L carterm33/carterm38 -f <测试配置>` 独立运行，配置先 `source-file ~/.tmux.conf` 再叠加 §8.3 基线 |
| 清理 | 编译源码与日志、测试 tmux 服务器与 socket、`/tmp/carterm-s3` 测试目录均已删除；保留 `~/.config/carterm/` 与 `~/.local/opt/tmux-3.8/`，去留待作者决定 |

注意：作者的 `~/.local/bin` 在 PATH 中位于 `/usr/bin` 之前，按 §8.2 原样安装到 `~/.local` 会直接替换日常使用的 tmux。

## 2. 结果

### 2.1 片段输出

`__carterm_osc7` 在 `/tmp/carterm-s3/中文 目录`、`a%b`、`sp ace` 下分别输出 `file://localhost/tmp/carterm-s3/%E4%B8%AD%E6%96%87%20%E7%9B%AE%E5%BD%95`、`…/a%25b`、`…/sp%20ace`，以 ST（`ESC \`）结尾，编码正确。

### 2.2 裸 shell（OSC 7 直达 libghostty）

S1 以 `bash --rcfile test-bashrc` 为远程命令，并用 `-input` 依次 `cd` 四个目录再回 `~`：每次 `cd` 均产生 PWD 事件，值分别为 `/tmp/carterm-s3/plain`、`/tmp/carterm-s3/中文 目录`、`/tmp/carterm-s3/a%b`、`/tmp/carterm-s3/sp ace`、`/home/linos`。

### 2.3 tmux（`drive-tmux.sh` 从另一个 mux 会话发 tmux 命令，与 S1 事件日志按时间对齐）

| 步骤 | tmux 3.3a | tmux 3.8 |
|---|---|---|
| attach | 空 PWD → `/home/linos` | 同左 |
| pane 1 `cd plain`、`cd 中文 目录` | ✅ 两次事件 | ✅ |
| `split-window -h` | 空 PWD → `/home/linos` | 同左 |
| pane 2 `cd a%b` | ✅ | ✅ |
| `select-pane -L` / `-R` | ✅ 中文 目录 / a%b | ✅ |
| `new-window` | 空 PWD → `/home/linos` | 同左 |
| window 2 `cd sp ace` | ✅ | ✅ |
| `previous-window` / `next-window` | ✅ a%b / sp ace | ✅ |
| `set-titles off` 后 `cd plain`、切窗口 | 无事件 | 无事件 |
| `set-titles on` | 立即重发活动 pane 路径（a%b） | 同左 |
| `cd ~` | ✅ | ✅ |

从发出 tmux 命令到 PWD 事件到达约 30–40 ms（含一次 ssh mux 往返）。

基线配置下 tmux 检测到的客户端特性（配置加载无错误）：

| 版本 | `client_termfeatures` |
|---|---|
| 3.3a | `bpaste,ccolour,clipboard,cstyle,extkeys,focus,osc7,RGB,sync,title,usstyle` |
| 3.8 | `256,bpaste,ccolour,clipboard,hyperlinks,cstyle,extkeys,focus,margins,mouse,osc7,overline,progressbar,RGB,strikethrough,sync,title,usstyle` |

### 2.4 作者验收（Claude Code）

两种 tmux 环境下 E1（撕裂/闪烁）、E2（`extended-keys`/`focus-events` 不产生多余字符）、E3（Shift+Enter 换行）均通过。作者 `~/.tmux.conf` 注释中提到的 `ESC[>u` 残留（WindTerm 环境）在 carTerm 下未出现。

## 3. 发现与对方案的修改建议

1. **空 PWD 事件**：tmux 在 attach、新建 pane、新建窗口时先发送路径为空的 OSC 7，libghostty 照常触发 `GHOSTTY_ACTION_PWD`（值为空串）。目录跟随须忽略空路径。（已写入 §7.5）
2. **PWD 兼作临时标题**：裸 shell 下收到 PWD 后 libghostty 会先以路径作为标题触发 `SET_TITLE`，随后被 shell 设置的标题覆盖。标签标题逻辑无需特殊处理，但不要用标题推断目录。（已写入 §4.1）
3. **`set-titles` 是转发开关**：关闭后无任何 PWD 事件，打开时立即补发。`carterm-doctor.sh` 应检查此项。（§7.1 已核实）
4. **localhost 方案可行**：M0–M3 维持 `file://localhost/<path>`，无需标题通道备选。（R4 结论）
5. **安装位置**：§8.2 增加提示——若 `~/.local/bin` 在 PATH 前部，安装即替换日常 tmux；只做测试时用独立前缀。
6. **撕裂（R3）**：作者在两种版本下均未报告问题。是否正式升级到 tmux 3.8 仍由作者决定（§13 未决项）。
