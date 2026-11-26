# carTerm

macOS 原生的 SSH + SFTP 一体化终端。终端用 [libghostty](https://github.com/ghostty-org/ghostty) 渲染，连接交给系统自带的 OpenSSH（ControlMaster 复用），文件面板用 Swift 实现的 SFTP v3 走同一条连接。

A native macOS SSH + SFTP terminal: libghostty rendering, the system OpenSSH with connection multiplexing, and a built-in SFTP file panel on the same connection.

![carTerm 主窗口：左侧是服务器上的文件，中间是终端（输出按内容着色，左侧有时间戳与行号），右侧是会话列表](docs/images/01-overview.png)

## 功能

- **终端**：libghostty 渲染（Metal、TrueColor、连字），中文输入法原生体验，tmux 与 Claude Code 等 TUI 显示正常。选中即复制、右键粘贴（可在设置里关闭）。
- **分屏**：像 WindTerm / VS Code 一样，把标签拖到终端画面的边上即在那一侧分出新区域，每个区域有自己的标签栏；标签可以在区域之间拖动（拖到标签栏或画面中部即移入），区域里最后一个标签移走后区域自动合并。⌘D / ⇧⌘D 新建右侧 / 下方区域，⌥⌘方向键切换区域，⌃⌘方向键调整大小。远程标签复用同一条连接。文件面板自动跟随正在使用的区域（点进或在其中打字的那个）。
- **输出着色**：参照 WindTerm，按内容给终端输出上色：错误 / 警告 / 成功等关键词、`ls -l` 的权限串与目录名、数字、日期时间、IP、路径、命令选项、引号字符串。只改程序没有自己上色的普通文字，vim 等全屏程序不受影响；设置里可关闭。
- **本机容器**：会话面板列出本机 docker 能看到的容器（OrbStack、Docker Desktop、colima），双击即连接；已停止的容器会自动启动，从容器自己的工作目录开始。开发容器显示对应的项目目录。容器里没有 sftp-server 时，文件面板改由 carTerm 内置的 SFTP 桥执行容器内命令完成，浏览、上传下载、编辑都可用。开发容器挂载的项目目录直接读写本机文件，速度与本地相同。新建或删除容器时列表自动更新。
- **时间戳与行号**：终端左侧一列显示每行输出的时间 `[HH:MM:SS]` 与行号（参照 WindTerm），tmux 等全屏程序里也有时间戳；不影响选择和复制。用状态栏右下角的时钟按钮或 ⌥⌘L 随时开关（全屏用 vim、Claude Code 时可关掉）。
- **查找**：⌘F 作用于焦点所在的面板。在终端里打开该终端自己的搜索栏（每个终端、包括底部的本地 Shell 各有一份，切换标签页后保持原样；⌘G / ⇧⌘G 上下跳转，⌘E 搜索选中的文字）；在文件面板里过滤目录树（支持 `*`、`?` 通配）；在会话面板里过滤主机。
- **面板布局**：状态栏右侧的按钮可收起或显示文件面板、底部面板、会话面板；⇧⌘↩ 把焦点所在的面板（终端、底部面板或文件面板）最大化，再按一次还原。
- **多行粘贴确认**：粘贴含换行的文本、而换行可能被直接执行时，先显示行数和内容让你确认（设置里可改为“总是”或“从不”）。
- **主机**：直接读取 `~/.ssh/config`；也可以在 carTerm 里新建连接（会话面板的“+”或 ⇧⌘O：主机、用户、端口、私钥、跳板机，可直接粘贴 `user@host:port` 或整条 ssh 命令），保存在 carTerm 自己的设置里，不改 `~/.ssh/config`；会话面板的过滤框里输入 `user@host:port` 回车即可临时连接。公钥、密码、ssh-agent、ProxyJump、Tailscale SSH 均可用。同一主机的多个标签页和文件面板共用一条连接，只认证一次。可以给主机标记颜色（如生产机标红），标签页和状态栏随之着色。
- **本地终端**：标签页也可以是本机的登录 shell，启动时默认打开一个。
- **文件面板**：浏览远程主机（或本机）的目录树；新建、重命名、删除、修改权限、上传、下载；面板内拖动即移动；与访达互相拖拽；把文件拖到终端即插入它的路径；显示 / 隐藏点文件；按主机收藏常用目录。双击远程文件在新标签里用 vim / nano 打开，并临时加上行号、语法高亮、鼠标等设置（只在这次编辑中有效，不改服务器上的配置）；编辑器从文件所在目录启动，面板停在那里并选中该文件，同一文件不会重复打开；图片、PDF、压缩包等二进制文件下载后用本机默认应用打开。终端里或编辑器中改动的文件约 2 秒内自动刷新到面板上。后退 / 前进（⌘[ / ⌘]、鼠标侧键），新建文件，在任意目录打开新终端，F2 行内重命名。
- **目录跟随**：在终端里 `cd`，文件面板跟着切到同一目录。默认不需要在服务器上安装任何东西；可选的“服务器集成”提供即时跟随与命令边界。
- **底部面板**：传输队列、本地 Shell、发送器（一次输入发往当前、本窗口或全部标签页；左侧是保存的快捷命令，双击直接发送、单击载入编辑框修改后再发）、命令历史、端口转发。
- **端口转发**：在已有连接上直接添加 `-L` / `-R` / `-D` 转发，不需要重新登录；列出服务器上正在监听的端口，一键转发到本机并在浏览器中打开；断线重连后转发自动恢复，也可以设为连接后自动启动。
- **服务器负载**：状态栏显示当前主机的 CPU、内存、网速和磁盘占用（只读采集，不在服务器上安装任何东西；可在设置中关闭）。
- **后台标签提醒**：后台标签响铃、发出通知或报告进度时，标签上出现标记。
- **断线处理**：连接断开时显示重连条，一键重连。

## 截图

截图里的主机、地址和文件都是演示用的虚构内容（`make screenshots` 在临时容器里生成，技术方案 §9.7）。

**分屏**：把标签拖到画面边上即分出新区域，每个区域有自己的标签栏；右边正在跑部署脚本。

![分屏](docs/images/02-split.png)

**文件面板**：右键菜单（用编辑器或本机应用打开、保存后自动上传、拷贝粘贴、压缩、计算大小、在此处打开新终端……）、在文件夹中按名称搜索、空格快速预览。

![文件右键菜单](docs/images/03-files-menu.png)

![在文件夹中搜索](docs/images/04-files-search.png)

![快速预览](docs/images/05-quick-look.png)

**新建标签页**：标签栏的“+”在末尾新建标签，右键可以选在本机、哪台主机或哪个容器上打开（彩色圆点是主机的颜色标记，红色为生产机）。

![新建标签页菜单](docs/images/06-new-tab-menu.png)

**底部面板**：发送器（一次发往当前、本窗口或全部标签，左侧是快捷命令）与命令历史。

![发送器](docs/images/07-sender.png)

![命令历史](docs/images/08-history.png)

**设置**：例如按后缀指定打开方式，`.md` 用本机应用编辑、保存后自动传回服务器。

![按后缀设置打开方式](docs/images/09-settings-open-rules.png)

**浅色主题**：跟随系统外观自动切换。

![浅色主题](docs/images/10-overview-light.png)

## 安装

要求 **macOS 15 或更高版本，Apple Silicon（M 系列芯片）**。

1. 从 [Releases](../../releases) 下载 `carTerm-<版本>.dmg`，打开后把 **carTerm** 拖进“应用程序”。
2. carTerm 只有 ad-hoc 签名，没有经过 Apple 公证（作者没有付费开发者账号），第一次打开会被系统拦下。放行方法：
   - 先双击打开一次，看到提示后点“完成”；
   - 打开 **系统设置 → 隐私与安全性**，在页面下方找到 carTerm，点 **仍要打开**，输入密码确认。
   - 或者在终端执行：

     ```sh
     xattr -dr com.apple.quarantine /Applications/CarTerm.app
     ```

可以用同目录下的 `.sha256` 文件核对下载：`shasum -a 256 -c carTerm-<版本>.dmg.sha256`。

## 从源码构建

需要 Xcode 26 或更高版本（Swift 6.2+）和 [XcodeGen](https://github.com/yonaskolb/XcodeGen)（`brew install xcodegen`）。

```sh
make bootstrap   # 检查工具并生成 CarTerm.xcodeproj
make run         # Debug 构建并启动
make test        # 单元测试
make install     # Release 构建，安装到 /Applications（INSTALL_DIR= 可改）
make dist        # 打包 build/dist/carTerm-<版本>.dmg（VERSION= 可覆盖版本号）
```

自己构建的 app 不带隔离属性，可以直接运行。

## 发布

推送形如 `v0.2.0` 的 tag，GitHub Actions（`.github/workflows/release.yml`）会运行单元测试、构建 dmg，并把 dmg 与校验和发布到该 tag 的 Release。也可以在 Actions 页面手动运行，并填入一个已有的 tag。

## 服务器集成（可选）

默认零安装：carTerm 不在服务器上写任何东西，目录跟随靠只读查询实现。在“会话 → 服务器集成…”里可以主动开启增强：把 shell 钩子放到 `~/.config/carterm/`，并在 rc 文件和 `~/.tmux.conf` 末尾追加带标记的一段（改前备份，可一键移除），换来即时的目录跟随和命令边界（跳到上/下一条命令、上一条命令的退出码与耗时）。

## 在本地 agent 中使用 carTerm 的连接

在 carTerm 的本地标签里启动的程序（例如 Claude Code），可以通过 carTerm 已经登录好的连接在远程主机上执行命令、读写文件，并在 carTerm 里打开标签页、打开文件或在文件面板中定位给你看。agent 只运行在本机，远程主机上不安装任何东西。注册一次即可（MCP）：

```sh
claude mcp add -s user carterm -- /Applications/CarTerm.app/Contents/MacOS/CarTerm --mcp
```

也可以在 **设置 → 接入 agent…** 里复制命令、一键添加到 Claude Code，或复制 Codex、Gemini CLI 的配置片段（Codex 需要在配置里用 `env_vars` 转发 carTerm 的两个环境变量，见该窗口）。

`-s user` 让它在任何目录下启动的 `claude` 里都可用（不加时只在执行命令的那个目录有效）。carTerm 装在别处时，把路径换成实际位置。其他支持 MCP 的 agent，按它自己的方式添加同一条命令（`CarTerm --mcp`，stdio）即可。

之后在 carTerm 的本地标签里启动 `claude`，就能让它在已连接的主机上工作。它执行的命令和改动作为该主机的后台操作出现在状态栏（点按可看最近记录）；标记为红色的主机上，执行命令和写文件前会先请你确认。设置里可以关闭，或改为全部需要确认。

## 文档

- [更新记录](CHANGELOG.md)：每个版本的变化。
- [技术方案](docs/technical-design.md)：架构、决策与实测结论。
- [里程碑报告](docs/milestones/)

## 许可证

GNU GPL v3 或更高版本（GPL-3.0-or-later），见 [LICENSE](LICENSE) 与 [NOTICE](NOTICE)。可以自由使用（包括商用）、复制、修改和分发；分发 carTerm 或基于它修改的版本时，须保留版权声明，并以同样的许可证提供完整源码。

Copyright 2026 Africar Li <lafricar@gmail.com>

第三方组件（Ghostty、libghostty-spm 及 libghostty 内含的字体和库）见 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。
