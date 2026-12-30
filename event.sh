#!/system/bin/sh
# carsystem_auto_switch_gear - initrc-triggered event service
# 本脚本只在 USB 属性变化 / 开机完成时由 Android init 启动，不常驻。
# 1) 带 wake 参数的事件服务只负责记录门铃唤醒诊断，不碰档位。
# 2) 主事件服务负责确认 CarLife、切换/保持档位、断开恢复。
# 主服务只在车机连接期间运行；写入失败会保留 active/pending 并重试。

STATE_DIR="${STATE_DIR:-/data/adb/carsystem_auto_switch_gear}"
MODE_FILE="${MODE_FILE:-/sdcard/Android/yc/uperf/cur_powermode.txt}"
CAR_PROC="${CAR_PROC:-com.baidu.carlife.oppo}"
POLL_INTERVAL="${POLL_INTERVAL:-2}"
CAR_CHECK_INTERVAL="${CAR_CHECK_INTERVAL:-4}"
SETTLE_INTERVAL="${SETTLE_INTERVAL:-2}"
SETTLE_TIMEOUT="${SETTLE_TIMEOUT:-120}"
# 非 accessory USB 模式（midi/rndis/PC 等）没有车机时只做短探测，
# 避免等满 settle_timeout；一旦看到 accessory 属性再扩展到完整等待。
SHORT_SETTLE_TIMEOUT="${SHORT_SETTLE_TIMEOUT:-10}"
USB_STATE_FILE="${USB_STATE_FILE:-/sys/class/android_usb/android0/state}"

CAR_GEAR_FILE="$STATE_DIR/car_gear"
ACTIVE_FILE="$STATE_DIR/active"
RESTORE_FILE="$STATE_DIR/restore_gear"
LAST_NORMAL_FILE="$STATE_DIR/last_normal"
PENDING_FILE="$STATE_DIR/pending"
LOCK_DIR="$STATE_DIR/event.lock"
EVENT_PID_FILE="$STATE_DIR/event.pid"
LOG_FILE="$STATE_DIR/event.log"
SETTLE_TIMEOUT_FILE="$STATE_DIR/settle_timeout"
DOORBELL_FILE="$STATE_DIR/doorbell"
DOORBELL_LOG="$STATE_DIR/doorbell.log"
DOORBELL_PREV_FILE="$STATE_DIR/doorbell.prev"
DOORBELL_CHANGED_FILE="$STATE_DIR/doorbell.changed"

ACTIVE=0
PENDING=""
WAITED=0

mkdir -p "$STATE_DIR" 2>/dev/null

# WebUI 可设置等待 CarLife 出现的时长（10~600 秒），默认保持 120 秒。
SETTLE_CFG=""
[ -r "$SETTLE_TIMEOUT_FILE" ] && IFS= read -r SETTLE_CFG < "$SETTLE_TIMEOUT_FILE"
case "$SETTLE_CFG" in
    ''|*[!0-9]*) ;;
    *)
        if [ "$SETTLE_CFG" -ge 10 ] && [ "$SETTLE_CFG" -le 600 ]; then
            SETTLE_TIMEOUT="$SETTLE_CFG"
        fi
        ;;
esac

log_line() {
    printf '%s %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*" >> "$LOG_FILE" 2>/dev/null
    if [ -f "$LOG_FILE" ]; then
        LINES=$(wc -l < "$LOG_FILE" 2>/dev/null)
        if [ "${LINES:-0}" -gt 220 ]; then
            tail -n 200 "$LOG_FILE" > "$LOG_FILE.tmp" 2>/dev/null && mv "$LOG_FILE.tmp" "$LOG_FILE" 2>/dev/null
        fi
    fi
}

log_doorbell() {
    printf '%s %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*" >> "$DOORBELL_LOG" 2>/dev/null
    if [ -f "$DOORBELL_LOG" ]; then
        LINES=$(wc -l < "$DOORBELL_LOG" 2>/dev/null)
        if [ "${LINES:-0}" -gt 30 ]; then
            tail -n 20 "$DOORBELL_LOG" > "$DOORBELL_LOG.tmp" 2>/dev/null && mv "$DOORBELL_LOG.tmp" "$DOORBELL_LOG" 2>/dev/null
        fi
    fi
}

read_line_file() {
    VALUE=""
    [ -r "$1" ] && IFS= read -r VALUE < "$1"
}

is_valid_car_gear() {
    case "$1" in
        powersave|balance|performance|fast) return 0 ;;
        *) return 1 ;;
    esac
}

is_valid_restore_gear() {
    case "$1" in
        powersave|balance|performance|fast|auto|pedestal|crazy) return 0 ;;
        *) return 1 ;;
    esac
}

is_connected_now() {
    if [ -n "${DETECT_CMD:-}" ]; then
        # 仅用于本地测试；模块正常运行不设置这个环境变量。
        sh -c "$DETECT_CMD" >/dev/null 2>&1
    else
        pidof "$CAR_PROC" >/dev/null 2>&1
    fi
}

usb_is_accessory() {
    case "$1 $2" in
        *accessory*) return 0 ;;
        *) return 1 ;;
    esac
}

# 写档位保持原 inode：Uperf 的 switchInode/inotify 监听原文件，不能 mv 换 inode。
write_mode() {
    [ -n "$1" ] || return 1
    [ -d "${MODE_FILE%/*}" ] || return 1
    printf '%s\n' "$1" > "$MODE_FILE" 2>/dev/null
}

set_pending() {
    PENDING="$1"
    printf '%s\n' "$1" > "$PENDING_FILE" 2>/dev/null
}

clear_pending() {
    PENDING=""
    rm -f "$PENDING_FILE" 2>/dev/null
}

restore_mode() {
    if [ "$ACTIVE" -ne 1 ] && [ "$PENDING" != "restore" ]; then
        return 0
    fi
    read_line_file "$RESTORE_FILE"
    R="$VALUE"
    if ! is_valid_restore_gear "$R"; then
        read_line_file "$LAST_NORMAL_FILE"
        R="$VALUE"
        if ! is_valid_restore_gear "$R"; then
            R=balance
        fi
    fi
    if write_mode "$R"; then
        rm -f "$ACTIVE_FILE" 2>/dev/null
        clear_pending
        printf '%s\n' "$R" > "$LAST_NORMAL_FILE" 2>/dev/null
        ACTIVE=0
        log_line "car disconnected, restored=$R"
    else
        # 写失败时保留 active 与 restore_gear，下一次触发继续重试，不把状态丢掉。
        set_pending restore
        log_line "restore write failed: $R; active/pending retained"
    fi
}

on_signal() {
    log_line "event service stopped by signal"
    restore_mode
    exit 0
}

cleanup_lock() {
    rm -rf "$LOCK_DIR" 2>/dev/null
    rm -f "$EVENT_PID_FILE" 2>/dev/null
}

# ---------------------------------------------------------------------------
# 独立的一次性门铃诊断服务（initrc 以 event.sh wake 启动）
# 它不获取 event.lock，所以主事件服务在等待/连接期间，新的属性触发仍能留下 WAKE。
# ---------------------------------------------------------------------------
if [ "${1:-}" = "wake" ]; then
    if [ "${IGNORE_BOOT:-0}" != "1" ]; then
        BOOT_DONE=$(getprop sys.boot_completed 2>/dev/null)
        [ "$BOOT_DONE" = "1" ] || exit 0
    fi

    CUR_STATE=$(getprop sys.usb.state 2>/dev/null)
    CUR_CONFIG=$(getprop sys.usb.config 2>/dev/null)
    CAR_NOW=0
    is_connected_now && CAR_NOW=1

    PREV_SNAP=""
    [ -r "$DOORBELL_PREV_FILE" ] && IFS= read -r PREV_SNAP < "$DOORBELL_PREV_FILE"
    case "$PREV_SNAP" in
        */*)
            PREV_STATE="${PREV_SNAP%%/*}"
            PREV_CONFIG="${PREV_SNAP#*/}"
            CHANGED=""
            [ "$CUR_STATE" != "$PREV_STATE" ] && CHANGED="sys.usb.state"
            [ "$CUR_CONFIG" != "$PREV_CONFIG" ] && CHANGED="${CHANGED:+$CHANGED,}sys.usb.config"
            [ -z "$CHANGED" ] && CHANGED="boot_or_other"
            ;;
        *)
            CHANGED="init"
            ;;
    esac

    printf '%s/%s\n' "$CUR_STATE" "$CUR_CONFIG" > "$DOORBELL_PREV_FILE" 2>/dev/null
    printf '%s\n' "$CHANGED" > "$DOORBELL_CHANGED_FILE" 2>/dev/null
    log_doorbell "WAKE changed=$CHANGED state=$CUR_STATE config=$CUR_CONFIG car=$CAR_NOW"
    exit 0
fi

# 同一时间只允许一个主事件服务；连接期间的纠偏循环也包含在内。
if ! mkdir "$LOCK_DIR" 2>/dev/null; then
    OLD_PID=""
    [ -r "$EVENT_PID_FILE" ] && IFS= read -r OLD_PID < "$EVENT_PID_FILE"
    if [ -n "$OLD_PID" ] && kill -0 "$OLD_PID" 2>/dev/null; then
        if tr '\000' ' ' < "/proc/$OLD_PID/cmdline" 2>/dev/null | grep -q 'event.sh'; then
            exit 0
        fi
    fi
    rm -rf "$LOCK_DIR" 2>/dev/null
    mkdir "$LOCK_DIR" 2>/dev/null || exit 0
fi

printf '%s\n' "$$" > "$EVENT_PID_FILE" 2>/dev/null
trap on_signal TERM INT
trap cleanup_lock EXIT

if [ "${IGNORE_BOOT:-0}" != "1" ]; then
    BOOT_DONE=$(getprop sys.boot_completed 2>/dev/null)
    if [ "$BOOT_DONE" != "1" ]; then
        exit 0
    fi
fi

read_line_file "$CAR_GEAR_FILE"
CAR_GEAR="$VALUE"
if ! is_valid_car_gear "$CAR_GEAR"; then
    CAR_GEAR=performance
    printf '%s\n' "$CAR_GEAR" > "$CAR_GEAR_FILE" 2>/dev/null
fi

if [ -f "$ACTIVE_FILE" ]; then
    ACTIVE=1
fi

read_line_file "$PENDING_FILE"
PENDING="$VALUE"
if [ "$ACTIVE" -eq 0 ] && [ "$PENDING" = "apply" ]; then
    # active 已不在时 apply 状态无意义，清理。
    clear_pending
fi

# 记录当前档位，异常情况下可用它作为恢复兜底。不要用 restore 待重试中的当前值污染它。
if [ "$ACTIVE" -eq 0 ] && [ -z "$PENDING" ]; then
    read_line_file "$MODE_FILE"
    if is_valid_restore_gear "$VALUE"; then
        printf '%s\n' "$VALUE" > "$LAST_NORMAL_FILE" 2>/dev/null
    fi
fi

# 本次唤醒只采样一次初始属性/进程，避免同一阶段重复 fork；等待循环里仍会重新检查。
INIT_STATE=$(getprop sys.usb.state 2>/dev/null)
INIT_CONFIG=$(getprop sys.usb.config 2>/dev/null)
CAR_PRESENT=0
is_connected_now && CAR_PRESENT=1
log_line "event start: active=$ACTIVE pending=${PENDING:-none} boot=${BOOT_DONE:-?} usb_state=$INIT_STATE usb_config=$INIT_CONFIG car=$CAR_PRESENT"

# 车机不在时，如果存在 active 或待恢复状态，立即尝试恢复；失败则保留 active/pending。
if [ "$CAR_PRESENT" -eq 0 ]; then
    if [ "$ACTIVE" -eq 1 ] || [ "$PENDING" = "restore" ]; then
        restore_mode
    fi
fi

# 车机已经在：之前失败的 restore 先记为待新会话结束时恢复，不要现在恢复。
if [ "$CAR_PRESENT" -eq 1 ] && [ "$PENDING" = "restore" ]; then
    clear_pending
fi

CONNECTED=$CAR_PRESENT

if [ "$CONNECTED" -eq 0 ]; then
    # 等待 CarLife 出现；连续 3 次 DISCONNECTED 才退出，避免 AOA 重新枚举时误退。
    WAIT_LIMIT="$SETTLE_TIMEOUT"
    SHORT_WAIT=0
    if [ "$ACTIVE" -eq 0 ] && [ -z "$PENDING" ]; then
        if ! usb_is_accessory "$INIT_STATE" "$INIT_CONFIG"; then
            if [ "$SETTLE_TIMEOUT" -gt "$SHORT_SETTLE_TIMEOUT" ]; then
                WAIT_LIMIT="$SHORT_SETTLE_TIMEOUT"
                SHORT_WAIT=1
                log_line "non-accessory usb, short settle=${WAIT_LIMIT}s"
            fi
        fi
    fi
    DISC_COUNT=0
    while [ "$WAITED" -lt "$SETTLE_TIMEOUT" ]; do
        if [ "$SHORT_WAIT" -eq 1 ]; then
            CUR_STATE=$(getprop sys.usb.state 2>/dev/null)
            CUR_CONFIG=$(getprop sys.usb.config 2>/dev/null)
            if usb_is_accessory "$CUR_STATE" "$CUR_CONFIG"; then
                WAIT_LIMIT="$SETTLE_TIMEOUT"
                SHORT_WAIT=0
                log_line "accessory property seen, extend settle wait to ${SETTLE_TIMEOUT}s"
            fi
        fi
        # 短探测到达上限时再检查一次扩展，避免 accessory 恰好在边界到达时被截断。
        if [ "$WAITED" -ge "$WAIT_LIMIT" ]; then
            break
        fi
        if is_connected_now; then
            if [ -r "$MODE_FILE" ]; then
                CONNECTED=1
                if [ "$PENDING" = "restore" ]; then
                    clear_pending
                fi
                break
            fi
        else
            read_line_file "$USB_STATE_FILE"
            if [ "$VALUE" = "DISCONNECTED" ]; then
                DISC_COUNT=$((DISC_COUNT + 1))
                if [ "$DISC_COUNT" -ge 3 ]; then
                    log_line "not connected, usb disconnected 3 times, exit"
                    exit 0
                fi
            else
                DISC_COUNT=0
            fi
        fi
        sleep "$SETTLE_INTERVAL"
        WAITED=$((WAITED + SETTLE_INTERVAL))
    done

    if [ "$CONNECTED" -ne 1 ]; then
        log_line "car process not found within ${WAIT_LIMIT}s, exit"
        exit 0
    fi
fi

if [ "$ACTIVE" -eq 0 ]; then
    # 优先使用非连接态启动时采样的 last_normal，避免等待窗口内 Scene 改写污染恢复值。
    read_line_file "$LAST_NORMAL_FILE"
    RESTORE_TARGET="$VALUE"
    if ! is_valid_restore_gear "$RESTORE_TARGET"; then
        read_line_file "$MODE_FILE"
        RESTORE_TARGET="$VALUE"
        if ! is_valid_restore_gear "$RESTORE_TARGET"; then
            RESTORE_TARGET=balance
        fi
    fi

    printf '%s\n' "$RESTORE_TARGET" > "$RESTORE_FILE" 2>/dev/null
    printf '1\n' > "$ACTIVE_FILE" 2>/dev/null
    ACTIVE=1

    # 成功连接时重新采样最终 AOA 属性；此前的门铃服务只记录唤醒瞬间。
    FINAL_STATE=$(getprop sys.usb.state 2>/dev/null)
    FINAL_CONFIG=$(getprop sys.usb.config 2>/dev/null)
    CHANGED=""
    read_line_file "$DOORBELL_CHANGED_FILE"
    CHANGED="$VALUE"
    [ -n "$CHANGED" ] || CHANGED=unknown

    if write_mode "$CAR_GEAR"; then
        clear_pending
        log_line "car connected, save restore=$RESTORE_TARGET, set=$CAR_GEAR"
    else
        # 不再回退/清 active；继续在连接循环里重试，pending 让 WebUI 能提示。
        set_pending apply
        log_line "car connected, save restore=$RESTORE_TARGET, write failed, pending apply"
    fi

    log_doorbell "CONNECTED changed=$CHANGED state=$FINAL_STATE config=$FINAL_CONFIG wait=${WAITED}s"
    printf '%s | CONNECTED | state=%s config=%s | changed=%s | wait=%ss\n' \
        "$(date '+%Y-%m-%d %H:%M:%S')" "$FINAL_STATE" "$FINAL_CONFIG" "$CHANGED" "$WAITED" \
        > "$DOORBELL_FILE" 2>/dev/null
fi

CAR_TICKS=$(( (CAR_CHECK_INTERVAL + POLL_INTERVAL - 1) / POLL_INTERVAL ))
[ "$CAR_TICKS" -lt 1 ] && CAR_TICKS=1
TICKS=0

while true; do
    read_line_file "$CAR_GEAR_FILE"
    if is_valid_car_gear "$VALUE"; then
        CAR_GEAR="$VALUE"
    else
        CAR_GEAR=performance
    fi

    if [ -r "$MODE_FILE" ]; then
        read_line_file "$MODE_FILE"
        if [ -n "$VALUE" ]; then
            if [ "$VALUE" != "$CAR_GEAR" ]; then
                if write_mode "$CAR_GEAR"; then
                    if [ "$PENDING" = "apply" ]; then
                        clear_pending
                    fi
                    log_line "mode changed while connected: $VALUE -> $CAR_GEAR, re-apply"
                else
                    if [ "$PENDING" != "apply" ]; then
                        set_pending apply
                        log_line "write mode failed while connected: $CAR_GEAR, will retry"
                    fi
                fi
            elif [ "$PENDING" = "apply" ]; then
                # 文件已经是目标档位内容，认为应用完成（原地写入不会换 inode）。
                clear_pending
            fi
        fi
    fi

    TICKS=$((TICKS + 1))
    if [ "$TICKS" -ge "$CAR_TICKS" ]; then
        TICKS=0
        if ! is_connected_now; then
            break
        fi
    fi

    sleep "$POLL_INTERVAL"
done

restore_mode
exit 0
