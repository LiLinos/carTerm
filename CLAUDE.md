# carTerm

macOS 15+（Apple Silicon）原生的 SSH + SFTP 一体化终端：Swift + AppKit 外壳，libghostty 渲染，系统 OpenSSH（ControlMaster）承载连接，Swift 自实现 SFTP v3。个人开源项目，GPL-3.0-or-later（版权声明见 `NOTICE`）。

## 事实来源

`docs/technical-design.md` 是方案的唯一事实来源，开工前完整阅读。实现中发现与文档不符的事实，先更新文档再改代码。

## 当前阶段

M0–M4、M6 已完成并验收；M5 第二档功能已交付。宿主自管 IO、输出着色、时间戳列（§4.7–4.9）已完成；改动前的版本在 git 标签 `exec-io-baseline`。本机容器连接（技术方案 §5.11）三块均已交付：① 终端与会话、② SFTP 桥、③ 挂载直读，待作者验收。tmux 集成（控制模式，技术方案 §15）：实验 S4 已完成；三步（每个 tmux 窗口一个标签；标签内分屏 §15.10；重开后接回、通知、当前窗口 §15.11）均已交付，待作者验收；服务器日用的 tmux 已由作者升级到 3.8（`/usr/local/bin/tmux`）。设置窗口分页与快捷键自定义（§16）已交付并验收。触发器（§17，参照 iTerm2 的 triggers）：第一批（高亮、通知、标记标签、响铃）已交付并验收；发送文字、运行脚本两种动作未做。配置方案（Profile，§18）：第一版（按主机指定方案；配色、字体、字号、触发器）已交付并验收。服务器没有 SFTP 时（§6.5）：直接运行服务器上的 sftp-server、一键用包管理器安装，已交付并随 0.7.1 发布（0.7.2 修了经跳板机的主机打不开 SFTP 等问题，作者确认同学的跳板机主机已能打开），一键安装还待在真实缺 SFTP 的服务器上验收。0.7.3：用 sudo 编辑（§6.4）、按需目录查询并入负载查询（§7.1）、Release 去符号表（§9.5），待作者验收。主机备用地址（§5.12）已交付并随 0.7.4 发布，待作者验收。MCP 修补（§14.5a：登录 shell、并发与取消、保留属主的写入）已交付并随 0.7.5 发布，待作者验收；同版修了终端读线程的内存泄漏，大量输出改为按速度暂停着色（§4.8）。0.7.6：标签关闭后过期的“已连接”状态先确认再用，agent 对断开的标签改为重连（§5.3、§14），待作者验收。0.7.7：fish 等非 sh 登录 shell 下 carTerm 自己的远程命令经 /bin/sh 与通用引号执行（§5.1）、busybox 上的目录跟随（§7.1）、agent 的连接标签放在后台并在报错里带上 ssh 的提示（§14），待作者验收。0.7.8：程序询问深浅色时按终端实际配色回答（§4.10）、路径栏回车跳转（§6.4）、重新打开关闭的标签（§13）、⌘ 点击服务器的本机网址经转发打开（§5.7）、睡眠或断网后自动重连（§5.3）、截图与本机文件进服务器终端时先上传（§6.4）、以后免密登录（§5.4）、快速终端（§13），已随 0.7.8 发布，作者已验收；Passwords app 联动未做（需先实验）。0.7.9：没有焦点的终端光标不再闪（§4.2）；一轮排查修的键盘焦点（§13“键盘焦点留在正在用的地方”）、自动重连（§5.3）、免密登录提示（§5.4）、终端上传（§6.4）等问题；时间戳列的重画开销（§4.9）与占用实测（§13），已随 0.7.9 发布，待作者上手验收。Git 面板（§19）：第一步（只读：目录树的状态标记、Git 视图里的分支、改动与提交历史）已交付并验收；第二步（§19.8：暂存、提交、切换与新建分支、拉取推送、丢弃改动）已交付并验收，随 0.7.0 发布。阶段切换时更新这一节。

## 架构约定

- 只有 `TerminalEngine` 模块可以 `import GhosttyKit`，GhosttyKit 的类型不出现在它的公开接口里。
- `ghostty_app_*`、`ghostty_surface_*` 只在主线程调用；唯一例外是 `ghostty_surface_write_buffer`，由每个终端自己的伪终端读线程调用（技术方案 §4.7）；tmux 窗格的终端没有伪终端，由网关标签的读线程写入（§15.3）。`wakeup_cb` 只做一次到主队列的 `ghostty_app_tick` 投递；`action_cb` 里只拷贝参数并投递事件。
- SSH 一律通过 `/usr/bin/ssh` + ControlMaster。项目里不引入 libssh2、swift-nio-ssh 或任何加密库。
- libghostty 依赖用精确版本固定，升级是一次单独的、带 IME 回归的改动。
- 移植自 Ghostty 的代码保留 MIT 版权声明。
- 界面文字一律写成 `L("中文原文")`（app 与包里各模块各有一个 `L`），英文在字符串目录里；改完界面文字跑 `make l10n` 同步、补英文，`make l10n-check` 应通过（技术方案 §9.8）。

## 操作边界

- 不读取 `~/.ssh` 下的私钥内容，不修改用户的 `~/.ssh/config` 和 `known_hosts`。
- 服务器上的改动（装包、编译 tmux、修改 rc 文件或 tmux 配置）先给出命令，得到作者同意后再执行。
- 不自行安装系统级工具（Xcode、Homebrew 包、Zig），缺少时告诉作者安装命令。
- §2 的技术决策（终端内核、SSH 方式、分发方式）走不通时，停下来说明原因并给出备选，由作者决定。
- 小步提交到本地 git；不 push，除非作者要求。

## 验收方式

- 纯逻辑（SFTP 编解码、ssh 命令行生成、路径处理）写单元测试，自己跑通。
- 需要真人操作的部分（IME、渲染观感、拖拽）：把 app 构建并启动，给作者一份逐条可勾选的清单，等待反馈。
- 每个实验或里程碑结束时写 `docs/spikes/` 或 `docs/milestones/` 下的报告，然后停下来等作者确认。

## 语言

与作者交流、文档用中文；代码标识符、注释、commit message 用英文。

## 常用命令

- `make bootstrap`：检查 Xcode、XcodeGen、/usr/bin/ssh 并生成 `CarTerm.xcodeproj`（工程文件不入库）。
- `make build` / `make run`：Debug 构建 / 构建并启动。
- `make test`：`Packages/CarTermKit` 的全部单元测试（`xcrun swift test`；不要用 PATH 里可能存在的 swiftly `swift`）。
- `make release` / `make install`：ad-hoc 签名的 Release 构建 / 安装到 `/Applications`（`INSTALL_DIR=` 可改；install 在钥匙串有 Apple Development 证书时用它签名，权限可跨版本保留；须在 carTerm 之外的终端执行，技术方案 §9.5）。
- `make dist`：打包 `build/dist/carTerm-<版本>.dmg` 与 `.sha256`（`VERSION=` 覆盖版本号）。推送 `v*` tag 时 `.github/workflows/release.yml` 在 GitHub 上做同样的事并发布 Release；推送由作者操作。发版前先在 `CHANGELOG.md` 写该版本的更新说明（面向使用者），Release 页面的说明取自这里，缺了发版流程会失败（技术方案 §9.6）。
- `make l10n` / `make l10n-check`：从代码同步字符串目录 / 检查是否有不经 `L` 的中文和缺英文的键（技术方案 §9.8）。
- `Scripts/dev/selftest.sh <名称> [启动参数…]`：在演示模式下后台运行开发版的 `-selfTest <名称>`（窗口浮在上层、不激活 app、用独立的设置），按测试的要求截真实屏幕（只在测试窗口确实在最前时截，否则会截到作者自己的屏幕），打印测试日志与布局约束冲突条数，结束后恢复被改动的默认项。先 `make build`。
- `make logs`：实时查看 app 日志（subsystem `dev.carterm.CarTerm`）。zsh 里 `log` 可能被同名函数遮蔽，命令行请用 `/usr/bin/log`。
- 启动参数 `-connect <别名>`：启动后直接连接该主机。
- `CarTerm --mcp`：MCP 服务端（stdio），只在 carTerm 本地标签里启动的程序可用（技术方案 §14）。
