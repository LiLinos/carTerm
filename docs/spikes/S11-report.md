# S11：独立的 Linux 发行版的实验

日期：2026-12-30。方案见技术方案 §23.12。**状态：前三项完成，都可行；第四项（WSL2）要一台 Windows，当时没做，后来在作者的 Windows 上做了（`docs/milestones/M16-report.md`）。**

在哪里试的：一台一次性的 Debian 13（ARM64，systemd 257，OpenSSH 10.0），用 macOS 自带的虚拟化框架在临时目录里跑，镜像来自 cloud.debian.org 并核对过校验和。作者的机器和 debian_NAS 上什么都没有装、没有改。

## 一：没有管理员权限，后台能不能常驻

用一个普通用户（不在 sudo 组），程序分两种启动方式：直接在 ssh 会话里放到后台，和经 systemd 的用户服务启动。

| 情形 | ssh 会话里直接启动的 | 用户服务启动的 |
|---|---|---|
| 退出登录 | 还在 | 还在 |
| 退出登录，机器设了 `KillUserProcesses=yes` | **被结束** | 还在 |
| 重启机器，之后没人登录 | 没了 | **自动启动** |

- `loginctl enable-linger` 普通用户给自己开，不要密码、不要管理员，前提是机器上有 polkit（Debian、Ubuntu 的常规安装都有）。没有 polkit 时会失败，说得出原因，这时退回 crontab。
- 所以有用户服务可用时，**一律经它启动后台**，不管是装好时、开机时还是 Mac 连上来时。好处是 `KillUserProcesses=yes` 的机器从“不支持”变成支持。
- `Type=forking` 能认出主进程，`systemctl --user start` 返回时套接字已经在了，不用改后台的启动方式。

## 二：不加加密库，能不能核对更新包的签名

能，而且**不用新密钥**。Mac 版更新用的 Sparkle 密钥是 Ed25519，OpenSSH 的签名（SSHSIG）里面也是一个 Ed25519 签名。用 Sparkle 自带的 `sign_update` 签 SSHSIG 规定的那段内容，再拼成 OpenSSH 的格式，`ssh-keygen -Y verify` 就认；改动一个字节就不认。Mac 和 Debian 上的 `ssh-keygen` 都试过。

- 签的内容以 `SSHSIG` 开头，不可能同时是一个能用的更新包，两种用途不会混。
- `-Y verify` 从 OpenSSH **8.1** 起才有（方案原来写的 8.0 不对）。CentOS 7、RHEL 8、Amazon Linux 2 自带的更旧，那里 `carterm update` 说明原因并给出重新安装的命令，不悄悄跳过核对。

## 三：从 `http://localhost` 打开

| 地址 | 能装成应用 | 离线打开、剪贴板 |
|---|---|---|
| `http://localhost:<端口>`、`http://127.0.0.1:<端口>` | 能 | 能 |
| `http://<局域网地址>:<端口>` | 不能，浏览器说不是安全的来源 | 不能 |

用 Chrome 自己的检查（`Page.getInstallabilityErrors`）看的，在 Mac 上的 Chrome 里；这项规则不分系统。Linux 桌面上没有实际点过安装，Firefox 本来就不能把网页装成应用。

## 四：WSL2

2026-12-30 在作者的 Windows 11 上做，用的是专给 ssh 的账户，新建了一个单独的 Ubuntu 24.04（`carterm-test`，默认的 NAT 网络），装上 0.17.1。WSL 2.7.14，Chrome 160。

| 问题 | 结果 |
|---|---|
| 什么都不开着，多久自己停 | **15 秒**，里面的程序全断，浏览器打不开 |
| 用一个没有窗口的程序撑着 | 一直在运行。用 `conhost --headless wsl.exe …`：三个很小的进程，合计 5 MB；WSL 被停掉（`wsl --terminate`）时它安静地结束。WSL 自带的 `wslg.exe` 不用：它出错时弹对话框（看过 WSL 的源码），换个启动方式又马上退出 |
| Windows 的浏览器打开 `localhost:7788` | 能，配对到显示 0.8 秒 |
| 打一个字到显示 | 约 15 毫秒 |
| 网页在 Windows 的 Chrome 里 | 中文、表格线、图标、着色正常；`Ctrl+C`、`Ctrl+W`、`Alt+B` 对 |
| WSL 里运行 Windows 的程序 | 只有 `HOME`、`USER` 时也行；WSL 这边结束它（`TERM`、`KILL`），Windows 上的也结束 |
| 从 WSL 打开 Chrome | 直接启动（`setsid`）就行，启动它的程序退出后窗口还在；`cmd /c start` 要一分钟，不能用 |
| 占用 | WSL 的虚拟机在 Windows 上约 1.5 GB，其中 Linux 自己用了 0.6 GB；磁盘 1.3 GB |

**要改的**

- `loginctl enable-linger` 在 WSL 里不带用户名会失败（`No such device or address`，WSL 里的会话不归 logind 管），带上就行。0.17.1 因此退回了 crontab。
- 标签页里没有 Windows 的 `PATH`，`explorer.exe`、`code` 找不到；`DISPLAY` 等也没有。
- 后台只找名叫 `tailscale` 的程序，不认识 Windows 上的 `tailscale.exe`。

**没有试的**：登录 Windows 时启动、睡眠再唤醒、经 Tailscale 从手机打开、真的窗口（标题栏、输入法）：要作者在那台机器前。做好以后的实测见 [M16 报告](../milestones/M16-report.md)。

## 对方案的影响

- 启动：用户服务优先，crontab 备用（§23.12 已是这样），并且 Mac 放过去的也改用同一种。
- 签名：沿用现有的密钥，作者不用再生成和保管一把。
- WSL2：可行，做法见 §23.13 第 2 步。
- 其余不变。
