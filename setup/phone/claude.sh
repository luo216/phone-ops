#!/data/data/com.termux/files/usr/bin/bash
# 在 Termux 内运行：安装/修复 Claude Code（Termux + glibc-runner 方案）。
#
# 原理：Claude Code 2.1.113+ 只发预编译二进制，平台只有 linux-arm64 (glibc)，
#       无 android-arm64。Termux 是 bionic libc，直接跑报 No such file / bad ELF magic。
#       用 Termux 的 glibc-runner(grun) 以 glibc loader 运行官方二进制。
set -euo pipefail

say()  { printf '\n\033[1;32m==> %s\033[0m\n' "$*"; }
die()  { printf '\033[1;31m[×] %s\033[0m\n' "$*" >&2; exit 1; }

TMPD=$HOME/.cache/claude-tmp
WRAP=$HOME/.local/bin/claude
mkdir -p "$HOME/.local/bin" "$TMPD"
export DEBIAN_FRONTEND=noninteractive
if ! command -v grun >/dev/null; then
  pkg update -y
  pkg install -y glibc-repo
  pkg update -y
  pkg install -y glibc-runner
fi
for cmd in curl jq sha256sum; do
  command -v "$cmd" >/dev/null || { pkg install -y curl jq coreutils; break; }
done

say "检查 Claude Code 版本"
cat > "$HOME/.local/bin/claude-update" <<'EOS'
#!/data/data/com.termux/files/usr/bin/bash
set -euo pipefail
BASE=https://downloads.claude.ai/claude-code-releases
BIN=$HOME/.local/share/claude/claude
mkdir -p "${BIN%/*}"
V=$(curl -fsSL "$BASE/latest")
want=$(curl -fsSL "$BASE/$V/manifest.json" | jq -er '.platforms["linux-arm64"].checksum')
[[ $want =~ ^[0-9a-f]{64}$ ]] || { echo '无效的 SHA-256' >&2; exit 1; }
if [[ -f $BIN && $(sha256sum "$BIN" | cut -d ' ' -f1) == "$want" ]]; then
  chmod +x "$BIN"
  echo "已是 $V"
  exit 0
fi
new=$(mktemp "$BIN.XXXXXX")
trap 'rm -f "$new"' EXIT
curl -fL --retry 3 -o "$new" "$BASE/$V/linux-arm64/claude"
printf '%s  %s\n' "$want" "$new" | sha256sum -c -
chmod +x "$new"
mv "$new" "$BIN"
echo "已更新到 $V"
EOS
chmod +x "$HOME/.local/bin/claude-update"
bash "$HOME/.local/bin/claude-update"

cat > "$WRAP" <<'EOS'
#!/data/data/com.termux/files/usr/bin/sh
# 在 Termux 上跑 glibc 版 Claude Code
#   1) 必须 unset LD_PRELOAD —— Termux 会给 shell 设 libtermux-exec.so，
#      它漏进 glibc 进程会导致 "invalid ELF header" / "bad ELF magic"
#   2) Android 没有 /tmp，必须自己给一个可写的 TMPDIR
unset LD_PRELOAD
export TMPDIR="${TMPDIR:-$HOME/.cache/claude-tmp}"
mkdir -p "$TMPDIR" 2>/dev/null
exec grun "$HOME/.local/share/claude/claude" "$@"
EOS
chmod +x "$WRAP"

# 登录 shell 找得到 ~/.local/bin，并防止 LD_PRELOAD 污染 glibc 版 coreutils
touch "$HOME/.bashrc"
grep -q 'export PATH="$HOME/.local/bin:$PATH"' "$HOME/.bashrc" || printf '\nexport PATH="$HOME/.local/bin:$PATH"\n' >> "$HOME/.bashrc"
grep -q '^unset LD_PRELOAD' "$HOME/.bashrc" || printf '\nunset LD_PRELOAD\n' >> "$HOME/.bashrc"

mkdir -p "$HOME/.claude"
SETTINGS="$HOME/.claude/settings.json"
[ -f "$SETTINGS" ] || printf '{}\n' > "$SETTINGS"
tmp=$(mktemp)
jq --arg tmpd "$TMPD" '.env = ((.env // {}) + {DISABLE_AUTOUPDATER: "1", TMPDIR: $tmpd})' "$SETTINGS" > "$tmp"
mv "$tmp" "$SETTINGS"
chmod 600 "$SETTINGS"

"$WRAP" --version || die "Claude Code 启动失败"
say "安装完成；升级用 claude-update，登录信息需自行配置。"
