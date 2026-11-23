# M1 可日用的终端 交付说明

| | |
|---|---|
| 日期 | 2026-11-23 |
| 状态 | 清单验收通过（2026-11-23）；一周试用与 M2 并行进行 |
| 构建 | `make bootstrap && make install`（Release、ad-hoc 签名，装到 `/Applications/CarTerm.app`） |
| 测试 | `make test`：51 项单元/集成测试全部通过 |

## 1. 交付内容

### 工程骨架（§3.2、§9.3）

- `project.yml`（XcodeGen，工程文件不入库）、`Makefile`（`bootstrap / build / test / run / release / install / logs / clean`）。
- `Packages/CarTermKit` 本地包：

| 模块 | 内容 | 测试 |
|---|---|---|
| `TerminalEngine` | S1 的视图与运行时，对外只暴露 `TerminalEngine`、`TerminalSurface`、`TerminalEvent`、`TerminalConfig`、`TerminalTheme`；唯一 `import GhosttyKit` 的模块 | 配置生成 4 项 |
| `SSHControl` | 主机名校验、§5.1 三类命令行、ControlPath 选择、`LC_*` 清理、`~/.ssh/config`（含 `Include`）主机列表、`ssh -G` 摘要、§5.3 状态机与 `HostConnection` 轮询 | 25 项 |
| `SFTPKit` | S2 的 SFTP v3 客户端（M2 接入界面） | 15 项 |
| `SessionCore` | 偏好与每主机设置存储、`TerminalLaunch`（含退出码包装）、`SessionEnd`、`HostRegistry` | 7 项 |

### 功能

- **主机列表**：左侧侧边栏列出 ssh config 中的主机；过滤框可输入 `user@host` 临时连接；右键菜单可在新标签页连接、编辑会话设置、拷贝别名。
- **多标签**：macOS 原生窗口标签。同一主机的多个标签复用一条连接；`Cmd+T` 新标签连接当前主机，`Cmd+N` 新窗口，`Cmd+1…9`、`Cmd+Shift+[ ]` 切换。
- **连接状态**：窗口副标题显示 `user@host · 连接中…/已连接/已断开`。
- **断线与重连**：ssh 退出后：
  - 正常退出（`exit`）默认自动关闭标签页；
  - 连接中断或远端命令失败时，在底部显示重连条（回车重连）；
  - `Cmd+Shift+R` 随时重连。
- **会话设置**（每主机）：自动执行命令（如 `tmux new -A -s main`）、远端 LANG（默认 `C.UTF-8`）。
- **设置**（`Cmd+,`）：字体（已安装的等宽字体）、字号、配色（5 套内置）、Option 键作 Alt、正常退出时关闭标签页；修改立即生效。
- **其他**：
  - 响铃：提示音，app 在后台时 Dock 图标跳动；
  - 桌面通知：OSC 9/777，例如 Claude Code 完成时提醒，仅在窗口不在前台时弹出；
  - 安全输入：ssh 提示输入密码时开启系统安全输入；
  - 退出 app 时关闭本次使用过的 master（最多等 2 秒）。

## 2. 实现中的新发现（已写入设计文档）

1. **libghostty 的子进程退出码在 macOS 上恒为 0**：子进程是 `/usr/bin/login`，它不传递退出码。终端命令因此包成 `/bin/sh -c '<ssh>; echo $? > <状态文件>'`，从状态文件读取 ssh 的真实退出码。实测 master 被强杀时读到 255，状态机进入 `disconnected`，标签页保留并显示重连条。
2. **远端 LANG**：`SetEnv` 经 mux 有效，但 Debian 的 sshd 经 PAM 读取 `/etc/default/locale`，覆盖了客户端发来的 `LANG`，作者服务器最终仍是 `en_AU.UTF-8`。`LC_*` 不会被覆盖，所以 app 启动时清除全部继承来的 `LC_*`；实测从 iTerm 启动时也没有泄漏到服务器。
3. **字体名注入**：字体名中的换行可以往 ghostty 配置文件里注入任意行，已在生成配置时过滤控制字符，并有测试覆盖。
4. **开发环境**：zsh 里的 `log` 被同名函数遮蔽，查看日志须用 `/usr/bin/log`，或者用 `make logs`。

## 3. 已知限制（M1 范围外或留待反馈）

- 关闭仍在运行的标签页时没有确认提示。
- 最后一个标签关闭后 master 保留，600 秒后由 ControlPersist 回收；还没有“立即断开”的偏好项。
- 主机列表只显示别名，`user@host` 摘要只在已连接标签的副标题里显示。
- 没有 app 图标。
- SFTP 侧边栏属于 M2，目录跟随属于 M3。

## 4. 验收结果

- H1、H2、T1、T2、E1、E2、S1、P1、P2、Q1、R1 全部通过（作者 2026-11-23）。
- 作者反馈：侧边栏主机未对齐。原因是图标 NSImageView 未限定宽度，被横向拉伸并居中绘制。已固定为 16×16，文字左对齐，并用新增的 `-snapshot <png>` 调试参数渲染确认。
- 作者反馈：最需要的 SFTP 图形化文件管理尚无（M2 内容），随即开始 M2。
