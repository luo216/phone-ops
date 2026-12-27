#!/usr/bin/env python3
"""Phone-side HTTP command channel.

This directory only provides the HTTP server and command slot. USB tethering,
HID keyboard output, SSH and CDC-ACM serial are handled by usbctl and the
existing scripts in tools/.
"""
import argparse
import http.server
import json
import os
import re
import signal
import socket
import subprocess
import sys
import threading
import time
import urllib.parse

BASE = os.path.dirname(os.path.abspath(__file__))
PAYLOAD = os.path.join(BASE, "payload")
CMD = os.path.join(PAYLOAD, "cmd.txt")
LOG = os.path.join(BASE, ".agent.log")
PIDF = os.path.join(BASE, ".httpd.pid")
SRVLOG = os.path.join(BASE, ".httpd.log")
TMPL = os.path.join(PAYLOAD, "agent.ps1.tmpl")
LAGENT_TMPL = os.path.join(PAYLOAD, "agent-linux.sh.tmpl")
STATIC_ALLOW = {"OpenSSH-Win64.zip", "key.pub"}


def _size(path):
    try:
        return os.path.getsize(path)
    except OSError:
        return 0


def _read(path, offset):
    try:
        with open(path, "rb") as f:
            f.seek(offset)
            return f.read().decode("utf-8", "replace")
    except OSError:
        return ""


def _render(template, host_header, linux=False):
    host, _, port = host_header.partition(":")
    port = port or "8080"
    try:
        text = open(template, encoding="utf-8").read()
    except OSError:
        raise RuntimeError("template missing: %s" % template)
    text = text.replace("__PHONE_IP__", host).replace(":8080", ":" + port)
    return text.replace("__PHONE_PORT__", port) if linux else text


class Handler(http.server.BaseHTTPRequestHandler):
    server_version = "http-server/1.0"

    def log_message(self, fmt, *args):
        pass

    def _send(self, body, code=200, ctype="text/plain; charset=utf-8"):
        if isinstance(body, str):
            body = body.encode("utf-8")
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("Cache-Control", "no-store")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        url = urllib.parse.urlparse(self.path)
        query = urllib.parse.parse_qs(url.query)

        if url.path == "/cmd.txt":
            try:
                self._send(open(CMD, "rb").read())
            except OSError:
                self._send(b"")

        elif url.path == "/cgi-bin/log":
            data = query.get("d", [""])[0]
            with open(LOG, "a", encoding="utf-8") as f:
                f.write("\n======== [%s] ========\n"
                        % time.strftime("%H:%M:%S"))
                f.write(data)
                f.write("\n")
            self._send("OK")

        elif url.path == "/cgi-bin/ack":
            open(CMD, "w").close()
            self._send("ACK")

        elif url.path in ("/a", "/agent"):
            try:
                self._send(_render(TMPL, self.headers.get("Host", "")))
            except RuntimeError as exc:
                self._send(str(exc), 500)

        elif url.path == "/lagent":
            try:
                self._send(_render(LAGENT_TMPL, self.headers.get("Host", ""), linux=True))
            except RuntimeError as exc:
                self._send(str(exc), 500)

        elif url.path == "/key.pub":
            path = os.path.join(PAYLOAD, "key.pub")
            if os.path.isfile(path):
                self._send(open(path, "rb").read())
            else:
                self._send("not found", 404)

        elif url.path == "/win-enable-ssh.ps1":
            path = os.path.join(os.path.dirname(BASE), "windows-ssh",
                                "win-enable-ssh.ps1")
            if os.path.isfile(path):
                self._send(open(path, "rb").read())
            else:
                self._send("not found", 404)

        elif url.path.startswith("/static/"):
            name = os.path.basename(url.path)
            path = os.path.join(PAYLOAD, name)
            if name in STATIC_ALLOW and os.path.isfile(path):
                self._send(open(path, "rb").read(),
                           ctype="application/octet-stream")
            else:
                self._send("not found", 404)

        elif url.path == "/":
            st = channel_status()
            self._send("http-server\nrunning: %s\npid: %s\nlog: %s\n"
                       % (st.get("running"), st.get("pid"), LOG))

        else:
            self._send("not found", 404)


def serve(host="0.0.0.0", port=8080, ttl=0):
    os.makedirs(PAYLOAD, exist_ok=True)
    open(CMD, "a").close()
    open(LOG, "a").close()
    httpd = http.server.ThreadingHTTPServer((host, port), Handler)
    httpd.daemon_threads = True
    if ttl:
        timer = threading.Timer(ttl, httpd.shutdown)
        timer.daemon = True
        timer.start()
    try:
        httpd.serve_forever()
    finally:
        httpd.server_close()


def start(host="0.0.0.0", port=8080, ttl=7200):
    args = [sys.executable, os.path.abspath(__file__), "serve",
            "--host", host, "--port", str(port), "--ttl", str(ttl)]
    with open(SRVLOG, "ab") as log:
        proc = subprocess.Popen(args, stdout=log, stderr=log,
                                start_new_session=True)
    with open(PIDF, "w") as f:
        f.write("%d\n" % proc.pid)
    time.sleep(0.6)
    return proc.pid


def stop():
    try:
        pid = int(open(PIDF).read().strip())
    except (OSError, ValueError):
        return False
    try:
        os.kill(pid, signal.SIGTERM)
    except ProcessLookupError:
        pass
    try:
        os.remove(PIDF)
    except OSError:
        pass
    return True


def channel_status(port=8080):
    try:
        pid = int(open(PIDF).read().strip())
    except (OSError, ValueError):
        return {"running": False}
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return {"running": False, "stale_pid": pid}
    reachable = False
    try:
        with socket.create_connection(("127.0.0.1", port), timeout=1):
            reachable = True
    except OSError:
        pass
    return {"running": True, "pid": pid, "port_open": reachable}


def run(cmd, wait=30):
    offset = _size(LOG)
    open(CMD, "w", encoding="utf-8").write(cmd)
    end = time.time() + wait
    data = ""
    while time.time() < end:
        data = _read(LOG, offset)
        if "[start]" in data and re.search(
                r"^\[\d+(?:\.\d+)?s\]\r?$", data, re.M):
            return data
        time.sleep(0.5)
    return data


def tail(lines=60):
    try:
        with open(LOG, "r", errors="replace") as f:
            return "".join(f.readlines()[-lines:])
    except OSError:
        return ""


def main(argv=None):
    parser = argparse.ArgumentParser(description="phone-ops HTTP command channel")
    sub = parser.add_subparsers(dest="command", required=True)
    for name in ("serve", "start"):
        p = sub.add_parser(name)
        p.add_argument("--host", default="0.0.0.0")
        p.add_argument("--port", type=int, default=8080)
        p.add_argument("--ttl", type=int, default=7200)
    sub.add_parser("stop")
    p = sub.add_parser("status")
    p.add_argument("--port", type=int, default=8080)
    p = sub.add_parser("run")
    p.add_argument("cmd")
    p.add_argument("--wait", type=int, default=30)
    p = sub.add_parser("tail")
    p.add_argument("--lines", type=int, default=60)
    args = parser.parse_args(argv)

    if args.command == "serve":
        serve(args.host, args.port, args.ttl)
    elif args.command == "start":
        print("httpd pid:", start(args.host, args.port, args.ttl))
    elif args.command == "stop":
        print("stopped" if stop() else "not running")
    elif args.command == "status":
        print(json.dumps(channel_status(args.port), ensure_ascii=False, indent=2))
    elif args.command == "run":
        print(run(args.cmd, args.wait))
    elif args.command == "tail":
        print(tail(args.lines))


if __name__ == "__main__":
    main()
