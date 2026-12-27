#!/usr/bin/env python3
"""Line-oriented command agent for the phone's CDC-ACM port on Linux hosts.

Usage: acm_agent2.py [/dev/ttyACMx]     (default: $ACM_DEV or /dev/ttyACM0)

Run it in a terminal on the Linux host while the phone is plugged in, then
drive it from the phone:

    <usbctl> acm tail 5 > out &        # reader first, then send
    <usbctl> acm send "uname -r"$'\\n'

Why this shape:
  * ModemManager probes a newly seen ttyACM for ~25s (AT + QCDM), so open()
    may fail with EBUSY -> retry once a second, up to 60 times.
  * cdc_acm lowers DTR on close, which drops carrier and hangs up the phone
    side; setting CLOCAL keeps the port usable across close/reopen.

Protocol (LF-terminated lines):
  phone -> host: command line
  host -> phone: "[start] <cmd>", combined stdout+stderr, "[done]"
Single command timeout: $ACM_TIMEOUT seconds (default 30).
"""
import os
import select
import subprocess
import sys
import termios
import time
import tty

DEV = sys.argv[1] if len(sys.argv) > 1 else os.environ.get("ACM_DEV", "/dev/ttyACM0")
TIMEOUT = float(os.environ.get("ACM_TIMEOUT", "30"))

fd = None
for _ in range(60):
    try:
        fd = os.open(DEV, os.O_RDWR | os.O_NOCTTY)
        break
    except OSError as exc:
        print("open retry:", exc, flush=True)
        time.sleep(1)
if fd is None:
    sys.exit(1)

tty.setraw(fd)
attrs = termios.tcgetattr(fd)
attrs[2] |= termios.CLOCAL
termios.tcsetattr(fd, termios.TCSANOW, attrs)
print("agent2 ready on", DEV, flush=True)

buf = b""
while True:
    ready, _, _ = select.select([fd], [], [], 1.0)
    if not ready:
        continue
    try:
        data = os.read(fd, 4096)
    except OSError as exc:
        print("read err", exc, flush=True)
        time.sleep(0.2)
        continue
    if not data:
        time.sleep(0.2)
        continue
    buf += data
    while b"\n" in buf:
        line, buf = buf.split(b"\n", 1)
        cmd = line.decode("utf-8", "replace").strip()
        if not cmd:
            continue
        os.write(fd, ("[start] %s\n" % cmd).encode())
        try:
            proc = subprocess.run(["bash", "-c", cmd], capture_output=True, timeout=TIMEOUT)
            out = (proc.stdout + proc.stderr).decode("utf-8", "replace")
        except Exception as exc:
            out = "ERR: %r" % exc
        os.write(fd, out.encode())
        if not out.endswith("\n"):
            os.write(fd, b"\n")
        os.write(fd, b"[done]\n")
