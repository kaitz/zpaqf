#!/bin/bash
# Reproduce the JIT MIX-update tail bug introduced by commit b1d710a
# ("Updates & Fixes").
#
# Root cause: in Predictor::assemble_p() the new AVX2 MIX update code emits
# an "add esi, k*4" pointer adjustment only inside the SSE 4-wide block.
# When the AVX2 8-wide loop runs and leaves a scalar tail of 1-3 elements
# (MIX input count m >= 9 with m%8 in {1,2,3}), that block is skipped, esi
# still points at wt[0], and the scalar tail loop updates wt[0..] instead of
# wt[k..]. Level 5 models use MIX with m=17,18,19 and are affected.
#
# Symptoms:
#   - self round-trip still passes (encoder and decoder share the bug), so
#     the bug is silent;
#   - streams written by pre-b1d710a versions cannot be decoded by b1d710a
#     and later, and vice versa, for affected models (e.g. level 5);
#   - compressed output deviates from the ZPAQL spec and from all earlier
#     versions.
#
# Note: the divergence is data-dependent. With trivially predictable input
# (e.g. a counter) the prediction error stays ~0, the erroneous weight
# updates compute to zero, and old/new output happens to be identical.
# Realistic data (this script uses the repo's own sources) triggers it.
#
# This script builds a minimal libzpaq-API harness (repro/harness.cpp)
# against (a) the last pre-bug libzpaq.cpp (b1d710a^) and (b) the current
# working-tree libzpaq.cpp, then cross-checks them. With the bug present it
# reports the cross-decode failures and exits 1; with the fix applied it
# reports all-OK with byte-identical output and exits 0.
set -u
cd "$(dirname "$0")/.."
ROOT=$PWD
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
CXX=${CXX:-g++}
CC=${CC:-gcc}

# deterministic, realistic test input (~600 KiB of C++ source)
cat libzpaq.cpp zpaq.cpp libzpaq.h > "$WORK/data.txt"

build() { # $1=name $2=libzpaq.cpp $3=libzpaq.h
  local d="$WORK/$1" f
  mkdir -p "$d"
  cp "$2" "$d/libzpaq.cpp"
  cp "$3" "$d/libzpaq.h"
  cp "$ROOT/repro/harness.cpp" "$d/"
  cp "$ROOT"/liblzma/*.h "$d/"
  for f in Alloc CpuArch LzFind LzFindOpt LzmaEnc LzmaLib; do
    cp "$ROOT/liblzma/$f.c" "$d/"
    (cd "$d" && $CC -O2 -DZ7_ST -I. -c "$f.c" -o "$f.o") || return 1
  done
  (cd "$d" && $CXX -O2 -Dunix -I. -c libzpaq.cpp -o libzpaq.o && \
   $CXX -O2 -Dunix -I. -o harness harness.cpp libzpaq.o \
     Alloc.o CpuArch.o LzFind.o LzFindOpt.o LzmaEnc.o LzmaLib.o)
}

echo "building harness against pre-bug libzpaq.cpp (b1d710a^) ..."
git show 'b1d710a^:libzpaq.cpp' > "$WORK/libzpaq-old.cpp" || exit 1
git show 'b1d710a^:libzpaq.h'  > "$WORK/libzpaq-old.h"  || exit 1
build old "$WORK/libzpaq-old.cpp" "$WORK/libzpaq-old.h" || { echo "BUILD FAILED (old)"; exit 1; }

echo "building harness against working-tree libzpaq.cpp ..."
build new "$ROOT/libzpaq.cpp" "$ROOT/libzpaq.h" || { echo "BUILD FAILED (new)"; exit 1; }

FAILS=0
check() { # $1=label $2=method
  local label=$1 m=$2 r
  "$WORK/old/harness" c "$m" < "$WORK/data.txt" > "$WORK/old.bin" 2>/dev/null
  "$WORK/new/harness" c "$m" < "$WORK/data.txt" > "$WORK/new.bin" 2>/dev/null

  "$WORK/old/harness" d < "$WORK/old.bin" > "$WORK/o.bin" 2>/dev/null \
    && cmp -s "$WORK/data.txt" "$WORK/o.bin" && r=OK || r=FAIL
  printf "  %-30s old->old (sanity)        %s\n" "$label" "$r"

  "$WORK/new/harness" d < "$WORK/new.bin" > "$WORK/n.bin" 2>/dev/null \
    && cmp -s "$WORK/data.txt" "$WORK/n.bin" && r=OK || r=FAIL
  printf "  %-30s new->new (self, silent)  %s\n" "$label" "$r"

  "$WORK/new/harness" d < "$WORK/old.bin" > "$WORK/x.bin" 2>"$WORK/e.txt" \
    && cmp -s "$WORK/data.txt" "$WORK/x.bin" && r=OK || { r=FAIL; FAILS=$((FAILS+1)); }
  printf "  %-30s old->new (cross)         %s %s\n" "$label" "$r" "$(head -c 60 "$WORK/e.txt")"

  "$WORK/old/harness" d < "$WORK/new.bin" > "$WORK/x.bin" 2>"$WORK/e.txt" \
    && cmp -s "$WORK/data.txt" "$WORK/x.bin" && r=OK || { r=FAIL; FAILS=$((FAILS+1)); }
  printf "  %-30s new->old (cross)         %s %s\n" "$label" "$r" "$(head -c 60 "$WORK/e.txt")"

  cmp -s "$WORK/old.bin" "$WORK/new.bin" && r=IDENTICAL || { r=DIFFER; FAILS=$((FAILS+1)); }
  printf "  %-30s compressed bytes         %s (old %s vs new %s)\n" "$label" "$r" \
    "$(stat -c%s "$WORK/old.bin")" "$(stat -c%s "$WORK/new.bin")"
  echo
}

# minimal models: 1 CM + (m-1) SSE components + MIX  =>  MIX with m inputs.
# m%8 in {1,2,3} and m>=9 are affected; m%8=4 is a control.
M9="x4.c$(printf 's%.0s' {1..8})m"     # MIX m=9  (m%8=1, affected)
M12="x4.c$(printf 's%.0s' {1..11})m"   # MIX m=12 (m%8=4, control)
M17="x4.c$(printf 's%.0s' {1..16})m"   # MIX m=17 (m%8=1, affected)

echo "cross-checking pre-bug vs working-tree libzpaq.cpp:"
echo
check "level 5 (MIX m=17,18,19)" "5"
check "level 4 (MIX m<=14, ctrl)" "4"
check "minimal model MIX m=9"    "$M9"
check "minimal model MIX m=17"   "$M17"
check "control model MIX m=12"   "$M12"

if [ "$FAILS" -eq 0 ]; then
  echo "RESULT: all cross-checks pass; output byte-identical to pre-bug version."
  exit 0
else
  echo "RESULT: BUG REPRODUCED ($FAILS failing checks). See repro/README.md."
  exit 1
fi
