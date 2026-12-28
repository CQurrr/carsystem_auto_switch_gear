#!/usr/bin/env sh
# 打包 KernelSU 模块 zip：固定文件权限与时间戳，输出根目录平铺的模块包。
set -eu
ROOT="$(cd "$(dirname "$0")" && pwd)"
OUT="${1:-$ROOT/carsystem_auto_switch_gear.zip}"
PYTHON="$(command -v python3 || command -v python || true)"
[ -n "$PYTHON" ] || { echo "python3 is required" >&2; exit 1; }

"$PYTHON" - "$ROOT" "$OUT" <<'PY'
import os, sys, stat, zipfile

root, out = sys.argv[1], sys.argv[2]
files = [
    ("module.prop", 0o644),
    ("README.md", 0o644),
    ("event.sh", 0o755),
    ("uninstall.sh", 0o755),
    ("initrc/carsystem_auto_switch_gear.rc", 0o644),
    ("webroot/index.html", 0o644),
]
for rel, _ in files:
    if not os.path.isfile(os.path.join(root, rel)):
        sys.exit("missing required file: " + rel)

with open(os.path.join(root, "module.prop"), encoding="utf-8") as f:
    prop = f.read()
if "id=carsystem_auto_switch_gear" not in prop or "versionCode=" not in prop:
    sys.exit("invalid module.prop")

with zipfile.ZipFile(out, "w", zipfile.ZIP_DEFLATED) as z:
    for rel, mode in files:
        with open(os.path.join(root, rel), "rb") as f:
            data = f.read()
        info = zipfile.ZipInfo(rel, date_time=(2026, 1, 1, 0, 0, 0))
        info.external_attr = (stat.S_IFREG | mode) << 16
        info.compress_type = zipfile.ZIP_DEFLATED
        z.writestr(info, data)
print("built:", out)
PY
