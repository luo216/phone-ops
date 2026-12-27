#!/data/data/com.termux/files/usr/bin/bash
# 找相册里最新的图，打印绝对路径 —— 给 Claude Code 用 Read 工具"看见"
# 用法: latest-photo.sh [数量] [camera|shot|download|all]
# 约定: 用户会说清数量和来源；没说就最新 1 张，看不清或不对再往前多翻几张
set -uo pipefail

N=1
SCOPE=all
for a in "$@"; do
  case "$a" in
    camera|shot|download|all) SCOPE="$a" ;;
    ''|*[!0-9]*) echo "[X] 无法识别参数: $a" >&2; exit 1 ;;
    *) N="$a" ;;
  esac
done

S=/storage/emulated/0
case "$SCOPE" in
  camera)   DIRS=("$S/DCIM/Camera") ;;
  shot)     DIRS=("$S/Pictures/Screenshots" "$S/DCIM/Screenshots") ;;
  download) DIRS=("$S/Download") ;;
  *)        DIRS=("$S/DCIM/Camera" "$S/Pictures/Screenshots" "$S/DCIM/Screenshots" "$S/Pictures" "$S/Download") ;;
esac

EXIST=()
for d in "${DIRS[@]}"; do [ -d "$d" ] && EXIST+=("$d"); done
if [ "${#EXIST[@]}" -eq 0 ]; then
  echo "[X] 图片目录都不存在 —— 先跑 termux-setup-storage 给存储权限" >&2
  exit 1
fi

# Screenshots 单独搜索两层，从 Pictures 遍历时跳过它。
photos() {
  local d
  local -a prune
  for d in "${EXIST[@]}"; do
    prune=()
    if [[ $d == "$S/Pictures" && -d $d/Screenshots ]]; then
      prune=(-path "$d/Screenshots" -prune -o)
    fi
    find "$d" -maxdepth 2 "${prune[@]}" -type f -not -path '*/.*' \
      \( -iname '*.jpg' -o -iname '*.jpeg' -o -iname '*.png' \
         -o -iname '*.webp' -o -iname '*.gif' -o -iname '*.heic' \) \
      -printf '%T@|%p\n' || return 1
  done
}

if ! LIST=$(photos | sort -rn | awk -v n="$N" 'NR <= n { sub(/^[^|]*[|]/, ""); print }'); then
  echo "[X] 图片搜索不完整，请检查存储权限" >&2
  exit 1
fi

if [ -z "$LIST" ]; then
  echo "[X] 没找到任何图片" >&2
  exit 1
fi
printf '%s\n' "$LIST"
