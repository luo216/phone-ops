#!/usr/bin/env bash
# Build the USBOPS FAT32 image used by the serial bootstrap (Windows + Linux).
# Contains r.bat + agent-win.ps1 + acm_agent2.py (volume label USBOPS).
#
# Usage: ./make-usbops.sh [output.img]
#        (Termux 没有 /usr/bin/env——在手机上用: bash ./make-usbops.sh)
#        SECTORS=262144 ./make-usbops.sh         # 128MB (default 64MB)
#
# Uses mtools instead of mount -o loop: the image may be mapped read-only by
# the USB gadget while we edit it; loop-mounted writes get lost in cache.
set -eu

HERE=$(cd "$(dirname "$0")" && pwd)
IMG="${1:-${IMG:-$HERE/usbops.img}}"
NEW="${IMG}.new.$$"
SECTORS="${SECTORS:-131072}"   # 131072 x 512 = 64MB
LABEL=USBOPS
USBCTL="${USBCTL:-/data/adb/modules/usb-gadget/bin/usbctl}"

command -v mformat >/dev/null 2>&1 || {
  echo "缺少 mtools，先执行: pkg install mtools" >&2
  exit 1
}
for f in r.bat agent-win.ps1 acm_agent2.py; do
  [ -f "$HERE/$f" ] || { echo "缺少源文件: $HERE/$f" >&2; exit 1; }
done

echo "=== 重建 $IMG (${SECTORS} 扇区, 卷标 $LABEL) ==="
mformat -i "$NEW" -C -T "$SECTORS" -F -v "$LABEL" ::
mcopy -i "$NEW" "$HERE/r.bat" "$HERE/agent-win.ps1" "$HERE/acm_agent2.py" ::

CHECK="${NEW}.chk"
mcopy -o -i "$NEW" ::agent-win.ps1 "$CHECK"
if ! command grep -q "VID_18D1" "$CHECK"; then
  echo "[FAIL] 镜像内 agent 不是预期版本" >&2
  rm -f "$NEW" "$CHECK"
  exit 1
fi
mcopy -o -i "$NEW" ::acm_agent2.py "$CHECK"
if ! command grep -q "CLOCAL" "$CHECK"; then
  echo "[FAIL] 镜像内 Linux ACM agent 不是预期版本" >&2
  rm -f "$NEW" "$CHECK"
  exit 1
fi
rm -f "$CHECK"

mv "$NEW" "$IMG"
echo "[OK] 已生成 $IMG ($(ls -lh "$IMG" | awk '{print $5}'))"
echo
echo "如果手机正把它挂给 Windows，让 USB 重新枚举一下:"
echo "  su -c '$USBCTL apply'"
