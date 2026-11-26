# carTerm

一个窗口里连服务器、敲命令、管文件的 macOS 终端。

A native macOS terminal for working on servers: SSH tabs, a file panel that follows your shell, and file transfers over the same connection.

![carTerm 主窗口](docs/images/01-overview.png)

在终端里 `cd`，左边的文件面板跟到同一个目录；双击文件就地编辑，拖进拖出就是上传下载。连接用的是系统自带的 OpenSSH，同一台服务器的所有标签和文件面板只需登录一次，服务器上不用安装任何东西。

## 功能

### 连接

- 直接使用 `~/.ssh/config` 里的主机；也可以在 carTerm 里新建连接（主机、用户、端口、私钥、跳板机），或在会话列表的搜索框里输入 `user@host:port` 回车临时连接。
- 公钥、密码、ssh-agent、ProxyJump、Tailscale SSH 都能用。
- 不能直连的服务器，可以经跳板机或 HTTP / SOCKS 代理连接，也可以接入 Cloudflare Access 这类代理命令；代理和跳板机可以一起用，跳板机可以直接选 carTerm 里保存的连接。
- 本机的 Docker 容器（OrbStack、Docker Desktop、colima）也在列表里，双击就进去；已停止的容器会自动启动。
- 也可以开本机的终端标签，文件面板随之浏览本机文件。
- 可以给主机标颜色，比如把生产机标红：标签和状态栏跟着变色，一眼分清自己在哪台机器上。
- 标签栏的“+”在末尾新建标签；右键选择在本机、哪台主机或哪个容器上打开。

![右键“+”选择在哪台主机上新建标签](docs/images/06-new-tab-menu.png)

### 终端

- 基于 Ghostty 的渲染引擎：GPU 绘制、真彩色、连字，中文输入法顺畅，tmux、vim、Claude Code 等全屏程序显示正常。
- 按内容给输出上色：错误、警告、成功、权限、路径、IP、日期、数字一眼可见；程序自己上了色的内容保持原样。
- 每行左边显示输出时间和行号，⌥⌘L 随时开关。
- 每个终端有自己的搜索栏（⌘F）；粘贴多行文本前先确认，避免误执行。
- 深色、浅色主题跟随系统切换。

![浅色主题](docs/images/10-overview-light.png)

### 分屏

把标签拖到画面边上，就在那一侧分出新区域。每个区域有自己的标签栏，标签可以在区域之间拖来拖去；⌘D / ⇧⌘D 向右或向下分屏。

![左边查看配置，右边运行部署脚本](docs/images/02-split.png)

### 文件面板

**跟着终端走。** 在终端里 `cd`，面板就切到同一个目录；切到别的标签再回来，面板还是你离开时的样子。终端里新建、删除的文件，面板两秒左右自动刷新。

**右键菜单。** 新建、重命名（F2）、删除、改权限；在服务器上直接压缩、解压、计算文件夹大小；在任意目录打开新终端。

![文件的右键菜单](docs/images/03-files-menu.png)

**找文件。** ⌥⌘F 按名称搜索整个文件夹，包括没展开的子文件夹；路径栏点哪一层就进哪一层；可以按名称、时间或大小排序，用 ⌘[ / ⌘] 后退前进，常用目录可以收藏。

![在文件夹中按名称搜索](docs/images/04-files-search.png)

**看文件。** 选中按空格快速预览，图片、PDF、文本都行。

![按空格预览](docs/images/05-quick-look.png)

**改文件。** 双击文本文件，在新标签里用 vim 或 nano 打开，并临时加上行号、语法高亮和鼠标支持（不改服务器上的配置）。也可以用 Mac 上的应用（如 VS Code、Typora）编辑远程文件，保存后自动传回服务器；还能按后缀指定默认的打开方式。

![按后缀设置打开方式](docs/images/09-settings-open-rules.png)

**传文件。** 和访达之间直接拖拽；⌘C / ⌘V 在两台服务器之间、服务器和本机之间拷贝；把文件拖进终端即插入它的路径。

### 底部面板

**发送器**：写好的一段命令可以一次发到当前标签、本窗口或所有标签；常用的存成快捷命令，双击就发。

![发送器](docs/images/07-sender.png)

**命令历史**：当前主机的 shell 历史，可以过滤；双击把命令填进终端，回车直接执行。

![命令历史](docs/images/08-history.png)

底部面板里还有传输进度、本机 Shell 和端口转发：不用重新登录就能在已有连接上加 `-L` / `-R` / `-D` 转发，服务器上正在监听的端口可以一键转发到本机并在浏览器里打开。

### 状态栏与提醒

- 状态栏显示当前服务器的 CPU、内存、网速和磁盘占用。
- 后台标签响铃、发出通知或报告进度时，标签上会出现标记。
- 断线后一键重连，端口转发自动恢复。

## 安装

需要 **macOS 15 或更高版本，Apple Silicon（M 系列芯片）**。

1. 从 [Releases](../../releases) 下载 `carTerm-<版本>.dmg`，打开后把 **carTerm** 拖进“应用程序”。
2. carTerm 没有经过 Apple 公证，第一次打开会被系统拦下。放行方法：先双击打开一次，看到提示后点“完成”；再到 **系统设置 → 隐私与安全性**，在页面下方找到 carTerm，点 **仍要打开**。也可以在终端里执行：

   ```sh
   xattr -dr com.apple.quarantine /Applications/CarTerm.app
   ```

## 让 AI 使用 carTerm 的连接

在 carTerm 本地标签里运行的 AI 工具（例如 Claude Code）可以借用 carTerm 已登录的连接：在服务器上执行命令、读写文件，并在 carTerm 里打开标签或文件给你看。远程服务器上不需要安装任何东西。添加一次即可：

```sh
claude mcp add -s user carterm -- /Applications/CarTerm.app/Contents/MacOS/CarTerm --mcp
```

也可以在 **设置 → 接入 agent…** 里一键添加到 Claude Code，或复制 Codex、Gemini CLI 的配置。AI 执行的命令会显示在状态栏里；在标成红色的主机上执行命令或改文件前，会先请你确认。

## 服务器集成（可选）

默认不往服务器写任何配置。如果想让目录跟随功能**更**即时，并能在命令之间跳转、看到上一条命令的退出码和耗时，可以在 **会话 → 服务器集成…** 里开启：carTerm 会把一小段 shell 配置放进服务器，改动前自动备份，随时可以一键移除。

## 从源码构建

需要 Xcode 26 或更高版本和 [XcodeGen](https://github.com/yonaskolb/XcodeGen)（`brew install xcodegen`）。

```sh
make bootstrap   # 检查工具并生成 Xcode 工程
make run         # 构建并启动
make test        # 单元测试
make install     # 构建并安装到 /Applications
```

## 文档

- [更新记录](CHANGELOG.md)
- [技术方案](docs/technical-design.md)

## 许可证

GNU GPL v3 或更高版本（GPL-3.0-or-later），见 [LICENSE](LICENSE) 与 [NOTICE](NOTICE)。可以自由使用（包括商用）、复制、修改和分发；分发 carTerm 或基于它修改的版本时，须保留版权声明，并以同样的许可证提供完整源码。

Copyright 2026 Africar Li <lafricar@gmail.com>

第三方组件见 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。
