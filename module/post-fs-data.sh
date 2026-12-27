#!/system/bin/sh
# KernelSU post-fs-data: disable init's gadget HAL (so class_start hal skips it)
# and start our shimmed supervisor, which brings up the HAL right after
# init's early-boot has created the configfs gadget.
MODDIR=${0%/*}
STATE=/data/adb/usb-gadget

mkdir -p "$STATE"
if [ ! -f "$STATE/config" ]; then
  cat > "$STATE/config" <<'EOF'
hid=0
acm=0
storage=0
storage_ro=1
storage_image=/data/adb/usb-gadget/storage.img
EOF
  chmod 644 "$STATE/config"
fi

if [ ! -x "$MODDIR/bin/usbd.sh" ] || ! command -v setsid >/dev/null; then
  echo 'supervisor unavailable; keeping stock HAL' >> "$STATE/log"
  exit 1
fi
setprop ctl.stop vendor.usb-gadget-hal || exit 1
setsid "$MODDIR/bin/usbd.sh" >/dev/null 2>&1 </dev/null &
