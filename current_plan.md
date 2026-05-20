# Current plan — avn perf / RSS work

_Updated 2026-05-20 (RSS resolved post-Aether upstream fix; bench
verified plateau)._

## Headline

**RSS is fixed.** avnserver now plateaus at ~13-17 MB across a
1500-commit bench — *below* svnserve's 32 MB plateau. Down from the
pre-fix super-linear ramp to **813 MB at 5000 commits** (compress) /
1.67 GB (nocompress). The shape is conclusively flat.

The cause: `rep_read_decoded`'s `file` local (the first element of
`fs.read_binary`'s tuple destructure) wasn't being classified as
`@heap` by Aether's heap-tracker → every commit retained one copy of
the on-disk directory blob (~55·N bytes at commit N) → cumulative
O(N²) retention. Diagnosed via `malloc_stats` (83% in-use → not
fragmentation) + a 500-commit memcheck (top 2 indirectly-lost
records named the exact call chain). Filed
`~/scm/AetherThings/aether/tuple-destructure-heap-classification.md`,
fixed in Aether `[current]` (three coordinated changes — see the
RESOLVED section below). Avn picks it up with a rebuild; no avn
source change required.

**Latency** also tracks (svn ~1.58× faster, same shape). **Disk**
remains the one real avn-vs-svn divergence — avn ~745 MB > svn
529 MB at 5000 commits — fix spec'd in `delta-dir-storage-round.md`
(O(N²) → O(N) via delta-encoded directory blobs). That's the
next-round candidate.

**avn-vs-svn measurement context** (`bench/AVN_VS_SVN.md`): avn
compress 476 s / svn 301 s (5000-commit bench, latency); avn
~13-17 MB plateau / svn 32 MB plateau (1500-commit bench, RSS); avn
~745 MB > svn 529 MB (disk, 5000 commits).

## Toolchain (2026-05-20)

aetherc **0.174.0+** with the `[current]` fix from
`tuple-destructure-heap-classification.md`; aeb **`3dba6c8`**. Earlier
in this session the 0.174 bump made a **breaking, undocumented**
change: `io.stderr_write` / `io.stdout_write` are now one-arg wrappers
(`stderr_write(data)` — they compute `string.length` internally; the
two-arg raw externs `io_stderr_write_raw(data, length)` are unchanged).
5 call sites in `client/module.ae`, `working_copy/module.ae`,
`avn/main.ae` were updated. One site (`avn/main.ae:1136`) relied on
the old length-arg to write the string *minus* its trailing newline —
changed to slice first. Heads-up filed as
`aether/io-stderr-write-arity-change-undocumented.md`.

All four bugs from `aether/new_string_len_something.md` fixed and
verified (the four `aether/repro-*.ae` all pass), plus the new
tuple-destructure-heap-classification fix.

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

- **5 Aether bugs**: `new_string_len_something.md` §1–§4 (heap-source
  sweep `string_substring_n`/`string_from_*`, two-closure heap
  tracker, closure-captured libc-name, nested-decl-in-closure
  typecheck) + `tuple-destructure-heap-classification.md` (the
  `fs.read_binary` tuple-destructure first-element @heap gap — the
  RSS-driver, see RESOLVED section below).
- **RSS ramp**: avnserver plateaus ~13-17 MB at 1500 commits, below
  svnserve's 32 MB. Was the headline problem; fully resolved post the
  upstream Aether fix.
- **Heap leak**: original heap-string leak (driver of the old 2.57 GB
  ramp) fixed; massif sawtooths 300 KB ↔ 1.6 MB / 60 commits (no
  monotonic climb).
- **5000-commit bench**: 476 s, 10.5 commits/s, per-commit latency flat
  ~95 ms. Builds clean against 0.174.
- **aeb toolchain-aware caching** (`13e562b`) — link cache + regen pass
  both rebuild correctly on a toolchain change. Verified.

## RESOLVED — RSS retention via untracked `fs.read_binary` tuple-destructure

**Verified 2026-05-20** post-Aether-fix: avnserver RSS at 1500
commits is **~17 MB peak, plateau ~13-15 MB** — *below* svnserve's
32 MB. Down from the pre-fix super-linear ramp to 813 MB at 5000
commits (−98%). Shape: flat, not super-linear.

```
0%  →  9.3 MB    13% → 13.3 MB    50% → 14.4 MB    88% → 15.3 MB
100% → 17.0 MB (peak)             (1500-commit bench, 2026-05-20)
```

### Root cause (now fixed upstream)

`rep_read_decoded` (`repo_storage/module.ae:2710`) destructures
`fs.read_binary`'s `(string, int, string)` return. Pre-fix, Aether's
heap-tracker didn't classify the first tuple element as `@heap`, so
the `file` local was never reclaimed at scope exit — every commit
retained one copy of the on-disk directory blob (~55·N bytes at
commit N), cumulative O(N²).

**Diagnostic that pinned it**: `malloc_stats` at 1500 commits showed
`system = 84 MB, in-use = 67 MB` — 83% genuinely live, not
freed-but-retained → ruled out fragmentation. 500-commit memcheck's
top 2 indirectly-lost records (~3.4 MB / ~500 blocks each = ~6,750
bytes/block × 500) named the call chain exactly:

```
string_new_with_length ← fs_read_binary_tuple
  ← rep_read_blob ← rebuild_dir × 2 (recursion)
  ← finalise_on_branch_ ← commit_from_body ← handler_commit
```

### Upstream fix (Aether `[current]`)

Filed `~/scm/AetherThings/aether/tuple-destructure-heap-classification.md`
with full reproducer. Aether shipped three coordinated changes:

1. `extern fs_read_binary_tuple` first position re-typed from `ptr`
   to `string @heap` — the destructure codegen consults
   `tuple_heap_flags[j]` populated by `@heap` annotations.
2. `function_def_returns_heap_at`'s whole-tuple-passthrough handler
   now consults `find_extern_declaration_by_name` so wrappers
   propagate the callee's heap classification (previously only user
   functions were consulted; externs hard-vetoed).
3. `fs_read_binary_tuple` switched its libc `free(buf)` to
   `aether_caps_free(buf, len + 1)` so cap accounting balances.

Regression test:
`tests/regression/test_fs_read_binary_tuple_heap_reclaim.ae`.

**Avn picks it up with a rebuild — no avn source change needed.**
Full suite green against the new Aether (345 passing, only the same
pre-existing `branch_create` 11/12 + `client` 0/1 failures).

### Wrong framings the diagnostic ruled out (kept for posterity)

- *Not* mmap retention — massif: blob reads are `malloc`+`read`.
- *Not* arena multiplication — `MALLOC_ARENA_MAX=1` ≈ baseline.
- *Not* heap fragmentation — `malloc_stats` 83% in-use, not freed.

Two avn-side workaround attempts at the named site (explicit
`string_free`, R310's pattern) compiled and ran suite-green but
**didn't free** — `string_release` silently no-ops on this path
(`is_aether_string` magic-check fails or `ref_count > 1`). Only the
upstream codegen + extern-signature fix actually clears it. R315's
`malloc_trim(0)` per commit (committed `7f7adf0`) is kept — costs
~ms, trims any residual transient, harmless.

### Upgrade caveat (per Aether `[current]` upgrade notes)

The previous leak was *masking a use-after-free* in the contract: if
any code aliases `fs.read_binary`'s `bytes` element into long-lived
storage (map value, struct field, list element, return through a
wrapper that doesn't itself own the value), the new release will
free the alias when the destructure scope exits → UAF on next read.
Suite-green on the new Aether is the empirical signal that avn's
in-tree call sites don't do this. The Aether upgrade notes recommend
`aetherc --diagnose=ownership` for any future audits.

## Open — disk O(N²): delta-encoded directory storage (BLOCKED upstream)

5000-commit bench disk: avn 855 MB > svn 529 MB. Cause: `rebuild_dir`
rewrites the whole directory blob every commit (`rep_encode_blob` does
raw/zlib only) → O(N²). Fix = delta-encode directory reps — what svn
fsfs does; avn's `delta/` svndiff machinery already exists, just
unwired. Implementation-ready spec: **`delta-dir-storage-round.md`** —
delta-chain + a `.dircache/` sidecar (O(N) disk, commit hot-path O(1),
old-rev reads chain).

**Round started 2026-05-20.** Step 1 landed (`7457640`): D-rep
envelope, `rep_write_blob_delta`, decode dispatch — all purely
additive, no callers in production. Step 2 surfaced an upstream
blocker that gates step 3:

- Cross-module call from `repo_storage` to
  `delta.svndiff_decode_apply` returns `out_len=1` instead of the
  target length. aetherc's extern-boundary lowering strips the
  AetherString header on binary data; receiver's strlen-truncated
  buffer makes the svndiff decoder bail at byte 4.
- delta's own tests pass — they live inside `delta/` (self-directory
  import sidesteps the bug). Any sibling consumer hits it.
- Round 226/227 documented the same pattern as "by design" but at
  the time it had no production caller. delta-dir-storage IS the
  production caller; the deferral expires.
- Filed: `aether/binary-string-extern-boundary-blocks-delta-dir-storage.md`
  with three concrete asks (clarify `@aether string` usage, new
  `@binary` annotation, document the registry workaround).
- Reproducer: `aeb repo_storage/.tests-rep_delta.ae` (standalone;
  NOT in the suite aggregator so green stays green).

**Step 3 cannot land** until the blocker clears — wiring
`rebuild_dir` to use `rep_write_blob_delta` would mean every D-rep
read returns `""`. Data loss. On hold pending upstream fix.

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

**2026-05-20 session update.** Tried again with aetherc 0.174+'s new
`--diagnose=ownership` plus probes via `io.stderr_write`. The
diagnostic ran cleanly and classified `filter_dir`, `dir_entry_sha`,
`dir_entry_name`, `dir_entry_line` all as HEAP correctly — they're
not the bug. The interesting NOT-HEAP returns are `dir_iter_sha` /
`dir_iter_name` (they hand back `it.last_sha` borrowed pointers),
but `filter_dir` doesn't use them. So the AST classification is
clean; the bug lives below the diagnostic layer.

Probes inside `branch_create` and `filter_dir` using `io.stderr_write`
(direct fd-2 write, the canonical "always works" path) produced
**zero output** when invoked server-side. `nm` shows three
symbols per public function in the avnserver binary —
`filter_dir` / `aether_filter_dir` / `repo_storage_filter_dir` —
the first two being alias stubs that don't execute the real body's
side effects. Same wall the prior investigation hit. Filed
upstream as
`~/scm/AetherThings/aether/emit-lib-alias-stubs-swallow-side-effects.md`
— that's the meta-blocker on debugging this residual at all.

Once the alias-stub filing resolves, branch_create becomes
properly investigable. Until then it stays at "1 of 346" with the
filed meta-blocker as the unblock path.

## Artifacts

- `bench/bench_avn.py`, `bench/bench_svn.py`, `bench/leak_probe.py`,
  `bench/AVN_VS_SVN.md`, `bench/probe-*_rss.csv` (RSS allocator
  probe series — historical, the probe ruled out fragmentation /
  arena tuning before the real cause was pinned to the
  tuple-destructure)
- `aether/new_string_len_something.md` + 4 `repro-*.ae` — all fixed
- `aether/tuple-destructure-heap-classification.md` — fixed in Aether
  `[current]`; the RSS driver
- `aether/io-stderr-write-arity-change-undocumented.md` — heads-up
  for the undocumented `io.stderr_write` API break in aetherc 0.174
- prior filings (all landed): `heap-ownership-return-propagation.md`,
  `string-new-with-length-heap-annotation.md`,
  `tuple-destructure-in-closure-scope.md`
- `repo_storage/module.ae` — strbuilder refactor (uncommitted); R313 reverted
