#!/system/bin/sh
# Keeps /dev nodes for our extras present. Android's ueventd does not create
# /dev/hidg0 for configfs HID, and a fresh acm function may lack its ttyGS node.
# Runs as root (KernelSU script), loops forever.
STATE=/data/adb/usb-gadget
FUNCS=/config/usb_gadget/g1/functions

while :; do
  if [ -e /sys/class/hidg/hidg0/dev ] && [ ! -c /dev/hidg0 ]; then
    spec=$(cat /sys/class/hidg/hidg0/dev 2>/dev/null)
    case "$spec" in
      *:*)
        [ -e /dev/hidg0 ] && rm -f /dev/hidg0
        mknod /dev/hidg0 c "${spec%%:*}" "${spec#*:}" 2>/dev/null && chmod 600 /dev/hidg0
        ;;
    esac
  fi

  port=$(cat "$FUNCS/acm.GS0/port_num" 2>/dev/null)
  case "$port" in
    ''|*[!0-9]*) ;;
    *)
      dev=/dev/ttyGS$port
      if [ -c "$dev" ]; then
        printf '%s\n' "$dev" > "$STATE/acm_dev" 2>/dev/null
      else
        spec=$(cat "/sys/class/tty/ttyGS$port/dev" 2>/dev/null)
        case "$spec" in
          *:*)
            mknod "$dev" c "${spec%%:*}" "${spec#*:}" 2>/dev/null && chmod 660 "$dev"
            ;;
        esac
      fi
      ;;
  esac

  sleep 1
done
