# carTerm

SSH + SFTP 一体化终端。Mac（macOS 15+，Apple Silicon）上是原生 app：Swift + AppKit 外壳，libghostty 渲染，系统 OpenSSH（ControlMaster）承载连接，Swift 自实现 SFTP v3。标签页里的程序由 Rust 写的后台 `carterm-service` 保管，它也运行在 Linux 和 Windows 上，并提供给手机、平板和浏览器用的网页。个人开源项目，GPL-3.0-or-later（版权声明见 `NOTICE`）。

## 事实来源

`docs/technical-design.md` 是方案的唯一事实来源，开工前完整阅读。实现中发现与文档不符的事实，先更新文档再改代码。

## 当前阶段

当前版本 **0.24.1**（2027-01-02 定版，待作者发布）。每一版做了什么、验收到哪里、哪些还没在真实环境里试过，在技术方案 §11“M4 之后”；未做的在 §13“未做的”。

- **现在的样子**：Mac 上是原生 app；Linux、Windows 上是后台加网页，可以不靠 Mac 单独安装（§23.12、§23.13）；手机、平板、别的电脑用浏览器，经用户自己的 Tailscale（§21、§22）。每台机器一个后台，互相直连、地位相同，标签页可以换一个后台保管（§23.14）；Mac 端可实时看到、提醒并按需接入全部后台上的标签页，同时保留窗口干净与“关标签即结束”的默认直觉（§25）。
- **待作者验收**：M10–M23 的报告（`docs/milestones/`）、§11 表里空白的各行，以及 0.24.0 的 Mac 全局标签页与跨后台同步（§25）。
- **下一步**：推送并发布 0.24.1（标准流程：推 tag 让 GitHub 编译 Linux/Windows，作者在 Mac 本地编译并运行 `Scripts/dist/release-local.sh 0.24.1` 发布）。之后做什么由作者定，没做的在 §13。
- **已经定下、不再提的**：Mac 的标签页不因手机、网页而变；手机不分屏、不推送；配色归各台设备，不同步；后台之间不转接；Linux、Windows 不做原生窗口。
- 宿主自管 IO 之前的版本在 git 标签 `exec-io-baseline`。

发版、验收、阶段切换时更新这一节和 §11 的表。

## 架构约定

- 先是一个普通的 Mac 终端（§23.1）：不看手册的人用起来和 iTerm2 没有多大差别，高级功能默认关、备好、写在手册里。新增的提示、名词、图标都要过这一关。
- 设置项不带说明（§23.1）：一项设置就是它的名字；只有会在别处留下东西、或者做了收不回来的才留一句。用法和缘由写在手册里。
- 只有 `TerminalEngine` 模块可以 `import GhosttyKit`，GhosttyKit 的类型不出现在它的公开接口里。
- `ghostty_app_*`、`ghostty_surface_*` 只在主线程调用；唯一例外是 `ghostty_surface_write_buffer`，由每个终端自己的伪终端读线程调用（技术方案 §4.7）；tmux 窗格的终端没有伪终端，由网关标签的读线程写入（§15.3）。`ghostty_surface_write_buffer_replay`（把旧内容放回终端，§20）反过来只能在后台线程调用，主线程上会卡死。`wakeup_cb` 只做一次到主队列的 `ghostty_app_tick` 投递；`action_cb` 里只拷贝参数并投递事件。
- SSH 一律通过 `/usr/bin/ssh` + ControlMaster。项目里不引入 libssh2、swift-nio-ssh 或任何加密库（唯一例外：更新用的 Sparkle，只有 `Updates` 模块可以 `import Sparkle`，技术方案 §9.9）。
- `Keeper/` 是随 app 附带的保管进程（技术方案 §20.2）：它与 app 之间的消息格式不能改，新旧版本要能互相交接；它只拿着描述符，不加别的功能。
- `Service/` 是 Rust 写的后台 `carterm-service`（技术方案 §23.8）：内部出错一律整个退出，由 carTerm 接手；libghostty-vt 的版本固定在 `Service/build.sh` 里。app 里只有 `TerminalEngine` 的 `ProgramService` 与它说话；后台在哪台机器上，界面照实标出（§23.11）。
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
- `make build` / `make run`：Debug 构建 / 构建并启动（只替换上一次的 Debug 版，不动已安装的）。
- `make service`：编译后台 `carterm-service`（要 Rust 和 Zig，`build`、`release` 会自动带上；没有这两样时照样能构建 carTerm，只是没有“留在后台”的开关，`make dist` 则必须有）。装了 rustup 的两个 linux-musl 目标时一并编译给服务器用的（`Service/build.sh linux`）。`Service/build.sh windows` 编译 Windows 用的（要 rustup 的 `x86_64-pc-windows-gnullvm` 目标，平时由 GitHub 编译）。`Service/build.sh test` 跑它自己的测试。
- `make test`：`Packages/CarTermKit` 的全部单元测试（`xcrun swift test`；不要用 PATH 里可能存在的 swiftly `swift`）。
- `make release` / `make install`：ad-hoc 签名的 Release 构建 / 安装到 `/Applications`（`INSTALL_DIR=` 可改；install 在钥匙串有 Apple Development 证书时用它签名，权限可跨版本保留，技术方案 §9.5）。install 会结束正在运行的 carTerm，换好后重新打开，标签里的程序不断（§20）；从 0.8.0 及更早的版本升级时例外，那时须在 carTerm 之外的终端执行。
- `make dist`：打包 `build/dist/carTerm-<版本>.dmg` 与 `.sha256`（`VERSION=` 覆盖版本号）。GitHub 上的发布版用固定的自签名证书签名，密钥由作者用 `Scripts/dist/make-signing-keys.sh` 生成并保管（技术方案 §9.5）；不读取、不索要这些密钥。发版流程同时生成增量更新包与更新清单（§9.9）；本机构建没有更新功能。推送 `v*` tag 时 GitHub 只编译 Linux 和 Windows 用的程序（`.github/workflows/linux.yml`，连同随带的 OpenSSH 打包，不签名、不发布），Mac 的由作者在本机编译（见下一条）；推送由作者操作。`release.yml` 能在 GitHub 上把全部做完，只手动运行；`publish` 设为 false 时只编译、不发布，用来先排练一次。发版前先在 `CHANGELOG.md` 写该版本的更新说明（面向使用者），Release 页面的说明取自这里，缺了发版流程会失败（技术方案 §9.6）。
- `Scripts/dist/release-local.sh <版本>`：取 GitHub 为已推送的标签编译好的 Linux 程序，在本机构建 Mac 的部分，一起发布；不跑单元测试；要输入签名证书的密码，由作者运行（技术方案 §9.5）。
- `make l10n` / `make l10n-check`：从代码同步字符串目录 / 检查是否有不经 `L` 的中文和缺英文的键（技术方案 §9.8）。
- `Scripts/dev/selftest.sh <名称> [启动参数…]`：在演示模式下后台运行开发版的 `-selfTest <名称>`（窗口浮在上层、不激活 app、用独立的设置），按测试的要求截真实屏幕（只在测试窗口确实在最前时截，否则会截到作者自己的屏幕），打印测试日志与布局约束冲突条数，结束后恢复被改动的默认项。先 `make build`。
- `make logs`：实时查看 app 日志（subsystem `dev.carterm.CarTerm`）。zsh 里 `log` 可能被同名函数遮蔽，命令行请用 `/usr/bin/log`。
- 启动参数 `-connect <别名>`：启动后直接连接该主机。
- `make service-kit`：把配色、着色规则、在别的机器上运行的脚本导出成 `Service/src/kit.json`，改了这些以后要跑一次（`make dist` 会检查）。
- `carterm`：命令行（技术方案 §24），人、agent（`carterm mcp`、`carterm skill`）和脚本共用一段代码，在 `Service/src` 的 `cli.rs`、`api.rs`、`mcp.rs`、`lua.rs`；三处的说明文字改了要一起改。`CarTerm --mcp` 照旧可用，它直接运行 `carterm mcp`。
