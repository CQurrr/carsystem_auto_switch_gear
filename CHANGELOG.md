# 更新日志

> 版本对应关系：GitHub Release `v1.0` 为手机内原版模块（`module.prop` 1.1.0 / versionCode 3）；`v1.1` 为优化版（同内部版本号，便于对照）；`v1.2` 升至 1.2.0 / versionCode 4；`v1.3` 升至 1.3.0 / versionCode 5；`v2.0.0` 统一品牌与模块标识，versionCode 6。

## v2.0.0

**破坏性更名版本**：统一 CarGear 品牌与模块标识；运行逻辑与 v1.3.0 相同。

- 项目名、GitHub 仓库、`module.prop` 显示名统一为 **CarGear**；模块 ID 改为 `CarGear`。
- 系统路径改为 `/data/adb/modules/CarGear`、`/data/adb/CarGear`；服务名改为 `cargear_usb_event` / `cargear_usb_wake`；initrc 文件改为 `initrc/CarGear.rc`。
- `module.prop` 显示名为 `CarGear v2.0.0`，版本 2.0.0 / versionCode 6。
- 发布资产改为 `CarGear.zip`、`CarGear_source.zip`；README 标题、下载链接和模块列表入口同步更新。
- **v1.x 不能直接覆盖升级到 v2.0.0**：请先卸载旧版模块并重启，再安装 CarGear v2.0.0；旧状态和档位设置不会自动迁移。

## v1.3

修复 v1.2 在非 accessory USB 模式下无车机时等待 120 秒的问题，仍不新增常驻进程。

- `event.sh`
  - 增加 `SHORT_SETTLE_TIMEOUT`（默认 10 秒）。
  - 无 CarLife、无 `active`/`pending`，且当前 `sys.usb.state` / `sys.usb.config` 不含 `accessory` 时，只做短探测，不再等满 `settle_timeout`。
  - 等待期间如果属性变为包含 `accessory`，立即把等待上限扩展到完整的 `settle_timeout`，避免误判 AOA 瞬态。
  - 保留 `accessory` 车机的完整 120 秒等待、连续 3 次 USB 断开退出、CarLife 进程确认和 pending/恢复逻辑。
  - event.log 增加 short probe / extend / 实际超时秒数记录，便于后续排查。
- WebUI
  - 等待时间说明明确只用于 accessory 车机；PC/OTG/充电器等非 accessory 场景只做短探测。
- 其它
  - `module.prop` 升至 `1.3.0` / `versionCode 5`。
  - 本地脚本测试已验证：非 accessory 短探测退出、accessory 车机正常连接、属性从非 accessory 延迟变为 accessory 时延长等待。
  - 尚未在手机上重新刷入做实车回归；需要再次确认车机连接/断开。

## v1.2

基于 v1.1 的下一版健壮性与诊断修复，仍保持无 App、无常驻进程。

![v1.2.0 改动](./docs/CHANGELOG-v1.2.0.png)

- 写档位与失败恢复
  - 恢复档位写入方式改回 v1.0 的原地写入，不再使用临时文件 `mv`，避免替换 inode 后 Uperf 的 `switchInode`/inotify 监听失效。
  - 写档位失败不再清掉 `active`、不再立即回退退出：保留 `active` 和 `restore_gear`，写 `pending=apply` / `pending=restore`。
  - 连接时写入失败：在当前连接循环中持续重试（`pending=apply`），成功后再清理；不再产生“写失败后丢失恢复信息”的状态。
  - 断开恢复写入失败：保留 `active` 与 `pending=restore`，下一次事件触发时重试；不会因为一次写失败把恢复目标丢掉。
- 触发与诊断
  - 新增独立的短命 `cargear_usb_wake` 服务（`event.sh wake`），不获取主服务锁；主服务等待/连接期间的新属性触发也能记录 `WAKE`。
  - 成功连接的门铃记录改为在连接确认时重新采样 `sys.usb.state` / `sys.usb.config`，不再复用唤醒瞬间的旧快照。
  - 每次唤醒只缓存一次初始 `pidof` / `getprop`；等待循环仍会周期性重新检测 CarLife。
  - 等待 CarLife 时连续 3 次读到 USB `DISCONNECTED` 才退出，兼顾拔线快速退出和 AOA 重新枚举时不误退。
  - `active` 残留但 CarLife 不存在时，恢复档位后继续等待/检测，不再直接退出，避免开机已连车或短暂重连时错过 CarLife。
- WebUI
  - 合并读取增加 `pending`，显示「已连接·写入待重试」「恢复待重试」警告状态；修正 active/connected 的显示语义（active 残留时不再显示为正常连接）。
  - 新增独立 wake 服务后，门铃唤醒记录能覆盖更多真实触发。
- 其它
  - `module.prop` 升至 `1.2.0` / `versionCode 4`。
  - README、VERIFICATION、CHANGELOG 同步更新。
  - 新增 `docs/FLOWCHART.md`：覆盖 init 触发、WAKE 诊断、主服务状态机、等待/连接/恢复流程、pending 状态转移、错误回退和重建机制。
  - v1.2.0 真车连接/断开实测记录（2026-12-30）已补充到 `docs/VERIFICATION.md`；实测确认 `sys.usb.config=accessory,adb` 门铃、CarLife 进程确认、Uperf 原位切换和断开恢复。
  - 补充 PC/USB 模式验证：默认 `mtp,adb` 不触发；`midi` 与网络共享 `rndis` 会触发主服务并在无 CarLife 时等待 120 秒（`midi` 已实测超时，`rndis` 拔线后按连续断开退出）。该问题列入 v1.3 的 accessory 值判断优化。
  - 补充 OTG U盘与普通充电器验证：两者都不会改变 `sys.usb.state/config` 或触发模块，Uperf 保持原档位。

## v1.1

基于 v1.0 的健壮性与资源开销优化，检测架构与门铃/确认信号保持不变，`SETTLE_TIMEOUT` 仍为 120 秒。

- `event.sh`
  - 恢复档位优先取 `last_normal`，避免连接等待窗口内 Scene 改写档位污染恢复值；`write_mode` 改为原子写，写入失败时回退并退出，不再出现「假连接」。
  - 残留 `active` 且 CarLife 进程已不存在时，恢复档位后立即退出，不再白等 120 秒。
  - 互斥锁在 PID 存活检查基础上增加 `/proc/$OLD_PID/cmdline` 校验，防止 PID 复用导致永久锁死。
  - 日志截断由每次写日志都 `tail + mv` 改为超过 220 行才截断，减少 fork 开销。
- `webroot/index.html`
  - 刷新时的 4 次 `ksu.exec("cat ...")` 合并为 1 次命令调用，降低 root 桥接开销。
  - 增加 CarLife 进程状态字段用于提示 `active` 残留，新增「立即重检」与「查看最近事件日志」。
- 实车门铃诊断与等待时间设置：
  - `event.sh` 每次唤醒记录 `sys.usb.state` / `sys.usb.config` 快照及较上次的变化源到 `doorbell.log`；仅在成功确认车机连接时追加 `CONNECTED` 行并更新 `doorbell` 摘要（不检查断开），供下次真车实连后优化连接判读。
  - WebUI 显示「最近成功连接的门铃」与最近 3 条门铃唤醒记录；新增「车机确认等待时间」设置项（默认 120 秒，范围 10–600 秒，保存到 `settle_timeout`）。
- 仓库规范化：README 精简，实机验证资料移至 `docs/VERIFICATION.md`；提供 `build.sh` 与 GitHub Actions 构建校验。

## v1.0

手机内已安装并验证的原版模块（对应 `module.prop` 1.1.0 / versionCode 3）。

- KernelSU `initrc` 属性事件触发，无常驻守护进程；`sys.usb.state` / `sys.usb.config` 门铃 + `pidof com.baidu.carlife.oppo` 确认车机。
- 连接车机时自动切换 Uperf 档位，断开后恢复连接前档位，连接期间每 2 秒纠偏抵抗 Scene 写回。
- 提供模块 WebUI 四档设置与卸载恢复脚本。
