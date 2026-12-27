#!/system/bin/sh
# Supervisor for the shimmed USB gadget HAL.
#
# Why: Android's USB framework binds to the gadget HAL once at boot and never
# reconnects after the HAL dies. We therefore keep the stock HAL binary, but
# run it ourselves with libgadgetshim.so preloaded and disable init's copy
# (post-fs-data does `ctl.stop vendor.usb-gadget-hal`). The shim re-links the
# extra functions on every UDC bind so framework toggles (tethering, etc.)
# keep working.
MODDIR=$(readlink -f "${0%/*}/.." 2>/dev/null)
[ -n "$MODDIR" ] || MODDIR=${0%/*}/..
STATE=/data/adb/usb-gadget
LOG=$STATE/log
SHIM=$MODDIR/lib/libgadgetshim.so
HAL=/vendor/bin/hw/android.hardware.usb.gadget-service
GADGET=/config/usb_gadget/g1

mkdir -p "$STATE"

log() {
  printf '%s usbd: %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*" >> "$LOG"
}

fallback() {
  if ! setprop ctl.start vendor.usb-gadget-hal; then
    log "stock HAL start request failed"
    exit 1
  fi
  checks=0
  running=0
  while [ "$checks" -lt 10 ]; do
    sleep 1
    if [ "$(getprop init.svc.vendor.usb-gadget-hal)" = running ]; then
      running=$((running + 1))
      if [ "$running" -ge 3 ]; then
        log "stock HAL running"
        exit 1
      fi
    else
      running=0
    fi
    checks=$((checks + 1))
  done
  log "stock HAL recovery not confirmed after 10s"
  exit 1
}

# Wait for init's early-boot to create the configfs gadget (HAL aborts
# otherwise). 180s is generous; normally this takes a second or two.
n=0
while [ ! -e "$GADGET/os_desc/b.1" ]; do
  n=$((n + 1))
  if [ "$n" -gt 900 ]; then
    log "configfs gadget never appeared; falling back to stock HAL"
    fallback
  fi
  sleep 0.2
done

# /dev node keeper (hidg0, ttyGS<n>)
if [ -x "$MODDIR/bin/nodesd.sh" ]; then
  for p in /proc/[0-9]*; do
    cmd=$(tr '\0' ' ' 2>/dev/null < "$p/cmdline")
    case "$cmd" in *nodesd.sh*) exec_nodes=1; break ;; *) exec_nodes=0 ;; esac
  done
  [ "$exec_nodes" = 0 ] && setsid "$MODDIR/bin/nodesd.sh" >/dev/null 2>&1 </dev/null &
fi

if [ ! -f "$SHIM" ]; then
  log "missing $SHIM; falling back to stock HAL"
  fallback
fi

# Android's linker namespace for /vendor binaries only permits libs under
# /odm /vendor /system/vendor, so LD_PRELOAD from /data is refused. Run the
# HAL in a private mount namespace with an overlayfs on /vendor/lib64 (tmpfs
# upperdir; f2fs upperdir fails with EINVAL) that adds libgadgetshim.so.
OV=$STATE/ovl
BUSYBOX=/data/adb/ksu/bin/busybox
mkdir -p "$OV"

log "starting shimmed HAL"
fails=0
while :; do
  start=$(date +%s)
  setsid "$BUSYBOX" unshare -m /system/bin/sh -c '
    OV=$1; SHIM=$2; STATE=$3
    mount -t tmpfs tmpfs "$OV" || exit 1
    mkdir -p "$OV/u" "$OV/w" || exit 1
    cp "$SHIM" "$OV/u/libgadgetshim.so" || exit 1
    chmod 644 "$OV/u/libgadgetshim.so"
    mount -t overlay overlay -o "lowerdir=/vendor/lib64,upperdir=$OV/u,workdir=$OV/w" /vendor/lib64 || exit 1
    exec env LD_PRELOAD=/vendor/lib64/libgadgetshim.so USB_GADGET_STATE="$STATE" /vendor/bin/hw/android.hardware.usb.gadget-service
  ' sh "$OV" "$SHIM" "$STATE" >>"$LOG" 2>&1 &
  hpid=$!
  wait "$hpid"
  rc=$?
  dur=$(( $(date +%s) - start ))
  log "HAL exited rc=$rc after ${dur}s"
  if [ "$dur" -lt 3 ]; then
    fails=$((fails + 1))
  else
    fails=0
  fi
  if [ "$fails" -ge 3 ]; then
    log "HAL keeps dying; falling back to stock HAL"
    fallback
  fi
  sleep 1
done
