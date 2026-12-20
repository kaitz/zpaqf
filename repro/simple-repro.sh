#!/bin/bash
# Simple reproduction: an archive compressed by the original zpaq (v7.15,
# /usr/bin/zpaq) cannot be unpacked by zpaqf 7.15.11f (b1d710a..a4b04a0).
#
# The archive uses a custom method whose MIX component has m=9 inputs
# (m%8=1, m>=9) -- one of the MIX sizes miscompiled by the AVX2 MIX-update
# code added in b1d710a (see repro/README.md). 7.15.11f's JIT then updates
# the wrong mixer weights while decoding, desynchronizes, and fails.
#
# Usage: ./repro/simple-repro.sh [file-to-compress]
# Env:   ZPAQ     compressor   (default /usr/bin/zpaq, original v7.15)
#        ZPAQF    unpacker     (default /usr/local/bin/zpaqf, 7.15.11f)
#        ZPAQFIX  fixed zpaqf  (default ./zpaqf, optional control)
set -u
cd "$(dirname "$0")/.."
ZPAQ=${ZPAQ:-/usr/bin/zpaq}
ZPAQF=${ZPAQF:-/usr/local/bin/zpaqf}
ZPAQFIX=${ZPAQFIX:-./zpaqf}
# normalize to absolute paths (try() runs unpackers from another directory)
for v in ZPAQ ZPAQF ZPAQFIX; do
  eval "$v=\$(readlink -f \"\$$v\" 2>/dev/null || echo \"\$$v\")"
done

W=$(mktemp -d)
trap 'rm -rf "$W"' EXIT

# test data: first 300 KiB of libzpaq.cpp (realistic, non-trivially
# predictable input; trivially predictable data can mask the bug)
DATA=${1:-libzpaq.cpp}
head -c 300000 "$DATA" > "$W/big.cpp"
[ -s "$W/big.cpp" ] || { echo "no data"; exit 1; }

# method with MIX m=9 (1 CM + 8 SSE + MIX); control has MIX m=13 (m%8=5)
M9="x4.0cssssssssm"
M13="x4.0cssssssssssssm"

echo "compression method (MIX m=9):  -m$M9"
echo "control method (MIX m=13):     -m$M13"
echo

"$ZPAQ" 2>&1 | head -1
"$ZPAQF" 2>&1 | head -1
echo

(cd "$W" && "$ZPAQ" a m9.zpaq big.cpp -m"$M9" >/dev/null 2>&1)
(cd "$W" && "$ZPAQ" a m13.zpaq big.cpp -m"$M13" >/dev/null 2>&1)

try() { # $1=archive $2=unpacker $3=label
  rm -rf "$W/out" && mkdir "$W/out"
  (cd "$W/out" && "$2" x "$W/$1" >"$W/log" 2>&1)
  if cmp -s "$W/big.cpp" "$W/out/big.cpp" 2>/dev/null; then
    echo "  $1 unpacked by $3: OK"
  else
    echo "  $1 unpacked by $3: FAIL"
    sed 's/^/      /' "$W/log" | grep -v '^$' | head -6
  fi
}

echo "results:"
try m9.zpaq  "$ZPAQ"           "original zpaq (compressor, control)"
try m9.zpaq  "$ZPAQF"          "zpaqf 7.15.11f"
[ -x "$ZPAQFIX" ] && try m9.zpaq "$ZPAQFIX" "fixed zpaqf (control)"
try m13.zpaq "$ZPAQF"          "zpaqf 7.15.11f (m=13 control)"
