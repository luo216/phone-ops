#!/usr/bin/env bash
# Install or upgrade the usb-gadget KernelSU module on this phone.
#
# Run as the Termux user (NOT root):   ./module/install.sh [--rebuild]
#
# What it does:
#   1. builds lib/libgadgetshim.so with Termux clang (if missing or --rebuild)
#   2. copies module files to /data/adb/modules/usb-gadget via su
#   3. fixes permissions; leaves /data/adb/usb-gadget runtime state untouched
#   4. tells you whether to reboot (first install / shim changed)
set -eu

HERE=$(cd "$(dirname "$0")" && pwd)
MODID=usb-gadget
DST=/data/adb/modules/$MODID
STATE=/data/adb/usb-gadget
PY=/data/data/com.termux/files/usr/bin/python3
CLANG=/data/data/com.termux/files/usr/bin/clang

REBUILD=0
case "${1:-}" in
  --rebuild) REBUILD=1 ;;
  -h|--help) sed -n '2,12p' "$0" | sed 's/^# \?//'; exit 0 ;;
  '') ;;
  *) echo "未知参数: $1  (试 --help)" >&2; exit 2 ;;
esac

die() { echo "[FAIL] $*" >&2; exit 1; }
ok()  { echo "  [OK] $*"; }

[ "$(id -u)" -eq 0 ] && die "请以 Termux 普通用户运行（脚本内部用 su 提权），不要整段 su -c 执行"

command -v su >/dev/null 2>&1 || die "找不到 su"
su -c id 2>/dev/null | grep -q 'uid=0' || die "root 不可用（需要 KernelSU root）"
su -c "[ -d /data/adb/modules ]" || die "/data/adb/modules 不存在 —— 需要 KernelSU"
ok "root / KernelSU 可用"

[ -x "$PY" ] || die "缺少 Termux python：pkg install python"
[ -x "$CLANG" ] || die "缺少 Termux clang：pkg install clang"
ok "python / clang 已安装"

SO="$HERE/lib/libgadgetshim.so"
if [ "$REBUILD" = 1 ] || [ ! -f "$SO" ]; then
  echo "[*] 编译 libgadgetshim.so ..."
  env -u TERMUX_EXEC__PROC_SELF_EXE sh "$HERE/lib/build.sh" "$SO"
fi
[ -f "$SO" ] || die "libgadgetshim.so 不存在"
ok "shim 就绪: $SO"

STAGE=$(mktemp -d "${HOME:-/data/data/com.termux/files/home}/.usb-gadget-stage.XXXXXX")
trap 'rm -rf "$STAGE"' EXIT
cp -r "$HERE"/. "$STAGE"/
rm -f "$STAGE/install.sh"

su -c "/system/bin/mkdir -p '$DST' && /system/bin/cp -rf '$STAGE'/. '$DST'/" || die "拷贝模块文件失败"
su -c "/system/bin/chmod 755 '$DST'/*.sh '$DST'/bin/*.sh '$DST'/bin/usbctl '$DST'/bin/hidctl.py '$DST'/lib/build.sh" || die "设置模块权限失败"
su -c "/system/bin/chmod 644 '$DST'/module.prop '$DST'/lib/*.so '$DST'/lib/hid-kbd.desc '$DST'/lib/gadgetshim.c" || die "设置模块权限失败"
ok "已安装到 $DST"

if su -c "[ -f '$DST/disable' ]"; then
  echo "[WARN] 模块处于禁用状态：启用请执行 su -c 'rm $DST/disable' 后重启"
fi

if su -c "'$DST/bin/usbctl' status" 2>/dev/null | grep -q 'shim=yes'; then
  echo
  echo "模块正在运行：usbctl 已更新。"
  echo "若本次改动了 shim / usbd.sh / post-fs-data.sh，请重启生效: su -c reboot"
else
  echo
  echo "首次安装或模块未运行 —— 请重启手机: su -c reboot"
  echo "重启后验证: su -c '$DST/bin/usbctl status'   # 应看到 hal: pid=... shim=yes"
fi
