# carTerm

[English](../README.md) | **简体中文**

**连服务器、用 AI CLI 做开发的 Mac 原生终端。**

服务器、远程文件和终端，都在一个窗口里。Apple Silicon 原生运行。

[**下载**](../../../releases/latest) · [使用手册](guide.zh-CN.md) · [更新记录](../CHANGELOG.md)

![carTerm 主窗口](images/overview.png)

## 为什么做 carTerm

在 Windows 上，MobaXterm 把终端、远程文件和服务器列表放在一个窗口里。M 芯片的 Mac 上，我一直没找到能与它对标的软件，于是从自己每天的工作出发做了 carTerm：连服务器，用 Claude Code、Codex 这类 AI CLI 做开发。

它的范围也由此而定：专注 SSH 和 SFTP，把这两件事做透。串口、RDP、VNC、Telnet 和内置 X server 不在其中。

## 连服务器

- **登录一次，处处可用**：同一台服务器的标签、文件和端口转发共用一个连接。连接用系统自带的 OpenSSH，直接读取 `~/.ssh/config`；跳板机、代理、ssh-agent、Tailscale SSH 都支持，服务器上无需安装任何东西。
- **文件跟着终端走**：`cd` 到哪里，文件面板就到哪里。双击用 vim 或 Mac 上的应用编辑，拖拽即传输，大文件断了接着传。
- **断线自己回来**：睡眠醒来或换了网络，标签自动重连。tmux 会话显示为原生的标签和分屏。
- **端口一点就通**：⌘ 点击服务器打印的 `localhost` 网址，carTerm 转发端口并在浏览器里打开。

## 用 AI CLI 开发

- **知道谁在等你**：Claude Code 等你回答时，标签亮橙点；完成亮绿点，出错亮红点。按 ⌘U 直接过去。
- **截图直接贴给服务器上的 CLI**：carTerm 先上传，再填入路径；从访达拖文件进来也一样。
- **把连接借给 AI**：本机标签里的 Claude Code、Codex 可以通过 [carTerm 的 MCP 服务](#接入-ai-工具)在你的服务器上执行命令、修改文件。标成红色的主机会先请你确认。
- **更新不打断工作**：装新版本时，标签里的程序照常运行，不管是 ssh 会话、没存盘的 vim，还是任务做到一半的 AI。

## 首先是一个好用的终端

![面板全部收起的 carTerm](images/plain.png)

收起面板，它就是一个干净、快速的终端，由 Ghostty 的引擎用 GPU 绘制。其余的都在键盘上：

| | |
|---|---|
| ⇧⌘P | 命令面板：命令、主机、标签、目录 |
| ⇧⌘↩ | 只留终端，之后面板盖在它上面打开 |
| ⌘J | 按字母选取屏幕上的路径、网址、提交号 |
| ⇧⌘C | 拷贝上一条命令的全部输出 |
| ⌘U | 跳到在等你的标签 |
| ⌘D / ⇧⌘D | 向右 / 向下分屏 |

此外还有 Git 视图、命令历史、向多个标签群发命令、按主机指定的配置方案、本机 Docker 容器，以及文本形式的设置文件，详见[使用手册](guide.zh-CN.md)。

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

也可以在 **设置 → 本地程序 → 接入 agent…** 里一键添加；那里还有 Codex 和 Gemini CLI 的配置（Gemini CLI 未实测）。在 carTerm 本机标签里启动的工具才能使用。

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
