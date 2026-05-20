# avn vs. classic Subversion — 5000-commit bench

**Date**: 2026-05-19 (re-run after the aetherc 0.173 → 0.174.0
toolchain bump — supersedes the earlier 2026-05-19 run).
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

### Server RAM — still diverges; now traced to heap fragmentation ⚠️

| server | RSS start → end | shape |
|---|---|---|
| svnserve | 8.8 MB → 32 MB (max 32 MB) | **plateaus** — bounded |
| avnserver compress | 5.3 MB → **813 MB** | **super-linear** ramp, accelerating, still climbing at commit 5000 |
| avnserver nocompress | 5.2 MB → **1.67 GB** | super-linear, ~2× the compress run |

The ramp is **not linear** — by-time samples of the compress run:
10%→24 MB, 30%→106 MB, 50%→237 MB, 70%→461 MB, 90%→666 MB. The
increments keep growing — the curve is convex, roughly **O(N²)** in
commit count. (An earlier "~162 KB/commit" figure was total÷N — a
misleading average.)

What it is **not**:
- Not a heap leak — massif shows live heap *sawtoothing* 300 KB ↔
  1.6 MB over 60 commits, no climb; memcheck definitely-lost is linear
  ~1.8 KB/commit (~25 MB at 5000 — an order of magnitude short).
- Not mmap'd repo pages — massif attributes blob reads to
  `fs_read_binary_tuple → string_new_with_length` (`malloc`+`read`,
  not `mmap`).
- Not glibc arena multiplication — a `MALLOC_ARENA_MAX=1` bench run is
  statistically identical to baseline (155 vs 154 MB at 2000 commits).

What it **is**: single-arena **heap fragmentation from
monotonically-growing transient allocations**. Every commit
`rebuild_dir` materializes the full directory listing, a buffer
*larger than the previous commit's*; each freed buffer leaves a
mid-heap hole one notch too small for the next request, so the holes
stack to Σ ≈ O(N²) resident bytes. Aggressive auto-trim thresholds
recover only ~11% (they release the heap *top*; the holes are
mid-heap). The nocompress 2× fits: larger blob buffers → larger holes.

So the RSS ramp and the disk O(N²) share a root cause — `rebuild_dir`
rewriting the full growing directory — but need **different** fixes
(see Verdict).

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

Latency tracks (svn ~1.58× faster, same shape). Two real divergences:

- **Disk** — avn ~745 MB > svn 529 MB, from O(N²) per-commit
  directory-blob rewrites in `rebuild_dir`. Fix spec'd in
  `delta-dir-storage-round.md`.
- **Server RAM** — avn ramps super-linearly to 813 MB (compress) /
  1.67 GB (nocompress) vs svn's bounded 32 MB. Not a heap leak, not
  mmap, not arena multiplication — single-arena heap fragmentation
  from `rebuild_dir`'s growing per-commit directory buffers.

The two divergences share a root cause — `rebuild_dir`'s
full-directory rewrite — but need **different** fixes:

- **Disk**: `delta-dir-storage-round.md` — store the directory blob as
  an svndiff, O(N²) → O(N). Changes the on-disk *encoding* only.
- **RSS**: delta-dir-storage does **not** fix this — `rebuild_dir`
  still materializes the full N-entry listing in memory every commit;
  only the *stored* form shrinks (the delta spec's own §11 expects
  "RSS unaffected"). Allocator env tuning is also a dead end
  (`MALLOC_ARENA_MAX=1` ≈ baseline; aggressive trim thresholds −11%).
  Untested next lever: an explicit `malloc_trim(0)` after each commit
  (releases mid-heap free pages the auto-trim threshold can't). The
  real structural fix is to stop materializing the whole directory
  per commit — a larger change than delta-dir-storage.
