#!/data/data/com.termux/files/usr/bin/bash
# 在 Termux 内运行：更新软件源并安装 phone-ops 基础包。
set -euo pipefail

say() { printf '\n==> %s\n' "$*"; }

CORE=(python clang git curl jq ripgrep coreutils procps busybox wget openssl iproute2 dnsutils mtools)
if [[ ${CHECK_ONLY:-0} == 1 ]]; then
  missing=0
  for package in "${CORE[@]}"; do
    [[ $(dpkg-query -W -f='${db:Status-Status}' "$package" 2>/dev/null) == installed ]] || { echo "缺少 $package"; missing=1; }
  done
  (( missing == 0 )) || exit 1
  echo PACKAGES_OK
  exit 0
fi

export DEBIAN_FRONTEND=noninteractive
pkg update -y
pkg install -y "${CORE[@]}"
say "安装可选包 (tcpdump 需 root-repo)"
pkg install -y root-repo >/dev/null 2>&1 || true
pkg update -y >/dev/null 2>&1 || true
pkg install -y tcpdump >/dev/null 2>&1 || echo "[WARN] tcpdump 安装失败（可选，不影响使用）"

say "完成"
