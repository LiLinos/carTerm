# M16 Windows 上能用（经 WSL2）

| | |
|---|---|
| 日期 | 2026-12-30 |
| 状态 | 已实现，未发布，待作者在自己的 Windows 上验收 |
| 技术方案 | §23.13 第 2 步 |

## 做了什么

- PowerShell 里运行一条命令就装好，不要管理员权限。窗口自己打开，已经配对好。
- 以后从开始菜单打开。窗口用 Chrome 开，没有 Chrome 时用默认浏览器。
- 登录 Windows 后在后台运行，WSL 不再因为闲置而停下，手机随时能连。
- 手机走 Windows 上装的 Tailscale，WSL 里不用再装。
- 标签页里能运行 `explorer.exe`、`code` 等 Windows 程序。
- `carterm remove` 把 Windows 里放的东西一起拿掉。

Windows 上只多三样，都在用户自己的文件夹里：开始菜单的 carTerm、启动应用里的 carTerm、一个图标。不改 `.wslconfig`，不建计划任务。

顺带：`carterm | head` 不再冒出一段报错。

## 实测

在作者的 Windows 11 上，用专给 ssh 的账户和一个单独的 Ubuntu 24.04（NAT 网络）。那个账户没有桌面，网页是在无界面的 Chrome 160 里看的。

| 情形 | 结果 |
|---|---|
| 安装 | 2 到 5 秒；用户服务在运行；开始菜单和启动应用里都有 |
| 停掉后台、关掉窗口，只留守着的进程，45 秒 | WSL 一直在运行 |
| WSL 停掉后从开始菜单打开 | 1.5 秒网页能用，1.8 秒窗口出来 |
| 再点一次 | 0.3 秒，守着的进程没有多出来 |
| 窗口开着时 WSL 被停掉，再从开始菜单打开 | 旧窗口先显示“连不上”，之后不到 3 秒自己恢复 |
| 标签页里跑着程序时更新 | 程序没断，网页自己接上，开始菜单和启动应用没有再动 |
| 后台启动的 Windows 程序有没有控制台窗口 | 没有，不会闪 |
| Windows 自带的杀毒 | 开着，没有报 |
| 守着的进程占用 | 三个，合计约 5 MB；WSL 的虚拟机另占约 1.5 GB |
| 卸载 | 两个快捷方式、图标和 `~/.carterm` 都没有了 |

`Service/build.sh test` 69 项通过，`make test`、`make l10n-check`、`make release` 通过。

## 没有验证的

- 真的窗口：标题栏、中文输入法、快捷键。
- 登录 Windows 时启动，睡眠再唤醒。
- 手机经 Windows 上的 Tailscale 连进来。
- Windows 10；ARM 的 Windows。
- 作者自己那个 WSL 用的是镜像网络，装在上面没有试过（后台直接问 Windows、浏览器连得进来，单独看过）。

## 验收清单

在你自己的 Windows 账户里，发布以后：

- [ ] PowerShell 里运行 `irm https://github.com/LiLinos/carTerm/releases/latest/download/install.ps1 | iex`，窗口自己打开，不用输数字。
- [ ] 窗口里用中文输入法打字；`Ctrl+C`、`Ctrl+V`、`Ctrl+Shift+T` 新开标签页。标题栏单独占一行，看顺不顺眼；要合成一行，按手册在 Chrome 里装成应用。
- [ ] 用十分钟，看有没有黑框闪过。
- [ ] 关掉窗口，等一分钟，从开始菜单再打开，标签页还在。
- [ ] 手机打开 `carterm` 里写的地址，能连。Windows 上的 Tailscale 会多一条 `serve`。
- [ ] 睡眠再唤醒，窗口自己恢复。
- [ ] 注销再登录，不打开窗口，手机直接能连。
