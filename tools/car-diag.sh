#!/system/bin/sh
# 只读抓取车机连接相关的包、服务、USB 状态、最近广播和日志。
# 用法：su -c 'sh /sdcard/Download/car-diag.sh'
# 注意：抓取结果含通知、使用统计等个人数据，请勿公开上传。
OUT=/sdcard/Download/car-diag
mkdir -p "$OUT" || exit 1
cd "$OUT" || exit 1

{
  date
  id
  echo '--- usb'
  getprop sys.usb.state
  getprop sys.usb.config
  echo '--- packages'
  pm list packages | grep -iE 'carlife|ocar|carplus|carlink'
  echo '--- processes'
  ps -A | grep -iE 'carlife|ocar|carplus|carlink'
  echo '--- uperf mode'
  cat /sdcard/Android/yc/uperf/cur_powermode.txt 2>/dev/null
  echo '--- powercfg'
  ls -l /data/powercfg.sh 2>&1
  echo '--- logcat oldest'
  logcat -b all -d -v threadtime 2>/dev/null | head -1
  echo '--- logcat newest'
  logcat -b all -d -t 1 -v threadtime 2>/dev/null | tail -1
} > state.txt 2>&1

dumpsys usb > usb.txt 2>&1
dumpsys activity broadcasts > broadcasts.txt 2>&1
dumpsys activity services > services.txt 2>&1
dumpsys activity recents > recents.txt 2>&1
dumpsys notification --noredact > notifications.txt 2>&1
dumpsys bluetooth_manager > bluetooth.txt 2>&1
dumpsys usagestats > usagestats.txt 2>&1
dumpsys procstats --hours 3 > procstats.txt 2>&1
dumpsys batterystats --charged > batterystats.txt 2>&1
logcat -b all -v threadtime -d -t 60000 > logcat.txt 2>&1
logcat -b events -v threadtime -d -t 20000 > events.txt 2>&1
cat /data/powercfg.sh > powercfg.txt 2>&1

pm list packages | grep -iE 'carlife|ocar|carplus|carlink' | cut -d: -f2 | while read -r p; do
  echo "===== $p"
  dumpsys package "$p"
done > packages.txt 2>&1

chmod -R a+r "$OUT" 2>/dev/null
echo "DONE $OUT"
