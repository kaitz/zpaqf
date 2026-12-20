# JIT MIX-update tail bug (introduced in b1d710a "Updates & Fixes")

## Summary

Commit `b1d710a` added AVX2 support to the JIT-compiled MIX update code in
`Predictor::assemble_p()` (libzpaq.cpp). The new code advances the weight
table pointer (`esi`) past the vector-processed elements only inside the
SSE 4-wide block:

```cpp
        if ( k+4<=cp[3]) {
          ...
          for (; k+4<=cp[3]; k+=4) { ... }   // SSE loop, uses [esi+k*4]
          if (k>0 && k<cp[3]) {
            if (S==8) put1(0x48);      // rex.w
            put2a(0x81c6, k*4);        // add esi, k*4   <-- inside SSE block
          }
        }
        for (; k<cp[3]; ++k) {          // scalar tail, uses [esi], esi+=4
          ...
        }
```

When the AVX2 8-wide loop runs and leaves a scalar tail of 1-3 elements —
i.e. MIX input count `m >= 9` with `m%8` in `{1,2,3}` — the SSE block is
skipped, `esi` still points at `wt[0]`, and the scalar tail updates
`wt[0..]` instead of `wt[k..]`. The affected weights are never updated and
`wt[0]` is updated twice, so the model deviates from the ZPAQL spec.

Level 5 models use MIX with m=17, 18, 19 and are affected. Level 4
(m=12,13,14) and any model whose MIX sizes all have m%8 in {0,4,5,6,7}
(or m<9) are not.

## Symptoms

- **Silent**: self round-trip still passes, because encoder and decoder
  share the same miscompiled code.
- **Incompatible**: streams written by `b1d710a` and later cannot be decoded
  by earlier versions, and vice versa, for affected models (e.g. level 5).
  Decoding fails with "archive corrupted" / "decoding end of stream".
- **Spec deviation**: compressed output differs from all previous versions
  and from the ZPAQL semantics, even though it round-trips.
- **Data-dependent visibility**: with trivially predictable input (e.g. a
  counter) the prediction error stays ~0, the erroneous weight updates
  compute to zero, and old/new output happens to be byte-identical.
  Realistic data triggers the divergence.

Affected releases: `b1d710a` through the current HEAD (`a4b04a0`).
Archives written by these versions at level 5 (or with affected custom
models) are corrupt per spec and cannot be decoded by any correct
implementation.

## Reproduce

Simplest version (two installed binaries, no builds) — an archive made by
the original zpaq v7.15 with a custom method whose MIX has m=9 inputs
cannot be unpacked by zpaqf 7.15.11f:

```sh
./repro/simple-repro.sh
# or manually:
head -c 300000 libzpaq.cpp > big.cpp
/usr/bin/zpaq a m9.zpaq big.cpp -m"x4.0cssssssssm"   # original zpaq 7.15
mkdir out && cd out
/usr/local/bin/zpaqf x ../m9.zpaq                      # 7.15.11f: FAILS
```

Note: the built-in levels of the original zpaq (-m1..-m5) unpack fine under
7.15.11f -- Mahoney's models do not use the affected MIX sizes. The failure
requires kaitz-style models: his level 5, or any custom method with a MIX
of m>=9 inputs and m%8 in {1,2,3}.

Full harness version (builds pre-bug vs working-tree libzpaq.cpp and
cross-checks them):

```sh
./repro/reproduce.sh
```

The script builds a minimal libzpaq-API harness (`repro/harness.cpp`)
against (a) the last pre-bug `libzpaq.cpp` (`b1d710a^`) and (b) the current
working-tree `libzpaq.cpp`, then cross-checks them on the repo's own
sources with level 5, level 4 (control), and minimal synthetic models with
MIX m=9, m=17 (affected) and m=12 (control, m%8=4). It exits 1 while the
bug is present and 0 once fixed (all cross-checks pass, output
byte-identical to the pre-bug version).

Observed with the bug present (excerpt):

```
  level 5 (MIX m=17,18,19)       old->new (cross)         FAIL archive corrupted
  level 5 (MIX m=17,18,19)       new->old (cross)         FAIL archive corrupted
  level 5 (MIX m=17,18,19)       compressed bytes         DIFFER (old 107249 vs new 107767)
  minimal model MIX m=9          old->new (cross)         FAIL archive corrupted
  minimal model MIX m=17         old->new (cross)         FAIL archive corrupted
  control model MIX m=12         old->new (cross)         OK
  level 4 (MIX m<=14, ctrl)      compressed bytes         IDENTICAL
```

## Fix

Move the `esi` advancement out of the SSE block so it runs whenever a
scalar tail remains (see `fix-mix-update-tail.patch`, also applied to the
working tree):

```cpp
        }                                    // end of SSE block
        // Advance esi past the elements handled by the vector loops before
        // the scalar tail. This must also run when the SSE block above was
        // skipped, i.e. when the AVX2 loop left a tail of 1-3 elements
        // (m%8 in {1,2,3}, m>=9); otherwise esi still points at wt[0] and
        // the tail updates wt[0..] instead of wt[k..].
        if (k>0 && k<cp[3]) {
          if (S==8) put1(0x48);      // rex.w
          put2a(0x81c6, k*4);        // add esi, k*4
        }
        for (; k<cp[3]; ++k) { ... }  // scalar tail
```

A correct vectorization is bit-identical to the old scalar code (integer
math is deterministic), so the fix restores full backward compatibility
while keeping the AVX2 speedup.

## Verification (with fix applied)

- `./repro/reproduce.sh` exits 0: all cross-checks pass and compressed
  output is byte-identical to the pre-bug version for level 4, level 5,
  and the synthetic m=9 / m=12 / m=17 models.
- Full `zpaqf` binary built from the fixed tree extracts level-5 archives
  written by a `b1d710a^` binary, and vice versa; self round-trip passes.
- The same fix is shipped in zpq (github.com/eddy/zpq), verified there
  against archives produced by the previous zpq release.
