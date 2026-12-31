## 安装

1. 下载 `carTerm-{{VERSION}}.dmg`，打开后把 **carTerm** 拖进“应用程序”。
2. carTerm 没有经过 Apple 公证，第一次打开会被系统拦下：
   - 先双击打开一次，看到提示后点“完成”；
   - 打开“系统设置 → 隐私与安全性”，在页面下方找到 carTerm，点“仍要打开”，输入密码确认。
   - 或者在终端执行：`xattr -dr com.apple.quarantine /Applications/CarTerm.app`

要求 macOS 15 或更高版本，Apple Silicon（M 系列芯片）。

**Linux**（x86-64、ARM，不需要 Mac）：`curl -fsSL https://github.com/{{REPO}}/releases/latest/download/install.sh | sh`，装好后用浏览器打开。

**Windows**（10、11，不需要管理员权限）：在 PowerShell 里 `irm https://github.com/{{REPO}}/releases/latest/download/install.ps1 | iex`，装好后窗口自己打开。

校验：`shasum -a 256 -c carTerm-{{VERSION}}.dmg.sha256`

carTerm 以 GPL-3.0-or-later 发布，本版本的源码：https://github.com/{{REPO}}/tree/{{TAG}}
