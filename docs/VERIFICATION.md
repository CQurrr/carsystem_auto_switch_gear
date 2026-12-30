# 实机验证与检测信号分析

> 本文件收录 v1.0 原版模块在 OnePlus 9 Pro（LE2120）上的实机验证环境、诊断证据与车机连接检测候选排序，以及 v1.2 的本地模拟验证记录，供排查与适配其他设备参考。主文档见 [README.md](../README.md)，运行流程图见 [FLOWCHART.md](./FLOWCHART.md)。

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

v1.2 尚未在真车上连车验证；已在本机环境用假属性和模拟 CarLife 进程完成脚本级测试：

- 独立 `WAKE` 服务：主事件服务等待期间模拟属性变化，`WAKE` 仍能写入 `doorbell.log`。
- 成功连接快照：等待期间把属性从 `mtp,adb` 改为 `accessory`，成功 `CONNECTED` 记录使用连接时重新采样后的 `accessory`，不是唤醒时的旧值。
- 拔线：USB 状态连续 3 次 `DISCONNECTED` 后退出（约 2 秒，按 1 秒测试间隔）。
- `active` 残留：恢复后继续等待，模拟 CarLife 后能重新连接并切换。
- 写失败：临时移走档位所在目录后，`active` 保留且 `pending=apply`，恢复目录/文件后连接循环自动重试成功；模拟断开时写失败留下 `pending=restore`，下一次事件触发后恢复成功并清理。

尚未验证：

- 真实车机 AOA 时 initrc 属性触发的实际属性值；
- 刷入 v1.2 后的 initrc 注入（新增 `carsystem_usb_wake` 服务）；
- Uperf 原地写入后的实际模式切换（预期比 v1.1 的 `mv` 替换 inode 更兼容 `switchInode`）。
