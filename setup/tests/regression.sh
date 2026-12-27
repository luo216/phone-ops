#!/usr/bin/env bash
# Host-only tests. No ADB, live configfs or Android service calls.
set -euo pipefail
cd "$(dirname "$0")/../.."
t=$(mktemp -d)
trap 'rm -rf "$t"' EXIT
export USB_GADGET_STATE=$t/state
ctl() { bash module/bin/usbctl "$@"; }
reject() { if "$@"; then printf 'unexpected success: %s\n' "$*" >&2; exit 1; fi; }
ctl config storage=1 storage_ro=0 storage_ro=1 "storage_image=$t/a = b"
cfg=$USB_GADGET_STATE/config
grep -Fx "storage_image=$t/a = b" "$cfg"
grep -Fx 'storage_ro=1' "$cfg"
cp "$cfg" "$t/before"
reject ctl config storage=0 storage_ro=2
reject ctl config storage
reject ctl config storage_image=
( mv() { return 1; }; export -f mv; reject ctl config storage=0 )
cmp "$cfg" "$t/before"
ctl config storage=1
grep -Fx 'storage=1' "$cfg"
(
  source module/bin/usbctl help >/dev/null
  MODDIR=$PWD/module
  load_android_env() { :; }; sleep() { :; }; svc() { return 1; }
  FUNCS=$t/functions CFGDIR=$t/links UDC_FILE=$t/UDC
  lun=$FUNCS/mass_storage.0/lun.0
  mkdir -p "$lun" "$CFGDIR"
  ln -s "$FUNCS/mass_storage.0" "$CFGDIR/function13"
  printf 'bound\n' > "$UDC_FILE"
  printf '1\n' > "$lun/ro"
  printf '%s\n' "$t/a = b" > "$lun/file"
  touch "$t/a = b"
  reject cmd_apply
  svc() { :; }
  cmd_apply
  printf '0\n' > "$lun/ro"
  reject cmd_apply
  printf '1\n' > "$lun/ro"
  printf 'wrong\n' > "$lun/file"
  reject cmd_apply
  printf '%s' /dev/null > "$USB_GADGET_STATE/acm_dev"
  acm_wait_dev
  [[ $ACMD == /dev/null ]]
)
mkdir -p "$t/Pictures/Screenshots/sub" "$t/Download"
touch -t 202501010101 "$t/Download/old.jpg"
touch -t 202502010101 "$t/Pictures/Screenshots/new.png"
touch -t 202503010101 "$t/Pictures/Screenshots/sub/latest.png"
sed "s|^S=/storage/emulated/0|S=$t|" tools/photo/latest-photo.sh > "$t/photo"
[[ $(bash "$t/photo" all 4) == "${t}/Pictures/Screenshots/sub/latest.png"$'\n'"${t}/Pictures/Screenshots/new.png"$'\n'"${t}/Download/old.jpg" ]]
[[ $(bash "$t/photo" shot) == "$t/Pictures/Screenshots/sub/latest.png" ]]
( find() { [[ $1 != */Screenshots ]] && command find "$@"; }; export -f find; reject bash "$t/photo" all )
# hidctl: named keys/combos validate and write cleanly without a real HID device.
for combo in ALT+F2 NUMLOCK F1 F12 CTRL+SHIFT+ENTER WIN+r; do
  HID_DEV=/dev/null python3 module/bin/hidctl.py key "$combo"
done
HID_DEV=/dev/null python3 module/bin/hidctl.py type "Ab3!"
HID_DEV=/dev/null python3 module/bin/hidctl.py alttext "A"
if HID_DEV=/dev/null python3 module/bin/hidctl.py key F13 2>/dev/null; then
  echo 'F13 unexpectedly accepted' >&2; exit 1
fi
if HID_DEV=/no/such/device python3 module/bin/hidctl.py type x 2>/dev/null; then
  echo 'missing HID device was not reported' >&2; exit 1
fi
printf 'regression tests passed\n'
