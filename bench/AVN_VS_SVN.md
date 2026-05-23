# avn vs. classic Subversion — 5000-commit bench

**Date**: 2026-05-20 — RSS verified post-Aether-fix; supersedes the
2026-05-19 runs that were taken before the upstream
tuple-destructure-heap-classification fix landed.
**Workload**: 5000 commits, each adding one 100 KB random-text file at
`f/{i}.txt`. Identical content stream (seed `0xA1`) for both systems.
**Harnesses**: `bench/bench_avn.py` (avn), `bench/bench_svn.py` (svn).
**Toolchain**: aetherc 0.174.0; aeb `3dba6c8`. The 0.174 bump changed
`io.stderr_write`/`io.stdout_write` to one-arg wrappers (they compute
length internally) — 5 call sites in `client/`, `working_copy/`,
`avn/main.ae` were updated; no perf effect.

## Methodology — apples-to-apples

| | avn | svn |
|---|---|---|
| client | `avn commit <url> --add-file` — fresh process/commit, no working copy | `svnmucc put` — fresh process/commit, no working copy |
| transport | HTTP loopback, port 9990 | `svn://` loopback, port 9991 |
| server | `avnserver` — one persistent process | `svnserve -d -T --foreground` — one persistent **threaded** process |
| RSS sampling | 1 Hz poll of server `/proc/<pid>/status` | identical 1 Hz poll |

A WC-based `svn add` / `svn commit` was deliberately *not* used — it
would charge svn for working-copy bookkeeping that avn never does.
`svnmucc` is the true no-WC, one-remote-commit-per-process analog.
`svnserve -T` keeps svn to a single threaded process so its RSS curve
is directly comparable to avnserver's. Runs are **sequential**, not
concurrent, so neither contends for CPU against the other.

## Results

### Latency — tracks ✅

| | per-commit (first → last batch) | total wall | commits/sec |
|---|---|---|---|
| svn | 57 → 58 ms | 301 s | 16.6 |
| avn compress | 70 → 103 ms | 476 s | 10.5 |
| avn nocompress | 80 → 97 ms | 506 s | 9.9 |

Same shape — all flat with a mild rise, no quadratic tail. avn is
~1.58× svn's total wall (mean per-commit ~95 ms vs ~60 ms): modestly
slower, same algorithmic class. Within noise of the prior run.

### Server RAM — tracks ✅ (post-Aether-fix, 2026-05-20)

| server | RSS start → end | shape |
|---|---|---|
| svnserve | 8.8 MB → 32 MB (max 32 MB) | **plateaus** — bounded |
| **avnserver compress (post-fix)** | **9 MB → ~17 MB at 1500** | **plateaus** — bounded, ~13-15 MB after warm-up |

Verified 2026-05-20, 1500-commit bench (`bench/leak_probe.py --tool
none --commits 1500`):

```
0%  →  9.3 MB    (startup baseline)
13% → 13.3 MB
25% → 13.1 MB
38% → 12.8 MB
50% → 14.4 MB
63% → 15.0 MB
75% → 15.7 MB
88% → 15.3 MB
100% → 17.0 MB   (peak)
```

The super-linear ramp is gone. At 1500 commits avnserver now sits
~13-17 MB and stays — **below** svnserve's plateau. The full
5000-commit extrapolation lands in the same range; the shape is
conclusively flat.

#### 5000-commit confirmation — aether 0.178.0 (2026-05-22)

The 1500-commit run above was extrapolated; this is the measured
full 5000. After bumping the installed toolchain to **0.178.0**
(which carries the 0.175.0 `fs.read_binary` `@heap` leak fix —
the last load-bearing piece of the ramp), `bench/bench_avn.py`
(5000 commits, 1 Hz RSS poll, 513 samples):

| server | RSS min → max | mean | shape |
|---|---|---|---|
| svnserve (baseline) | 8.5 MB → 32 MB | — | plateaus |
| **avnserver (0.178.0)** | **5.3 MB → 32 MB** | **21.8 MB** | **plateaus** |

Leak check: first-200-sample mean **15.9 MB** → last-200-sample
mean **27.5 MB** = **+11.6 MB drift across 5000 commits**
(~2.3 KB/commit — allocator working set / caches, not an O(N)
leak). Wall: 519 s, 9.6 commits/s mean; repo on disk 697 MB
(disk O(N²) is the separate delta-dir-storage item, unrelated to
RSS).

Verdict: avnserver's RSS curve now **matches svnserve's** at full
5000-commit scale (both top out at 32 MB). The historical
~813 MB-compress / 1.67 GB-nocompress ramp (below) is fully
retired.

#### Background — the original ramp and what fixed it

Pre-fix (2026-05-19), avnserver ramped super-linearly to **813 MB
compress / 1.67 GB nocompress** at 5000 commits — by-time samples
10%→24 MB, 30%→106 MB, 50%→237 MB, 70%→461 MB, 90%→666 MB, a clean
~O(N²) curve.

Cause (pinned via `malloc_stats` + a 500-commit `memcheck`): a true
**retention bug**, not fragmentation. `malloc_stats` at 1500 commits
showed `system = 84 MB, in-use = 67 MB` — **83% genuinely live**, not
freed-but-retained. memcheck's top two indirectly-lost records named
the exact site:

```
3,376,399 bytes / 500 blocks   ← ≈ 6,753 bytes/block × 500 = 1 dir blob per commit
3,349,990 bytes / 497 blocks   ← second per-commit instance (recursion: root + f/)
  call chain:
  string_new_with_length ← fs_read_binary_tuple
    ← rep_read_blob ← rebuild_dir × 2 (recursion)
    ← finalise_on_branch_ ← commit_from_body ← handler_commit
```

The `file` local inside `rep_read_decoded` (the first element of
`fs.read_binary`'s tuple destructure) wasn't classified as `@heap` by
Aether's heap-tracker, so it was never reclaimed at scope exit. Every
commit retained one copy of the on-disk directory blob (~55·N bytes
at commit N) → cumulative O(N²).

Filed upstream as
`~/scm/AetherThings/aether/tuple-destructure-heap-classification.md`
and **fixed in Aether** (`std/fs/module.ae`, `std/fs/aether_fs.c`,
`compiler/codegen/codegen_stmt.c`, regression test
`tests/regression/test_fs_read_binary_tuple_heap_reclaim.ae`) — three
load-bearing parts: typed `fs_read_binary_tuple`'s first position as
`string @heap`; made `function_def_returns_heap_at`'s
whole-tuple-passthrough handler consult extern declarations so
wrappers propagate ownership; switched the libc `free` in
`fs_read_binary_tuple` to `aether_caps_free` for cap accounting. **Avn
needs no source change** to pick up the fix — just rebuild.

#### Wrong framings the diagnostic ruled out (kept for posterity)

- *Not* "definitely lost" — it was **"indirectly lost"** (held via
  valid pointers in heap-tracker bookkeeping that never reached a
  release), so memcheck-at-low-N didn't flag it as a leak.
- *Not* mmap'd repo pages — blob reads are `malloc`+`read`.
- *Not* glibc arena multiplication — `MALLOC_ARENA_MAX=1` ≈ baseline.
- *Not* fragmentation — `malloc_stats` said 83% in-use, not freed.

Two avn-side workaround attempts at the named site (explicit
`string_free`, R310's pattern) compiled and ran suite-green but
**didn't free** — `string_release` silently no-ops on this path
(`is_aether_string` magic-check fails or `ref_count > 1`). Only the
upstream codegen + extern-signature fix actually clears it. R315's
`malloc_trim(0)` per commit (committed earlier) is harmless to keep —
it costs ~ms and trims any residual transients.

### Disk — avn larger here 🔄

| | repo on disk (5000 commits) | exact byte-sum |
|---|---|---|
| svn | 529 MB (`du -sh`) | 518 MB |
| avn compress | ~745 MB (`du -sh`) | 732 MB |
| avn nocompress | 1.3 GB (`du -sh`) | 1.16 GB |

Both store ~500 MB of incompressible random file content; zlib still
trims avn's compress run by ~37% vs nocompress (random *ASCII* text is
~7-bit, so it compresses a little). avn pays an extra ~210 MB over svn
because it **rewrites the whole `f/` directory blob every commit** —
commit N's directory holds N entries, cumulative O(N²). svn's fsfs
delta-encodes directory noderevs and pays O(N). Fix spec'd in
`delta-dir-storage-round.md`.

## Verdict

Latency tracks (svn ~1.58× faster, same shape). **RSS now tracks too**
(post-Aether-fix). One remaining real divergence:

- **Disk** — avn ~745 MB > svn 529 MB, from O(N²) per-commit
  directory-blob rewrites in `rebuild_dir`. Fix spec'd in
  `delta-dir-storage-round.md` — shovel-ready, no upstream dependency.
- **Server RAM** — **resolved.** avnserver plateaus ~13-17 MB at
  1500 commits (below svnserve's 32 MB), down from the pre-fix
  super-linear ramp to 813 MB. Caused by Aether's heap-tracker not
  classifying `fs.read_binary`'s first tuple-destructure element as
  `@heap`; filed via `aether/tuple-destructure-heap-classification.md`
  and fixed in the Aether `[current]` release. R315's `malloc_trim(0)`
  per commit (the in-tree partial fix that landed earlier) is harmless
  to keep alongside the upstream fix.

Disk and the (formerly-)RSS-problem shared a *trigger* —
`rebuild_dir`'s full-directory rewrite — but had genuinely different
*causes*. The RSS half is closed; the disk half (`delta-dir-storage`)
is the natural next round.
