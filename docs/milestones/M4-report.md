# M4 发布准备 进展

| | |
|---|---|
| 日期 | 2026-11-23 |
| 状态 | 打包、发布流水线、文档与第一档功能完成，待作者验收（2026-11-24） |

## 作者决定（2026-11-23）

- libghostty 继续用 libghostty-spm 预编译包，暂不自建。
- 暂不推送远程，不做 GitHub Actions。
- 先做图标，并完成全部积压小项。

## 已完成

- **图标**：`Scripts/dev/make-icon.swift` 用代码绘制（深色圆角窗口、绿色 `>_` 提示符、左侧文件栏示意、右下角蓝色上下箭头传输徽章）；`make icon` 生成 `AppIcon.appiconset`，构建后得到 `AppIcon.icns`。
- **关闭前确认**：关闭仍在运行的标签页（×、中键、⌘W、libghostty 的关闭请求）、关闭有运行中会话的窗口、退出 app 时，都会先询问；可勾选“不再询问”，设置里也能开关。已断开或已结束的会话不询问。
- **窄文件面板**：宽度不足以让名称保留约 150 pt 时自动隐藏日期列。截图确认：210 pt 宽时文件名完整显示。
- **面板内拖动移动**：拖到文件夹行上即移动；列表顶部新增 `..` 行（双击返回上级目录，拖到这一行就是移到上级目录）。不能移到自身或自身的子目录里，也不能移到它已经所在的目录；同名时先确认再替换。`RemotePath.canMove` 有单元测试覆盖。
  - **作者反馈“拖动移动不生效”**。原因：面板里的行以“文件承诺”格式上拖拽板（这样才能拖进访达），里面不含 `public.file-url`；而面板只登记接收 `public.file-url`，所以内部拖动根本不会进入放下逻辑。最初交付时只给判断逻辑写了单元测试，拖拽机制本身没测到，却报成了完成。
  - 修复：同时登记 `NSFilePromiseReceiver.readableDraggedTypes`；外部拖入只接受真实文件；落点改按指针下的文件夹行判断（行与行之间的位置也能识别）。
  - 验证：新增 Debug 版的自测 `-selfTest dragMove`。因为没有辅助功能权限、无法合成鼠标拖动，自测用桩 NSDraggingInfo 加上我们的行真实产生的拖拽板，驱动面板的放下入口。实测：修复前的类型交集为空，修复后非空；拖到文件夹允许移动，拖到普通文件被拒；在服务器 `/tmp/carterm-dragtest` 内真实移动成功，`..` 指向上级目录；测试目录已清理。
  - **作者第二次反馈“显示移动失败”**（把 `~/test` 拖到 `projects`）。日志：`SFTP status failure: Failure`。原因：`~/projects` 是指向 `/srv/storage/dev/projects` 的符号链接，后者在另一块盘（nvme0n1p1）上，`rename(2)` 跨文件系统返回 EXDEV，SFTP v3 只能报笼统的 Failure。修复：SFTP rename 失败后经 mux 在服务器上执行 `mv --`（参数单引号转义，有单元测试覆盖怪异文件名）。自测增加跨文件系统的场景：`/tmp` 里建一个指向 `/dev/shm`（tmpfs）的符号链接目录，把文件拖进去，日志里先出现 rename 失败、再由 mv 完成，文件确实到达目标；`/tmp` 和 `/dev/shm` 下的测试目录都已清理。
- **传输使用独立连接**（可选，默认关）：传输改用自己的 ControlMaster（`x-%C`）和 BatchMode，窗口恢复为 16；无法免密认证时退回共用连接；退出 app 时关闭。实测（300 MiB）：

| 方案 | 上传 | 上传期间回显 p50 | 下载 | 下载期间回显 p50 |
|---|---|---|---|---|
| 共用连接，窗口 4（默认） | 40.6 MiB/s | 17.8 ms | 60.7 MiB/s | 10.6 ms |
| 独立连接，窗口 16 | 36.5 MiB/s | 13.3 ms | 66.9 MiB/s | 20.7 ms |

  下载跑满时瓶颈在链路本身，独立连接不能让按键免于排队，所以默认关闭，设置里的说明也照实写。

- **本地终端标签**（作者：终端应该默认就能连本机）：会话模型改为“远程主机或本机”。会话列表顶部是“本机”；启动和新建窗口时默认打开本地标签（设置项“启动时打开本地终端”）；“新建会话”页有“打开本地终端”按钮；本地标签里 ⌘T 新开本地标签，⌥⌘T 随时新建本地终端。本地 shell 退出视为正常结束。截图确认：启动即进入本机 zsh。
- **作者反馈：滚动时行被标成高亮；拖动时文件夹被自动展开**。
  - 高亮：悬停背景靠 mouseEntered/mouseExited 维护，但滚动时行在静止的指针下移走，收不到 exited，行视图复用后也带着旧状态。改为在滚动、行位置变化、复用时按指针实际位置重新计算。
  - 自动展开：NSOutlineView 在拖动悬停时会展开文件夹（spring-loading），没有公开开关；改为拖动经过面板期间，`shouldExpandItem` 一律拒绝，落点只做高亮。
  - 验证：Debug 自测 `-selfTest panel`（本机标签，不碰服务器）。人为给 6 行设置悬停后滚动，旧代码残留 5 行，新代码为 0；模拟拖动进入后请求展开被拒，拖动离开后展开成功。
- **作者反馈：退出很卡；拖进嵌套目录后整棵树折叠**。
  - 退出：原实现返回 `terminateLater`，在主线程 Task 里关闭 master，并想用 2 秒做上限。实际有两个错误：一是 `await (关闭, 计时)` 要等两者都完成，每次退出至少 2 秒；二是退出请求如果发自主队列上的代码（自测里就是这样，libghostty 的退出动作也是），AppKit 等待回复期间主队列无法执行，Task 永远不运行，进程卡死（自测中 5 分钟未退出，采样确认）。改为在 `applicationShouldTerminate` 里同步、并行执行 `ssh -O exit`，最多等 1.5 秒。实测（连着 debian_NAS）：从请求退出到退出 41 ms，master 已关闭。
  - 目录树：文件操作后，如果刷新的是当前所在的那一层，原代码走重新进入目录，整棵树被重建。改为原地合并：同名项复用原节点（保留已加载的子目录），只增删有变化的项，再恢复原先展开的目录。Debug 自测 `-selfTest treeKeep <目录>`（本机临时目录）：展开 A、A/B、C 后把 f 拖进 A/B，再拖进 C。旧代码第一步之后全部折叠，新代码三个目录始终保持展开。
- **作者反馈：把文件从嵌套目录拖出来时 app 崩溃**。崩溃报告：`-[KeyOutlineView draggingEnded:]: unrecognized selector`。上一轮为禁止拖动时自动展开，在 KeyOutlineView 里重写了几个拖动目标方法并调用父类实现，但 NSOutlineView 并没有实现 `draggingEnded:`（脚本核实：其余几个都有）。子类实现了这个方法，AppKit 就会在拖动结束时调用；转发给父类时抛出异常，app 崩溃。上一轮的自测只调用了拖入和拖离，没有覆盖拖动结束，所以没测出来。修复：父类确实实现时才转发。`-selfTest panel` 增加了 AppKit 结束拖动时的调用序列：旧代码在这一步崩溃退出，新代码正常。
- **作者：不能拖到最外层（当前目录）**。第一次修拖动时把落点限定为文件夹行，当前目录就没有地方可以放了。改为按指针位置定目标：文件夹行是这个文件夹，文件行是它所在的文件夹，顶层空白处或顶层行之间是当前目录。`-selfTest treeKeep` 增加三步：从 C 拖到顶层成功；已在顶层的再拖到顶层被拒；拖到 A 里的文件行，进入 A。全程展开状态保持不变。
- **拖到终端插入路径**（作者提出）：文件面板的行（远程或本机）和访达的文件拖到终端上，在提示符处插入加好引号的路径。引号规则有单元测试，并用 `/bin/sh` 读回验证与原路径一致（空格、单引号、`$`、中文、通配符、反斜杠）。Debug 自测 `-selfTest termDrop`（连着 debian_NAS）：先在终端里输入 `printf '%s\n' `，再把面板里第一个文件行真实生成的拖拽内容交给终端视图，然后补上 ` > /tmp/carterm-droptest` 并回车；经 SFTP 读回的内容就是该行的路径。测试文件已删除。
- **本地标签的文件面板**（作者：连本机时左侧不显示本机目录树）：面板抽出 `FileBackend`，远程走 SFTP，本机走 FileManager，界面和操作共用（见设计文档 §6.4）。跟随目录读前台进程的 cwd，不需要 shell 集成。开发中发现 `FileManager.attributesOfItem` 在 home 下某个项目上卡死主线程（sample 显示阻塞在读扩展属性），改为 `lstat`/`stat` 并在后台列目录。截图确认：本地标签执行 `cd /usr/share` 后，面板自动切到 `/usr/share`。

## 待做

- ~~打包、“关于”窗口、README、LICENSE 与第三方声明~~（2026-11-24 完成，见下）。
- README 截图：截图会带出主机列表与本机路径，留给作者自己挑选后补上。

## 2026-11-24：收尾、发布流水线与第一档功能

### 作者决定

- 发布物为 dmg，面向 macOS 15 及以上；推送 `v*` tag 时由 GitHub Actions 构建并发布到该 tag 的 Release（推送由作者操作）。Homebrew tap 暂不做。
- 第一档功能全部实现；搜索参考 WindTerm，每个终端一份。

### 发布

- **最低系统改为 macOS 15**（`project.yml`、`Package.swift`、`LSMinimumSystemVersion`）。另一个依据：libghostty 预编译包里的 `libcxx-verbose-abort-compat.o` 本身就是按 minos 15.0 编译的。
- **`make dist`**：Release 构建 → ad-hoc 签名 → `codesign --verify --deep --strict` → `Scripts/dist/make-dmg.sh` 生成 `build/dist/carTerm-<版本>.dmg`（`CarTerm.app` + 指向“应用程序”的链接，UDZO 压缩，约 4.5 MB）和 `.sha256`。实测：挂载后 app 版本号 0.1.0、`LSMinimumSystemVersion` 15.0、二进制 minos 15.0、arm64、`Signature=adhoc`、校验通过；给 dmg 加上隔离属性模拟浏览器下载，拷出的 app 被 `spctl` 拒绝（预期，README 写了放行方法），去掉隔离属性后正常启动。
- **`.github/workflows/release.yml`**：`v*` tag 或手动触发（填已有 tag）→ `macos-26` runner → 选用已安装的最高版本 Xcode（不低于 26）→ `brew install xcodegen` → `make test` → `make dist VERSION=<tag 去掉 v>` → `gh release create`（已存在则覆盖上传）。Release 说明取自 `Scripts/dist/release-notes.md`。**未在 GitHub 上实际运行过**（仓库还没有远程）；本地验证了 YAML 解析、选 Xcode 的脚本片段和版本号截取，`make test`、`make dist` 本身在本机通过。GitHub 当前 `macos-26` 镜像默认 Xcode 26.6，Xcode 27 处于预览；项目只在 Xcode 27.2 上构建过，第一次运行时如果 Xcode 26 编不过，把 `runs-on` 或选 Xcode 的规则改为预览版 Xcode 27。
- **README、LICENSE（MIT）、THIRD_PARTY_NOTICES.md**：第三方声明列出 Ghostty、libghostty-spm（含完整 MIT 文本），以及从 libghostty 二进制中识别出的字体和库（JetBrains Mono、Symbols Nerd Font、Kawkab Mono、FreeType、zlib、libpng、Oniguruma、simdutf、Highway、Wuffs、libxev、uucode）。LICENSE 与声明一起打进 app 的 Resources。
- **“关于 carTerm”**：标准关于面板，加上 libghostty 版本和两个链接（许可证、第三方声明）。

### 第一档功能

| 功能 | 验证 |
|---|---|
| 终端内搜索（⌘F / ⌘G / ⇧⌘G / ⌘E，Esc 关闭） | `-selfTest search`：标签 A 搜 `wombat` 得 1/3，新标签 B 搜 `kangaroo` 得“共 2”；A 隐藏期间状态不变，切回后搜索栏仍在、关键词与计数不变；关闭 A 的搜索不影响 B；真实 ⌘F 键事件由终端的 libghostty 快捷键处理并打开 A 的搜索栏、焦点进入输入框；底部本地 Shell 的搜索独立（“无匹配”）。截图确认：搜索栏在右上角，匹配项黄色高亮 |
| 多行粘贴确认 | `-selfTest paste`（真实剪贴板，结束后恢复）：“总是”模式弹出“粘贴 2 行文本？”，取消后命令未执行，确认后执行；默认模式在 zsh（bracketed paste）里不询问；“从不”不询问；`/bin/sh`（无 bracketed paste）里默认模式询问，取消后未执行 |
| 主机颜色标记 | `-selfTest color`（两个临时别名，结束后删除）：截图确认红、蓝标签顶部色条和底色，当前红色主机的状态栏为红色调；存取有单元测试 |
| 快捷命令（⌥⌘5） | `-selfTest quick`（结束后恢复原列表）：“回车”命令在本地标签执行，“不回车”命令只输入不执行；截图确认列表与底部按钮 |
| 文件面板：隐藏文件 / 权限 / 收藏 | `-selfTest files`，本机临时目录与 debian_NAS 的 `/tmp/carterm-filestest` 各跑一遍：关闭隐藏文件后 `.dot`、`.inner` 消失且展开的 `sub` 保持展开，再打开恢复；`plain` 权限 640 → 755，行信息同步；收藏添加后再移除，存储恢复原状；测试目录已删除（服务器上 `ls` 确认不存在） |

单元测试新增：粘贴确认三种模式的配置行、主机颜色与旧数据兼容、快捷命令与收藏的存取、`FileMode`（保留特殊位、解析八进制、格式化）。

### 未能自动验证、需要作者确认

- GitHub Actions 的实际运行（需要推送仓库与 tag）。
- 在 macOS 15 真机上安装 dmg（本机是 macOS 27）。
- 权限对话框、快捷命令编辑框的外观（AppKit 的离屏截图画不出 NSAlert 的文字，只确认了逻辑）。
