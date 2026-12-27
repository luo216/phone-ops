#!/data/data/com.termux/files/usr/bin/bash
# 经 SSH 在 Windows 上跑 PowerShell：命令转 UTF-16LE base64 走 -EncodedCommand，
# 避免引号转义和中文编码问题。
# 用法: win-ssh.sh [-t 超时秒数(默认60)] [-f 脚本.ps1] 'PowerShell 命令'
# 目标: $WINHOST（默认 winbox），别名见 ~/.ssh/config
set -u

HOST="${WINHOST:-winbox}"
TIMEOUT=60
CMD=""

while [ $# -gt 0 ]; do
  case "$1" in
    -t)
      [ -n "${2:-}" ] || { echo "[X] -t 需要秒数" >&2; exit 1; }
      TIMEOUT="$2"; shift 2 ;;
    -f)
      [ -f "${2:-}" ] || { echo "[X] 文件不存在: ${2:-}" >&2; exit 1; }
      CMD=$(cat "$2"); shift 2 ;;
    -h|--help)
      sed -n '2,5p' "$0" | sed 's/^# \?//'; exit 0 ;;
    *)
      [ -z "$CMD" ] || { echo "[X] 命令重复指定: $1" >&2; exit 1; }
      CMD="$1"; shift ;;
  esac
done

[ -n "$CMD" ] || { echo "用法: win-ssh.sh [-t 秒] [-f 文件] 'PowerShell 命令'" >&2; exit 1; }

# 关进度通知（否则 PowerShell 往 stderr 发 CLIXML 进度块），输出统一 UTF-8
CMD='$ProgressPreference="SilentlyContinue"; [Console]::OutputEncoding=[Text.Encoding]::UTF8; $OutputEncoding=[Text.Encoding]::UTF8; '"$CMD"

B64=$(python3 -c 'import base64,sys; print(base64.b64encode(sys.argv[1].encode("utf-16-le")).decode())' "$CMD") || exit 1

# -OutputFormat Text 避免输出被 CLIXML 包装；grep -a 去掉 ssh 警告噪音
timeout "$TIMEOUT" ssh "$HOST" \
  "powershell -NoProfile -ExecutionPolicy Bypass -OutputFormat Text -EncodedCommand $B64" 2>&1 \
  | command grep -a -v "post-quantum\|store now\|may need to be upgraded\|^\*\* "
