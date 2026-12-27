#!/usr/bin/env python3
"""USB HID keyboard output via /dev/hidg0 (port of phone ops hid.py).

Usage:
  hidctl.py type <text>            normal typing (US layout)
  hidctl.py key <combo>            e.g. WIN+r, CTRL+SHIFT+ENTER, ALT+F2, NUMLOCK
  hidctl.py alttext <text>         ASCII via Alt+numpad (needs NumLock ON)
  hidctl.py probe [timeout]        ok / no-device / not-read
"""
import os
import signal
import stat
import sys
import time

HID_DEV = os.environ.get("HID_DEV", "/dev/hidg0")

_LAYOUT = [
    (0x04, 'a', 'A'), (0x05, 'b', 'B'), (0x06, 'c', 'C'), (0x07, 'd', 'D'),
    (0x08, 'e', 'E'), (0x09, 'f', 'F'), (0x0a, 'g', 'G'), (0x0b, 'h', 'H'),
    (0x0c, 'i', 'I'), (0x0d, 'j', 'J'), (0x0e, 'k', 'K'), (0x0f, 'l', 'L'),
    (0x10, 'm', 'M'), (0x11, 'n', 'N'), (0x12, 'o', 'O'), (0x13, 'p', 'P'),
    (0x14, 'q', 'Q'), (0x15, 'r', 'R'), (0x16, 's', 'S'), (0x17, 't', 'T'),
    (0x18, 'u', 'U'), (0x19, 'v', 'V'), (0x1a, 'w', 'W'), (0x1b, 'x', 'X'),
    (0x1c, 'y', 'Y'), (0x1d, 'z', 'Z'),
    (0x1e, '1', '!'), (0x1f, '2', '@'), (0x20, '3', '#'), (0x21, '4', '$'),
    (0x22, '5', '%'), (0x23, '6', '^'), (0x24, '7', '&'), (0x25, '8', '*'),
    (0x26, '9', '('), (0x27, '0', ')'),
    (0x2c, ' ', None), (0x2d, '-', '_'), (0x2e, '=', '+'),
    (0x2f, '[', '{'), (0x30, ']', '}'), (0x31, '\\', '|'),
    (0x33, ';', ':'), (0x34, "'", '"'), (0x35, '`', '~'),
    (0x36, ',', '<'), (0x37, '.', '>'), (0x38, '/', '?'),
]

UNMOD = {}
SHIFTED = {}
for _code, _plain, _shift in _LAYOUT:
    if _plain:
        UNMOD[_plain] = _code
    if _shift:
        SHIFTED[_shift] = _code

SPECIAL = {
    'ENTER': 0x28, 'RETURN': 0x28, 'ESC': 0x29, 'BACKSPACE': 0x2a,
    'TAB': 0x2b, 'SPACE': 0x2c, 'CAPS': 0x39, 'NUMLOCK': 0x53,
    'PRINTSCREEN': 0x46, 'SCROLLLOCK': 0x47, 'PAUSE': 0x48,
    'INSERT': 0x49, 'HOME': 0x4a, 'PAGEUP': 0x4b, 'DELETE': 0x4c,
    'END': 0x4d, 'PAGEDOWN': 0x4e, 'RIGHT': 0x4f, 'LEFT': 0x50,
    'DOWN': 0x51, 'UP': 0x52, 'MENU': 0x65,
}
SPECIAL.update({'F%d' % i: 0x39 + i for i in range(1, 13)})
MODS = {'CTRL': 0x01, 'SHIFT': 0x02, 'ALT': 0x04, 'WIN': 0x08}
KP = {'0': 0x62, '1': 0x59, '2': 0x5a, '3': 0x5b, '4': 0x5c,
      '5': 0x5d, '6': 0x5e, '7': 0x5f, '8': 0x60, '9': 0x61}

_REL = bytes(8)
_ALT = bytes([0x04, 0, 0, 0, 0, 0, 0, 0])


def _open_dev():
    # O_WRONLY only: a missing node must never turn into a plain file in /dev
    try:
        st = os.stat(HID_DEV)
    except OSError as exc:
        raise RuntimeError("HID node missing: %s" % exc)
    if not stat.S_ISCHR(st.st_mode):
        raise RuntimeError("%s is not a char device (was it created as a "
                           "plain file? rm it and let nodesd recreate)" % HID_DEV)
    return os.open(HID_DEV, os.O_WRONLY)


def _report(f, mod, key):
    f.write(bytes([mod, 0, key, 0, 0, 0, 0, 0]))


def _tap(f, mod, key, delay=0.06, mod_hold=0.03, post_mod=0.15):
    if mod:
        _report(f, mod, 0)
        time.sleep(mod_hold)
        _report(f, mod, key)
        time.sleep(delay)
        _report(f, mod, 0)
        time.sleep(mod_hold)
        f.write(_REL)
        time.sleep(post_mod)
    else:
        _report(f, 0, key)
        time.sleep(delay)
        f.write(_REL)
        time.sleep(delay)


def _code(ch):
    if ch in UNMOD:
        return 0, UNMOD[ch]
    if ch in SHIFTED:
        return 0x02, SHIFTED[ch]
    return None


class _Timeout(Exception):
    pass


def probe_host(timeout=2.0):
    try:
        st = os.stat(HID_DEV)
    except OSError:
        return "no-device"
    if not stat.S_ISCHR(st.st_mode):
        return "no-device"

    def _alarm(signum, frame):
        raise _Timeout()

    old = signal.signal(signal.SIGALRM, _alarm)
    seconds = max(1, int(timeout))
    try:
        fd = os.open(HID_DEV, os.O_WRONLY)
        try:
            signal.alarm(seconds)
            os.write(fd, _REL)
            return "ok"
        finally:
            os.close(fd)
    except (_Timeout, OSError):
        return "not-read"
    finally:
        signal.alarm(0)
        signal.signal(signal.SIGALRM, old)


def type_text(text, delay=0.06, post_mod=0.15):
    fd = _open_dev()
    with os.fdopen(fd, "wb", buffering=0) as f:
        for ch in text:
            if ch == '\n':
                _tap(f, 0, 0x28, delay, post_mod=post_mod)
            elif ch == '\t':
                _tap(f, 0, 0x2b, delay, post_mod=post_mod)
            else:
                cc = _code(ch)
                if cc is None:
                    raise ValueError("unsupported character: %r" % ch)
                _tap(f, cc[0], cc[1], delay, post_mod=post_mod)


def press(combo, delay=0.05, mod_hold=0.03, post_mod=0.15):
    parts = [p.upper() for p in combo.split('+')]
    key = parts[-1]
    mod = 0
    for p in parts[:-1]:
        if p not in MODS:
            raise ValueError("unknown modifier: %r" % p)
        mod |= MODS[p]
    kc = SPECIAL.get(key)
    if kc is None and len(key) == 1:
        cc = _code(key.lower())
        if cc is None:
            raise ValueError("unsupported key: %r" % combo)
        mod |= cc[0]
        kc = cc[1]
    if kc is None:
        raise ValueError("unsupported key: %r" % combo)
    fd = _open_dev()
    with os.fdopen(fd, "wb", buffering=0) as f:
        _tap(f, mod, kc, delay, mod_hold=mod_hold, post_mod=post_mod)


def alt_text(text, delay=0.004, char_delay=0.02):
    data = text.encode('ascii')
    fd = _open_dev()
    with os.fdopen(fd, "wb", buffering=0) as f:
        for b in data:
            f.write(_ALT)
            time.sleep(delay)
            for d in str(b):
                _report(f, 0x04, KP[d])
                time.sleep(delay)
                f.write(_ALT)
                time.sleep(delay)
            f.write(_REL)
            time.sleep(delay)
            time.sleep(char_delay)


def main(argv):
    if len(argv) < 2:
        sys.stderr.write(__doc__)
        return 2
    cmd = argv[1]
    try:
        if cmd == "type":
            type_text(argv[2])
        elif cmd == "key":
            press(argv[2])
        elif cmd == "alttext":
            alt_text(argv[2])
        elif cmd == "probe":
            print(probe_host(float(argv[2]) if len(argv) > 2 else 2.0))
        else:
            sys.stderr.write(__doc__)
            return 2
    except (RuntimeError, ValueError, IndexError) as exc:
        sys.stderr.write("hidctl: %s\n" % exc)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
