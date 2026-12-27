#!/system/bin/sh
# KernelSU late_start: check the supervisor.
MODDIR=${0%/*}
STATE=/data/adb/usb-gadget
HAL=/vendor/bin/hw/android.hardware.usb.gadget-service

mkdir -p "$STATE"
alive=0
for p in /proc/[0-9]*; do
  cmd=$(tr '\0' ' ' 2>/dev/null < "$p/cmdline")
  case "$cmd" in
    *usbd.sh*|*"$HAL"*) alive=1; break ;;
  esac
done

if [ "$alive" -eq 0 ]; then
  setsid "$MODDIR/bin/usbd.sh" >>"$STATE/log" 2>&1 </dev/null &
fi
