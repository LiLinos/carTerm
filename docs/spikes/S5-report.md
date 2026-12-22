# S5：用 Sparkle 自动增量更新

日期：2026-12-22。macOS 27.3，Sparkle 2.11.0。代码在 `Spikes/S5-sparkle/`。**状态：完成，可行。**

## 要回答的问题

1. 没有开发者账号（ad-hoc 或自签名）的 app，Sparkle 能不能更新它自己？
2. macOS 会不会用“App 管理”拦下来？
3. 更新后，已给的隐私授权还在不在？
4. 增量包有多大？坏包、假包会怎样？

## 做法

一个没有窗口的小 app（bundle id `dev.carterm.UpdateSpike.*`）装进 `/Applications`，用 `open` 启动（系统把它当作独立的 app，不沾终端的权限），从 localhost 的更新源在后台查到新版、下载，退出时安装。EdDSA 测试密钥和自签名证书都在 `out/`（不入库），证书在单独的钥匙串里，不动登录钥匙串，也不设为受信任。Sparkle 只留 arm64，去掉 XPC 服务。

## 结果（自动）

| 情形 | 结果 |
|---|---|
| A ad-hoc → ad-hoc，增量 | 更新成功，只下载增量 |
| B ad-hoc → ad-hoc，完整包 | 更新成功 |
| C 自签名 → 自签名，增量 | 更新成功 |
| D ad-hoc → 自签名，增量 | 更新成功：已有的签名方式可以换 |
| E 增量损坏 | 自动改下完整包，更新成功 |
| F 完好、但不是用我们的密钥签的包 | 拒绝（4005 / 3002），仍是旧版 |
| K EdDSA 密钥丢失，换新密钥、证书不变（自签名） | 更新成功 |
| L 同 K，但开了 `SUVerifyUpdateBeforeExtraction` | 拒绝：只认 Developer ID 的团队标识 |
| N 同 K，但是 ad-hoc 签名 | 拒绝：两版签名对不上 |

成功的几项，装好的 app 与新版逐文件一致，签名校验通过。

- **增量大小**（用已发布的 carTerm 实测）：0.7.11 → 0.7.12 为 0.36 MB，0.7.8 → 0.7.12 为 0.64 MB；完整 dmg 8.1 MB。
- **签名身份**：ad-hoc 的签名要求是 `cdhash …`，每版不同；自签名是 `identifier … and certificate leaf = H"…"`，两版相同。授权按签名要求记录，自签名因此能保留（见手动验证）。
- **App 管理**：以上过程中 `tccd` 没有查过 `kTCCServiceSystemPolicyAppBundles`，没有弹窗。但对照实验里，另一个 app 往这种 app 里写文件同样放行，说明本机直接放进去的 app 不受这项保护；**不能**据此推断从网上下载并放行的 app。
- 完整包默认先解压、再验签（F 的日志）。可以用 `SUVerifyUpdateBeforeExtraction` 改成先验签，但那样丢了 EdDSA 密钥就无法补救（L），所以不开。
- 更新包用 zip，不用 dmg：Sparkle 解 dmg 时调用 `hdiutil`（技术方案 §9.3 的问题）。

## 手动验证（2026-12-22，作者）

`manual.sh` 生成带隔离标记的 dmg，作者用 Finder 把 app 拖进“应用程序”、放行后打开自签名的 `UpdateSpikeFixed`，允许访问“桌面”，再点安装更新：

- 更新成功并自动重开为版本 2，签名有效，新版不带隔离标记，不用再放行一次。
- **没有被“App 管理”拦下**：日志里没有这个 app 或 Sparkle 安装程序的 `SystemPolicyAppBundles` 请求。
- **授权保留**：版本 1 读“桌面”等了 2.1 秒（弹窗询问），版本 2 用时 0.0 秒，没有再问。

ad-hoc 的对照 app 没有运行；它换版后授权失效已有实例（技术方案 §9.5，0.2.1 的屏幕录制），发布版也不再用 ad-hoc。

## 结论

用 Sparkle 加固定的自签名证书，没有开发者账号也能自动增量更新，用户只需首次放行一次，授权跨版本保留。
