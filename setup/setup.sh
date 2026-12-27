#!/usr/bin/env bash
# phone-ops setup — 从一台电脑通过 adb 完成手机的全生命周期环境准备与修复。
#
# 典型用法（电脑上，手机已开 USB 调试并 root）：
#   ./setup/setup.sh                    # 全流程：check → termux → packages → claude → skill → module → verify
#   ./setup/setup.sh verify             # 只做体检
#   ./setup/setup.sh claude             # 只修 Claude Code
#   ./setup/setup.sh --serial <id> all  # 多台设备时指定序列号
#
# 详细说明与修复矩阵见 setup/README.md。
set -euo pipefail

HERE=$(cd "$(dirname "$0")" && pwd)
ROOT=$(cd "$HERE/.." && pwd)
PHONE_DIR="$HERE/phone"

T_HOME=/data/data/com.termux/files/home
T_PREFIX=/data/data/com.termux/files/usr
PKG=com.termux

ADB=${ADB:-adb}
SERIAL=""
TERMUX_REINSTALL=${TERMUX_REINSTALL:-0}   # 1 = 强制重装 Termux APK（保留数据）
TERMUX_APK=${TERMUX_APK:-}                # 本地 APK 路径，跳过下载
MODULE_REBUILD=${MODULE_REBUILD:-0}       # 1 = 强制重编 libgadgetshim.so
SSH_PUBKEY_FILE=${SSH_PUBKEY_FILE:-}      # 授权给手机的宿主公钥（默认 ~/.ssh/id_ed25519.pub）

T_UID=""
FAILED=0

info() { printf '\033[1;34m[*]\033[0m %s\n' "$*"; }
ok()   { printf '\033[1;32m[OK]\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m[!]\033[0m %s\n' "$*" >&2; }
die()  { printf '\033[1;31m[X]\033[0m %s\n' "$*" >&2; exit 1; }

usage() {
  sed -n '2,10p' "$0" | sed 's/^# \{0,1\}//'
  cat <<'EOF'

阶段: check termux packages claude skill module verify all（默认 all）
可选调试: ssh（不参与 all 和 verify）
选项:
  --serial <id>         adb 设备序列号（多设备时）
  --apk <file>          指定 Termux APK（默认从 GitHub latest 下载并校验 SHA-256）
  --reinstall-termux    强制重装 Termux APK（adb install -r，保留数据）
  --ssh-pubkey <file>   指定要授权给手机的宿主公钥文件
  --rebuild-module      强制重编 usb-gadget shim（libgadgetshim.so）
  -h, --help            显示帮助

环境变量: ADB, TERMUX_APK, TERMUX_REINSTALL, MODULE_REBUILD, SSH_PUBKEY_FILE
EOF
}

# ---------------------------------------------------------------- adb helpers

ad() {
  if [ -n "$SERIAL" ]; then "$ADB" -s "$SERIAL" "$@"; else "$ADB" "$@"; fi
}

need_device() {
  command -v "$ADB" >/dev/null 2>&1 || die "找不到 adb（NixOS: nix shell nixpkgs#android-tools，或设置 ADB=/path/to/adb）"
  local st
  st=$(ad get-state 2>/dev/null || true)
  if [ "$st" != device ]; then
    die "没有已授权的 adb 设备（adb devices 查看；手机需开 USB 调试并在弹窗点允许）"
  fi
}

need_root() {
  if ! ad shell 'su -c id' 2>/dev/null | grep -q 'uid=0'; then
    die "手机没有 root：本 skill 依赖 KernelSU（模块 + su 提权），请先安装 KernelSU"
  fi
}

phone_uid() {
  if [ -z "$T_UID" ]; then
    T_UID=$(ad shell "su -c 'stat -c %u $T_HOME'" 2>/dev/null | tr -dc '0-9')
    if [ -z "$T_UID" ]; then
      die "读不到 Termux 家目录 $T_HOME：Termux 未安装/未初始化，先运行: $0 termux"
    fi
  fi
}

# 以 Termux 应用身份执行脚本（带 zygote 同款附加组：inet/everybody/ext-storage）
# 用法: termux_run [KEY=VAL ...] < 本地脚本
#       termux_run_cmd '脚本内容' [KEY=VAL ...]
termux_run() {
  phone_uid </dev/null
  local envs="" kv
  for kv in "$@"; do envs="$envs $kv"; done
  local tmp="$T_HOME/.phone-ops-run.$BASHPID.sh"
  local b64
  b64=$(base64 | tr -d '\n')
  [[ -n $b64 ]] || die '拒绝执行空脚本'
  ad shell "su -c 'echo $b64 | base64 -d > $tmp && chmod 700 $tmp && chown $T_UID:$T_UID $tmp'" >/dev/null || die "写入临时脚本失败"
  local rc=0
  ad shell "su -g $T_UID -G 3003 -G 9997 -G $((T_UID+10000)) -G $((T_UID+40000)) $T_UID -c 'env -i HOME=$T_HOME PREFIX=$T_PREFIX PATH=$T_HOME/.local/bin:$T_PREFIX/bin LD_LIBRARY_PATH=$T_PREFIX/lib TMPDIR=$T_PREFIX/tmp TERM=dumb$envs $T_PREFIX/bin/bash $tmp </dev/null'" || rc=$?
  ad shell "su -c 'rm -f $tmp'" >/dev/null 2>&1 || true
  return "$rc"
}

termux_run_cmd() {
  local cmd="$1"; shift
  printf '%s\n' "$cmd" | termux_run "$@"
}

# Termux 的 App 必须被 AMS 跟踪其进程/FGS，否则 netd 会拦截 uid 10385 的流量
ensure_termux_service() {
  ad shell "su -c 'dumpsys activity services $PKG 2>/dev/null | grep -q TermuxService || { am start -n $PKG/.app.TermuxActivity >/dev/null 2>&1; sleep 1; am start-foreground-service -n $PKG/.app.TermuxService >/dev/null 2>&1; }'" >/dev/null 2>&1 || true
}

# ---------------------------------------------------------------- stages

stage_check() {
  info "== 前置检查 =="
  local abi model sdk
  abi=$(ad shell getprop ro.product.cpu.abi | tr -d '\r')
  model=$(ad shell getprop ro.product.model | tr -d '\r')
  sdk=$(ad shell getprop ro.build.version.sdk | tr -d '\r')
  ok "设备: $model (Android API $sdk, ABI $abi)"
  if ad shell 'su -c id' 2>/dev/null | grep -q 'uid=0'; then
    ok "root 可用 (KernelSU/Magisk)"
  else
    die "手机没有 root：本 skill 依赖 KernelSU（模块 + su 提权）"
  fi
  if termux_installed; then
    ok "Termux 已安装"
  else
    warn "Termux 未安装（运行 termux 阶段）"
  fi
  if ad shell "su -c 'test -x $T_PREFIX/bin/bash'" >/dev/null 2>&1; then
    ok "Termux bootstrap 已初始化"
  else
    warn "Termux bootstrap 未初始化（运行 termux 阶段）"
  fi
}

termux_installed() {
  ad shell "pm path $PKG" | grep -q '^package:'
}

storage_allowed() {
  ad shell "appops get $PKG MANAGE_EXTERNAL_STORAGE" |
    grep -Ei '(^|[[:space:]])MANAGE_EXTERNAL_STORAGE:[[:space:]]*allow([;[:space:]]|$)' >/dev/null
}

install_termux_apk() (
  if [[ -n $TERMUX_APK ]]; then
    [[ -f $TERMUX_APK ]] || die "找不到 $TERMUX_APK"
    ad install -r "$TERMUX_APK"
    exit
  fi
  repo=https://github.com/termux/termux-app/releases
  tag=$(curl -fsSLI -o /dev/null -w '%{url_effective}' "$repo/latest")
  tag=${tag##*/}
  [[ $tag == v[0-9]* ]] || die "无法解析 Termux 版本"
  base="$repo/download/$tag"
  prefix="termux-app_${tag}+github-debug"
  sums=$(curl -fsSL "$base/${prefix}_sha256sums") || die "无法获取 Termux 校验清单"
  abi=$(ad shell getprop ro.product.cpu.abi | tr -d '\r')
  for arch in "$abi" universal; do
    asset="${prefix}_${arch}.apk"
    want=$(awk -v f="$asset" '{sub(/^\*/,"",$2)} $2==f {print $1}' <<< "$sums")
    [[ -z $want ]] || break
  done
  [[ $want =~ ^[0-9a-f]{64}$ ]] || die "缺少有效的 APK 摘要"
  tmp=$(mktemp -d)
  trap 'rm -rf "$tmp"' EXIT
  curl -fL --retry 3 -o "$tmp/$asset" "$base/$asset"
  printf '%s  %s\n' "$want" "$tmp/$asset" | sha256sum -c - || die "APK 校验失败"
  ad install -r "$tmp/$asset"
)

stage_termux() {
  info "== Termux 安装与权限 =="
  if [[ $TERMUX_REINSTALL != 1 ]] && termux_installed; then
    ok "Termux 已安装，跳过 APK（修 APK 时用 --reinstall-termux）"
  else
    install_termux_apk
  fi

  info "授予存储 / 通知 / 后台保活权限"
  if ! ad shell "appops set $PKG MANAGE_EXTERNAL_STORAGE allow" >/dev/null 2>&1; then
    warn "appops MANAGE_EXTERNAL_STORAGE 设置失败"
  fi
  ad shell "pm grant $PKG android.permission.POST_NOTIFICATIONS" >/dev/null 2>&1 || true
  ad shell "su -c 'cmd deviceidle whitelist +$PKG'" >/dev/null 2>&1 || true
  storage_allowed || warn "未确认共享存储权限"

  info "启动 Termux 并等待 bootstrap 初始化（需要手机联网）"
  ad shell "am start -n $PKG/.app.TermuxActivity" >/dev/null 2>&1 || true
  sleep 1
  ad shell "su -c 'am start-foreground-service -n $PKG/.app.TermuxService'" >/dev/null 2>&1 || true
  local i
  for i in $(seq 1 90); do
    if ad shell "su -c 'test -x $T_PREFIX/bin/bash'" >/dev/null 2>&1; then break; fi
    if [ "$i" = 1 ]; then info "等待 Termux bootstrap 下载（最多 3 分钟）..."; fi
    sleep 2
  done
  if ! ad shell "su -c 'test -x $T_PREFIX/bin/bash'" >/dev/null 2>&1; then
    die "Termux 引导未完成：解锁手机并打开 Termux 应用一次、确认能联网，然后重跑: $0 termux"
  fi
  ok "Termux bootstrap 就绪"

  info "创建存储软链 (termux-setup-storage)"
  termux_run_cmd 'printf "y\n" | termux-setup-storage >/dev/null 2>&1 || true'
  if termux_run_cmd 'test -L "$HOME/storage/shared" && ls "$HOME/storage/shared" >/dev/null 2>&1' >/dev/null 2>&1; then
    ok "存储可访问: ~/storage/shared -> /storage/emulated/0"
  else
    warn "~/storage/shared 不可读，请检查 appops 授权与 应用附加组（见 setup/README.md）"
  fi
}

stage_packages() {
  info "== Termux 基础包 =="
  ensure_termux_service
  termux_run < "$PHONE_DIR/packages.sh"
}

stage_claude() {
  info "== Claude Code (Termux + glibc-runner) =="
  ensure_termux_service
  termux_run < "$PHONE_DIR/claude.sh"
}

stage_ssh() {
  info "== SSH 配置 (8022 / 仅公钥) =="
  local key=${SSH_PUBKEY_FILE:-}
  if [ -z "$key" ]; then
    local c
    for c in "$HOME/.ssh/id_ed25519.pub" "$HOME/.ssh/id_rsa.pub" "$HOME/.ssh/id_ecdsa.pub"; do
      if [ -f "$c" ]; then key=$c; break; fi
    done
  fi
  if [ -z "$key" ] || [ ! -f "$key" ]; then
    die "找不到宿主 SSH 公钥（--ssh-pubkey <file> 指定；可先 ssh-keygen -t ed25519 生成）"
  fi
  local b64 out
  b64=$(base64 < "$key" | tr -d '\n')
  out=$(termux_run SSH_PUBKEY_B64="$b64" < "$PHONE_DIR/ssh-config.sh")
  printf '%s\n' "$out"
  if ! printf '%s\n' "$out" | grep -q SSH_CONFIG_OK; then
    die "SSH 配置脚本未成功完成"
  fi
  ensure_termux_service

  # 先验证配置与可启动性，避免把现有可用的 sshd 停掉后起不来
  local out2
  out2=$(termux_run_cmd 'sshd -t 2>&1 && echo SSHD_CONF_OK' 2>&1 || true)
  if ! printf '%s' "$out2" | grep -q SSHD_CONF_OK; then
    die "sshd 配置检查失败（未重启现有 sshd）: $out2"
  fi
  ok "sshd 配置检查通过"
  out2=$(termux_run_cmd 'sshd -D -p 8023 >/dev/null 2>&1 & tp=$!; sleep 0.6; if kill -0 $tp 2>/dev/null && grep -q ":1F57 " /proc/net/tcp /proc/net/tcp6 2>/dev/null; then echo PREFLIGHT_OK; else echo PREFLIGHT_FAIL; fi; kill $tp 2>/dev/null; wait $tp 2>/dev/null' 2>&1 || true)
  if ! printf '%s' "$out2" | grep -q PREFLIGHT_OK; then
    die "sshd 无法在 8023 端口临时启动（未重启现有 sshd）: $out2"
  fi

  # 已在 8022 监听且进程带 everybody(9997) 附加组：配置对新连接即时生效，无需重启
  local st
  st=$(termux_run_cmd 'p=$(pidof sshd 2>/dev/null); p=${p%% *}; if [ -n "$p" ] && grep -q ":1F56 " /proc/net/tcp /proc/net/tcp6 2>/dev/null && grep "^Groups:" /proc/$p/status 2>/dev/null | grep -qw 9997; then echo SSHD_HEALTHY; else echo SSHD_NEED_RESTART; fi' 2>&1 || true)
  if printf '%s' "$st" | grep -q SSHD_HEALTHY; then
    ok "sshd 已在 8022 运行（带 everybody 组），跳过重启"
    return 0
  fi

  info "重启 sshd（旧进程缺少附加组或未监听）..."
  local rc_out
  rc_out=$(termux_run_cmd 'pids=$(pidof sshd 2>/dev/null || true); if [ -n "$pids" ]; then kill $pids 2>/dev/null || true; i=0; while [ $i -lt 30 ] && pidof sshd >/dev/null 2>&1; do sleep 0.2; i=$((i+1)); done; if pidof sshd >/dev/null 2>&1; then kill -9 $pids 2>/dev/null || true; sleep 0.3; fi; fi; sshd 2>&1 || true; sleep 1; p=$(pidof sshd 2>/dev/null); p=${p%% *}; if [ -n "$p" ]; then echo "SSHD_UP pid=$p"; grep "^Groups:" /proc/$p/status 2>/dev/null || true; else echo SSHD_DOWN; fi' 2>&1 || true)
  printf '%s\n' "$rc_out"
  if printf '%s' "$rc_out" | grep -q SSHD_UP; then
    # 从宿主经 adb forward 读取 SSH banner，确认端口真的可连
    ad forward tcp:18022 tcp:8022 >/dev/null 2>&1 || true
    local banner=""
    banner=$(timeout 3 bash -c 'exec 3<>/dev/tcp/127.0.0.1/18022; head -c 8 <&3' 2>/dev/null || true)
    ad forward --remove tcp:18022 >/dev/null 2>&1 || true
    if [ "$banner" = "SSH-2.0-" ]; then
      ok "sshd 已重启并监听 8022"
    else
      warn "sshd 进程存在但 8022 端口未返回 SSH banner（banner='$banner'）"
    fi
  else
    warn "sshd 启动失败，尝试恢复无附加组启动: $rc_out"
    termux_run_cmd 'sshd 2>&1 || true; sleep 1; pidof sshd >/dev/null 2>&1 && echo SSHD_RECOVERED || echo SSHD_FAILED' 2>&1 || true
  fi
}

SKILL_FILES="SKILL.md module/install.sh tools/photo/latest-photo.sh tools/http-server/http-server.py tools/http-server/README.md tools/http-server/win-cmd.sh"

stage_skill() (
  phone_uid
  local archive remote dir
  dir=$T_HOME/.claude/skills
  termux_run_cmd 'mkdir -p "$HOME/.claude/skills" && test -w "$HOME/.claude/skills"' || die "Termux 无法写入 $dir"
  archive=$(mktemp)
  remote=/data/local/tmp/phone-ops-$BASHPID.tar
  trap 'rm -f "$archive"; ad shell "rm -f $remote" >/dev/null 2>&1 || true' EXIT
  tar -C "$ROOT" --exclude=.git --exclude='*.so' --exclude='*.img' --exclude='__pycache__' --exclude='*.pyc' --exclude='tools/key.pub' -cf "$archive" SKILL.md README.md setup tools module
  ad push "$archive" "$remote" >/dev/null
  ad shell "su -c '
    set -e
    cd $dir
    test ! -e .phone-ops.previous || exit 1
    mkdir .phone-ops.new
    trap \"rm -rf .phone-ops.new\" EXIT
    tar -xf $remote -C .phone-ops.new
    for f in $SKILL_FILES; do test -s .phone-ops.new/\$f; done
    chown -R $T_UID:$T_UID .phone-ops.new
    backup=
    if test -d phone-ops; then
      backup=\$(mktemp -d $T_HOME/.phone-ops-backup.XXXXXX)
      chown $T_UID:$T_UID \"\$backup\"
      echo 手机旧版备份位置: \"\$backup/phone-ops\"
      mv phone-ops \"\$backup/phone-ops\"
    fi
    if ! mv .phone-ops.new phone-ops; then
      if test -n \"\$backup\"; then mv \"\$backup/phone-ops\" phone-ops; fi
      exit 1
    fi
  '" || die "同步或备份失败，请检查 $dir 下的暂存、旧版目录及 $T_HOME/.phone-ops-backup.*"
  ok "skill 已同步"
)

stage_module() {
  info "== usb-gadget KernelSU 模块 =="
  phone_uid
  if ! ad shell "su -c 'test -f $T_HOME/.claude/skills/phone-ops/module/install.sh'" >/dev/null 2>&1; then
    die "手机上没有 skill 文件，先运行: $0 skill"
  fi
  local arg=""
  if [ "$MODULE_REBUILD" = 1 ]; then arg="--rebuild"; fi
  ensure_termux_service
  termux_run_cmd "cd $T_HOME/.claude/skills/phone-ops/module && bash ./install.sh $arg"
}

fail() { warn "[FAIL] $*"; FAILED=$((FAILED+1)); }

stage_verify() {
  local v pending=0
  FAILED=0
  info "== 体检 =="
  ad shell "su -c 'test -x $T_PREFIX/bin/bash'" || die "Termux 未初始化"
  if v=$(termux_run CHECK_ONLY=1 < "$PHONE_DIR/packages.sh" 2>&1) && [[ $v == PACKAGES_OK ]]; then
    ok "Termux 基础包齐全"
  else
    fail "基础包检查失败: $v"
  fi
  if v=$(termux_run_cmd 'claude --version' 2>&1) && [[ $v =~ [0-9]+\.[0-9]+\.[0-9]+ ]]; then
    ok "Claude Code: $v"
  else
    fail "claude --version 失败: $v"
  fi
  if storage_allowed; then ok "共享存储已授权"; else fail "未确认共享存储授权"; fi
  if termux_run_cmd 'test -L "$HOME/storage/shared" && ls "$HOME/storage/shared" >/dev/null'; then
    ok "共享目录可读"
  else
    fail "共享目录不可读"
  fi
  if termux_run_cmd "
    test -w ~/.claude/skills && cd ~/.claude/skills/phone-ops || exit 1
    for f in $SKILL_FILES; do test -s \"\$f\" || { echo \"缺少 \$f\" >&2; exit 1; }; done"; then
    ok "skill 基础文件存在，技能目录可写"
  else
    fail "skill 缺少基础文件或技能目录不可写"
  fi
  if ! v=$(ad shell "su -c '/data/adb/modules/usb-gadget/bin/usbctl status'" 2>&1); then
    fail "无法读取模块状态: $v"
  elif [[ $v == *shim=yes* ]]; then
    ok "模块已生效"
  elif [[ $v == *hal:* ]]; then
    warn "模块尚未生效；首次安装后请重启再验证"
    pending=1
  else
    fail "无法识别模块状态"
  fi
  (( FAILED == 0 )) || die "$FAILED 项验证失败"
  (( pending == 0 )) || exit 2
  ok "体检通过"
}

# ---------------------------------------------------------------- main

STAGES=()
while [ $# -gt 0 ]; do
  case "$1" in
    --serial) [ $# -ge 2 ] || die "--serial 需要参数"; SERIAL=$2; shift 2 ;;
    --serial=*) SERIAL=${1#*=}; shift ;;
    --apk) [ $# -ge 2 ] || die "--apk 需要参数"; TERMUX_APK=$2; shift 2 ;;
    --apk=*) TERMUX_APK=${1#*=}; shift ;;
    --reinstall-termux) TERMUX_REINSTALL=1; shift ;;
    --ssh-pubkey) [ $# -ge 2 ] || die "--ssh-pubkey 需要参数"; SSH_PUBKEY_FILE=$2; shift 2 ;;
    --ssh-pubkey=*) SSH_PUBKEY_FILE=${1#*=}; shift ;;
    --rebuild-module) MODULE_REBUILD=1; shift ;;
    -h|--help) usage; exit 0 ;;
    -*) die "未知选项: $1（--help 查看用法）" ;;
    *) STAGES+=("$1"); shift ;;
  esac
done
if [ ${#STAGES[@]} -eq 0 ]; then STAGES=(all); fi

need_device

for s in "${STAGES[@]}"; do
  case "$s" in
    check)    stage_check ;;
    termux)   need_root; stage_termux ;;
    packages) need_root; stage_packages ;;
    claude)   need_root; stage_claude ;;
    ssh)      need_root; stage_ssh ;;
    skill)    need_root; stage_skill ;;
    module)   need_root; stage_module ;;
    verify)   need_root; stage_verify ;;
    all)
      stage_check
      stage_termux
      stage_packages
      stage_claude
      stage_skill
      stage_module
      stage_verify
      ;;
    *) die "未知阶段: $s（可用: check termux packages claude ssh skill module verify all）" ;;
  esac
done
