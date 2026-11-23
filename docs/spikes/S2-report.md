# S2 连接复用与 SFTP 实验报告

| | |
|---|---|
| 日期 | 2026-11-23 |
| 代码 | `Spikes/S2-sftp/`（SwiftPM：`SFTPCore` 库 + `s2sftp` 命令行 + 测试；`bench.sh`、`r5-master-ready.sh`） |
| 结论 | **通过**。全程无二次认证；吞吐上传为系统 `sftp` 的 98%，下载为 106%。另发现 §5.1 关于 `BatchMode=yes` 的假设不成立，已找到修正方式 |

## 1. 环境

| 项 | 版本 |
|---|---|
| 工具链 | Xcode 27.2 自带 Swift **6.4.2**（`xcrun swift`）。注意 PATH 中 `~/.swiftly/bin/swift` 是 6.2，与 Xcode SDK 不匹配（`unknown argument: '-target-arch-variant'`），构建一律用 `xcrun swift` |
| 本机 | OpenSSH_10.5p1；测试用 `/usr/libexec/sftp-server` |
| 服务器 | OpenSSH 9.2p1，`/usr/lib/openssh/sftp-server` |
| 网络 | Tailscale（100.95.104.32） |

## 2. 做了什么

- `SFTPCore`
  - `Wire`：大端整数、`string`、ATTRS 的编解码；`PacketFramer` 把任意切分的字节流还原成完整报文。
  - `ProcessTransport`：启动 `ssh -s … sftp`（或本机 `sftp-server`）。专用读线程阻塞读 stdout，整包写入加锁串行。
  - `SFTPClient`：`INIT/VERSION` 握手解析扩展；请求表 `[request-id: CheckedContinuation]` 由读线程直接按 id 唤醒；EOF 时所有等待者以 `connectionLost` 失败。实现了 REALPATH、STAT/LSTAT/FSTAT、SETSTAT、OPEN/CLOSE/READ/WRITE、OPENDIR/READDIR、MKDIR/RMDIR/REMOVE/RENAME，以及 `posix-rename@openssh.com`、`limits@openssh.com`。
  - `Transfer`：§6.3 的流水线下载（`.part` 文件、`pwrite` 按偏移写、短读补齐、完成后改名并恢复 mtime）和上传（`.<name>.carterm-part`、设置 mtime、`posix-rename` 覆盖）。
- `s2sftp`：`info / ls / get / put / rm`，只接入已有 master，自己从不认证。
- 测试（`xcrun swift test`，16 项全部通过）
  - 9 项编解码单元测试：大端、UTF-8 字符串、ATTRS 往返、截断输入、逐字节喂入的分帧、超长报文拒绝、§5.1 命令行。
  - 7 项对本机 `sftp-server` 的集成测试：握手、中文/空格/`%` 目录名、NO_SUCH_FILE、三种块大小/窗口组合下 5 MB 往返且内容与 mtime 一致、覆盖已有目标、空文件、连接关闭后请求失败。

## 3. 通过标准逐项结果

### 3.1 接入已有 master、握手、列目录

- `ssh -v` 显示 SFTP 进程只有 `mux_client_request_session: master session id: 2`，没有 `Connecting to` 或 `Authenticated`，**未进行二次认证**。
- 经 master 的 SFTP 握手耗时 19–69 ms（典型 20–30 ms）。
- 服务器扩展：`copy-data, expand-path@openssh.com, fstatvfs@openssh.com, fsync@openssh.com, hardlink@openssh.com, home-directory, limits@openssh.com, lsetstat@openssh.com, posix-rename@openssh.com, statvfs@openssh.com, users-groups-by-id@openssh.com`。
- `limits@openssh.com`：packet 262144，read/write **261120**，handles 1019。
- 列出 `/home/linos` 正常（19 项）。

### 3.2 100 MiB 上传下载与吞吐

两种客户端都通过同一个 master，计时包含进程启动与握手，每次传输都核对本地和远端的 SHA-256（全部一致）。数据保存在 `Spikes/S2-sftp/out/bench-*.txt`。

**第一组**（3 轮，固定顺序，中位数，MiB/s）

| 客户端 | 上传 | 下载 |
|---|---|---|
| 系统 `sftp`（默认 `-B 32768 -R 64`） | 38.1 | 68.0 |
| s2 块 32 KiB × 窗口 16 | 33.3 | **37.2** |
| s2 块 32 KiB × 窗口 64 | 36.8 | 56.2 |
| s2 块 255 KiB（limits）× 窗口 16 | 35.5 | 58.2 |
| s2 块 255 KiB（limits）× 窗口 64 | 36.1 | 58.8 |

下载方向波动大（同一客户端 46–76 MiB/s），且第一组系统 `sftp` 总是先跑。第二组改为每轮交替先后顺序，只对比推荐配置：

**第二组**（6 轮，交替顺序，中位数，MiB/s）

| 客户端 | 上传 | 下载 |
|---|---|---|
| 系统 `sftp` | 38.0 | 71.2 |
| s2 块 255 KiB × 窗口 16 | 37.3（**98%**） | 75.5（**106%**） |

结论：
- 上传受链路上行带宽限制，各配置相差不大。
- 下载需要足够的在途数据量。32 KiB × 16（512 KiB 在途）只有约 54%；在途达到 2 MiB 以上（32 KiB × 64 或 255 KiB × 16）后与系统 `sftp` 持平或略高。
- §6.3 的设计（块大小取 `limits` 通告值，16 个未决请求）达标。"缺省 32 KiB"只在服务器不通告 `limits` 时使用，此时应把窗口提高到 64。

## 4. 发现的问题与实测差异

### 4.1 `BatchMode=yes` 不能保证"master 不可用时立即失败"（与 §5.1 不符）

master 不存在时，`ControlMaster=no` 的 ssh 会**回退为直连并自行认证**：

```
debug1: Connecting to 100.95.104.32 [100.95.104.32] port 22.
Authenticated to 100.95.104.32 ([100.95.104.32]:22) using "publickey".
```

`BatchMode=yes` 只禁止交互式认证：公钥或 agent 用户会悄悄建立第二条连接（违背"共用一条连接"），密码用户则失败。

**修正**：SFTP 命令行增加 `-o ProxyCommand=/usr/bin/false`。
- mux 路径不使用 ProxyCommand，master 存在时行为不变（已验证 `mux_client_request_session`）。
- master 不存在或 socket 残留时，ssh 立即失败（rc=255，约 20 ms）。
- 命令行上的 ProxyCommand 优先于 config 中的 `ProxyJump`（`ssh -G` 显示 `proxycommand /usr/bin/false`），对使用 ProxyJump 的主机同样有效。
- `-O check` 等控制命令不受影响。

### 4.2 R5：master 就绪时机（`r5-master-ready.sh`）

| 事件 | 时间（相对启动终端 ssh） |
|---|---|
| 就绪前的 SFTP 尝试 | 约 21 ms 后失败：`Connection closed by UNKNOWN port 65535`，不挂起 |
| `-O check` 首次成功 | 325–385 ms（公钥认证，3 次测量） |
| 之后 SFTP 握手 | 19–69 ms |
| 终端 ssh 退出后 | master 仍在（ControlPersist） |

第 1 次测量中，提前尝试的 SFTP 成功了，原因是上一个 master 在 `-O exit` 后尚未完全退出。§5.3 的"每 300 ms 轮询 `-O check`"足够。

### 4.3 master 崩溃（`kill -9`）留下的 socket

- socket 文件残留，`-O check` 报 `Connection refused`，rc=255。
- SFTP（带 4.1 的修正）在 15 ms 内失败，stderr 含 `Control socket connect(...): Connection refused`，可直接用于状态机判断。
- 新启动的终端 ssh（`ControlMaster=auto`）会自动清理残留 socket 并成为新 master，§5.3 的"重连即重新建立会话"可行，app 无需自己删 socket。

### 4.4 其他

- 主动 `close()` 之后再发请求，旧实现会从已关闭的 `FileHandle` 取 fd，抛出 ObjC 异常导致崩溃；已由测试发现并修复（transport 记录关闭状态）。M2 照此处理。
- SFTP v3 不规定字符编码。spike 按 UTF-8 解码路径，非法序列会被有损替换；M2 应同时保留原始字节。
- 请求表用 `NSLock` 保护，读线程直接 resume continuation，未经 actor 跳转。Swift 6.4 禁止在 async 上下文调用 `NSLock.lock()`，需用 `withLock`。§6.2 写的是 actor，M2 可以保留"actor 对外 + 内部锁保护请求表"的结构。

## 5. 对方案的修改建议

1. §5.1 SFTP 命令行加 `-o ProxyCommand=/usr/bin/false`，并改写 `BatchMode=yes` 的说明。（已更新文档）
2. §5.3 写入实测就绪时间与残留 socket 行为。（已更新文档）
3. §6.3：块大小取 `limits` 通告值、窗口 16；服务器不通告 `limits` 时用 32 KiB × 64。（已更新文档）
4. §9.1 / 常用命令：SwiftPM 构建和测试一律用 `xcrun swift`；更正 S1 报告中的 Swift 版本。（已更新）
5. R6（经 mux 的 SFTP 吞吐）在本链路上不构成风险。R7（传输时的终端按键延迟）未在 S2 测量，留到 M2 验收。
