#!/data/data/com.termux/files/usr/bin/bash
# 在 Termux 内运行：配置手机 sshd（8022 端口、仅公钥）与 host 公钥授权。
# 用法: SSH_PUBKEY_B64=<host-pubkey-base64> ssh-config.sh
set -euo pipefail

B64=${SSH_PUBKEY_B64:-}
if [ -z "$B64" ]; then
  echo "缺少环境变量 SSH_PUBKEY_B64（宿主公钥的 base64）" >&2
  exit 2
fi
PUB=$(printf '%s' "$B64" | base64 -d)
case "$PUB" in
  ssh-*|ecdsa-*|sk-*) ;;
  *) echo "[X] 公钥内容不合法" >&2; exit 1 ;;
esac

SSHD_CONF="$PREFIX/etc/ssh/sshd_config.d/90-phone.conf"
mkdir -p "$(dirname "$SSHD_CONF")"
cat > "$SSHD_CONF" <<'EOF'
# phone-ops 生成的 Termux sshd 配置（只认公钥，禁止 root 登录）
Port 8022
PasswordAuthentication no
KbdInteractiveAuthentication no
PubkeyAuthentication yes
PermitRootLogin no
# 空闲 10 分钟断开，避免手机挂着死连接
ClientAliveInterval 60
ClientAliveCountMax 10
# 允许 ~/.ssh/environment 注入变量（清空 LD_PRELOAD）
PermitUserEnvironment yes
EOF
chmod 600 "$SSHD_CONF"

mkdir -p "$HOME/.ssh"
chmod 700 "$HOME/.ssh"
touch "$HOME/.ssh/authorized_keys"
chmod 600 "$HOME/.ssh/authorized_keys"
if ! grep -qxF "$PUB" "$HOME/.ssh/authorized_keys"; then
  printf '%s\n' "$PUB" >> "$HOME/.ssh/authorized_keys"
fi

cat > "$HOME/.ssh/termux-env.sh" <<'EOF'
#!/data/data/com.termux/files/usr/bin/sh
# SSH 会话专用：清掉 Termux 的 LD_PRELOAD，让 glibc 版 coreutils 能跑
unset LD_PRELOAD
EOF
chmod 700 "$HOME/.ssh/termux-env.sh"
cat > "$HOME/.ssh/environment" <<EOF
BASH_ENV=$HOME/.ssh/termux-env.sh
PATH=$HOME/.local/bin:$PREFIX/bin
EOF
chmod 600 "$HOME/.ssh/environment"

touch "$HOME/.bashrc"
grep -q 'export PATH="$HOME/.local/bin:$PATH"' "$HOME/.bashrc" || printf '\nexport PATH="$HOME/.local/bin:$PATH"\n' >> "$HOME/.bashrc"
grep -q '^unset LD_PRELOAD' "$HOME/.bashrc" || printf '\nunset LD_PRELOAD\n' >> "$HOME/.bashrc"

if [ ! -f "$HOME/.ssh/id_ed25519" ]; then
  ssh-keygen -t ed25519 -N '' -f "$HOME/.ssh/id_ed25519" -C "termux-phone" >/dev/null
fi
ssh-keygen -A >/dev/null 2>&1 || true

echo "PHONE_PUBKEY=$(cat "$HOME/.ssh/id_ed25519.pub")"
echo "SSH_CONFIG_OK"
