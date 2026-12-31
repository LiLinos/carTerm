# M19 原生的 Windows 版，Mac 接过去

| | |
|---|---|
| 日期 | 2026-12-31 |
| 状态 | 已实现，随 0.19.0 发布，待作者验收 |
| 技术方案 | §23.13 第 3 步、§23.14；实验见 [S12 报告](../spikes/S12-report.md) |

## 做了什么

**Windows 上**

- 还是那一条安装命令，直接装在 Windows 上，不要 WSL2，也不要管理员权限。下载约 12 MB，装好约 27 MB。标签页里是 PowerShell。
- 一台服务器登录一次，标签页、文件和端口共用这条 ssh 连接。用的是随带的原版 OpenSSH。
- 设置里可以选 shell：列出这台电脑上有的 PowerShell、Windows PowerShell、cmd、Git Bash 和每个 WSL。
- 开始菜单里有它，登录后自己启动，更新时正在运行的程序不断。

**Mac 上**

- “换到别的机器…”的菜单多了一项“用网址接上别的电脑…”，和同意的那张图一样。装了 carTerm 的 Windows 和 Linux 都能这样接，不用 ssh，六位数字配对一次。
- 接上以后，标签页、文件、Git、端口转发和 agent 都能用，那边的程序不随 Mac 关机断开。
- 这台 Mac 自己的网页上也有那台机器，carTerm 开着、关着都行。

**为以后把后台连成一片准备的**（§23.14）

- 每个后台有一个固定的编号，配对和机器列表都认编号，网址变了还是同一台。
- 开标签页、文件、端口、在不在，都走同一种连接，说同一套话。以后一个后台能把它原样转给另一个。
- 图里的第 ③ 步“接到 … 上的后台？”，到那时就没有了。现在只想加一台机器、不想换后台的，接上以后在同一个菜单里换回这台 Mac，那台还留在列表里。

顺带修的几处记在 `CHANGELOG.md` 的“修复”里。

## 实测

Windows 是作者的一台 Windows 11，用专给 ssh 用的那个账户。Mac 经家里的 Wi-Fi 和 ssh 转发连过去。

| 情形 | 结果 |
|---|---|
| 真的装、更新、卸载各走过一遍 | 装约 3 秒（从局域网下载）。开始菜单、启动项、“已安装的应用”和 `PATH` 四处都对，卸载后和装之前一样 |
| 模拟注销再登录 | 0.7 秒后网页能连 |
| 更新时有 5 个会话 | 1.0 秒，都没有断 |
| Mac 上新开一个 PowerShell 标签页 | 0.6–1.0 秒出现提示符 |
| 连接断开再接上 | 1.6 秒，断着时打的字也送到了 |
| ⌘Q 再打开 carTerm | 程序还在跑，离开时的输出都补上；离开时打印了 12 万行的，补上最后 4 万多行 |
| 那边移除了这台 Mac | 标签页里写明，重新配对后接着用 |
| 文件：上传、下载、改名、复制、搜索、zip 和 tar.gz、中文名 | 都对 |
| Git、端口转发、agent 运行命令和断线不丢的长任务 | 都对 |
| 没装 Git for Windows | 写明要先装它；双击文本文件改用 Mac 上的程序打开，保存后传回去。装好以后不用重启就能用 |
| 经 https | 用自己签的证书搭的替身，整套走过一遍；真的证书和名字只对着这台 Mac 自己的网页核对过 |
| 从 0.18.2 更新过来 | Mac 和 Linux 上正在跑的程序都没有断，输出一行不缺 |
| GitHub 编译的 Windows 版 | 装 2.3 秒；标签页、断开后接回、网页都对，连一台 Linux 的三个标签页共用一条 ssh 连接。查出一处并修好：在那台电脑上手工往 `hosts.json` 里加的机器，没有网页开着时从 Mac 上打不开 |
| 正式发布的 0.19.0 | 作者的 Mac 在应用内更新，5 个标签页里的程序都没有断，0.7 秒恢复；Linux 上 `carterm update` 从 0.18.2 更新 1.1 秒，会话没断；Windows 用手册里的那条命令装 3.4 秒，Mac 接上去、网页、经它连 Linux 都对。各个包的校验和与签名都对 |

`make test`（763 项）、`Service/build.sh test`（Mac 上 88 项，Windows 上 86 项）、`make l10n-check`、`make release` 都通过。Mac 上的 app 大了 0.3 MB。

测试中有一次漏了参数，在作者的桌面上打开了一个“文本编辑”窗口，不到一分钟就关掉了。现在自动测试一律不打开别的程序。

## 没有验证的

- 真的桌面：Chrome 的窗口、开始菜单、睡眠再唤醒、中文输入法、SmartScreen 会不会拦、从“已安装的应用”里卸载。测试用的账户只能 ssh 进去，没有桌面。
- 真的 Tailscale：Mac 经 `https://….ts.net` 接上那台电脑，手机连 Windows。
- 真实的服务器；Windows 自带的 ssh-agent 和 1Password 本身（用替身试过）。
- Windows 10、ARM64 的 Windows。
- 应用商店和 winget 装的 PowerShell 7（同一个版本放在 `PATH` 里试过）。
- 用鼠标把文件拖进那台机器的文件面板。

## 做不到的

- 用网址接的机器，没有用 sudo 编辑、rsync、免密登录这些要 ssh 的功能。
- 注销或重启 Windows，正在跑的程序会结束；登录后后台自己回来。
- 后台不在 Mac 上时，那边的 agent 还用不了 carTerm 的 AI 接口。这是下一步。
- OpenSSH 是我们带的，它有安全修复时，carTerm 要跟着发版。

## 验收清单

Windows，在平时用的账户里：

- [ ] 在 PowerShell 里运行[使用手册](../guide.zh-CN.md#装在-windows-上)上的那条命令。装过 WSL2 那一份的，先在 WSL 里运行 `carterm remove`。看杀毒软件拦不拦。
- [ ] 窗口自己打开，里面是 PowerShell；关掉后从开始菜单再打开一次。
- [ ] 输入中文；运行 Claude Code，按 Ctrl+C。
- [ ] 连一台 `.ssh\config` 里的服务器，再开第二个标签页，不应该再问密码。
- [ ] 在 **设置 → 启动** 里按“命令”旁边的 **选择**，换一个 shell，新开标签页。
- [ ] 手机经 Tailscale 连上它。
- [ ] 睡眠后唤醒，标签页还在；注销再登录，手机还能连。

Mac：

- [ ] 点 **后台** 标记 → **换到别的机器… → 用网址接上别的电脑…**，面板里应该出现那台 Windows。输入数字，接上去。
- [ ] 开一个它的标签页，换目录，看文件面板跟不跟；改一个文件；看一个仓库的 Git。
- [ ] 在那边起一个开发服务器，⌘ 点击它的 `http://localhost:…`。
- [ ] 关掉 Mac 的 Wi-Fi 再打开；⌘Q 再打开 carTerm。标签页都应该接着用。
- [ ] 把后台换回这台 Mac，那台 Windows 还在列表里，还能开标签页。

## 来源

PowerShell 7.7 起没有 MSI 安装包：[安装说明](https://learn.microsoft.com/powershell/scripting/install/install-powershell-on-windows)、[公告](https://devblogs.microsoft.com/powershell/powershell-msi-deprecation/)、[7.7](https://devblogs.microsoft.com/powershell/announcing-powershell-7-7/)。
