# 车联智档 (CarGear)

连接车机时自动把 Uperf 切换到所选档位，断开后恢复到连接前的档位。

> 内部模块 ID 仍为 `carsystem_auto_switch_gear`，以便旧版可以直接覆盖升级；GitHub 仓库路径也暂保持不变。

- **无 App**：只通过 root 管理器安装模块。
- **无常驻守护进程**：由 KernelSU `initrc` 注入的属性事件驱动，空闲时等待事件的是 Android init。
- **有 WebUI**：显示当前档位、设置连接车机时的档位与等待时间，并展示门铃/成功连接诊断信息。
- 当前版本：`v1.3`（对应 `module.prop` 1.3.0 / versionCode 5；v1.2 加入 pending/独立门铃，v1.1 为优化版，v1.0 为手机内原版，见 [CHANGELOG.md](./CHANGELOG.md)）。

详细运行流程图、状态机、出错回退与重建机制见 [docs/FLOWCHART.md](./docs/FLOWCHART.md)。

## 用途

- 有线 Car+ / CarLife+ 通过 USB AOA 接入车机时，自动把 Uperf 切到指定档位（省电 / 均衡 / 性能 / 极速）。
- 断开后恢复到连接前的档位，避免影响日常使用。
- 连接期间如果 Scene 写回其他档位，临时事件服务会每 2 秒检查并纠正。
- 连接期间只有临时事件服务在运行；空闲时没有本模块的 shell / logcat 进程。

## 先决条件

1. **KernelSU 系 root 管理器**，支持模块 `initrc/` 注入（已验证：ReSukiSU）。参考 [KernelSU 模块开发指南](https://kernelsu.org/zh_CN/guide/module.html)。
2. **标准启动模式**：`runtime_mode: built-in`、`lkm: false`、`late_load: false`。`late-load` 下 initrc 注入不可用；root 管理器里「禁用模块 init.rc / custom rc」需保持关闭禁用。
3. **Uperf** 使用 `/sdcard/Android/yc/uperf/cur_powermode.txt` 作为档位文件；已确认档位：`powersave`、`balance`、`performance`、`fast`，恢复时还允许 `auto`、`pedestal`、`crazy`。
4. **车机连接通道**：有线 Car+ / CarLife+，USB AOA accessory，以 `com.baidu.carlife.oppo` 进程存在作为车机在线确认。其他通道（CarLink、无线 CarPlay、蓝牙）需调整检测。
5. 安装后需要**重启一次**，让 initrc 在开机时注入。

实机验证环境、完整日志证据与检测候选排序见 [docs/VERIFICATION.md](./docs/VERIFICATION.md)。

## 安装

1. 从 [Releases](https://github.com/CQurrr/carsystem_auto_switch_gear/releases) 下载 `carsystem_auto_switch_gear.zip`。
2. 在 root 管理器里进入「模块」→ 从本地安装。
3. 重启手机。
4. 在模块列表里进入 **车联智档 (CarGear)**（内部 ID 仍为 `carsystem_auto_switch_gear`），打开 **WebUI**。

安装后如果 initrc 没有触发，可执行：

```sh
su -c 'ksud initrc refresh'
```

然后再次重启。确认 `/metadata/vold/ksu/modules.rc` 中包含 `carsystem_usb_event` 和 `carsystem_usb_wake`，且当前不是 late-load 模式。

## WebUI 使用

- **当前档位**：只读，实时显示 Uperf 当前档位；连接车机时提示断开后恢复的目标档位。
- **连接车机时使用**：四档选择；未连接时只保存，连接中修改约 2 秒内生效。默认 `performance`。
- **门铃与连接诊断**：
  - 「最近成功连接的门铃」：显示最近一次确认车机时**重新采样**的 `sys.usb.state` / `sys.usb.config` 最终快照、门铃变化源与等待耗时；只在确认连接时更新，不记录断开。
  - 「门铃唤醒记录」：最近 3 条 `WAKE` / `CONNECTED` 记录。`WAKE` 由独立的短命诊断服务记录，主服务在等待/连接时也不会漏掉后续属性触发。
  - 「车机确认等待时间」：默认 **120 秒**，可设为 10–600 秒，保存到 `settle_timeout`，仅用于 accessory 车机触发的等待。无 CarLife 且无 `active`/`pending` 的非 accessory USB 模式只做短探测。
  - 「立即重检」手动刷新；展开「查看最近事件日志」读取 `event.log` 末 20 行。
  - 状态提示：`active` 残留而 CarLife 已退出时显示「状态残留」；连接时写入档位失败显示「已连接·写入待重试」；断开恢复写入失败显示「恢复待重试」。

WebUI 打开时每 1.5 秒刷新一次，刷新只发起 1 次 root 命令；关闭页面后不刷新。它不负责后台检测。

## 原理

### 1. initrc 属性触发

模块包含 [`initrc/carsystem_auto_switch_gear.rc`](./initrc/carsystem_auto_switch_gear.rc)，开机时由 KernelSU 注入。它定义两个短命服务（主事件服务 + 轻量门铃服务）和四个属性触发条件：

- `on property:sys.usb.state=*`
- `on property:sys.usb.config=*`
- `on property:sys.boot_completed=1`
- `on property:sys.user.0.ce_available=true`

属性变化时，系统 init 同时尝试启动两个服务：

- `carsystem_usb_wake`：执行 `event.sh wake`，只记录唤醒瞬间的属性/进程快照，不获取 `event.lock`，所以主服务等待或连接期间的新属性触发仍能留下 `WAKE` 记录。
- `carsystem_usb_event`：主服务，负责等待/确认 CarLife、切换/保持档位、写入 pending 状态和断开恢复。

普通 USB 事件只是「门铃」；真正确认连接的是 CarLife 进程。

```rc
service carsystem_usb_event /system/bin/sh /data/adb/modules/carsystem_auto_switch_gear/event.sh
    user root
    group root
    oneshot
    disabled
    seclabel u:r:ksu:s0
    environment PATH /data/adb/ksu/bin:/system/bin:/system/xbin

service carsystem_usb_wake /system/bin/sh /data/adb/modules/carsystem_auto_switch_gear/event.sh wake
    user root
    group root
    oneshot
    disabled
    seclabel u:r:ksu:s0
    environment PATH /data/adb/ksu/bin:/system/bin:/system/xbin
```

使用 `/system/bin/sh` 显式启动，避免依赖模块文件的执行位。

### 2. 连接流程（`event.sh`）

1. `carsystem_usb_wake` 每次唤醒读取一次 `sys.usb.state` / `sys.usb.config` 和 `pidof`，与上次快照比较后写 `doorbell.log` 的 `WAKE` 行；主服务不拿锁也能看见这些触发。
2. 主服务用 `event.lock` 互斥，并校验 PID 对应 `/proc/$OLD_PID/cmdline` 含 `event.sh`，避免连续触发启动多个实例或 PID 复用导致锁死。
3. 仅在 `sys.boot_completed=1` 后工作；读取 `settle_timeout`（默认 120 秒，合法范围 10–600）。
4. 读取 `car_gear`；首次为空或非法时默认 `performance`；读取 `active` 与 `pending`。
5. 若 `active` 存在但 CarLife 不存在：先尝试恢复档位。恢复成功会清 `active`；恢复失败则保留 `active` 和 `pending=restore`。恢复后不直接退出，而是继续走等待流程（USB 断开时按连续 3 次退出），避免开机已连车/重连时错过 CarLife。
6. 若暂时看不到 CarLife，等待分两档：
   - 当前 USB 属性包含 `accessory`：最多等待 `SETTLE_TIMEOUT` 秒；
   - 无 `active`/`pending` 且当前属性不含 `accessory`：只做 `SHORT_SETTLE_TIMEOUT` 短探测（默认 10 秒），避免 PC/网络共享/MIDI 等模式等满 120 秒；
   - 等待中如果检测到 `accessory` 属性，立即扩展到完整的 `SETTLE_TIMEOUT`；
   - 每 2 秒检查一次 `pidof`，连续 3 次读到 USB `DISCONNECTED` 才退出，避免 AOA 重新枚举中的短暂断开误退。
7. 确认连接后：用 `last_normal`（异常时回退当前档位/`balance`）保存恢复档位，写 `active=1`，**原地写入** Uperf 档位为 `car_gear`，并追加一条 `CONNECTED` 门铃记录；该记录使用**连接时重新采样**的 `sys.usb.state` / `sys.usb.config`，不是唤醒时的旧快照。
   - 写入失败时**不删除 `active`**，写入 `pending=apply`，在连接循环中持续重试；不再把一次临时写失败当成断开。
   - 写成功后清理 `pending`；`CONNECTED` 记录表示 CarLife 连接已确认，不代表 Uperf 写入成功，写入状态看 `pending` / WebUI。
8. **连接期间**：每 2 秒用 shell 内建 `read` 比较 Uperf 档位，Scene 写回时重新写为 `car_gear`；每 4 秒检查一次 CarLife 进程是否消失。写入失败只设置 `pending=apply`，连接循环继续重试。
9. CarLife 进程消失后：恢复 `restore_gear`（非法时用 `last_normal`，再不行用 `balance`）。
   - 恢复成功：清 `active` 和 `pending`。
   - 恢复失败：保留 `active` 和 `pending=restore`，下次事件触发继续重试。
10. 收到 `TERM` / `INT` 时也会先尝试恢复；写失败则保留待重试状态。

### 3. pending 状态

`pending` 文件只在写 Uperf 档位失败时出现：

- `pending=apply`：连接已确认，但车机档位没写进去；`active` 保留，连接循环会继续重试。
- `pending=restore`：断开后恢复档位没写进去；`active` / `restore_gear` 保留，下一次 USB/开机/CE 事件会再次恢复。

写档位改为原地 `>`，不再用临时文件 `mv`，因为 Uperf 的配置项叫 `switchInode`，其二进制包含 `inotify_add_watch` / `CreatePresetInode`；替换 inode 可能让 Uperf 收不到新模式。恢复档位优先取 `last_normal`，避免等待窗口内 Scene 改档污染恢复值。

### 4. 为什么没有常驻进程

本版不使用 `service.sh` / `daemon.sh` / `logcat` 监听，也不使用周期性 `pidof` 兜底。空闲时等待事件的是系统 init；只有 USB 属性变化、开机完成、CE 可用时才启动两个短命的 `event.sh` 服务（门铃 + 主服务）。

### 5. 为什么是「USB 属性 + 进程确认」

Android init 只能监听系统属性，不能直接接收 USB accessory `Intent` / Broadcast。`sys.usb.state` / `sys.usb.config` 作为 USB 事件的「门铃」，`com.baidu.carlife.oppo` 进程作为确认条件，两者结合即可在不安装 App、不常驻进程的前提下完成检测。详细日志证据与候选信号评估见 [docs/VERIFICATION.md](./docs/VERIFICATION.md)。

## 性能与资源

- 空闲时没有本模块的常驻进程。
- 每次属性触发会产生一个短命的 `carsystem_usb_wake` 服务；它不等待、不轮询，写完就退出。
- 普通充电器、PC 默认 MTP、OTG U盘不会触发；网络共享/MIDI 等非 accessory 模式若触发主服务，默认只做 10 秒短探测后退出。accessory 车机连接最多等待 `settle_timeout` 秒，连续 3 次 USB 断开则提前退出。
- 车机连接期间：每 2 秒用 shell 内建命令读取 Uperf 档位，每 4 秒一次 `pidof` 检查；`event.log` 超过 220 行、`doorbell.log` 超过 30 行才截断一次，避免频繁 fork。

## 状态文件与日志

目录：`/data/adb/carsystem_auto_switch_gear/`

| 文件 | 用途 |
|---|---|
| `car_gear` | WebUI 保存的连接时档位 |
| `active` | 存在表示车机会话进行中，或恢复失败尚待重试（值为 `1`） |
| `pending` | 写档位失败时的待恢复状态：`apply` 或 `restore` |
| `restore_gear` | 断开后恢复的档位 |
| `last_normal` | 非车机状态下的最后档位，异常重启时作为恢复兜底 |
| `settle_timeout` | WebUI 保存的等待时间（10–600 秒，默认 120） |
| `doorbell` | 最近一次确认连接时的最终门铃摘要（WebUI 直接显示） |
| `doorbell.log` | 门铃唤醒与连接记录（保留约 20 行） |
| `doorbell.prev` | 上一次唤醒时的 USB 属性快照，用于推断变化源 |
| `doorbell.changed` | 最近一次唤醒推断出的变化源，连接记录会引用 |
| `event.log` | 事件启动、切换、纠正、恢复、退出记录（保留约 200 行） |
| `event.pid` / `event.lock` | 事件服务的互斥运行标记，正常退出会清理 |

## 已知限制

- **v1.2.0 已在 OnePlus 9 Pro（LE2120）上完成一次真实车机连接/断开验证（2026-12-30）**：`sys.usb.config` 在 AOA 时变为 `accessory,adb`，主服务在 `21:14:23` 启动、CarLife 进程在 `21:14:25` 出现、Uperf 在 `21:14:26` 切到 `performance`；断开后恢复 `balance`。其他车型和更多循环仍待验证，详见 [docs/VERIFICATION.md](./docs/VERIFICATION.md)。
- **v1.3.0 已修复 v1.2 的非 accessory 空等**：PC 默认 `mtp,adb`、OTG U盘、普通充电器都不触发；`midi`/USB 网络共享 `rndis` 即使触发，也只做短探测，不会等待 120 秒。修复已做本地脚本验证，尚未重新刷入手机做实车回归。
- **v1.3.0 真车回归仍待做**：v1.2.0 的车机连接/断开和 PC/OTG/充电器测试已验证；v1.3.0 改了等待策略，需要重新验证 accessory 车机连接仍正常。
- CarLife 进程确认存在最多 `settle_timeout` 秒的等待窗口（默认 120 秒）；如果车机组件在窗口后才启动，可能错过这次触发，需要重新插拔或重新触发 USB 事件。
- 门铃诊断通过前后属性快照推断变化源，不能区分 init 内部具体是哪条 `on property:` 先触发；但可准确记录连车瞬间 `sys.usb.state` / `sys.usb.config` 的实际值与变化。
- 事件服务如果被 `SIGKILL`（而不是正常退出/`TERM`）时正在连接中，可能留下 `active` 和性能档位；下一次开机/事件服务运行时会再次尝试恢复。`pending` 可帮助区分是 `apply` 还是 `restore` 待重试。
- 如果 `active` 残留导致恢复失败，WebUI 会显示「恢复待重试」；只有下一次触发才重试，因为模块没有常驻进程。
- 如果 Uperf 实际不是监听 inode，而是其他方式，原地写入同样有效；本版不再使用换 inode 的原子替换，避免不确定性。
- 依赖有线 CarLife+ 与包名 `com.baidu.carlife.oppo`；其他车机方案需要修改检测。
- 依赖 root 管理器的 initrc 注入；不适用于 late-load。
- 真实车机只在 OnePlus 9 Pro / ColorOS 14 / 本机 Uperf+Scene 组合上验证过（v1.2.0 实测）；v1.3.0 目前仅本地脚本验证，待真机回归。其他设备还需确认档位文件路径和模式名称。

## 排查

```sh
# 事件服务日志
su -c 'cat /data/adb/carsystem_auto_switch_gear/event.log'

# 门铃与成功连接记录
su -c 'cat /data/adb/carsystem_auto_switch_gear/doorbell.log'

# 事件服务是否注入
su -c 'grep carsystem /metadata/vold/ksu/modules.rc'

# 两个 initrc 服务状态
su -c 'getprop init.svc.carsystem_usb_event; getprop init.svc.carsystem_usb_wake'

# 当前 USB 属性（连车时分别看一次）
su -c 'getprop sys.usb.state; getprop sys.usb.config; cat /sys/class/android_usb/android0/state'

# 当前是否检测到车机进程
su -c 'pidof com.baidu.carlife.oppo'
```

- `event.log` 完全没有 `event start`：initrc 未注入，或 USB 属性没有变化。执行 `ksud initrc refresh` 后重启；确认模块 init.rc 未被禁用、当前非 late-load。
- 有 `event start` 但 `car=0` 后退出：USB 属性触发了，但在等待窗口内没有看到 CarLife 进程；连车时检查 `pidof`，并查看 WebUI 门铃记录中的 `state` / `config` 值。
- `active=1` 但档位不对：先看 `pending` 是否为 `apply`（写入失败重试）或 `restore`（断开恢复失败）；再检查 Scene 是否在连接期间启动/改写，观察 `mode changed while connected` 日志。
- 真实连车后看 `doorbell.log`：`WAKE` 行现在由独立的 `carsystem_usb_wake` 记录，`CONNECTED` 行使用连接时的最终属性；如果 `WAKE` 有记录但 `CONNECTED` 没出现，说明 CarLife 进程没有在等待窗口内出现。

诊断脚本见 [`tools/car-diag.sh`](./tools/car-diag.sh)。**注意**：抓取结果含通知、使用统计等个人数据，请勿公开上传。

## 文件结构

模块 zip 内只含 6 个文件（根目录平铺）；`initrc` 里定义了两个服务，但不需要额外模块文件：

```text
carsystem_auto_switch_gear.zip
├── README.md
├── module.prop
├── event.sh
├── uninstall.sh
├── initrc/carsystem_auto_switch_gear.rc
└── webroot/index.html
```

仓库额外包含 `LICENSE`、`CHANGELOG.md`、`build.sh`、`docs/VERIFICATION.md`、`tools/car-diag.sh` 与 `.github/workflows/release.yml`，这些不会打进模块 zip。没有 `service.sh`、`daemon.sh`。

## 从源码打包

```sh
sh build.sh
```

脚本会校验必需文件与 `module.prop`，固定脚本权限 755、其余 644 与时间戳，输出 `carsystem_auto_switch_gear.zip`。

## 卸载

在 root 管理器里删除模块即可；`uninstall.sh` 会停止事件服务，在 `active` 存在或 `pending=restore` 时恢复 `restore_gear`，并清理 `/data/adb/carsystem_auto_switch_gear/`。

## 参考

- [KernelSU 模块开发指南](https://kernelsu.org/zh_CN/guide/module.html)
- [Android init 属性触发器](https://android.googlesource.com/platform/system/core/+/master/init/README.md)
- [Android USB accessory 概述](https://developer.android.com/develop/connectivity/usb/accessory)
