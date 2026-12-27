#!/usr/bin/env bash
# Run the installer against a disposable tree without adb or root.
set -euo pipefail
cd "$(dirname "$0")/../.."
t=$(mktemp -d)
trap 'rm -rf "$t"' EXIT
ROOT=$PWD
T_HOME=$t/home
T_UID=$(id -u)
export HOME=$T_HOME
mkdir -p "$HOME"
source <(sed -n '/^SKILL_FILES=/,/^)/p' setup/setup.sh)
phone_uid() { :; }
termux_run_cmd() { bash -c "$1"; }
die() { echo "$*" >&2; exit 1; }
ok() { :; }
ad() {
  case "$1" in
    push) cp "$2" "$t/archive" ;;
    shell)
      [[ $2 == 'rm -f '* ]] && return 0
      local script=${2#su -c \'}
      script=${script%\'}
      script=${script//\/data\/local\/tmp\//$t/}
      script=${script//phone-ops-$BASHPID.tar/archive}
      bash -ec "$script" ;;
    *) exit 1 ;;
  esac
}
chown() { :; }
export -f chown
stage_skill
live=$HOME/.claude/skills/phone-ops
[[ -s $live/tools/connection-guide.md ]]
! compgen -G "$HOME/.phone-ops-backup.*" >/dev/null
printf 'local edits' > "$live/README.md"
printf 'fixture' > "$live/local.img"
stage_skill
backups=("$HOME"/.phone-ops-backup.*/phone-ops)
[[ ${#backups[@]} == 1 ]]
grep -qx 'fixture' "${backups[0]}/local.img"
grep -qx 'local edits' "${backups[0]}/README.md"
cmp README.md "$live/README.md"
[[ ! -e $live/local.img ]]
mv() { if [[ $1 == .phone-ops.new ]]; then return 1; fi; command mv "$@"; }
export -f mv
printf 'keep' > "$live/local.img"
if stage_skill; then exit 1; fi
grep -qx keep "$live/local.img"
printf 'skill sync tests passed\n'
