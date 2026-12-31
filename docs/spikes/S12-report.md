# S12：原生的 Windows 后台的实验

日期：2026-12-31。方案见技术方案 §23.13。**状态：完成，都可行，剩下没测的列在后面。作者同日选定 A（原版 OpenSSH）。**

在哪里试的：作者的一台 Windows 11（64 位 Intel），用专给 ssh 用的那个账户，东西都放在它自己的一个文件夹里，没有往系统里装任何东西。当“另一台服务器”的是同一台 Windows 上临时的 WSL2，所以下面 ssh 的数字不含网络。程序在 Mac 上编译好再传过去。

做法：没有另写小样，直接把现在的 `carterm-service` 移到 Windows（本机的 `windows` 分支，新增约 2700 行，没有推送）。要另写的比原来估计的两千行多一些。

## 要回答的问题

1. 作者要求必须能共用 ssh 连接。带哪一个 ssh？
2. 作者要求 Mac 客户端必须接得上。怎么接？
3. PowerShell 放进后台好不好用？更新时会不会断？
4. 整个后台在 Windows 上跑起来是什么样？

## 一：共用 ssh 连接

| | 能共用吗 | 执行一条命令 | 传输 | `~/.ssh/config` 和密钥 | 另外带多少 |
|---|---|---|---|---|---|
| **A. 原版 OpenSSH（MSYS2 编译的，Git for Windows 带的就是它）** | 能，见下 | 6 毫秒 | 51–73 MB/s | 直接用 | 下载 6.6 MB，占 16 MB |
| B. 微软的 OpenSSH | 发布的版本不能。有人提了补丁（[#863](https://github.com/PowerShell/openssh-portable/pull/863)），7 月至今没有合并，没有拿来运行 | | | 直接用 | |
| C. PuTTY 的 plink 0.85 | 能 | 59 毫秒 | 52 MB/s | 不读，密钥要转格式 | 约 1 MB |
| D. WSL 里的 ssh | 能 | 没有量 | 没有量 | 用 WSL 里的那一份 | 要先装 WSL2 |

作为对比，不共用、每次重新登录要 316 毫秒。

**建议用 A。** 它平常那种共用办法在 Windows 上确实不行（要把打开的文件交给另一个进程，Windows 上做不到）。但 OpenSSH 另有一种给程序用的办法（`-O proxy`，写在它自己的 `PROTOCOL.mux` 里），在 Windows 上是好的。后台自己说这种话：

- 登录、加密、`~/.ssh/config`、密钥、跳板机仍然全部是 OpenSSH 的事，后台只在登录好的连接上开新的会话，不碰密钥，也不引入加密库。
- 每个标签页、每条命令不用再起一个 ssh 进程，比 Mac 上现在的做法还省：同时开 20 个会话共 240–275 毫秒，打字的来回 2.4 毫秒（中位数）。
- 一条连接 7.2 MB 内存，另有 1 MB 的控制台。没人用了，一分钟内自己结束。

要一直做的事：OpenSSH 和 OpenSSL 出了安全修复，carTerm 得跟着发新版，因为这一份是我们带的。带的东西都是开源的，许可证与本项目的 GPL-3.0 相容，发布时在 `NOTICE` 里写明来处。

## 二：Mac 客户端接过去

两条路是同一个程序：**Mac 客户端和手机一样，用那台机器的网页地址，输一次六位数字配对**。Windows 上不用打开 ssh 服务，也不要管理员权限。用户已经打开了 ssh 服务的，经 ssh 转发到同一个端口，后面完全一样。Linux 上的后台也能这样接。

做法：网页那个端口多一个 `/line`，配对过的设备才能用。连上之后说的就是后台本来的话，不另定一套协议。Mac 这一头是 app 里已经带着的 `carterm-service`，原来的命令 `ssh 那台机器 carterm-service <做什么>` 变成 `carterm-service at <地址> <做什么>`，app 里其余的解析都不用改。

从这台 Mac 经家里的 Wi-Fi 和 ssh 转发实测（两台电脑之间一个来回，最短 5.7 毫秒，平均 19 毫秒）：

| | |
|---|---|
| 问一次现状 | 0.1 秒 |
| 新开一个 PowerShell，到出现提示符 | 0.40–0.43 秒 |
| 经它在另一台机器上新开标签页 | 0.16–0.19 秒 |
| 按键到回显 | 中位数 11–15 毫秒，最慢 100 毫秒（这段 Wi-Fi 自己就会抖到 65 毫秒） |
| 61 MB 的输出 | 2.8 秒，22 MB/s |
| 标签页开着时后台换新版 | 输出一行不少、一行不重 |
| Mac 上每个标签页多出的进程 | 3 MB |
| 没有配对的 | 被拒绝 |

- **Windows 自己的文件也能看**：同一个包里带着 `sftp-server`（143 KB），Mac 的文件面板用现有的 SFTP 就行。中文名、空格、改名、30 MB 的文件来回都对。
- **加密用系统自带的**（Network.framework）：和公开的网站握手 17–36 毫秒；证书过期、名字不符、自己签的，三种都拒绝。
- 真正经过 Tailscale 的没有试。它的[源码](https://github.com/tailscale/tailscale/blob/main/ipn/ipnlocal/serve.go)用的是 Go 自带的反向代理，这种连接会原样放行。

## 三：Windows 上的终端

**带一份微软新的终端接口（ConPTY）**：

| | 系统自带的 | 带一份新的（MIT 许可，微软签名） |
|---|---|---|
| 输出 | 10.7 MB/s，会把整屏重画一遍 | 71–76 MB/s，基本原样 |
| 大小 | 0 | 下载 0.6 MB，占 1.2 MB |

每个终端占 2.2–2.4 MB。按微软的说明，Windows 10 上也能用这一份，没有试。

**更新时程序不断**，也不用原来打算的看守进程：新版启动后，旧版把终端和 ssh 会话直接交给它，再退出。有 10–18 个标签页开着时：

- `carterm-service update` 用 0.1–0.6 秒，网页断开不到 1 秒，自己接回来；
- PowerShell 和 ssh 标签页里正在数数的脚本一直数到底，变量还在；
- 换到 Windows 从没见过的新程序，也是这个速度。

## 四：整个后台

| | |
|---|---|
| 程序 | 7 MB |
| 全部装好 | 约 25 MB，下载约 12 MB |
| 启动到能用 | 0.65 秒 |
| 内存 | 刚启动 5 MB；开着十来个标签页 22–26 MB |
| 空闲 30 秒 | 处理器时间 0 |
| Windows 自带的杀毒 | 没有报警（程序、ssh、终端接口都扫了） |

用没有窗口的 Chrome 走过一遍，都正常：

- PowerShell：中文、✓、真彩色、大小、换目录后标签名跟着变、`cmd`、Ctrl+C、`exit`。
- ssh：第一次连问要不要信任、在标签页里输密码、输错再问、连上后提议以后免密登录；第二个标签页 0.17 秒，不再问；经跳板机的机器。
- 文件：Windows 自己的（`/` 下面是各个盘）和别的机器的，看、改、存；换行符保持原样。
- 端口的列表。
- 账户名里有空格、中文、单引号。

后台自己的测试：Mac 上 79 项、Windows 上 56 项，全部通过。

## 还没做的

（当天都做了，见 [M19 报告](../milestones/M19-report.md)。）

- 安装和卸载、开始菜单、登录时启动。
- Mac app 里的界面。上面的数字是用命令行里的 `carterm-service at …` 量的。
- 设置页里给 Linux 写的那些话（`sudo`、Tailscale 的下载地址等）换成 Windows 的。

## 没有测的

- 真的桌面上：开始菜单、登录时启动、Chrome 的窗口、中文输入法、睡眠再唤醒；SmartScreen 会不会拦。
- 真实的 Tailscale、真实的服务器、手机。
- Windows 10、ARM64 的 Windows。
- 在端口页打开一个端口；Windows 上的 Git 面板、PDF 和 HEIC 预览。
- Windows 自带的 ssh-agent 和 1Password 里的密钥：要写一小段转接，还没写。

第一次试更新时，网页隔了 13 秒才接回来。后面又开着网页试了 6 次，都在 1 秒以内，没有查出那一次的原因。

## 接着做要知道的

- MSYS2 的程序用自己的规矩拆命令行，每个词都要加双引号；经跳板机时它按 `SHELL` 找 shell，Windows 的 ssh 服务会把 `SHELL` 设成 `cmd.exe`，所以要自己指定，并带上 `sh.exe`。
- ssh 的主连接不能放在标签页的控制台里，标签页一关它就跟着结束。
- Rust 自带的 `Command` 会把所有能继承的句柄都交给新进程，后台要自己调用 `CreateProcess`，不然交接后旧的管道一直关不掉。
- Rust 稳定版在 Windows 上没有 Unix 套接字，自己包了一层 WinSock。
- 只为追加而打开的文件不能加锁，要同时能读。
- 正在运行的程序可以改名，不能覆盖。所以更新是：旧的改名，放上新的，再叫后台交接。
- 用户 `ProxyCommand` 里写反斜杠的路径会出错，因为它由 `sh` 运行；和 Git for Windows 的 ssh 一样。

## 来源

- OpenSSH 的 [PROTOCOL.mux](https://github.com/openssh/openssh-portable/blob/master/PROTOCOL.mux)；Cygwin 上[为什么平常的共用不行](https://cygwin.com/ml/cygwin/2015-11/msg00251.html)
- 微软的 OpenSSH：[设计说明](https://github.com/PowerShell/Win32-OpenSSH/wiki/About-Win32-OpenSSH-and-Design-Details)、[补丁 #863](https://github.com/PowerShell/openssh-portable/pull/863)
- [PuTTY 的共用连接](https://putty.cs.utah.edu/0.84/htmldoc/Chapter7.html)、[MSYS2 的软件包](https://repo.msys2.org/msys/x86_64/)
- [ConPTY 的源码](https://github.com/microsoft/terminal/blob/main/src/winconpty/winconpty.h)；[Go 的反向代理](https://github.com/golang/go/blob/master/src/net/http/httputil/reverseproxy.go)
