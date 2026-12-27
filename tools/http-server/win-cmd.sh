#!/data/data/com.termux/files/usr/bin/bash
# 通过命令通道在目标 Windows 上执行命令，实时显示进度和输出
#
# 前提: Windows 上已跑起 agent（用 http-server.py start 启动 HTTP 服务）
#
# 用法:
#   win-cmd.sh "PowerShell命令"        执行，默认最多等 30 秒
#   win-cmd.sh "命令" 200              最多等 200 秒（长任务用，如装 OpenSSH）
#   win-cmd.sh --tail                  只看最近的回传，不下发命令
#   win-cmd.sh --clear                 清空回传日志
#
# 进度显示: 命令被取走 → "执行中" + 心跳点；agent 执行完会回传完成标记，
#           本脚本一检测到就立刻显示结果，不用干等满超时。

OPS=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
LOG="$OPS/.agent.log"
SLOT="$OPS/payload/cmd.txt"
WAIT_DEFAULT=30

case "${1:-}" in
  --tail)
    echo "=== 回传日志 (最近 60 行) ==="
    tail -60 "$LOG" 2>/dev/null || echo "(暂无数据)"
    exit 0
    ;;
  --clear)
    : > "$LOG"
    echo "[OK] 已清空日志"
    exit 0
    ;;
  --nowait)
    shift
    if [ -z "${1:-}" ]; then echo "用法: win-cmd.sh --nowait \"命令\"" >&2; exit 1; fi
    printf '%s' "$1" > "$SLOT"
    echo "[OK] 已下发（不等待）: $1"
    exit 0
    ;;
  '')
    echo "用法: win-cmd.sh \"命令\" [等待秒数]" >&2
    echo "      win-cmd.sh --tail | --clear | --nowait \"命令\"" >&2
    exit 1
    ;;
esac

CMD="$1"
WAIT="${2:-$WAIT_DEFAULT}"

# 记下当前位置，只显示新增的
# 注意: 不能写 `wc -l < "$LOG" 2>/dev/null` —— 文件不存在时失败的是重定向本身，
#       重定向错误发生在 2>/dev/null 生效之前，会往终端喷一行 bash 报错
if [ -f "$LOG" ]; then
  BEFORE=$(wc -l < "$LOG")
else
  BEFORE=0
fi

echo ">>> 下发: $CMD"
printf '%s' "$CMD" > "$SLOT"

TAKEN=0
DONE=0
i=0
while [ "$i" -lt "$WAIT" ]; do
  sleep 1
  i=$((i+1))

  # 命令被取走？（agent 取走后会清空槽位）
  if [ "$TAKEN" = 0 ] && [ ! -s "$SLOT" ]; then
    TAKEN=1
    printf '    目标机已取走，执行中'
  fi

  # 有新增回传吗？
  NEW=$(tail -n +$((BEFORE+1)) "$LOG" 2>/dev/null)
  if [ -n "$NEW" ]; then
    # agent 执行完会在末尾回传 [耗时s] 这样的完成标记
    if printf '%s\n' "$NEW" | command grep -qE '^\[[0-9.]+s\]$'; then
      DONE=1
      break
    fi
  fi

  # 心跳：已取走但还没结果时，每 5 秒点一个
  if [ "$TAKEN" = 1 ] && [ $((i % 5)) -eq 0 ]; then
    printf '.'
  fi
done
[ "$TAKEN" = 1 ] && echo

echo
if [ "$DONE" = 1 ]; then
  echo "=== 输出 ==="
  tail -n +$((BEFORE+1)) "$LOG" 2>/dev/null
elif [ "$TAKEN" = 1 ]; then
  echo "=== 命令执行中，已等 ${WAIT} 秒仍未完成 ==="
  echo "    （可能真的很久，也可能卡住了）"
  echo "    当前已收到的回传:"
  tail -n +$((BEFORE+1)) "$LOG" 2>/dev/null
  echo
  echo "    继续等:  $0 --tail"
  echo "    强制重来: $0 --nowait \"命令\"   然后 --tail 观察"
else
  echo "=== [X] 命令槽一直没被取走 —— Windows 上的 agent 可能不在跑了 ==="
  echo "    检查: 虚拟机/电脑上的 PowerShell 窗口是否还开着（关掉就断了）"
  echo "    重开: 重跑 http-server.py start"
  echo
  echo "    最近的回传:"
  tail -20 "$LOG" 2>/dev/null
  exit 1
fi
