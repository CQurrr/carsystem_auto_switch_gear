# 更新日志

> 版本对应关系：GitHub Release `v1.0` 为手机内原版模块（`module.prop` 1.1.0 / versionCode 3）；`v1.1` 为优化版。模块内部 `module.prop` 版本号保持与设备已安装版本一致，便于对照。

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
