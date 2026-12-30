# v1.3.0 详细流程图、状态机与恢复机制

> 对应模块：`carsystem_auto_switch_gear` v1.3.0（`module.prop` 1.3.0 / versionCode 5）。
>
> 代码入口：[`event.sh`](../event.sh)、[`initrc/carsystem_auto_switch_gear.rc`](../initrc/carsystem_auto_switch_gear.rc)、[`webroot/index.html`](../webroot/index.html)。
>
> 本文件按当前源码整理。v1.2.0 已完成一次真实车机连接/断开以及 PC MTP/`midi`/`rndis`、OTG U盘、普通充电器测试（2026-12-30）；v1.3.0 增加 accessory 值门控并完成本地脚本测试，真车回归待做。详见 [VERIFICATION.md](./VERIFICATION.md)。

## 术语

- **监控**：读取系统属性、`pidof`、USB sysfs、Uperf 档位文件、状态文件，或者在等待窗口中计时。
- **激活**：init 启动服务、获取锁、建立/恢复会话、处理 pending、进入连接循环。
- **改写**：写 Uperf 档位、写 `active` / `pending` / `restore_gear` / `last_normal`、写门铃与日志。
- **回退/重建**：写失败后保留状态并重试；服务重启、开机或下一次属性触发时根据磁盘状态恢复。

## 1. 系统总览

### 1.1 触发和服务

initrc 注入的四个属性触发条件：

| 属性 | 值 |
|---|---|
| `sys.usb.state` | 任意变化 |
| `sys.usb.config` | 任意变化 |
| `sys.boot_completed` | `1` |
| `sys.user.0.ce_available` | `true` |

每个触发同时尝试启动两个 `oneshot`、`disabled` 服务：

| 服务 | 执行 | 作用 | 是否持锁 |
|---|---|---|---|
| `carsystem_usb_wake` | `event.sh wake` | 记录门铃唤醒快照，便于判断真实触发属性 | 否 |
| `carsystem_usb_event` | `event.sh` | 等待/确认 CarLife、切换/保持档位、断开恢复、pending 重试 | 是，`event.lock` |

两个服务都由 `seclabel u:r:ksu:s0` 启动；`event.sh` 由 `/system/bin/sh` 显式执行，不依赖 zip 文件执行位。

```mermaid
flowchart TD
    T["init 属性触发 / USB 或开机 / CE"] --> W["start carsystem_usb_wake"]
    T --> M["start carsystem_usb_event"]
    W --> W0{"boot_completed = 1 ?"}
    W0 -->|否| WX["退出，不写状态"]
    W0 -->|是| W1["一次采样 usb.state / usb.config / pidof"]
    W1 --> W2["比较 doorbell.prev，写 changed"]
    W2 --> W3["写 doorbell.log 的 WAKE 行后退出"]
    M --> M0["获取 event.lock，校验旧 PID"]
    M0 -->|已有存活 event.sh| MX["退出重复实例"]
    M0 --> M1["boot_completed 检查和状态读取"]
    M1 --> M2["等待 CarLife 或确认已有连接"]
    M2 --> M3["新会话 / 写入档位 / 门铃记录"]
    M3 --> M4["连接期间循环纠偏"]
    M4 --> M5["断开恢复、释放锁、退出"]
```

### 1.2 运行资源模型

- 空闲时没有模块进程；等待触发的是 Android init。
- 每个属性触发会产生短命 `carsystem_usb_wake` 进程；它不等待、不轮询。
- 主服务在等待 CarLife（最多 `settle_timeout` 秒）或连接期间才存在。
- 主服务等待时有每 2 秒一次的 `pidof` / USB 状态检查；连接期间每 2 秒读档位、每 4 秒检查 CarLife。
- WebUI 只在页面打开时每 1.5 秒刷新一次，每次刷新发起 **1 次** `ksu.exec`。

## 2. 门铃诊断服务 WAKE

### 2.1 流程

```mermaid
flowchart TD
    S["init 启动 event.sh wake"] --> B{"boot_completed = 1 ?"}
    B -->|否| X["退出，无写入"]
    B -->|是| C["读取 usb.state、usb.config、pidof 各一次"]
    C --> D["读取 doorbell.prev"]
    D --> E{"prev 存在?"}
    E -->|否| F["CHANGED = init"]
    E -->|是| G["逐项比较 state/config"]
    G --> H["CHANGED = 变化项，或 boot_or_other"]
    F --> I["写 doorbell.prev"]
    H --> I
    I --> J["写 doorbell.changed"]
    J --> K["追加 doorbell.log 的 WAKE 行"]
    K --> X
```

### 2.2 步骤、监控、改写与回退

| 步骤 | 监控/判断 | 激活/执行 | 改写 | 出错回退 |
|---|---|---|---|---|
| 1 | 读 `sys.boot_completed` | 未完成直接退出 | 无 | 等下一次触发或开机完成事件 |
| 2 | 读 `sys.usb.state`、`sys.usb.config`、`pidof` | 每次唤醒只取一次，减少重复 fork | 不写 Uperf；不碰 `active`/`pending` | 属性为空也继续，记录空值 |
| 3 | 读 `doorbell.prev` | 无 prev 时 `changed=init`；有则比较 | 写新的 `doorbell.prev` | 缺失/损坏按无 prev 处理 |
| 4 | 推断变化源 | 记录 `sys.usb.state` / `sys.usb.config` / 两者 / `boot_or_other` | 写 `doorbell.changed` | 没有变化时记 `boot_or_other`，不强行猜来源 |
| 5 | 追加 WAKE 记录 | 不获取 `event.lock`，所以主服务等待/连接时也能记录 | 写 `doorbell.log` | 超过 30 行截断为 20 行；文件缺失则创建 |

> WAKE 服务不切档、不写 `active`、不写 `pending`、不写 `restore_gear`，也不参与连接锁。它只负责收集“哪个属性触发了”以及唤醒瞬间的快照。

## 3. 主服务启动与初始化

### 3.1 流程图

```mermaid
flowchart TD
    S["主服务 event.sh 启动"] --> D["mkdir -p STATE_DIR"]
    D --> L0["尝试 mkdir event.lock"]
    L0 --> L1{"锁已存在?"}
    L1 -->|否| L2["写 event.pid，安装 TERM/INT/EXIT trap"]
    L1 -->|是| L3{"旧 PID 存活且 cmdline 含 event.sh ?"}
    L3 -->|是| LX["退出，避免重复实例"]
    L3 -->|否| L4["删除陈旧锁并重试 mkdir"]
    L4 --> L2
    L2 --> B{"boot_completed = 1 ?"}
    B -->|否| LX
    B -->|是| G0["读 car_gear；非法则 performance 并回写"]
    G0 --> A0["读 active 文件 → ACTIVE"]
    A0 --> P0["读 pending 文件 → PENDING"]
    P0 --> P1{"ACTIVE=0 且 PENDING=apply ?"}
    P1 -->|是| P2["清理孤立 pending=apply"]
    P1 -->|否| N0
    P2 --> N0{"ACTIVE=0 且 pending 为空 ?"}
    N0 -->|是| N1["读当前档位，写 last_normal"]
    N0 -->|否| N2["保持 last_normal"]
    N1 --> S0["初始采样 state/config/pidof 各一次"]
    N2 --> S0
    S0 --> S1["写 event start 日志"]
    S1 --> M0["进入状态处理（第 4 节）"]
```

### 3.2 步骤表

| 步骤 | 监控/判断 | 激活/执行 | 改写 | 出错/回退 |
|---|---|---|---|---|
| 锁 | `event.lock` 是否存在；旧 `event.pid` 是否存活；`/proc/<pid>/cmdline` 是否含 `event.sh` | 拿到锁后写 `event.pid`，安装信号和退出清理 | 创建 `event.lock`、`event.pid` | 活着的同脚本实例：直接退出；死 PID/复用 PID：删锁重试；重试失败退出 |
| 启动门禁 | `sys.boot_completed` | 未完成不进入业务 | 无 | 等待下一次触发；防止开机早期误操作 |
| 档位配置 | `car_gear` 文件 | 非法/空 → `performance` | 写回 `car_gear` | 读失败按空处理并回写默认值 |
| 状态读取 | `active`、`pending` | 读出会话和待恢复状态 | 无 | 缺文件视为无；空值安全处理 |
| 孤立 pending | `ACTIVE=0` 且 `PENDING=apply` | 清掉无会话可应用的状态 | 删 `pending` | 其他 pending 留到后续处理 |
| last_normal | `ACTIVE=0` 且 `pending` 为空 | 用当前合法档位更新备用恢复值 | 写 `last_normal` | 当前值非法时不覆盖旧 `last_normal` |
| 初始快照 | 一次读取 state/config/pidof | 写 `event start`，减少重复调用 | 写 `event.log` | 属性为空仍继续；后续等待会重新检查 |
| 信号 | TERM/INT/EXIT | TERM/INT 先尝试恢复；EXIT 清理锁 | 恢复档位、清 `active`/`pending`（成功时） | 恢复失败保留 `active`/`pending=restore`，继续退出（见第 8 节） |

## 4. 状态处理主流程

### 4.1 入口分支

主服务拿到初始 `CAR_PRESENT` 后，按以下顺序处理；它不会立即把“没有 CarLife”当成永久断开。

```mermaid
flowchart TD
    A["初始 CAR_PRESENT / ACTIVE / PENDING"] --> B{"CAR_PRESENT=0 ?"}
    B -->|是| C{"ACTIVE=1 或 PENDING=restore ?"}
    C -->|是| D["restore_mode()"]
    C -->|否| E["继续"]
    D --> E
    B -->|否| E
    E --> F{"CAR_PRESENT=1 且 PENDING=restore ?"}
    F -->|是| G["清 pending=restore"]
    F -->|否| H["保持 pending"]
    G --> I["进入等待/连接选择"]
    H --> I
    I --> J{"CAR_PRESENT=1 ?"}
    J -->|否| K["进入等待循环"]
    K -->|发现 CarLife 且 MODE_FILE 可读| L["CONNECTED=1，清 pending=restore"]
    K -->|3 次 DISCONNECTED 或超时| X["exit，保留 active/pending"]
    J -->|是| L
    L --> M{"ACTIVE=0 ?"}
    M -->|是| N["建立新会话"]
    M -->|否| O["沿用已有 active 会话"]
    N --> P["进入连接循环"]
    O --> P
```

### 4.2 步骤表

| 步骤 | 监控/判断 | 激活/执行 | 改写 | 出错/回退 |
|---|---|---|---|---|
| 恢复尝试 | CarLife 不存在且（`active=1` 或 `pending=restore`） | 调 `restore_mode()` | 写 Uperf 恢复目标；成功后清 `active`/`pending`，失败写 `pending=restore` | 恢复失败保留 `active`、`restore_gear`、`pending=restore`；之后继续等待 |
| pending 归一 | CarLife 存在且 `pending=restore` | 清除恢复待办，转入当前会话 | 删 `pending` | 不立即恢复，避免连车时把档位写回旧值 |
| 等待 | CarLife 不存在 | 进入等待循环（见第 5 节） | 可能清 `pending=restore` | 超时退出；连续断开退出；状态保留 |
| 不新建会话 | `ACTIVE=1` 且 CarLife 存在 | 保留原 `restore_gear`，进入循环 | 不清 `active`；保留 `pending=apply` | 已有连接状态不会重复保存恢复目标 |
| 新建会话 | `ACTIVE=0` 且 CarLife 存在 | 保存恢复档位、写 `active=1`、采样最终属性、写车机档位、写门铃 | `restore_gear`、`active`、Uperf、`pending`、`doorbell` | 写 Uperf 失败 → `pending=apply`，不删 `active`，进入循环重试 |

## 5. 等待 CarLife

等待仅在当前没有确认的 CarLife 时进行；等待中仍会检测 USB 是否已被拔掉。

```mermaid
flowchart TD
    S["进入等待：WAITED=0，DISC_COUNT=0"] --> L["计算 WAIT_LIMIT：accessory 或 active/pending 用完整值，否则用短探测"]
    L --> A{"WAITED < WAIT_LIMIT ?"}
    A -->|否| T["event.log 记录实际 WAIT_LIMIT 超时；exit"]
    A -->|是| X{"SHORT_WAIT=1 ?"}
    X -->|是| Y["getprop state/config；含 accessory 则 WAIT_LIMIT=SETTLE_TIMEOUT、SHORT_WAIT=0"]
    X -->|否| B
    Y --> B{"is_connected_now 成功?"}
    B -->|是| C{"MODE_FILE 可读?"}
    C -->|是| D["CONNECTED=1；清 pending=restore；break"]
    C -->|否| E["sleep SETTLE_INTERVAL；WAITED 累加"]
    B -->|否| F["读 USB_STATE_FILE"]
    F --> G{"值为 DISCONNECTED ?"}
    G -->|是| H["DISC_COUNT + 1"]
    G -->|否| I["DISC_COUNT 归零"]
    H --> J{"DISC_COUNT >= 3 ?"}
    J -->|是| K["event.log 记录 USB 连续断开；exit"]
    J -->|否| E
    I --> E
    E --> A
```

### 5.1 等待参数

| 参数 | 默认 | 说明 |
|---|---:|---|
| `SETTLE_TIMEOUT` | 120 秒 | 可通过 WebUI 写 `settle_timeout`，合法 10–600 秒；用于 accessory 或 active/pending 场景 |
| `SHORT_SETTLE_TIMEOUT` | 10 秒 | 无 CarLife、无 active/pending 且 USB 属性不含 accessory 时的短探测 |
| `SETTLE_INTERVAL` | 2 秒 | 等待时检查 CarLife / USB 的间隔 |
| 连续断开次数 | 3 | 只有连续 3 次读到 `DISCONNECTED` 才退出 |
| 超时行为 | 退出 | 保留现有 `active` / `pending`，下一次触发再重建 |

### 5.2 关键边界

- **USB 重新枚举**：车机 AOA 握手可能短暂出现 `DISCONNECTED`；必须连续 3 次才退出，避免误判。
- **CarLife 存在但档位文件不可读**：不会计入 USB 断开次数，继续等文件可读或超时。
- **USB 状态文件缺失**：`VALUE` 为空，不增加断开计数，最长等 `SETTLE_TIMEOUT`。
- **非 accessory 短探测**：PC `midi` / 网络共享 `rndis` 等模式没有车机时，默认最多探测 10 秒；如果等待中看到 `accessory` 属性会立即扩展到完整等待。
- **短探测日志**：event.log 会记录 `non-accessory usb, short settle=...` 和 `accessory property seen, extend settle wait to ...`，便于确认等待策略。
- **短探测边界**：到达短探测上限时会再读取一次属性；如果此时才出现 `accessory`，仍会扩展到完整等待，不会在边界直接退出。
- **超时退出**：不清 `active`/`pending`；如果此前恢复失败，保留恢复待办；后续触发继续。
- **发现 CarLife**：若原先有 `pending=restore`，此时清掉它并进入现有/新会话处理，避免把车机连接中的档位误恢复。

## 6. 连接确认、写档位与门铃记录

### 6.1 流程图

```mermaid
flowchart TD
    A["抵达连接确认：CONNECTED=1"] --> B{"ACTIVE=0 ?"}
    B -->|否| H["沿用已有会话，不重写 restore"]
    B -->|是| C["从 last_normal 取恢复目标；非法则当前档位；再非法 balance"]
    C --> D["写 restore_gear；写 active=1；ACTIVE=1"]
    D --> E["重新采样最终 usb.state / usb.config"]
    E --> F["读取 doorbell.changed"]
    F --> G["原地写 MODE_FILE = car_gear"]
    G -->|成功| G1["清 pending；事件日志 car connected"]
    G -->|失败| G2["写 pending=apply；active 保留"]
    G1 --> I["写 CONNECTED 门铃记录，使用最终属性"]
    G2 --> I
    I --> H
    H --> J["连接循环"]
```

### 6.2 步骤表

| 步骤 | 监控/判断 | 激活/执行 | 改写 | 出错/回退 |
|---|---|---|---|---|
| 新建会话判断 | `ACTIVE` 是否为 0 | 仅新会话保存恢复目标；已有会话保留 | 无或写状态 | 已连接时不重复保存 `restore_gear` |
| 恢复目标 | 读 `last_normal`，否则当前档位/`balance` | 记录断开后恢复值 | 写 `restore_gear` | 连续回退到 `balance` |
| 会话标记 | `active` | 允许后续连接循环使用 | 写 `active=1` | 写 Uperf 失败也不会删除此标记 |
| 最终属性 | 重新 `getprop`（这是连接时快照） | 修正门铃旧值问题 | 写 `doorbell` / `doorbell.log` | 属性缺失记为空值 |
| 车机档位写入 | 原地写 `MODE_FILE` | 写 `car_gear` | 只改文件内容，不换 inode | 失败 → `pending=apply`，继续循环重试 |
| 门铃 | `doorbell.changed` + 最终属性 + 等待秒数 | 记录最近一次确认连接 | 覆盖 `doorbell`，追加 `CONNECTED` | `changed` 缺失记 `unknown`；日志超 30 行截断 |
| 进入循环 | 写入结果 | 成功/失败都进入连接循环 | 无 | 失败不是断开，只是 pending |

> 这里的 `CONNECTED` 记录表示“CarLife 连接已确认”，不等同于“Uperf 已实际生效”。Uperf 的写入结果看 `pending` 与 WebUI 状态。

## 7. 连接循环：监控与纠偏

```mermaid
flowchart TD
    S["连接循环"] --> A["读 car_gear；非法则按 performance"]
    A --> B{"MODE_FILE 可读?"}
    B -->|是| C["读当前档位"]
    C --> D{"当前非空且不等于 car_gear ?"}
    D -->|是| E["原地写 car_gear"]
    E -->|成功| F["清 pending=apply；记录 re-apply"]
    E -->|失败| G["设 pending=apply，只记首次失败"]
    D -->|否| H{"当前非空且等于 car_gear ?"}
    H -->|是| I["清 pending=apply"]
    H -->|否| J["保持 pending"]
    B -->|否| J
    F --> K["TICKS++"]
    G --> K
    I --> K
    J --> K
    K --> L{"达到 CAR_CHECK_INTERVAL 周期?"}
    L -->|否| N["sleep POLL_INTERVAL"]
    L -->|是| M{"CarLife 仍存在?"}
    M -->|是| N
    M -->|否| O["break"]
    N --> S
    O --> P["restore_mode() 后退出"]
```

### 7.1 连接期步骤表

| 步骤 | 监控/判断 | 激活/执行 | 改写 | 出错/回退 |
|---|---|---|---|---|
| 读配置 | 每次循环读 `car_gear` | 非法则使用 `performance` | 无（初始化阶段才会写回非法默认值） | 继续运行 |
| 比较档位 | 读 Uperf 当前档位 | 当前值 != `car_gear` 时重写 | 原地写 `MODE_FILE` | 写失败设 `pending=apply`，不退出 |
| 清 pending | 当前值已等于 `car_gear` | 认为应用完成 | 删 `pending` | 文件不可读时不清 |
| 记录限流 | `pending=apply` 已存在 | 不重复刷写失败日志 | 追加 `event.log` | 日志仍按 220 行阈值截断 |
| 断开检测 | 每 4 秒 `pidof` | CarLife 消失 → break | 无 | 进入 `restore_mode()`；恢复失败保留状态 |
| 周期 | 每 2 秒 | 保持纠偏 | 无 | 连接期间持续运行；断开后退出 |

### 7.2 档位写入方式

`write_mode` 使用 shell 重定向原地写：

```sh
printf '%s\n' "$1" > "$MODE_FILE" 2>/dev/null
```

不写临时文件、不 `mv`，因为 Uperf 的接口配置名是 `switchInode`，并使用了 inotify/`CreatePresetInode`；换 inode 可能导致 Uperf 监听的旧文件失效。写入失败只表现为命令返回非零，由调用方置 `pending` 并重试。

## 8. 断开与恢复：`restore_mode()`

```mermaid
flowchart TD
    S["restore_mode()"] --> A{"ACTIVE=1 或 PENDING=restore ?"}
    A -->|否| X["立即返回，不改状态"]
    A -->|是| B["读 restore_gear"]
    B --> C{"合法?"}
    C -->|是| D["R = restore_gear"]
    C -->|否| E["读 last_normal"]
    E --> F{"合法?"}
    F -->|是| G["R = last_normal"]
    F -->|否| H["R = balance"]
    D --> I["原地写 MODE_FILE = R"]
    G --> I
    H --> I
    I -->|成功| J["删 active；清 pending；last_normal=R；ACTIVE=0；记录 restored"]
    I -->|失败| K["写 pending=restore；保留 active 与 restore_gear"]
    J --> X2["返回"]
    K --> X2["返回"]
```

### 8.1 触发场景

| 场景 | 处理 | 成功后 | 失败后 |
|---|---|---|---|
| 连接循环发现 CarLife 消失 | 调 `restore_mode()` | 删 `active`/`pending`，更新 `last_normal` | 保留 `active`/`restore_gear`，写 `pending=restore` |
| 启动时 `active=1` 且无 CarLife | 先恢复；成功则继续等待，失败保留 pending | 进入等待流程 | 保留 `active`/`pending=restore`，等待或退出 |
| 启动时 `pending=restore` | 尝试恢复 | 清 pending | 保留 pending，等下次触发 |
| 收到 TERM/INT | 先恢复，再退出 | 清 active/pending | 保留 active/pending，退出 |
| 卸载 | 卸载脚本停止主服务，再根据 active 或 `pending=restore` 恢复 | 清理状态目录 | 仍清理状态目录（模块将移除） |

### 8.2 恢复目标优先级

1. `restore_gear`
2. `last_normal`
3. `balance`

`restore_gear` 在新建会话时由 `last_normal`（非连接态采样）保存；`last_normal` 由每次无会话事件读取当前合法档位更新。

## 9. `active` / `pending` 状态机

```mermaid
flowchart LR
    IDLE["Idle<br/>active=0 pending=无"] --> WAIT["Waiting<br/>active=0 pending=无"]
    IDLE --> ACTIVE["Active<br/>active=1 pending=无"]
    IDLE --> APPLY["ApplyPending<br/>active=1 pending=apply"]
    WAIT --> ACTIVE
    WAIT --> APPLY
    WAIT --> IDLE
    ACTIVE -->|"2秒纠偏成功"| ACTIVE
    ACTIVE -->|"写档失败"| APPLY
    APPLY -->|"重试成功 / 文件已为目标值"| ACTIVE
    APPLY -->|"写仍失败"| APPLY
    ACTIVE -->|"断开恢复成功"| IDLE
    ACTIVE -->|"断开恢复失败"| RESTORE["RestorePending<br/>active=1 pending=restore"]
    APPLY -->|"断开恢复成功"| IDLE
    APPLY -->|"断开恢复失败"| RESTORE
    RESTORE -->|"下次触发恢复成功"| IDLE
    RESTORE -->|"下次触发恢复仍失败"| RESTORE
    RESTORE -->|"车机重新出现，清 restore pending"| ACTIVE
    ACTIVE -->|"服务被 SIGKILL 后残留"| STALE["StaleActive<br/>active=1 无车"]
    STALE -->|"新触发恢复成功"| IDLE
    STALE -->|"新触发恢复失败"| RESTORE
```

### 9.1 状态含义

| 状态 | 文件 | 说明 |
|---|---|---|
| Idle | 无 `active`，无 `pending` | 没有车机会话 |
| Waiting | 无 `active`，无 `pending` | 主服务等待 CarLife；不是持久状态，只在事件服务存在期间 |
| Active | `active=1`，无 `pending` | 车机确认，档位已写入；连接循环纠偏 |
| ApplyPending | `active=1`，`pending=apply` | 已确认连接但 Uperf 写档失败；连接循环持续重试；UI 警告 |
| RestorePending | `active=1`，`pending=restore` | 断开恢复写失败；`active` 保留以便重试；UI 显示恢复待重试 |
| StaleActive | `active=1` 无车 | 通常是 SIGKILL/异常残留；下一次触发先恢复 |

补充：

- `active=0` 加 `pending=apply` 是无效组合，启动时清理。
- `active=1`、`pending=restore` 时，WebUI 判定为“恢复待重试”，而不是“正常连接”。
- 新触发如果发现车机已重新出现，会清除 `pending=restore`，沿用原有 `active` 会话；恢复目标仍保留，等下一次断开使用。
- 处于 `RestorePending` 时模块没有常驻进程；只有下一次 USB/开机/CE 触发才会重试恢复。

### 9.2 WebUI 的派生状态

| active | CarLife 进程 | pending | 状态文字 | 颜色/提示 |
|---|---|---|---|---|
| 1 | 1 | apply | 已连接·写入待重试 | 警告 |
| 1 | 1 | 无 | 车机已连接 | 正常 |
| 1 | 0 | restore | 恢复待重试 | 警告 |
| 1 | 0 | 无 | 状态残留 | 警告 |
| 0 | 0 | restore | 恢复待重试 | 警告 |
| 其他 | 任意 | 任意 | 车机未连接 | 默认 |

UI 的 `connected` 只表示 `active && CarLife 进程存在`；只有这个状态才会在点选档位时同步写 Uperf。

## 10. 错误回退矩阵

| 错误/边界 | 检测方式 | 即时处理 | 状态/重试/重建 |
|---|---|---|---|
| `boot_completed` 不是 1 | `getprop` | 主/唤醒服务退出 | 无状态改动；等下一次触发或 boot_completed |
| 锁目录存在，旧 PID 已死 | `/proc`/`kill -0` | 删除陈旧锁，重试创建 | 新实例继续；避免永久锁死 |
| 锁存在，PID 复用但 cmdline 不含 event.sh | 读 `/proc/<pid>/cmdline` | 按陈旧锁处理 | 清除锁、重建 |
| 锁存在，旧进程真是 event.sh | cmdline 匹配 | 退出 | 等现有实例结束或下一次触发 |
| 无 CarLife 超过 `settle_timeout` | 等待循环计时 | 退出 | 保留 active/pending（若有）；下次触发重建 |
| USB 连续 3 次 `DISCONNECTED` | 每次等待采样 sysfs | 退出 | 保留 active/pending；避免拔线空等 |
| CarLife 存在但 MODE_FILE 不可读 | 等待循环检查 | 继续等待 | 不增加断开计数；可等超时/文件恢复 |
| 新建会话写车机档位失败 | `write_mode` 非零 | `pending=apply`；active 保留；进入连接循环 | 循环内每 2 秒重试；成功清 pending |
| 连接期间 Scene 写回档位 | 每 2 秒读 MODE_FILE | 再写 `car_gear` | 写失败 → `pending=apply`；成功→清 pending |
| 断开恢复写失败 | `write_mode` 非零 | `pending=restore`；保留 active/restore_gear | 下一次触发恢复；恢复成功后清 |
| `restore_gear` 非法 | 合法性检查 | 用 `last_normal` | 再非法用 `balance` |
| `pending` 孤立且 active=0 | 启动检查 | 清理孤立 apply | 不参与后续恢复 |
| 属性缺失或 USB 状态文件不可读 | 读文件为空 | 不强制判车机/不计数 | 超时退出；后续触发重建 |
| TERM/INT | 信号 trap | 尝试恢复，再退出 | 恢复失败则保留 pending/active |
| SIGKILL / 服务被强杀 | 无 trap | 磁盘状态保留 | 下一次触发：清陈旧锁、读 active/pending、恢复；开机同理 |
| 日志文件缺失/损坏 | 文件检查 | 新建或按空值 | 门铃 prev 缺失 → `init`；changed 缺失 → `unknown` |
| 卸载 | 卸载脚本 | 停主服务；active 或 pending restore 时写恢复目标 | 删除状态目录 |
| initrc 不可用（late-load/禁用） | 外部/模块检查 | 没有服务启动 | 需标准启动模式、启用 initrc、`ksud initrc refresh` 后重启 |
| WebUI 没有 root 桥或命令失败 | JS 检查/异常 | 显示错误 | 不修改状态；刷新重试；用户可手动重连 root 管理器 |

### 10.1 运行中的重建顺序

每次服务重启、开机、下一次属性触发都按同一套“从磁盘重建”的流程：

1. 创建/读取状态目录；
2. 获取锁，或清理陈旧锁；
3. 检查 `boot_completed`；
4. 读取 `car_gear`、`active`、`pending`；
5. 清理孤立 `pending=apply`；
6. 在合适时重用/更新 `last_normal`；
7. 初始采样属性与 CarLife；
8. 按第 4 节处理恢复、等待、连接；
9. 改写状态并记录日志；
10. 退出或进入连接循环。

### 10.2 冷启动示意

```mermaid
flowchart TD
    A["开机/新触发/上轮服务被杀"] --> B["创建状态目录，拿锁"]
    B --> C{"锁可重建?"}
    C -->|否| X["退出等待"]
    C -->|是| D["读 car_gear/active/pending"]
    D --> E{"active=1 或 pending=restore 且无车?"}
    E -->|是| F["restore_mode()"]
    F --> G{"恢复成功?"}
    G -->|是| H["清 active/pending；继续等待"]
    G -->|否| I["保留 active/pending=restore；等待下一次"]
    E -->|否| J{"车机存在?"}
    J -->|是| K["新建会话或沿用 active；进入循环"]
    J -->|否| L["等待 CarLife"]
    L --> M["找到则连接；3次断开/超时则退出"]
```

### 10.3 构建与注入层面的重建

- `sh build.sh` 打包 6 个模块文件；固定权限：`event.sh`/`uninstall.sh` 为 755，其余为 644，并固定 zip 时间戳。
- 模块安装后必须**重启**，让 root 管理器把 `initrc/*.rc` 注入 `init.rc`；本版 `.rc` 同时定义 `carsystem_usb_event`、`carsystem_usb_wake` 两个服务。
- 若注入未生效：检查模块 init.rc 未禁用、当前非 late-load；执行 `ksud initrc refresh` 后再次重启。
- 版本号升到 `1.3.0` / `versionCode 5`，覆盖旧版安装时 root 管理器可识别更新。

## 11. WebUI 流程

```mermaid
flowchart TD
    A["打开模块 WebUI"] --> B{"检测到 window.ksu.exec ?"}
    B -->|否| X["显示无桥接错误，不刷新"]
    B -->|是| C["初始化按钮和 1.5 秒定时刷新"]
    C --> D["一次 ksu.exec 读取 9 项：当前档位 / car_gear / active / restore / pidof / settle_timeout / doorbell / doorbell.log 末 3 行 / pending"]
    D --> E["解析并更新当前档位、门铃诊断、等待时间"]
    E --> F["根据 active、CarLife、pending 派生状态"]
    F --> G["渲染状态文字与颜色"]
    C --> H["用户点击档位"]
    H --> I["写 car_gear；若 connected 则同步写 Uperf"]
    C --> J["用户保存等待时间"]
    J --> K["校验 10–600，写 settle_timeout"]
    C --> L["展开事件日志"]
    L --> M["读取 event.log 末 20 行"]
```

### 11.1 WebUI 步骤表

| 操作 | 监控/判断 | 激活/执行 | 改写 | 失败回退 |
|---|---|---|---|---|
| 刷新 | 1.5 秒一次；`busy` 防止并发；桥接必须存在 | 一次 root 调用读全部字段 | 无（只读） | 异常显示错误条；保留上次视图 |
| 状态派生 | `active`、`pidof`、`pending` | 计算连接/待写入/待恢复/残留 | 无 | 不把 active 残留误显示为正常连接 |
| 选择档位 | 合法性 | 写 `car_gear`；仅在 `connected` 时直接写 Uperf 文件 | `car_gear`，可能写 `cur_powermode.txt` | 命令失败显示错误；不改变 `selected` 直到成功完成流程 |
| 保存等待时间 | 10–600 整数 | 写 `settle_timeout` | `settle_timeout` | 输入非法或命令失败时提示并保持旧值 |
| 查看事件日志 | `<details>` 展开 | `tail -n 20 event.log` | 无 | 显示错误/“暂无事件日志” |
| 立即重检 | 按钮 | 再执行 refresh | 无 | 错误条 |

`connected` 在前端定义为 `active && (pidof CarLife)`；因此 pending restore 即使 `active=1` 也不会被当作正常连接，选择档位时不会直接改 Uperf。

## 12. 监控、激活、改写总表

### 12.1 监控

| 监控对象 | 谁在监控 | 频率/时机 | 失败处理 |
|---|---|---|---|
| `sys.usb.state` / `sys.usb.config` | Android init | 属性变化 | 后续触发；依赖系统属性确实变化 |
| `sys.boot_completed` | 主/唤醒服务 | 每次启动 | 非 1 退出；等下一次触发 |
| `sys.user.0.ce_available` | Android init | 属性变为 true | 仅作额外触发；主服务仍检查 boot |
| `pidof com.baidu.carlife.oppo` | 主服务 | 等待每 2 秒；连接每 4 秒 | 缺失→等待或断开恢复；超时/连续断开退出 |
| `/sys/class/android_usb/android0/state` | 主服务 | 等待循环每次 | 连续 3 次 DISCONNECTED 才退出 |
| `cur_powermode.txt` | 主服务 | 连接期间每 2 秒 | 不可读时跳过；写失败 pending |
| `event.log` | 主/唤醒服务 | 每次日志 | 超过 220 行截断为 200 行 |
| `doorbell.log` | WAKE/主服务 | 每次唤醒/连接 | 超过 30 行截断为 20 行 |
| `settle_timeout` | 主服务/WebUI | 服务启动；UI 保存 | 非法/越界时保持默认 120 秒 |
| WebUI 状态 | 页面 | 打开时每 1.5 秒 | 显示错误条；不修改状态 |

### 12.2 激活

| 激活点 | 条件 | 结果 |
|---|---|---|
| init 属性触发 | 四个属性变化 | 同时尝试启动两个 oneshot 服务 |
| 主服务锁 | `event.lock` 可创建，或旧锁可重建 | 启动主事件处理 |
| 新建会话 | `ACTIVE=0` 且确认 CarLife | 写 `active=1`、保存恢复目标 |
| pending apply | 新建会话或纠偏写 Uperf 失败 | 保持会话，循环重试 |
| pending restore | 断开恢复写失败 | 保留 active，下一次触发恢复 |
| 等待结束 | 超时/连续 3 次断开 | 退出，不产生常驻进程 |
| 信号 | TERM/INT | 尝试恢复后退出 |
| 车机重新出现 | 等待中/新触发检测到 CarLife | 清 pending restore（若存在），进入连接流程 |

### 12.3 改写

| 文件 | 写入者/时机 | 写入方式 | 失败影响 |
|---|---|---|---|
| `/sdcard/Android/yc/uperf/cur_powermode.txt` | 主服务连接/纠偏/恢复；WebUI 已连接时选择档位 | 原地 shell 重定向，不换 inode | 写失败置 `pending=apply/restore` |
| `car_gear` | WebUI 选择；主服务非法时回写默认 | 直接写 | 读失败按空处理 |
| `active` | 主服务新建会话写入；恢复成功删除；写失败时保留 | 直接写/删除 | 作为恢复与 WebUI 状态依据 |
| `pending` | 主服务写 `apply`/`restore`，成功后清 | 直接写/删除 | 保留以防下一次触发丢失恢复信息 |
| `restore_gear` | 新建会话保存恢复目标 | 直接写 | 非法则回退 `last_normal`/`balance` |
| `last_normal` | 无会话启动且无 pending 时采样；恢复成功更新 | 直接写 | 作为异常恢复兜底 |
| `settle_timeout` | WebUI 保存 | 直接写，10–600 校验 | 非法值被服务忽略 |
| `doorbell` | 连接确认时更新 | 直接写最终快照 | 仅影响诊断显示 |
| `doorbell.log` | WAKE 服务每次唤醒；主服务连接 | 追加，超过 30 行截断 | 丢失旧诊断记录，不影响连接 |
| `doorbell.prev` / `doorbell.changed` | WAKE 服务 | 覆盖 | 首次无 prev 用 `init`；缺失用 `unknown` |
| `event.log` | 主服务事件 | 追加，超过 220 行截断 | 不影响控制流 |
| `event.lock` / `event.pid` | 主服务启动/退出 | 创建/删除 | 异常残留由下一次触发验证重建 |

## 13. 时序常数

| 项目 | 默认 | 来源/说明 |
|---|---:|---|
| 等待 CarLife 总时长 | 120 秒 | `SETTLE_TIMEOUT`，可被 `settle_timeout` 覆盖，10–600 秒 |
| 非 accessory 短探测 | 10 秒 | `SHORT_SETTLE_TIMEOUT`；仅无 active/pending 且无 accessory 时 |
| 等待检查间隔 | 2 秒 | `SETTLE_INTERVAL` |
| 连接纠偏间隔 | 2 秒 | `POLL_INTERVAL` |
| CarLife 断开检查 | 4 秒 | `CAR_CHECK_INTERVAL` |
| USB 连续断开退出阈值 | 3 次 | 默认约 4 秒 |
| WebUI 刷新 | 1.5 秒 | 仅页面打开时 |
| 属性触发 | 无固定周期 | Android init 属性事件 |
| 日志截断 | 220/30 行 | `event.log`/`doorbell.log` |

## 14. 已知边界与未验证项

- v1.2.0 已完成一次真车连接/断开测试（2026-12-30）：两个服务均已注入；AOA 时 `sys.usb.config` 变为 `accessory,adb`；`uperf_log.txt` 实际出现 `Preset inode -> 'performance'` 与 `Preset inode -> 'balance'`。样例时序见 [VERIFICATION.md](./VERIFICATION.md)。
- v1.2.0 的 PC 测试确认：默认 MTP、OTG U盘、普通充电器不触发；`midi` 与 `rndis` 会触发并在无 CarLife 时等待 120 秒。
- v1.3.0 已增加 `SHORT_SETTLE_TIMEOUT`：非 accessory 且无 active/pending 时短探测，检测到 accessory 后扩展；本地脚本已验证。尚需刷入后做车机/PC 回归。
- 仍需验证不同车机、USB 调试关闭（可能是 `accessory` 而非 `accessory,adb`）、没有 CarLife / CarLife 启动很晚、写失败 pending 和重复插拔等场景。
- CarLife 进程如果在恢复成功后立刻再次出现，而没有新的 USB 属性触发，模块不会常驻轮询；需要下一次事件触发。
- 如果车机组件启动超过 `settle_timeout`，本次触发会错过；可增大等待时间或重新插拔触发。
- 模块不处理 CarLink、无线 CarPlay、蓝牙；仅针对有线 CarLife+ 的 `com.baidu.carlife.oppo`。
- late-load 模式不支持 initrc 注入；需要标准启动模式。
- 事件服务被 SIGKILL 时，`active`/`pending` 会留在磁盘；下一次开机/触发重建；`TERM`/`INT` 有恢复逻辑。
