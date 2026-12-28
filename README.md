# carsystem_auto_switch_gear

连接车机时自动把 Uperf 切换到所选档位，断开后恢复到连接前的档位。

- **无 App**：只通过 root 管理器安装模块。
- **无常驻守护进程**：由 KernelSU `initrc` 注入的属性事件驱动，平时等待事件的是 Android init。
- **有 WebUI**：在 root 管理器的模块详情里打开，显示当前档位并可选择连接车机时使用的档位。
- 当前版本：`1.1.0`

## 用途

- 有线 Car+ / CarLife+ 通过 USB 接入车机时，自动把 Uperf 切到指定档位（省电 / 均衡 / 性能 / 极速）。
- 断开后恢复到连接前的档位，避免影响日常使用。
- Scene 在连接期间写回其他档位时，临时事件服务会每 2 秒检查并纠正。
- 连接期间只有临时事件服务在运行；空闲时没有本模块的 shell / logcat 进程。

## 先决条件

1. **KernelSU 系 root 管理器**，支持模块 `initrc/` 注入。
   - 已验证：ReSukiSU。
   - 参考：[KernelSU 模块开发指南](https://kernelsu.org/zh_CN/guide/module.html)。
2. **标准启动模式**。
   - 当前 root 为 `built-in`；`lkm: false`、`late_load: false`。
   - `late-load` 模式下 initrc 注入不可用；如果以后改用 LKM late-load，本模块不工作。
   - 如果 root 管理器里有“禁用模块 init.rc / custom rc”的选项，需要保持开启。
3. **Uperf** 使用 `/sdcard/Android/yc/uperf/cur_powermode.txt` 作为档位文件；本机已确认可用档位包含：
   - 省电：`powersave`
   - 均衡：`balance`
   - 性能：`performance`
   - 极速：`fast`
   - 恢复时还允许：`auto`、`pedestal`、`crazy`
4. **车机连接通道**：有线 Car+ / CarLife+，走 USB AOA accessory。
   - 当前以 `com.baidu.carlife.oppo` 进程存在作为车机在线确认。
   - 如果以后换成 CarLink、无线 CarPlay、蓝牙等通道，进程名或触发属性需要调整。
5. 安装后需要**重启一次**，让 initrc 在开机时注入。
6. 车机必须连接过至少一次；具体哪个 USB 属性在 AOA 时变化还需要真机确认。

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

## 原理

### 1. initrc 属性触发

模块包含 [`initrc/carsystem_auto_switch_gear.rc`](./initrc/carsystem_auto_switch_gear.rc)，开机时由 KernelSU 注入。它定义一个 `oneshot`、`disabled` 的服务和四个属性触发条件：

- `on property:sys.usb.state=*`
- `on property:sys.usb.config=*`
- `on property:sys.boot_completed=1`
- `on property:sys.user.0.ce_available=true`

这些属性变化时，系统 init 才启动一次 `event.sh`。普通 USB 事件只是触发条件；真正确认连接的是 CarLife 进程。

服务定义：

```rc
service carsystem_usb_event /system/bin/sh /data/adb/modules/carsystem_auto_switch_gear/event.sh
    user root
    group root
    oneshot
    disabled
    seclabel u:r:ksu:s0
    environment PATH /data/adb/ksu/bin:/system/bin:/system/xbin
```

使用 `/system/bin/sh` 显式启动，避免依赖模块文件的执行位。

### 2. 连接流程（`event.sh`）

1. 用 `event.lock` 互斥，避免 USB 属性连续变化时启动多个实例。
2. 仅在 `sys.boot_completed=1` 后工作。
3. 读取 `car_gear`；首次为空或非法时默认 `performance`。
4. 如果已有 `active` 但 CarLife 进程不存在，先恢复档位。
5. 如果暂时看不到 CarLife：
   - 最多等待 **120 秒**，每 2 秒检查 `pidof com.baidu.carlife.oppo`；
   - 如果 USB 状态明确为 `DISCONNECTED`，会先短暂等待后退出；
   - 插着充电器或连电脑但没车机时，可能短暂运行最多约 120 秒，确认不是车机后退出。
6. 确认车机连接后：
   - 保存当前档位到 `restore_gear`；
   - 写入 `active=1`；
   - 把 Uperf 档位写成 `car_gear`。
7. **连接期间**：
   - 每 2 秒用 shell 内建 `read` 比较 Uperf 档位；Scene 写回时重新写为 `car_gear`；
   - 每 4 秒检查一次 CarLife 进程是否消失。
8. CarLife 进程消失后：
   - 恢复 `restore_gear`（非法时用 `last_normal`，再不行用 `balance`）；
   - 删除 `active`；
   - 释放锁并退出。
9. 收到 `TERM` / `INT` 时也会先恢复档位再退出。

### 3. WebUI

[`webroot/index.html`](./webroot/index.html) 提供两个设置区：

- **当前档位**：读取 `cur_powermode.txt`，只读；
- **连接车机时使用**：四档选择，默认 `performance`，记住上次选择。

WebUI 打开时页面每 1.5 秒刷新一次；关闭页面后不刷新。它不负责后台检测。

### 4. 为什么没有常驻进程

本版不再使用 `service.sh` / `daemon.sh` / `logcat` 监听，也不使用每 15 秒的 `pidof` 兜底。模块只保留：

- `initrc` 注入的属性和 `oneshot` 服务；
- 事件发生时启动的 `event.sh`；
- 服务运行期间的纠偏循环。

检查时已验证：开机触发事件服务运行后退出，`init.svc.carsystem_usb_event=stopped`，没有 `event.sh` 进程。

### 5. 为什么是“USB 属性 + 进程确认”

- `initrc` 只能监听系统属性，不能直接接收 Android 的 USB accessory `Intent` / Broadcast。
- `sys.usb.state` / `sys.usb.config` 可以作为 USB 事件的“门铃”，但它们不是车机专用。
- `com.baidu.carlife.oppo` 进程作为确认，日志显示它只在车机连接期间存在。
- 因此：**属性变化唤醒事件服务，CarLife 进程确认连接**。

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

## 安装

1. 从 Releases 下载 `carsystem_auto_switch_gear.zip`。
2. 在 root 管理器里进入「模块」→ 从本地安装。
3. 重启手机。
4. 在模块列表里进入 `carsystem_auto_switch_gear`，打开 **WebUI**。

安装后如果 initrc 没有触发，可执行：

```sh
su -c 'ksud initrc refresh'
```

然后再次重启。确认 `/metadata/vold/ksu/modules.rc` 中包含 `carsystem_usb_event`，且当前不是 late-load 模式。

## WebUI 使用

- **当前档位**：只读，实时显示 Uperf 当前档位；连接车机时提示断开后恢复的目标档位。
- **连接车机时使用**：四档选择；未连接时只保存，连接中修改约 2 秒内生效。
- 默认档位：`performance`（从未保存过时）。

## 性能与资源

- 空闲时没有本模块的常驻进程；等待事件的是系统 init。
- USB 属性变化、开机完成、CE 可用时才启动一次 `event.sh`。
- 如果只是插充电器或连接电脑，事件服务会短暂等待确认车机，最多约 120 秒后退出；确认不是车机后不切换。
- 车机连接期间：
  - 每 2 秒用 shell 内建命令读取 Uperf 档位；
  - 每 4 秒一次 `pidof` 检查 CarLife 是否退出。
- 相比旧版的常驻 2 秒主循环、logcat 监听和 15 秒兜底，空闲态不再持续轮询。

## 状态文件与日志

目录：`/data/adb/carsystem_auto_switch_gear/`

| 文件 | 用途 |
|---|---|
| `car_gear` | WebUI 保存的连接时档位 |
| `active` | 存在表示车机连接中（值为 `1`） |
| `restore_gear` | 断开后恢复的档位 |
| `last_normal` | 非车机状态下的最后档位，异常重启时作为恢复兜底 |
| `event.log` | 事件启动、切换、纠正、恢复、退出记录（保留约 200 行） |
| `event.pid` / `event.lock` | 事件服务的互斥运行标记，正常退出会清理 |

## 已知限制

- **真实车机 USB 属性触发尚未验证**；这是本版唯一的实车待验证点。
- CarLife 进程确认存在约最多 120 秒的等待窗口；如果车机组件在 120 秒后才启动，可能错过这次触发，需要重新插拔或重新触发 USB 事件。
- 事件服务如果被 `SIGKILL`（而不是正常退出/`TERM`）时正在连接中，可能留下 `active` 和性能档位；下一次开机/事件服务运行时会恢复。`TERM` / `INT` 已有恢复逻辑。
- 依赖具体车机通道：有线 CarLife+、包名 `com.baidu.carlife.oppo`。无线 CarLink、蓝牙或其他车机方案需要修改检测。
- 依赖 root 管理器的 initrc 注入；不适用于 late-load。
- 只在 OnePlus 9 Pro / ColorOS 14 / 本机 Uperf+Scene 组合验证过；其他设备需要确认档位文件路径和模式名称。
- 没有 App，也没有通知；WebUI 只提供基本设置。

## 排查

```sh
# 事件服务日志
su -c 'cat /data/adb/carsystem_auto_switch_gear/event.log'

# 事件服务是否注入
su -c 'grep carsystem /metadata/vold/ksu/modules.rc'

# 当前 USB 属性（连车时分别看一次）
su -c 'getprop sys.usb.state; getprop sys.usb.config; cat /sys/class/android_usb/android0/state'

# 当前是否检测到车机进程
su -c 'pidof com.baidu.carlife.oppo'

# 服务状态
su -c 'getprop init.svc.carsystem_usb_event'
```

- `event.log` 完全没有 `event start`：initrc 未注入，或 USB 属性没有变化。执行 `ksud initrc refresh` 后重启；确认模块 init.rc 未被禁用、当前非 late-load。
- 有 `event start` 但 `car=0` 后退出：USB 属性触发了，但在等待窗口内没有看到 CarLife 进程；连车时检查 `pidof`。
- `active=1` 但档位不对：检查 Scene 是否在连接期间启动/改写；观察 `mode changed while connected` 日志。

## 文件结构

```text
carsystem_auto_switch_gear/
├── README.md
├── module.prop
├── event.sh
├── initrc/
│   └── carsystem_auto_switch_gear.rc
├── uninstall.sh
└── webroot/
    └── index.html
```

没有 `service.sh`、`daemon.sh`；模块只含 initrc、事件脚本、WebUI、卸载脚本和说明。

## 从源码打包

```sh
chmod 755 event.sh uninstall.sh
chmod 644 module.prop README.md initrc/*.rc webroot/index.html
zip -r ../carsystem_auto_switch_gear.zip .
```

## 卸载

在 root 管理器里删除模块即可；`uninstall.sh` 会：

- 停止事件服务；
- 如果 `active` 存在，恢复 `restore_gear`；
- 清理 `/data/adb/carsystem_auto_switch_gear/` 状态目录。

## 参考

- [KernelSU 模块开发指南](https://kernelsu.org/zh_CN/guide/module.html)
- [Android init 属性触发器](https://android.googlesource.com/platform/system/core/+/master/init/README.md)
- [Android USB accessory 概述](https://developer.android.com/develop/connectivity/usb/accessory)
