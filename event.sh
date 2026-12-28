#!/system/bin/sh
# carsystem_auto_switch_gear - initrc-triggered event service
# 本脚本只在 USB 属性变化 / 开机完成时由 Android init 启动，不常驻。
# 插入 USB 后最多等待 SETTLE_TIMEOUT 秒确认 CarLife 进程；
# 连接车机期间才运行 2 秒一次的档位纠偏循环，断开后恢复并退出。

STATE_DIR="${STATE_DIR:-/data/adb/carsystem_auto_switch_gear}"
MODE_FILE="${MODE_FILE:-/sdcard/Android/yc/uperf/cur_powermode.txt}"
CAR_PROC="${CAR_PROC:-com.baidu.carlife.oppo}"
POLL_INTERVAL="${POLL_INTERVAL:-2}"
CAR_CHECK_INTERVAL="${CAR_CHECK_INTERVAL:-4}"
SETTLE_INTERVAL="${SETTLE_INTERVAL:-2}"
SETTLE_TIMEOUT="${SETTLE_TIMEOUT:-120}"
USB_STATE_FILE="${USB_STATE_FILE:-/sys/class/android_usb/android0/state}"

CAR_GEAR_FILE="$STATE_DIR/car_gear"
ACTIVE_FILE="$STATE_DIR/active"
RESTORE_FILE="$STATE_DIR/restore_gear"
LAST_NORMAL_FILE="$STATE_DIR/last_normal"
LOCK_DIR="$STATE_DIR/event.lock"
EVENT_PID_FILE="$STATE_DIR/event.pid"
LOG_FILE="$STATE_DIR/event.log"

ACTIVE=0

mkdir -p "$STATE_DIR" 2>/dev/null

log_line() {
    printf '%s %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*" >> "$LOG_FILE" 2>/dev/null
    if [ -f "$LOG_FILE" ]; then
        tail -n 200 "$LOG_FILE" > "$LOG_FILE.tmp" 2>/dev/null && mv "$LOG_FILE.tmp" "$LOG_FILE" 2>/dev/null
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

write_mode() {
    [ -n "$1" ] || return 1
    [ -d "${MODE_FILE%/*}" ] || return 1
    printf '%s\n' "$1" > "$MODE_FILE" 2>/dev/null
}

is_connected_now() {
    if [ -n "${DETECT_CMD:-}" ]; then
        # 仅用于本地测试；模块正常运行不设置这个环境变量。
        sh -c "$DETECT_CMD" >/dev/null 2>&1
    else
        pidof "$CAR_PROC" >/dev/null 2>&1
    fi
}

restore_mode() {
    if [ "$ACTIVE" -ne 1 ]; then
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
    write_mode "$R"
    rm -f "$ACTIVE_FILE" 2>/dev/null
    printf '%s\n' "$R" > "$LAST_NORMAL_FILE" 2>/dev/null
    ACTIVE=0
    log_line "car disconnected, restored=$R"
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

# 同一时间只允许一个事件服务；连接期间的纠偏循环也包含在内。
if ! mkdir "$LOCK_DIR" 2>/dev/null; then
    OLD_PID=""
    [ -r "$EVENT_PID_FILE" ] && IFS= read -r OLD_PID < "$EVENT_PID_FILE"
    if [ -n "$OLD_PID" ] && kill -0 "$OLD_PID" 2>/dev/null; then
        exit 0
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

# 记录当前档位，异常情况下可用它作为恢复兜底。
if [ "$ACTIVE" -eq 0 ]; then
    read_line_file "$MODE_FILE"
    if is_valid_restore_gear "$VALUE"; then
        printf '%s\n' "$VALUE" > "$LAST_NORMAL_FILE" 2>/dev/null
    fi
fi

log_line "event start: active=$ACTIVE boot=${BOOT_DONE:-?} usb_state=$(getprop sys.usb.state 2>/dev/null) usb_config=$(getprop sys.usb.config 2>/dev/null) car=$(is_connected_now && echo 1 || echo 0)"

if is_connected_now; then
    CONNECTED=1
else
    CONNECTED=0
fi

if [ "$ACTIVE" -eq 1 ] && [ "$CONNECTED" -eq 0 ]; then
    # 上次连接状态残留，但 CarLife 进程已不存在：先恢复。
    restore_mode
fi

if [ "$CONNECTED" -eq 0 ]; then
    # 给 USB 枚举和持久化存储一点时间；若已明显断开则不等待。
    sleep "$SETTLE_INTERVAL"
    read_line_file "$USB_STATE_FILE"
    if [ "$VALUE" = "DISCONNECTED" ]; then
        log_line "not connected, usb state is DISCONNECTED, exit"
        exit 0
    fi

    WAITED=0
    while [ "$WAITED" -lt "$SETTLE_TIMEOUT" ]; do
        if is_connected_now && [ -r "$MODE_FILE" ]; then
            CONNECTED=1
            break
        fi
        sleep "$SETTLE_INTERVAL"
        WAITED=$((WAITED + SETTLE_INTERVAL))
    done

    if [ "$CONNECTED" -ne 1 ]; then
        log_line "car process not found within ${SETTLE_TIMEOUT}s, exit"
        exit 0
    fi
fi

if [ "$ACTIVE" -eq 0 ]; then
    read_line_file "$MODE_FILE"
    RESTORE_TARGET="$VALUE"
    if ! is_valid_restore_gear "$RESTORE_TARGET"; then
        read_line_file "$LAST_NORMAL_FILE"
        RESTORE_TARGET="$VALUE"
        if ! is_valid_restore_gear "$RESTORE_TARGET"; then
            RESTORE_TARGET=balance
        fi
    fi

    printf '%s\n' "$RESTORE_TARGET" > "$RESTORE_FILE" 2>/dev/null
    printf '1\n' > "$ACTIVE_FILE" 2>/dev/null
    ACTIVE=1
    log_line "car connected, save restore=$RESTORE_TARGET, set=$CAR_GEAR"
    write_mode "$CAR_GEAR"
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
        if [ -n "$VALUE" ] && [ "$VALUE" != "$CAR_GEAR" ]; then
            write_mode "$CAR_GEAR"
            log_line "mode changed while connected: $VALUE -> $CAR_GEAR, re-apply"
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
