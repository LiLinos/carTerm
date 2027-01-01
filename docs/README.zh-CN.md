# carTerm

[English](../README.md) | **简体中文**

**Mac 上的 SSH + SFTP 终端，用来连服务器，也用来跑 Claude Code、Codex 这类 AI CLI。**

终端、远程文件和服务器列表在同一个窗口里。只支持 Apple Silicon。

[**下载**](../../../releases/latest) · [使用手册](guide.zh-CN.md) · [更新记录](../CHANGELOG.md)

![carTerm 主窗口](images/overview.png)

## 为什么做 carTerm

Windows 上有 MobaXterm，终端、远程文件、服务器列表都在一个窗口里。M 芯片的 Mac 上一直缺一个能对标它的软件，我就自己写了一个。

我日常主要是连服务器，用各家的 AI CLI 做开发，所以 carTerm 围绕 SSH 和 SFTP 来做。串口、RDP、VNC、Telnet 和内置 X server 都没有做。

## 连服务器

- **一台服务器只登录一次**：它的标签、文件面板和端口转发共用一个连接。连接走系统自带的 OpenSSH，直接读 `~/.ssh/config`，跳板机、代理、ssh-agent、Tailscale SSH 都能用，服务器上不用装东西。
- **文件面板跟着终端走**：在终端里 `cd`，文件面板也切到那个目录。双击文件用 vim 或 Mac 上的应用编辑，拖拽就能上传下载，大文件传到一半断了可以接着传。
- **断线自动重连**：睡眠醒来或换了网络，标签会自己连回去。让一台常开的服务器也当后台，由它保管的会话 Mac 关机也不断，[做法](guide.zh-CN.md#后台会话由谁保管)。服务器上的 tmux 会话可以显示成 carTerm 的标签和分屏。
- **打开服务器上的本地网址**：服务器打印出 `localhost` 网址时，⌘ 点击它，carTerm 会转发端口并在浏览器里打开。

## 用 AI CLI 开发

- **标签上能看到 Claude Code 的状态**：等你回答时是橙点，做完是绿点，出错是红点。⌘U 跳到在等你的那个标签。
- **截图可以直接粘贴给服务器上的 CLI**：carTerm 先把图传上去，再填入服务器上的路径。从访达拖文件进来也一样。
- **AI 可以用你已经连上的服务器**：标签页里的 Claude Code、Codex、Pi 通过 [carTerm 的接口](#接入-ai-工具)在服务器上执行命令、改文件。标成红色的主机，动手前会先问你。
- **能用命令和脚本操作**：`carterm` 命令在任何一台机器上打开、读写标签页，执行命令、复制文件；用 Lua 可以加自己的命令，或者在某件事发生时做点什么。[用法](guide.zh-CN.md#命令行脚本和-ai)。
- **离开电脑也能接着用**：在 iPhone、iPad 的浏览器里看这台 Mac 上的标签，回答在等你的 Claude Code，敲几条命令，或者改文件里的一行。手机经过你自己的 Tailscale 网络连过来；由服务器保管的标签页，Mac 关着也能看。默认关闭，[设置方法](guide.zh-CN.md#在手机和平板上用)。
- **没有 Mac 也能用**：在一台常开的 Linux 上装好 carTerm，手机、平板和任何电脑的浏览器打开就是完整的终端，[做法](guide.zh-CN.md#装在-linux-上)。Windows 上也能装，[做法](guide.zh-CN.md#装在-windows-上)。
- **更新时程序不会断**：装新版本期间，标签里的 ssh 会话、没存盘的 vim、跑到一半的 AI 任务都继续运行。退出时也可以选择留着它们，再打开时连同期间的输出一起回来。

## 平时当终端用

![面板全部收起的 carTerm](images/plain.png)

把面板都收起来，就只剩一个终端。渲染用的是 Ghostty 的引擎，走 GPU。常用的快捷键：

| | |
|---|---|
| ⇧⌘P | 命令面板：命令、主机、标签、目录 |
| ⇧⌘↩ | 只留终端，之后面板盖在它上面打开 |
| ⌘J | 按字母选取屏幕上的路径、网址、提交号 |
| ⇧⌘C | 拷贝上一条命令的全部输出 |
| ⌘U | 跳到在等你的标签 |
| ⌘L | 把选中的文字或上一段输出放进 AI agent 的输入框 |
| ⌘D / ⇧⌘D | 向右 / 向下分屏 |

另外还有 Git 视图、命令历史、向多个标签群发命令、给某些机器单独选的配色和字体、本机 Docker 容器和文本形式的设置文件，用法都写在[使用手册](guide.zh-CN.md)里。

## 安装

需要 **macOS 15 或更高版本，Apple Silicon（M 系列芯片）**。

1. 从 [Releases](../../../releases/latest) 下载 `carTerm-<版本>.dmg`，打开后把 **carTerm** 拖进“应用程序”。
2. carTerm 没有经过 Apple 公证，第一次打开会被系统拦下。先双击打开一次，看到提示后点“完成”；再到 **系统设置 → 隐私与安全性**，在页面下方找到 carTerm，点 **仍要打开**。也可以在终端里执行：

   ```sh
   xattr -dr com.apple.quarantine /Applications/CarTerm.app
   ```

更新在后台下载，退出时装好；想马上换，点 **carTerm → 重启并更新**。可以在 **设置 → 通用** 里关闭自动更新。

## 接入 AI 工具

Claude Code 执行一次：

```sh
claude mcp add -s user carterm -- /Applications/CarTerm.app/Contents/MacOS/CarTerm --mcp
```

也可以在 **设置 → Agent → 接入 agent…** 里一键添加；那里还有 Codex 和 Gemini CLI 的配置（Gemini CLI 未实测），Pi 在那里也是一键。在 carTerm 的标签页里启动的工具才能使用。

在 Linux 和 Windows 的后台上，把上面那一行最后的部分换成 `carterm mcp`；Pi 执行一次 `carterm skill --install pi`。[细节](guide.zh-CN.md#让-ai-用)。

这些工具自己运行的 `ssh`、`scp`、`rsync` 也能走 carTerm 已有的连接：加上 `-F ~/.carterm/ssh_config`，它们从 MCP 的说明里知道这一点。标成红色的主机除外。

## 从源码构建

需要 Xcode 26 或更高版本和 [XcodeGen](https://github.com/yonaskolb/XcodeGen)（`brew install xcodegen`）。

```sh
make bootstrap   # 检查工具并生成 Xcode 工程
make run         # 构建并启动
make test        # 单元测试
make install     # 构建并安装到 /Applications
```

设计与实现见[技术方案](technical-design.md)。

## 许可证

GNU GPL v3 或更高版本（GPL-3.0-or-later），见 [LICENSE](../LICENSE) 与 [NOTICE](../NOTICE)。可以自由使用（包括商用）、复制、修改和分发；分发 carTerm 或基于它修改的版本时，须保留版权声明，并以同样的许可证提供完整源码。

Copyright 2026 Africar Li <lafricar@gmail.com>

第三方组件见 [THIRD_PARTY_NOTICES.md](../THIRD_PARTY_NOTICES.md)。
