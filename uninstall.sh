#!/system/bin/sh

# 卸载时停止事件服务（以及旧版的守护进程），恢复连接前档位并清理状态。
STATE_DIR=/data/adb/carsystem_auto_switch_gear
MODE_FILE=/sdcard/Android/yc/uperf/cur_powermode.txt

# 当前版本：事件服务。先 TERM，让脚本有机会自行恢复档位。
EVENT_PID=$(cat "$STATE_DIR/event.pid" 2>/dev/null)
if [ -n "$EVENT_PID" ]; then
    kill -TERM "$EVENT_PID" 2>/dev/null
    sleep 1
fi

# 旧版兼容：清理 v1.0.x 的守护进程 / 事件监听。
PID=$(cat "$STATE_DIR/daemon.pid" 2>/dev/null)
if [ -n "$PID" ]; then
    kill -TERM "-$PID" 2>/dev/null
    kill -TERM "$PID" 2>/dev/null
fi

WATCHER=$(cat "$STATE_DIR/watcher.pid" 2>/dev/null)
if [ -n "$WATCHER" ]; then
    kill -TERM "$WATCHER" 2>/dev/null
fi

PENDING=$(cat "$STATE_DIR/pending" 2>/dev/null)
if [ -f "$STATE_DIR/active" ] || [ "$PENDING" = "restore" ]; then
    RESTORE=$(cat "$STATE_DIR/restore_gear" 2>/dev/null)
    case "$RESTORE" in
        powersave|balance|performance|fast|auto|pedestal|crazy) ;;
        *)
            RESTORE=$(cat "$STATE_DIR/last_normal" 2>/dev/null)
            case "$RESTORE" in
                powersave|balance|performance|fast|auto|pedestal|crazy) ;;
                *) RESTORE=balance ;;
            esac
            ;;
    esac
    if [ -d "${MODE_FILE%/*}" ]; then
        printf '%s\n' "$RESTORE" > "$MODE_FILE" 2>/dev/null
    fi
fi

rm -rf "$STATE_DIR" 2>/dev/null
