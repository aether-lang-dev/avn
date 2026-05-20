# Current plan — avn perf / RSS work

_Updated 2026-05-19 (post aetherc 0.174 bench re-run)._

## Headline

The **heap-string leak is fixed.** It was the filed problem and the
driver of the old 2.57 GB RSS ramp. Verified: massif heap sawtooths
300 KB ↔ 1.6 MB over 60 commits (no monotonic climb); memcheck shows
the residual definitely-lost leak is linear ~1.8 KB/commit.

But the 5000-commit bench still shows RSS climbing to **~813 MB
(compress)** — and that is **not** a heap leak (see below). It's a
separate problem.

**avn-vs-svn re-run 2026-05-19** (`bench/AVN_VS_SVN.md` refreshed,
post aetherc 0.173→0.174 bump): avn compress 476 s / svn 301 s
(latency ~1.58×, same shape); avn RSS 5 MB → 813 MB ramp / svn
9 → 32 MB plateau; disk avn ~745 MB > svn 529 MB — from O(N²) full
per-commit directory-blob rewrites. Every figure within noise of the
prior run — the toolchain bump was perf-neutral.

**NEW evidence — nocompress run.** This re-run also did a
`--no-compress` 5000-commit run: RSS ramps to **1.67 GB**, ~2× the
compress run (334 vs 162 KB/commit). The RSS ramp **scales with blob
size, not commit count** — strong corroboration that it is glibc
arena fragmentation, and it rules out mmap retention (massif shows
blob reads go through `malloc`+`read`, not `mmap`). See the Open
section below.

## Toolchain (2026-05-19)

aetherc **0.174.0** (was 0.173); aeb **`3dba6c8`**. The 0.174 bump
made a **breaking, undocumented** change: `io.stderr_write` /
`io.stdout_write` are now one-arg wrappers (`stderr_write(data)` —
they compute `string.length` internally; the two-arg raw externs
`io_stderr_write_raw(data, length)` are unchanged). 5 call sites in
`client/module.ae`, `working_copy/module.ae`, `avn/main.ae` were
updated. One site (`avn/main.ae:1136`) relied on the old length-arg
to write the string *minus* its trailing newline — changed to slice
first. No changelog entry for the break — worth flagging upstream.

Earlier: all four bugs from `aether/new_string_len_something.md` fixed
and verified (the four `aether/repro-*.ae` all pass).

## Bulk-test status (2026-05-19) — 2 failures of ~46 targets

Full `aeb` suite from the repo root: ~340 driver+unit assertions green.
Two failures:
- `avn:branch_create` 11/12 — the known pre-existing residual (see
  the dedicated section below).
- `client` 0/1 — **new toolchain regression**: `client/test_client.ae`
  lives inside `client/` and does `import client` (its own enclosing
  module); under aetherc 0.173 that self-directory import no longer
  surfaces `client/module.ae`'s functions — every `client.remote_*`
  call is `E0301 Undefined function`, so `test_client` won't link.
  Narrow — does not affect the `avn` binary (which imports `client`
  from a sibling dir and builds fine) or any other test target.
  Not yet filed.

## What's fixed and verified

- **4 Aether bugs** (`new_string_len_something.md` §1–§4): heap-source
  sweep (`string_substring_n`, `string_from_*`), two-closure heap
  tracker, closure-captured libc-name, nested-decl-in-closure typecheck.
- **Heap leak**: massif sawtooths 300 KB ↔ 1.6 MB / 60 commits (no
  monotonic climb); memcheck definitely-lost is linear ~1.8 KB/commit.
- **5000-commit bench**: 476 s, 10.5 commits/s, per-commit latency flat
  ~95 ms. Builds clean against 0.174.
- **aeb toolchain-aware caching** (`13e562b`) — link cache + regen pass
  both rebuild correctly on a toolchain change. Verified.

## Open — RSS ramps super-linearly to ~813 MB — heap fragmentation

5000-commit bench RSS: 5 MB → 813 MB (compress); nocompress → 1.67 GB.
svn plateaus at 32 MB. The ramp is **super-linear / O(N²)-ish**, not
linear — by-time samples: 10%→24, 30%→106, 50%→237, 70%→461,
90%→666 MB; increments keep growing. (A prior "~162 KB/commit" figure
was total÷N, a misleading average.)

Cause (probe + massif/memcheck, 2026-05-19):
- **Not a heap leak.** massif: live heap sawtooths 300 KB ↔ 1.6 MB
  over 60 commits, no climb. memcheck definitely-lost linear
  ~1.8 KB/commit → ~25 MB at 5000 — an order of magnitude short.
- **Not mmap retention.** massif: blob reads are `malloc`+`read`
  (`fs_read_binary_tuple → string_new_with_length`), not `mmap`.
- **Not arena multiplication.** RSS probe (`bench/probe-*_rss.csv`,
  2000-commit runs): `MALLOC_ARENA_MAX=1` 155 MB ≈ baseline 154 MB.
  No env-var fix. Aggressive trim thresholds: −11% only.
- **It is single-arena heap fragmentation from growing transients.**
  Every commit `rebuild_dir` materializes the full directory listing
  — a buffer bigger than last commit's; each freed buffer leaves a
  mid-heap hole one notch too small for the next → holes sum to
  O(N²). nocompress 2× fits: bigger blob buffers → bigger holes.

Next levers (in order of cost/risk):
1. **Explicit `malloc_trim(0)` after each commit** — untested;
   releases mid-heap free pages the auto-trim threshold can't reach.
   ~2-line change (extern + call in the commit handler). Cheap probe.
2. **Structural** — stop materializing the whole directory per commit.
   Larger than delta-dir-storage (which keeps the materialization).

The memcheck definitely-lost, though not the RSS driver, is
*concentrated* (not "diffuse"): dominant chain `repo_secondary_hashes_joined
→ rep_write_blob → rebuild_dir`, plus `string_concat`/`string_substring`/
`sha_hex` in the same path — a targeted ~25 MB fix.

## Open — disk O(N²): delta-encoded directory storage (SPEC'D, next round)

5000-commit bench disk: avn 855 MB > svn 529 MB. Cause: `rebuild_dir`
rewrites the whole directory blob every commit (`rep_encode_blob` does
raw/zlib only) → O(N²). Fix = delta-encode directory reps — what svn
fsfs does; avn's `delta/` svndiff machinery already exists, just
unwired. Implementation-ready spec: **`delta-dir-storage-round.md`** —
delta-chain + a `.dircache/` sidecar (O(N) disk, commit hot-path O(1),
old-rev reads chain). Deferred to a dedicated round — it's a core
storage-format change with corruption-class blast radius.

## RESOLVED — the `bash -c` / driver-tests-fail bug

Root cause: avn had **dot-prefixed its `aether.driver_test` driver
*source* files** (`avn/.test_*_driver.ae` etc.). aeb's full-tree scan
treats every dot-prefixed `.ae` as a build-graph target, so the
orchestrator ran each driver's `main()` (an aeocha test) directly,
in-process, with no fixture → `os.getenv("AVN_BIN")` NULL →
`string.concat(...,NULL)` NULL command → `bash -c` with no arg.
Proven via `_sorted.txt` (driver files listed as nodes), ASan-clean
(not memory), strace (`["/bin/bash","-c"]`, cmd absent from call #1).

Fix (avn-side, done): renamed all 30 `*/.test_*_driver.ae` →
`*/test_*_driver.ae` and updated the `driver("…")` refs in the
`.tests-*.ae` files. `cd avn && aeb` → 0 `bash -c` errors, driver
tests run with fixtures: **324 passing / 32 failing**. No aeb code
change needed (aeb Claude may add a defensive guard — their call).
Filed resolution: `aeb/bash-issue.md`.

## RESOLVED — `double free or corruption` (aetherc codegen bug, fixed)

Root cause: aetherc rewrote an explicit `map_put_raw(map, key, value)`
→ `map_put_string_owned` whenever `value` was a string-typed *bare
identifier* — including a literal-only one (`is_heap_string_expr` on a
bare identifier answers "heap-tracked name?", true for any assigned
string var). The owned variant made `map_free` `free()` a `.rodata`
literal. Filed `aether/map-put-raw-rewritten-to-owned.md` (+ 9-line
repro); the Aether team fixed it — the owned-routing now resolves a
bare identifier *structurally* (`body_assigns_var_from_heap`) so a
literal-only var stays on the non-owning path. (Note: my proposed fix
— gate on the runtime `_heap_<value>` flag — would NOT have worked;
that flag reads stale for a value escaped into a container call. The
structural resolution is the correct one.)

**Full suite after the fix: 345 passing / 1 failing**, 0 double-frees,
0 `bash -c` errors. No avn source change was needed.

## Open — 1 residual: `branch_create` (D) — `feat/src` empty

`avn branch create feat --include 'src/**' --include README` → the
`feat` branch's `src/` is empty; `src/main.c` is dropped. Confirmed
genuine, not a display bug: `/rev/4/cat/src/main.c` → `not found`.

**Investigation (narrowed, not finished):**
- A standalone harness calling `repo_storage.branch_create` directly,
  with `filter_dir` instrumented, was built (hand-linked past avn's
  `repos`↔`repo_storage` extern cycle). Its trace **proves
  `filter_dir` matches `src/main.c`** — `[FILT] file match=1`. So the
  glob matcher / `path_join_rel` / `dir_entry_*` are all fine; the
  drop happens in `filter_dir`'s **post-match path** (`include=1` →
  `dir_entry_line` → `body` `string.concat` → `rep_write_blob` → the
  parent's `src` entry).
- Couldn't trace the post-match path: the hand-linked harness's
  `--allow-multiple-definition` link resolves `filter_dir` to the
  `--emit=lib` `module_generated.c` copy (no post-match prints), not
  the instrumented one. Forcing the harness's own copy needs
  whole-programming the full `repos`↔`repo_storage` cycle into one TU.
- Server-side tracing is dead: `println` from `--emit=lib`-compiled
  `repo_storage` produces nothing.
- Suspected: a heap-ownership quirk in `--emit=lib` codegen on the
  `dir_entry_line(...)` result or `body` — consistent with the
  session's other `--emit=lib` findings — but unproven.

Pre-existing (reproduces with the strbuilder refactor stashed). 1 of
346. Finishing needs a harness that whole-programs the avn module
graph so the instrumented `filter_dir` actually runs.

## Artifacts

- `bench/bench_avn.py`, `bench/bench_svn.py`, `bench/leak_probe.py`,
  `bench/AVN_VS_SVN.md`
- `aether/new_string_len_something.md` + 4 `repro-*.ae` — all fixed
- prior filings (all landed): `heap-ownership-return-propagation.md`,
  `string-new-with-length-heap-annotation.md`,
  `tuple-destructure-in-closure-scope.md`
- `repo_storage/module.ae` — strbuilder refactor (uncommitted); R313 reverted
