#!/system/bin/sh
# Build libgadgetshim.so on the phone with Termux's clang.
# Usage: sh build.sh [output.so]
set -e
HERE=$(readlink -f "${0%/*}")
OUT=${1:-$HERE/libgadgetshim.so}
CLANG=${CLANG:-/data/data/com.termux/files/usr/bin/clang}

"$CLANG" -shared -fPIC -O2 -Wall -Wextra \
  -D_FORTIFY_SOURCE=0 -U_FORTIFY_SOURCE -fno-stack-protector \
  -o "$OUT" "$HERE/gadgetshim.c"
chmod 644 "$OUT"
echo "built $OUT"
