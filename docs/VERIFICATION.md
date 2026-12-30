# 实机验证与检测信号分析

> 本文件收录 v1.0 原版模块在 OnePlus 9 Pro（LE2120）上的实机验证环境、诊断证据与车机连接检测候选排序，以及 v1.2 的本地模拟/真车连接实测和 v1.3 的本地模拟记录，供排查与适配其他设备参考。主文档见 [README.md](../README.md)，运行流程图见 [FLOWCHART.md](./FLOWCHART.md)。

## 本机验证环境

| 项目 | 值 |
|---|---|
| 设备 | OnePlus 9 Pro（LE2120） |
| 系统 | Android 14 / ColorOS 14 |
| 内核 | 5.4.254-qgki（arm64） |
| root 管理器 | ReSukiSU 管理器 v1.0.0（`com.resukisu.resukisu`） |
| KernelSU 状态 | `ksud 1.0.0-10-g4ccbfff0`、full_version `v1.0.0-5a0e8dd6`、uapi 7；`runtime_mode: built-in`；`lkm: false`；`late_load: false` |
| initrc 注入 | `/metadata/vold/ksu/modules.rc` 中存在 `carsystem_usb_event` 服务 |
| Uperf | Uperf v3 改版（安装 IMS_VAROS 屏蔽官方调度）；档位文件 `/sdcard/Android/yc/uperf/cur_powermode.txt` |
| Scene | 星野Scene（`com.omarea.vtools`）N1 2026.11；会在亮屏/切 App 等场景写回档位 |
| 车机 | 有线 Car+ / CarLife+ USB AOA；附件描述 `Baidu CarLife` |
| 车机进程 | `com.baidu.carlife.oppo`；连接时出现，断开即退出 |
| 蓝牙 | 当天诊断时 Bluetooth 为 OFF，不能作为触发 |
| 自动化替代品 | 未使用 MacroDroid / Tasker |

连接时的日志证据：

- `USB_ACCESSORY_ATTACHED` 于 20:20:09.964，`accessory_description=Baidu CarLife`
- 相关 UID：10107（`com.oplus.ocar`）、10344（`com.baidu.carlife.oppo`）
- `com.baidu.carlife.oppo` 进程在连接期间存在；21:33:55.805 出现 `am_proc_died`
- `CarlifeConnectService` 与 `com.oplus.ocar/.connect.engine.ConnectionEngineService` 在 20:20:10 启动、21:33:55 停止

## 怀疑列表：检测候选排序

以下按“作为本模块检测目标”的可用性和可靠性排序。日志来自本机 2026-12-27 的车机诊断记录；第 1 最推荐。若按“事件与连接本身的直接性”，第 3 项 `USB_ACCESSORY_ATTACHED` 应排第一，但纯 initrc 不能直接订阅这个事件。

1. **`com.baidu.carlife.oppo` 进程**（当前使用）
   - 车机连接时存在，21:33:55.805 有 `am_proc_died`；断开即退出。
   - 纯模块可用：`pidof` 即可。最稳、最实用，作为当前确认条件。
2. **`com.baidu.carlife.oppo/com.baidu.carlife.service.CarlifeConnectService`**
   - 20:20:10 启动、21:33:55 停止的前台服务，与连接同步精确。
   - 比检查进程更专一，但需要查询服务列表或监听前台服务事件。
3. **`USB_ACCESSORY_ATTACHED` / `USB_ACCESSORY_HANDSHAKE` 事件（Baidu CarLife）**
   - 20:20:09.964 / 20:20:09.998；附件描述为 `Baidu CarLife`。
   - 最直接的系统事件，但需要 App 接收器或 logcat/常驻监听；纯 initrc 用不了。
4. **`com.oplus.ocar/.connect.engine.ConnectionEngineService`**
   - 20:20:10 启动、21:33:55 停止，Car+ 的连接引擎前台服务。
   - `com.oplus.ocar` 进程本身不干净（会为 CarLink 等其他功能启动），不要直接用它判断。
5. **`sys.usb.config` / `sys.usb.state` 属性变化**（当前唤醒触发）
   - USB 状态变化时可用，但不是车机专用；AOA 时具体怎么变还需真机确认。
   - 事件触发后仍要用第 1 项确认。
6. **`com.oplus.ocar/.connect.carlife.CarlifeAccessoryFoundActivity`**
   - 20:20:10 出现后立刻停止；可识别附件，但需要监听 Activity。
7. **`am_proc_start` / `am_proc_died` / `am_foreground_service_*` 日志事件**
   - 能直接看到 CarLife 进程和服务启停；需要常驻 `logcat`。
8. **`USB_STATE` UEVENT / `USB_STATE` 广播**
   - 可见 `CONNECTED`、`CONFIGURED` 等状态；只表示 USB，不专属于车机。
9. **`com.baidu.iov.log.LogService`、`com.baidu.carlife.voice.logic.VRInitService`**
   - 同包伴随服务，随连接启停；更间接。
10. **`com.oplus.ocar` 进程 / `com.oplus.ocar:connect`**
    - 不可靠。21:38~21:47 车机已经断开后，它为 CarLink 等任务继续启停。
11. **`com.heytap.opluscarlink`**
    - CarLink 的进程；不是这次有线 CarLife 的处理者。
12. **蓝牙连接**
    - 诊断时 Bluetooth 为 OFF，不能作为触发。
13. **充电 / 电源连接**
    - 通用事件，只能做弱提示；所有充电器都会触发。
14. **`car_service_notification`（Car+ 通知）**
    - 连接时出现，但需要通知监听，且可能有残留通知，不适合做主要判据。

### 两个常见误判

- `/dev/usb_accessory` 一直存在，不是车机连接标志。
- `/sys/class/android_usb/android0/state` 只能说明 USB 是否连接，不能区分车机、电脑或充电器。

### 当前模块的选择

- 门铃：第 5 项（USB 属性）
- 确认：第 1 项（CarLife 进程）
- 没有使用需要 App/常驻进程的第 3、7 项。

## 已验证记录

### 安装与 initrc 注入

- 已安装 `v1.1.0`，并重启。
- `/metadata/vold/ksu/modules.rc` 中能看到 `carsystem_usb_event` 服务。
- 开机事件：

```text
2026-12-28 00:18:45 event start: active=0 boot=1 usb_state=mtp,adb usb_config=mtp,adb car=0
2026-12-28 00:18:47 not connected, usb state is DISCONNECTED, exit
```

- 事后 `init.svc.carsystem_usb_event=stopped`，无 `event.sh` 进程。

### 无车模拟

没有启动真实 CarLife，而是启动名为 `com.baidu.carlife.oppo` 的哑进程，并用 `setprop ctl.start carsystem_usb_event` 启动事件服务：

1. 检测到 CarLife → 保存 `restore=balance`、写入 `active=1`、切换到 `performance`。
2. 手动把 Uperf 改回 `balance` 模拟 Scene 写回，约 3 秒后事件服务改回 `performance`。
3. 杀掉哑进程后恢复为 `balance`，删除 `active`，事件服务退出。

这次模拟没有修改 `sys.usb.*`，所以验证了 **initrc 注入 + 事件服务逻辑 + 进程检测 + 切换/纠正/恢复**，但**没有验证真实车机 AOA 时哪个 USB 属性会变化**。

### 当前尚未验证

- 真实车机连接时，`sys.usb.state` / `sys.usb.config` 是否一定触发属性事件。
- 如果车机 AOA 没有改变这些属性，需要按上面的“怀疑列表”补充触发条件。

下次连车后可检查 `/data/adb/carsystem_auto_switch_gear/event.log`；正常应出现新 `event start` 和切换记录。

## v1.2 本地验证

以下为本机用假属性和模拟 CarLife 进程完成的脚本级测试；真车连接结果见下一节。

- 独立 `WAKE` 服务：主事件服务等待期间模拟属性变化，`WAKE` 仍能写入 `doorbell.log`。
- 成功连接快照：等待期间把属性从 `mtp,adb` 改为 `accessory`，成功 `CONNECTED` 记录使用连接时重新采样后的 `accessory`，不是唤醒时的旧值。
- 拔线：USB 状态连续 3 次 `DISCONNECTED` 后退出（约 2 秒，按 1 秒测试间隔）。
- `active` 残留：恢复后继续等待，模拟 CarLife 后能重新连接并切换。
- 写失败：临时移走档位所在目录后，`active` 保留且 `pending=apply`，恢复目录/文件后连接循环自动重试成功；模拟断开时写失败留下 `pending=restore`，下一次事件触发后恢复成功并清理。

## v1.2.0 真车连接实测（2026-12-30）

### 环境与方法

- 设备：OnePlus 9 Pro（LE2120），Android 14 / ColorOS 14。
- 模块：v1.2.0 / versionCode 4；`carsystem_usb_event` 与 `carsystem_usb_wake` 均出现在 `/metadata/vold/ksu/modules.rc`。
- 档位：连接前 Uperf 当前档位为 `balance`；模块 `car_gear=performance`。
- 使用临时脚本每秒采样 USB 属性、USB sysfs、CarLife/OCar 进程、模块状态文件、服务状态和 Uperf 日志，并记录完整 `logcat`；采样从 `21:12:22` 开始，测试后停止。原始采样保存在设备的 `/sdcard/Download/DSH-Go/car-live/`。
- 操作：连接 USB 并打开车机连接系统；连接一段时间后退出/断开。

### 连接时间线

| 时间（2026-12-30） | 观察到的信号 |
|---|---|
| 21:14:05 | USB sysfs 先出现 `CONFIGURED`，但 `sys.usb.state/config` 仍为 `mtp,adb`；模块主服务没有启动，`event.log` / `doorbell.log` 行数未增加 |
| 21:14:23.486 | `UsbDeviceManager`：USB UEVENT `ACCESSORY=START` |
| 21:14:23.535 | `setUsbConfig(none)` |
| 21:14:23.659 | `setUsbConfig(accessory,adb)` |
| 21:14:23 | 主事件服务启动；`event start: ... usb_state=none usb_config=accessory,adb car=0` |
| 21:14:23 | `WAKE changed=sys.usb.config state=mtp,adb config=none car=0` |
| 21:14:24.330～.450 | USB 重新枚举：`CONNECTED`、短暂 `DISCONNECTED`、再 `CONNECTED`、最终 `CONFIGURED`（属性为 accessory） |
| 21:14:24.457 | `UsbDeviceManager: entering USB accessory mode: UsbAccessory[...mModel=CarLife...]` |
| 21:14:24.580 | `com.oplus.ocar:connect` 进程启动（`CarlifeAccessoryFoundActivity`） |
| 21:14:25.116 | `com.baidu.carlife.oppo` 进程启动（`CarlifeConnectService`） |
| 21:14:26 | Uperf 日志出现 `Preset inode -> 'performance'`；成功门铃为 `state=accessory,adb config=accessory,adb | changed=sys.usb.config | wait=2s` |
| 21:14:27 | `active=1`，`restore_gear=balance`，当前档位 `performance`，`pending` 为空 |

关键点：

- `sys.usb.config` 在这一轮中是最早进入最终 accessory 状态的属性；`sys.usb.state` 在事件服务启动采样时还短暂为空，最终也为 `accessory,adb`。
- 同一次连接中，WAKE 记录到的是 `state=mtp,adb config=none` 的中间态，而成功连接门铃使用最终快照；这验证了“连接确认时重新采样”的必要性。
- 从 USB accessory 启动到 CarLife 进程出现约 1.4 秒；模块在 CarLife 出现后约 1 秒完成 Uperf 切换。等待门铃记录为 `wait=2s`。

### 断开时间线

| 时间（2026-12-30） | 观察到的信号 |
|---|---|
| 21:15:52.973 | `UsbDeviceManager`：USB_STATE `DISCONNECTED` |
| 21:15:53.277 | `am_proc_died: com.baidu.carlife.oppo` |
| 21:15:53.801～.932 | USB 配置先转 `none`，再回到 `mtp,adb` |
| 21:15:53、21:15:54 | WAKE 记录多次 USB 属性变化（`accessory,adb → none → mtp,adb`） |
| 21:15:55 | `event.log: car disconnected, restored=balance`；Uperf 日志出现 `Preset inode -> 'balance'` |
| 21:15:56 | `active` 清空、主服务停止；当前档位和 Uperf 均为 `balance` |

### 本次结论

- 真实连接中 `sys.usb.state` / `sys.usb.config` 属性触发确实发生；`sys.usb.config` 到达 `accessory,adb` 后主服务启动。
- 主/唤醒服务、CarLife 进程确认、`doorbell` 最终快照、Uperf 原地写入、连接期间保持档位和断开恢复均按预期工作。
- 断开后 Uperf 恢复 `balance`，`active` 清空，`pending` 为空，服务退出；未发现残留。
- 此次车机连接测试没有覆盖无 CarLife、延迟打开 CarLife、写失败 pending、信号或重复插拔场景；也没有测试 USB 调试关闭（届时属性可能是 `accessory` 而非 `accessory,adb`）。PC 测试见下节。

### 对监控方案的含义

- 本次测试中，普通 USB `mtp,adb` 配置阶段没有触发事件服务；只有在 AOA 属性变化后才启动，因此当前通配触发在本次场景下没有造成无意义的 120 秒等待。
- 但若后续要避免 PC/充电器误等，较稳妥的方向是保留通配触发以“提前进入等待”，再按 `sys.usb.config` / `sys.usb.state` 是否包含 `accessory` 决定等待完整 `settle_timeout` 还是短窗口；PC 测试结果见下节，充电器仍未测试。
- `sys.usb.config` 比 `sys.usb.state` 更早进入最终 accessory 值；在保留通配作为兜底的前提下，可把它作为主要判断值。CarLife 进程确认仍是必要的，2 秒轮询在本次实测中已足够快。
- 不需要把诊断用的 `logcat` 监控改造成常驻模块；临时监控只用于这次实车取证。

## PC / 非 accessory USB 模式测试（2026-12-30）

在车机测试后，继续用同一临时监控测试了 PC 连接和 USB 模式切换。

### 结果

| 场景 | 观察 |
|---|---|
| PC 默认连接 | `21:28:01` USB sysfs 变为 `CONFIGURED`，`sys.usb.state/config` 仍为 `mtp,adb`；`event.log`、`doorbell.log` 行数未增加，模块两个服务均为 `stopped`，没有启动 120 秒等待 |
| USB 模式 `midi` | `21:28:59` 属性切换过程中主服务启动；`event start` 采样为 `usb_state=none usb_config=adb`；最终属性为 `midi`；无 CarLife；`active` 为空、当前档位仍为 `balance` |
| USB 网络共享 `rndis,none` | `21:31:51` 主服务启动；`event start` 采样为 `usb_state=none usb_config=rndis,none`；无 CarLife；`active` 为空 |
| OTG U盘 | 手机进入 USB Host 模式，U盘分区挂载成功；`/sys/class/android_usb/android0/state` 仍为 `DISCONNECTED`，`sys.usb.state/config` 仍为 `mtp`；`event.log` / `doorbell.log` 不增长，模块未启动 |
| 普通充电器 | 系统报告 `charging=true`、USB_PD，但 `sysfs` 仍为 `DISCONNECTED`，`sys.usb.state/config` 仍为 `mtp`；模块未启动 |
| `midi` 等待结束 | `21:31:04` `event.log: car process not found within 120s, exit`；说明非 accessory 模式会进入完整 120 秒空等 |
| `rndis` 拔线结束 | 用户拔掉 USB 后，`21:33:25` `event.log: not connected, usb disconnected 3 times, exit`；服务停止，`active`/`pending` 为空，Uperf 档位保持 `balance` |

### 结论

- 当前的 `sys.usb.state=*` / `sys.usb.config=*` 通配触发不仅会在车机 AOA 时启动，也会在 `midi`、`rndis` 等非 accessory USB 模式变化时启动。
- 因为 PC 仍保持 `CONFIGURED`，主服务的“连续 3 次 DISCONNECTED”不会触发；没有 CarLife 时会一直等到 120 秒超时。`midi` 实测已在 `21:31:04` 超时退出。
- 拔掉 USB 后，3 次 `DISCONNECTED` 退出逻辑本身工作正常。
- 这说明 v1.2 的 USB 模式触发仍有优化空间：需要在等待逻辑中按 `accessory` 属性区分长等待和短窗口；仅凭“进入 accessory”或“连续断开”不能覆盖所有场景。
- 本次仍未测试 USB 调试关闭、其他转接头、其他车机和其他 OS；PC 默认 MTP、`midi`、`rndis`、OTG U盘和普通充电器已覆盖到。

## v1.3 本地验证

v1.3 针对 v1.2 的 `midi` / `rndis` 120 秒空等，在 `event.sh` 中增加等待上限门控。**尚未刷入手机做车机/PC 真机回归**；已用假属性和模拟 CarLife 进程验证：

- 非 accessory 且无 `active`/`pending`、无 CarLife：启动后记录 `non-accessory usb, short settle=2s`（测试环境将默认 10 秒缩短为 2 秒），约 2 秒后 `car process not found within 2s, exit`；不再等待完整 120 秒。
- accessory 车机属性：`event start` 后正常等待 CarLife，写入 `performance`、`active=1`，断开后恢复 `balance`。
- 属性延迟：启动时 `sys.usb.state=none`、`sys.usb.config=adb`，约 1 秒后属性变为 `accessory,adb`；日志出现 `accessory property seen, extend settle wait to 120s`，随后正常连接。
- 其余逻辑保留：`active`/`pending` 恢复逻辑、连续 3 次断开、CarLife 进程确认均未改动。

仍需真机验证：

- 刷入 v1.3 后车机 AOA 是否仍能正常触发并等待；
- PC `midi` / 网络共享 `rndis` 是否只短探测退出；
- 属性快速抖动时能否稳定扩展等待；
- 延迟打开 CarLife、写失败 pending、USB 调试关闭和其他车机。
