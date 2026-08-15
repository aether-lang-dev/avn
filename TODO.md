# TODO

> **⚠ OPEN UPSTREAM ASK (2026-08-15) — `aether_lib_meta` multiple
> definition under the multi-TU link.** aeb 009c830 dropped
> `-Wl,--allow-multiple-definition` (aether 0.539's multi-TU model
> makes imported clones `static`), but every `aetherc --emit=lib`
> TU still exports the `aether_lib_meta()` reflection catalog, so
> any target linking ≥2 regen'd modules fails with
> "multiple definition of `aether_lib_meta`". Upstream's
> multi-TU regression test uses plain (non-lib) emission, so it
> doesn't see this. Local workaround: the 12 multi-regen
> `.build*.ae`/`.tests-*.ae` configs re-add the flag via
> `link_flag("-Wl,--allow-multiple-definition")` (Linux-only repo,
> so the macOS objection doesn't bite). Proper fix belongs
> upstream: emit the catalog weak/static under lib emission, or
> give aeb a per-TU catalog rename. Filed as **aether#1590**
> (2026-08-15); the aeb sibling is doing the aeb-side half. Drop
> the 12 flags when either lands.

Outstanding work on the avn port. Prioritised by leverage.
Tests are 32/32 green at HEAD (bash integration suite) plus 8/8
Aether-native unit tests; 100% Aether (zero hand-written C); naming
sweep finished through Round 206.

> **✅ RESOLVED — H1 + H2 (2026-05-27); ⚠ new build-infra blocker H3**
>
> **(H1) branch-create `--include` dropped files — RESOLVED.** Root
> cause was NOT the matcher/filter_dir logic (which is correct — traced
> `filter_dir` building `src` with main.c, `spec_matches_any`=1) and NOT
> avn code at all. It was a **stale `repo_storage_generated.c`
> miscompiled by an old aetherc**: the pre-0.181 heap-string aliasing
> bug (fixed upstream by `0dd4396`, defensive-copy on live alias)
> corrupted `filter_dir`'s `body = string.concat(body, …)` accumulator,
> so the filtered tree came out empty. The earlier "bisect says
> pre-existing on every version" was misleading — aeb's cache/regen
> issues meant each version test reused the same stale generated.c
> instead of recompiling. A genuine fresh regen on aether 0.190 (which
> includes the 0.181 fix) produces correct code: **`avn:branch_create`
> 12/12, case (D) ✓**. No avn source change needed.
>
> **(H2) avnserver `extern http_server_set_host` E1001 — RESOLVED**
> (commit 68160ab). Dropped the local extern; call the
> `http.server_set_host` wrapper. Verified module-level emit=lib clean.
>
> **(H3) aeb transitive-regen dropped `--emit=lib` caps — RESOLVED.**
> aetherc 0.190 newly *requires* `--with` caps for `--emit=lib`; aeb's
> `_expand_transitive_regens` re-added an explicit
> `regen_with("../client/module.ae", "fs,os,net")` (relative) as a
> duplicate absolute-path entry with weaker auto-detected caps (dedup
> compared raw strings), so aetherc rejected the duplicate. Filed
> `aeb/asks/transitive-regen-caps-shadowed-by-duplicate.md`; the aeb
> sibling fixed it by deduping on a canonical path (`_canonical_path`,
> collapsing `.`/`..`) so the explicit caps win. Verified: clean
> `aeb avnserver` regens + builds with no manual workaround; key suites
> green (branch_create 12/12, avnserver:server 50/50, avnproxy:proxy
> 5/5, lzf 3/3, log_verbose 8/8).

> **⚠ ACTIVE UPSTREAM SNAFUS (status 2026-05-21)** — four filings,
> two now resolved upstream, one resolved-but-not-released, one
> still pending. Local aetherc is **0.174.0**; aether trunk is
> **0.175.0 + [current]** (two post-release fixes).
>
> **(1) delta-dir-storage round** — **RESOLVED upstream**. A3
> binary-string extern-boundary fix landed via the per-param
> `@aether string` annotation (aether changelog line 902, fixed in
> some version <= 0.115.0 era based on changelog placement).
> Action when we revisit: add `@aether string` to
> `delta.svndiff_decode_apply`'s in/out string params and re-run
> `aeb repo_storage/.tests-rep_delta.ae`. Filed:
> `aether/binary-string-extern-boundary-blocks-delta-dir-storage.md`.
>
> **(2) gh-issue #2 lzf wire envelope** — **RESOLVED on aether
> trunk** (`[current]` block, commit `55730ad` + hardening
> `fcdcb70`). `http_parse_request_n(buf, len)` consults
> Content-Length and memcpy's exact byte count. Not yet in a
> released aetherc — locally we're on 0.174.0. Re-run gh-issue
> #2 smoke once we bump to whatever ships next (0.176.0+).
> Filed: `aether/std-http-body-truncates-at-nul.md`.
>
> **(3) repo_storage debug observability** (A5) — **still
> pending upstream**. `--emit=lib` alias stubs swallow function-
> body side effects (println, `io.stderr_write`,
> `fs.append_file`), making the `branch_create` 11/12 residual
> undebuggable. Filed:
> `aether/emit-lib-alias-stubs-swallow-side-effects.md`.
>
> **(4) repo_storage prefix-collision drop** (A6) — **fix
> implicit in 0.175.0** per sibling commit `55730ad`'s second
> paragraph ("doesn't reproduce on 0.175.0"; regression test
> `tests/regression/emit_lib_prefix_shadow_tuple/` locked in).
> Our `srv_text_3way_merge` rename in repo_storage stays in
> place until we upgrade local aetherc past 0.174.0 — pure
> caution, no urgency to revert. Filed:
> `aether/emit-lib-export-filter-drops-prefix-shadowed-symbols.md`.
>
> **Related but separate**: 0.175.0 also closes the avn-filed
> `fs.read_binary` heap-leak that drove avnserver's O(N²)
> ~800 MB-at-5000-commits RSS retention. **VALIDATED 2026-05-22**
> on the 0.178.0 toolchain: full 5000-commit bench plateaus at
> ~30 MB (max 32 MB, +11.6 MB drift over the run vs the old
> ~800 MB ramp) — matches svnserve's curve. See
> `bench/AVN_VS_SVN.md` §"5000-commit confirmation".
>
> See the "Delta-dir-storage round — BLOCKED", "gh-issue #2 —
> BLOCKED", and "Aether-side asks awaiting upstream" sections
> below.

## Delta-dir-storage round — BLOCKED on upstream Aether

`delta-dir-storage-round.md` is the spec. **Step 1 landed (`7457640`)**:
D-rep envelope, encode/decode dispatch, `rep_write_blob_delta` —
purely additive, no callers in production. **Step 2 surfaced an
upstream blocker** that gates step 3.

### The blocker (2026-05-20)

Cross-module call from `repo_storage.rep_read_decoded`'s D-branch
to `delta.svndiff_decode_apply` consistently returns `out_len=1`
regardless of input. Reason: aetherc's call-site lowering strips
the AetherString header on extern boundaries (Round 226/227, "by
design" per Nic). `delta`'s own tests pass because they live inside
`delta/` itself — sibling modules can't call `svndiff_decode_apply`
on binary data without truncation.

Filed: `~/scm/AetherThings/aether/binary-string-extern-boundary-blocks-delta-dir-storage.md`
with three concrete ask shapes (clarify `@aether string` usage,
new `@binary` annotation, or document the `std.config` workaround).

### Repro

`aeb repo_storage/.tests-rep_delta.ae` — standalone reproducer
(NOT in the `.tests.ae` aggregator so the suite stays green).
Test 0 fails cleanly with no disk involved: in-memory
`delta.xdelta_compute` → `delta.svndiff_decode_apply` from
repo_storage returns out_len=1 instead of the target length.
Test 4 (R/Z fallback) passes — step 1's fallback path is fine;
the D-branch is the blocker.

### State of the three steps

- **Step 1** ✅ landed in `7457640`. Format support clean. R/Z
  fallback path tested. D-branch code present but dormant.
- **Step 2** ✅ landed (commits `80131d4` + `b0c19ee`). All four
  test cases (in-memory, round-trip, 3-deep chain, missing base,
  self-tuning fallback) pass. `repo_storage/.tests-rep_delta.ae`
  is in the top-level aggregator.
- **Step 3** ⏸ ready-to-go. `rebuild_dir` wiring — switch
  directory-blob writes from `rep_write_blob` to
  `rep_write_blob_delta` against the nearest prior directory
  version. Read side proven correct; activation is purely
  encode-side.

### Progress 2026-05-21

**A3 unblock + disk round-trip lands** (commits `80131d4`,
`b0c19ee`). Three coupled fixes resolved the on-disk D-rep
chain:

  1. `@aether string` annotation on cross-module svndiff externs
     (A3 fix, aether 0.116.0). Preserves AetherString header
     end-to-end across `repo_storage→delta` extern boundary.

  2. Status-vs-length confusion in `rep_read_decoded`'s D-branch.
     `svndiff_decode_apply` returns (decoded, status) where
     status=1 means success. Code was comparing status to
     `uncompressed_size` and always returning empty regardless
     of binary correctness. Now checks both status AND
     `string.length(out) == uncompressed_size`.

  3. `util.slice` produces a plain malloc'd `char*` (no
     AetherString magic header). Receiver's
     `string.char_at` / `string.length` then strlen-truncate at
     the first embedded NUL. svndiff byte 4 is 0x00 so the
     decoder was seeing only 4 bytes. New
     `util.slice_bin(s, s_len, start, end)` builds the slice via
     bytes.new + bytes.copy_from_string + bytes.finish so the
     returned AetherString carries the magic.

While here, fixed an analogous test-design bug in
`test_rep_delta.ae` test 0 — was asserting `out_len == b2_len`
(status vs length).

### Step 3 next moves

Switch `rebuild_dir`'s directory-blob write from
`rep_write_blob(...)` to `rep_write_blob_delta(..., prev_dir_sha,
prev_dir_data, prev_dir_len)`. Decision points:

- "Nearest prior directory version" — for the SAME path in the
  parent revision. Lookup via `resolve_sha(repo, prev_rev_root,
  dir_path)`.
- Fallback: when no prior version exists (new dir),
  `rep_write_blob_delta` already self-tunes to raw/zlib via the
  D-vs-plain size check at line 2727.
- Performance: every directory write now does an extra
  `resolve_sha` and `rep_read_blob` for the prior. Could cache
  per-commit; defer until profiling shows a problem.

### Hypothetical follow-ons (deferred — file when one becomes load-bearing)

- **Skip-deltas** (spec §10) — O(log N) old-rev reads without the
  cache crutch. Needs per-directory version-history tracking, which
  avn's content-addressed store doesn't carry natively. Land only
  if old-rev read latency becomes a real complaint.
- **Delta-encoding file blobs** — same `D`-rep envelope, applied to
  file content reps. Useful only for files with stable structure
  across versions (source code, configs); useless for binary +
  already-compressed content. Self-tuning fallback handles the
  no-win case but adds an `xdelta_compute` call per write.
- **`.dircache` lifecycle hygiene** — once step 3 lands, the cache
  needs an LRU bound or per-branch eviction. Today's spec evicts
  only on supersession (step 5); a churning branch could keep
  many old generations resident.
- **`avnadmin verify` for D-rep chains** — walk every D-rep and
  confirm `hash(reconstructed_payload) == sha`. Currently
  `rep_read_decoded` length-checks against the rep-cache row but
  not the hash itself.
- **Repack / GC round** — once D-rep is wired, write-amplification
  of churning files goes up modestly (each write writes a small
  delta against a not-yet-collapsed base). A `avnadmin repack`
  round would consolidate long delta chains into a new raw root
  + fresh deltas off it. Same shape as `git gc`.

## gh-issue #2 — lzf compression — ✅ UNBLOCKED + e2e green (aether 0.178.0)

<https://github.com/aether-lang-org/avn/issues/2>

**Steps 1, 2, 3 landed earlier**; end-to-end was blocked by the
std.http NUL-truncation bug (A4). aether **0.178.0** ships the fix
(`http_parse_request_n` memcpy's the exact Content-Length instead
of strdup/strlen), so the `AVN_LZF=1` path now round-trips binary
wire bodies intact — **no avn source change needed**.

**Step 5 done (uncommitted, 2026-05-22)**: `working_copy/.tests-lzf.ae`
+ `test_lzf_driver.ae` — 3/3. Commits a 200-line highly-
compressible file with `AVN_LZF=1` (compressed bytes carry the
embedded NULs that pre-A4 truncated), asserts the stored content
reads back byte-identical (sha1 match + full 200 lines, no
first-NUL truncation). Wired into the top-level aggregator.

Remaining (steps 4, 6, 7): capability advertisement, a bench
round (5000 commits with AVN_LZF=1, wall + RSS vs baseline), and
extending the envelope to `path_put` / merge / copy bodies.

--- historical (blocker, now resolved) ---

The blocker was: wire bodies got strlen-truncated at the first
NUL byte despite explicit `length` arguments to `set_body`.
Client emitted N bytes; server received ≤ first-NUL bytes. Filed
`~/scm/AetherThings/aether/std-http-body-truncates-at-nul.md`
with full reproducer — fixed in 0.178.0.

Committed today:
- `a32f61e` step 1 — client-side `lzf_compress_`/`lzf_decompress_`
  wrappers in `client/module.ae`.
- `261430f` step 2 — `should_lzf_()` env-var gate +
  `post_commit_()` lzf-aware POST helper + parallel
  `post_commit_for_rev_*` variants; `remote_commit_finish` and
  `_with_sha` route through the new helpers. Default off; with
  `AVN_LZF=1` env, commits go lzf'd.
- `7c5e54b` step 3 — server hook in `commit_from_body` that
  detects `Content-Encoding: x-lzf` + `X-Avn-Raw-Length` and
  decompresses. Default off; suite 346 green.

When the std.http blocker clears (no avn source change needed),
the AVN_LZF=1 path will work end-to-end, and:

  4. **Capability advertisement** — optional. Skip until the
     bench shows the round-trip win and someone wants the
     negotiation.

  5. **Driver test for the e2e lzf round-trip.** Once
     std.http transports binary correctly, add a driver test
     that fixture-spawns avnserver, commits with `AVN_LZF=1`,
     reads back the stored blob, and asserts equality with the
     original content.

  6. **Bench round.** 5000-commit run with `AVN_LZF=1`; measure
     wall time + RSS vs. baseline.

  7. **Extend to `path_put`** (and possibly merge / copy bodies).

Workaround if priority is high: base64-wrap the lzf bytes for
transport to dodge the NUL issue. ~33% overhead, eats most of the
lzf wire-bytes win — tactical fallback only.

---

Original design (preserved for context when the blocker clears):

Add a wire-only lzf envelope to the **commit-upload** path: client
lzf-compresses the request body, server un-lzf's on receive, then
hashes the plaintext and zlib-encodes for at-rest storage as today.
Pure transport — never touches disk, never changes a Merkle hash.
Module to wrap: `std.lzf` (Marc Lehmann's liblzf, vendored at
`~/scm/AetherThings/aether/std/lzf/`).

Why it's the right shape:
- Commit upload is **transient, one-shot, latency-sensitive** — lzf's
  speed-over-ratio tradeoff is correct here. (zlib stays for at-rest.)
- `un-lzf` is faster than zlib-inflate with a tiny working set —
  relevant for server RSS.
- **No storage-format change.** The `R`/`Z` blob header
  (`repo_storage/module.ae:2504`) stays a clean two-way axis. lzf
  never reaches disk → no third on-disk codec.
- **Merkle-safe.** `rep_write_blob` (`repo_storage/module.ae:2766`)
  hashes the **uncompressed** bytes via `crypto_hash_hex(primary,
  data, length)` before `rep_encode_blob` applies zlib. Hash is
  identical whether the wire was lzf'd or not — dedup
  (`rep_cache_has`) and secondary-hash tables all unaffected.

Design constraints:
- **Length sidecar** — lzf streams don't self-describe output length
  (`std/lzf/module.ae:8` — `decompress` requires `output_length`).
  Carry the raw length in an `X-Avn-Raw-Length` header alongside
  `Content-Encoding: x-lzf`, or a fixed 4-byte length prefix.
- **Negotiation / fallback** — absent the `Content-Encoding: x-lzf`
  header, server behaves exactly as today. Old clients keep working.
  Keep it opt-in for benching (`--no-compress`-style escape hatch).
- **Asymmetry is intended** — lzf up (client→server, speed-critical);
  zlib at rest (ratio-critical). Do **not** lzf the download path
  here — GETs are read-many and zlib earns its keep there; separate
  measurement.

Steps (each one baby commit per cadence):

  1. **Client-side lzf wrapper** — thin helper in `client/` (or
     `util/`) wrapping `std.lzf`'s `compress`. Mind the
     closure-extern-ordering gotcha (`LLM.md` lines 230–253) if any
     call lands inside a closure body.

  2. **Client: compress the commit body.** In the commit-upload path,
     lzf-compress the request body, set `Content-Encoding: x-lzf` +
     `X-Avn-Raw-Length` (or 4-byte length prefix). Gate behind an
     opt-in flag for benching.

  3. **Server: decompress hook in `commit_from_body`.** In
     `avnserver/module.ae:516`, right after `http.request_body(req)`,
     detect the `x-lzf` header; if present, read the raw length and
     un-lzf before the body is parsed. Absent header → unchanged path.

  4. **Capability advertisement** (optional) — client learns server
     lzf support via `/info`, or always sends lzf to a server known
     to advertise it.

  5. **Test.** Driver test covering a commit with an lzf'd body
     end-to-end (round-trip: compressed upload → stored blob → hash
     matches uncompressed). Confirm a non-lzf client still commits
     fine against the same server.

  6. **Bench round.** 5000-commit run; measure wall time + RSS vs.
     baseline. Win = wire bytes + client CPU; cost = one un-lzf per
     commit. Commit as a numbered round per the baby-commit convention.

  7. **If green: extend to `path_put`.** Same envelope, same decompress
     pattern. Leave downloads alone pending separate measurement.

Out of scope:
- Download-path (GET) compression — measure separately before deciding.
- Any change to the at-rest storage codec.

### Lzf for other wire operations (hypothetical, after #2)

Once #2 lands and a 5000-commit bench has shown win, the same envelope
(`Content-Encoding: x-lzf` + `X-Avn-Raw-Length`) extends mechanically
to other wire ops. Candidates, ordered by likely win:

- **`PUT` (path_put)** — same shape as commit-upload, single-blob body.
  Likely win ≈ commit-upload's. Spec explicitly calls this out as
  the natural follow-on.
- **`avn merge` request body** — currently sends the txn description
  back to the server; small but compressible. Marginal win, but free
  once the helper exists.
- **`avn cp URL@REV URL/dst`** — copy-from-past-rev request body
  carries the source spec; small.
- **Bulk-read responses (`GET /log`, `/blame`, `/list`)** — *downloads*,
  out of scope for the commit-upload doc but the bigger potential
  win for reading large repos. Has different tradeoffs (response is
  cacheable, ratio matters more than latency, multiple consumers
  per write); needs its own measurement and might want gzip via
  `std.http.middleware.use_gzip` rather than lzf.

Don't land any of these without a measurement against the baseline.
A wire-compression knob that doesn't pay rent in the bench is noise.

## Pluggable server-side storage backends — design

See `git_storage.md` (full design for git's pack/object format as a
hidden backend) and the "other backends" section there. Companion docs:

- `horizontal-scaling-possibilities.md` — sharding strategies if
  vertical Perforce-shape scaling stops being enough (Piper analog).
- `sidecar-possibilities.md` — auxiliary services around avnserver
  (auth/audit/cache/notification/search/metrics), leveraging
  `std.http.middleware` / `std.http.proxy` / `std.http.script_gateway`
  / `std.http.server.vcr`.

All three are exploratory — read before deciding. None are committed
work yet.

## AvnSync v1 — filesystem-sync client (OxenSync → Aether rewrite)

`~/scm/AetherThings/OxenSync/` is a Go filesystem-sync daemon
(~4 KLOC) targeting OxenServer VCS. Rewriting clean-slate in
Aether against avnserver. **No backward compatibility required.**

### Design decisions (2026-05-20 design pass)

| Q | Answer |
|---|---|
| Daemon vs CLI | **CLI-first**. `init`/`pull`/`push`/`sync`/`status` v1. Watch mode + TUI in v2. |
| Conflict model | **Server-side auto-merge** (new server work — see MB-I below). v1 ships with `--parent-sha`-style fail-on-conflict; v1.x adopts MB-I's merged-content response. |
| File watching | **Defer to v2.** `std.fs.watch` upstream ask filed (`aether/std-fs-watch-needed.md`). v1 doesn't need it. |
| Change detection | **Polling only.** `GET /log?since=N` against avnserver. |
| State store | `<sync_dir>/.avnsync/state.db` (sqlite). Schema: path, hash, local_hash, parent_sha, branch, modified, sync_status, is_dir. No content_type, no migration framework — v1 version-locks. |
| URL grammar | `avnsync init http://host/repo --branch main /local/dir`. Inherits avn's placeholder `X-Svnae-User` auth (becomes real when D2 lands). |
| UI | TUI status display (template: `aether/examples/calculator-tui.ae`). v2. v1 is plain CLI output. |
| Cross-platform | **Linux only.** Honest scope vs OxenSync's three-platform claim. |
| Name | **`avnsync`**. Mirrors `oxensync`. |

### v1 baby-commit plan

  1. **`avnsync/` skeleton** — new dir at repo root with `main.ae`
     + `.build.ae`. CLI dispatch on argv[1] to stubs:
     `init` / `pull` / `push` / `sync` / `status` / `watch` /
     `help`. Each subcommand prints "not yet implemented" and
     exits non-zero. Just gets the binary building and the
     dispatch shape right.

  2. **`avnsync init <url> --branch main <local>`** — create
     `<local>/.avnsync/state.db`, do a server-side
     `GET /repos/<repo>/list?branch=main`, fetch every file
     listed via `GET /cat`, write to disk, populate state DB
     with (path, parent_sha, hash, branch, sync_status="clean").
     Mirrors `avn checkout` but persists more state.

  3. **`avnsync status`** — read state DB, walk local dir,
     compare each file's hash with state's local_hash. Report
     3 columns: server-rev, local-state, drift (clean / locally
     modified / locally deleted / new local file / unknown
     server change). No network calls — purely local.

  4. **`avnsync pull`** — query `GET /log?since=parent_sha` on
     each tracked file. For each changed file, `GET /cat` and
     write locally IF local state is "clean." If local state
     is "locally modified," skip + mark as conflict in state
     DB; user resolves manually or via MB-I when it lands.

  5. **`avnsync push`** — scan tracked files for "locally
     modified" status. For each, build a `POST /commit` body
     with `--parent-sha`. If server rejects (409 = out-of-date),
     mark conflict in state DB and surface in `status` output.
     v1.x: when MB-I lands, switch to the auto-merge endpoint
     and write back `merged_content` on success.

  6. **`avnsync sync`** — convenience: pull then push. Single
     command for the common case.

  7. **Driver test** — `avnsync/test_basic_driver.ae`. Spawn
     avnserver, run `init` against it, modify a file locally,
     run `push`, run `pull` on a second sync-dir against the
     same server, assert convergence. Same `aether.driver_test`
     pattern as the existing test suite.

### Out-of-scope for v1 (queued for v2)

- Watch mode (`avnsync watch` daemon).
- ~~TUI status display.~~ Replaced by **GUI** — see "AvnSync v2"
  section below; `aether-ui` lands all the widgets we'd want.
- Webhook receiver (avnserver has no webhook system).
- ~~Tray UI (no Aether GUI binding).~~ The DSL exists now
  (`aether-ui`); tray-icon specifically is still missing — see
  "AvnSync v2" below for the upstream-ask shape.
- ~~macOS / Windows binaries (avn is Linux-only).~~ aether-ui
  is tri-platform (GTK4 / AppKit / Win32) and the rest of avn
  is portable Aether. v2 can re-open the cross-platform question.
- Auto-commit message conventions, debounce, exponential backoff,
  idle-cycle slowdown — daemon concerns.
- MB-I (server-side auto-merge) — parallel work; v1 functions
  without it (conflicts fail loudly; v1.x adopts).

### Build layout

`avnsync/` at repo root, sibling to `avn/` / `avnadmin/` /
`avnserver/`. Own `.build.ae`, own `main.ae`, no `module.ae`
needed initially (everything in main.ae like `avn/` does).

Imports v1 will pull in: `client/module.ae` (for the avn HTTP
protocol — remote_cat, remote_log, remote_commit_*),
`contrib.sqlite` (state.db), `std.fs`, `std.os`, `std.string`,
`ffi.openssl` (file hashing).

Effort: medium. v1 is ~1-2 KLOC of Aether, multi-round at the
baby-commit cadence.

## MB-I — server-side auto-merge (parallel to AvnSync v1)

**New server feature** picked by Q2 of the 2026-05-20 AvnSync
design pass. The OxenServer feature AvnSync's UX depends on for
"invisible merges of non-conflicting concurrent text edits."
Without MB-I, AvnSync surfaces conflicts to users as failed pushes
and they reconcile manually (v1.0 acceptable; v1.x improves).

### What it does

Extends `POST /commit` (or adds a new endpoint, TBD) so the server
attempts a 3-way line-level merge when the incoming `--parent-sha`
is behind HEAD AND the path has been modified between
parent_sha and HEAD. If the merge succeeds (no overlapping
line-edits), commit proceeds with the merged content and the
response carries `merged_content` so the client can write it back
locally.

### Roughly

1. `POST /commit` with `--parent-sha = old_sha` for a file the
   server's HEAD has touched since `old_sha`.
2. Server fetches: (a) file content at `old_sha` (the common base),
   (b) file content at HEAD, (c) content from the request body.
3. Server attempts 3-way merge — `diff3 -m`-equivalent at the
   line level for text files; failure for binary.
4. If merge clean: write the merged content as a new commit. Return
   `{rev: N, sha: ..., merged_content: "<merged bytes>"}` so the
   client can update its local copy without a separate `GET /cat`
   round-trip.
5. If merge conflicts (overlapping line-edits): return 409 with
   `merged_content` carrying conflict markers (`<<<<<<<`, `=======`,
   `>>>>>>>` SVN-style). Client surfaces.

### Baby-commit plan

  i.1. **DONE — commit `e480879`.** Pure 3-way line-merge
       primitive `repo_storage.srv_text_3way_merge(base, ours,
       theirs) -> (string, int)`. Status: -1=error, 0=clean,
       1=conflict (markers labelled OURS/BASE/THEIRS in the
       returned bytes). Implementation mirrors
       `working_copy/merge3`'s diff3 wrapper (write three /tmp
       files; shell out to `/usr/bin/diff3 -m`; capture stdout).
       Pure server-side: no working_copy import. Future
       consolidation into a util-layer primitive deferred until
       i.2 wiring shape is proven. Unit test
       `util/test_text_merge.ae` (5 cases, 18/18 PASS:
       non-overlap-clean, conflict-with-markers, identity,
       only-ours, only-theirs).

       **Name forced** by an emit=lib export-filter quirk
       (filed as `A6` below): the bare name `text_merge` was
       a prefix of the helper functions in the same module
       and got dropped from the lib's type-info surface.
       `srv_text_3way_merge` is the workaround.

  i.2.a. **DONE — commit `22659e1`.** Refactor
         `check_txn_out_of_date_` → `collect_drifted_paths_`.
         Returns a list of drifted path strings (caller frees);
         empty = no drift. Existing call site keeps today's
         `> 0 → -12` behaviour. Same coverage (50/50 + 12/12 +
         8/8) passes unchanged.

  i.2.b. **DONE — commit `55ff6db`.** Wire the per-drifted-path
         merge driver into `finalise_on_branch_`. New helpers:
         `txn_edit_set_content_` (list_set + int_vec_set
         mutator; latter is a util commit `c770af0`),
         `txn_find_slot_` (linear-scan lookup),
         `merge_drifted_paths_` (the driver — fetches BASE
         via `extern repos_cat`, OURS from the txn slot,
         THEIRS via repos_cat at HEAD, calls
         `srv_text_3way_merge`, mutates txn on clean merge).
         Conflicts → -12 preserved.

  i.2.c. **DONE — commit `c9bc78f`.** Server-side R286 CAS
         relaxed to accept `sent_parent_sha == sha_at(base_rev)`
         OR `sent_parent_sha == sha_at(HEAD)`. Today's WC client
         sends sha-at-HEAD (every commit); a stale WC committing
         on top of base_rev would now also pass. Belt-and-braces
         preserved (still proves the WC saw a valid point in the
         chain), just two-arm instead of one-arm. New integration
         test `working_copy/test_mb_i_merge_driver.ae` (wired into
         `.tests.ae`): 6/6 — two WCs commit non-overlapping line
         edits, server auto-merges to a fresh rev whose README
         carries both edits.

  i.3.a. **DONE — commit `8e9d7c2`.** Txn tracks auto-merged
         paths: new `merged_paths: ptr` field on the Txn struct,
         appended by `merge_drifted_paths_` on each clean
         3-way merge. Public accessor `txn_merged_paths(t)`.
         Bumped malloc 112→120 to accommodate the new field.

  i.3.b. **DONE — commit `0fe94a7`.** Server emits the merged
         content in the commit response. Before txn_free,
         commit_from_body walks txn_merged_paths, base64-encodes
         each path's content (via openssl.crypto_b64_encode), and
         packs into a `{"<path>":"<b64>",...}` JSON object on the
         success-path `msg` slot. handler_commit splices it into
         the existing `{"rev":N,"rev_sha":"..."}` envelope as
         `,"merged":{...}`. Empty `{}` skips the splice so the
         no-drift wire shape is byte-identical to pre-MB-I.

  i.3.c. **DONE — commit `c440038`.** Client parses `merged` and
         WC writes back. Client adds:

           * `parse_merged_packed_(body)` — walks `merged` object
             into `<path>\x01<base64>\x02...` packed string.
           * `post_commit_for_rev_sha_merged_(...)` — tuple-3
             return picks up merged_packed alongside (rev, sha).
           * `remote_commit_finish_with_merged(...)` — public
             commit entry.

         WC adds:

           * `wc_apply_merged_packed_(wc_root, packed)` —
             tokenises, base64-decodes via
             `cryptography.base64_decode`, writes
             `<wc_root>/<path>` via `util.io_write_atomic`.
           * `wc_commit` switched to
             `remote_commit_finish_with_merged`; on success with
             non-empty merged_packed it calls
             `wc_apply_merged_packed_` before returning.

         Integration test `working_copy:mb_i_merge` extended to
         9/9 (was 6/6): three new assertions on WC2's local
         README post-merge — has FIRST (server's edit), has
         THIRD (own edit), no longer has the pre-merge `line1`.

  i.4. **DONE — commit `876b626`.** avnsync surfaces server-side
       auto-merges. cmd_push_ now uses
       `client.remote_commit_finish_with_merged`; on success with
       non-empty merged_packed, walks the packed pairs and writes
       each merged file back to the sync dir via fs.write_binary.
       Push stdout gets a per-file `  auto-merged: <path>` line
       plus a summary `... ; N file(s) auto-merged.` New
       integration test `avnsync/.tests-auto_merge.ae` —
       7/7 PASS — exercises the full two-sync-dir flow: A pushes
       a multi-line README, B pushes a non-overlapping edit on
       the same file, server auto-merges, B's stdout surfaces
       it, B's local file has both edits.

**Effort summary**: i.1, i.2.a/b/c, i.3.a/b/c, i.4 all done —
MB-I server-side auto-merge is feature-complete end-to-end
through both the `avn` CLI (via working_copy/wc_commit) and
`avnsync` (via avnsync/cmd_push_). Two-client non-overlap
commit-or-push lands cleanly with both clients' edits in HEAD;
the lagging client's local file gets the merged bytes written
back; the auto-merge is surfaced in the lagging client's stdout.

  i.5. **DONE — commit `3bccb2a`.** Conflict-marker write-back
       on the 409 path. When the server's 3-way merge produces
       diff3 conflicts (overlapping line edits), the marker
       bodies (`<<<<<<< OURS / ======= / >>>>>>> THEIRS`) ride
       back to the client in the 409 response body. Wire shape:

         server:  KIND_CONFLICT (=14) → handler_commit emits a
                  JSON body verbatim (skips error_response_json
                  re-wrap) with status 409.

         response body: `{"error":"...","conflicts":{path:b64,...}}`

         client:  post_commit_for_rev_sha_merged_ extracts
                  `conflicts` on the 409 path, reuses the
                  merged_packed slot. Renamed
                  parse_merged_packed_ →
                  parse_path_b64_object_(body, field) — one
                  helper, two field names ("merged" / "conflicts").

         WC:      wc_commit on rev==-12 with non-empty packed
                  writes markers locally via
                  wc_apply_merged_packed_, returns new code -5
                  ("conflict written, resolve").

         avn:     cmd_commit -5 prints
                  "avn commit: conflict — server's 3-way merge
                  produced markers in your file(s). resolve the
                  conflicts in place, then `avn commit` again."

         avnsync: cmd_push_ -12 with conflicts writes markers via
                  apply_merged_packed_, exits with code 5 and
                  surfaces "conflict" in stdout.

       Test coverage extended: avnsync:auto_merge 13/13 (was 7/7),
       working_copy:mb_i_merge 13/13 (was 9/9). Conflict scenarios
       (overlap-edit line 2 of a file) verify exit code, message,
       and presence of `<<<<<<<` markers in the local file.

**Effort summary**: MB-I closed completely — i.1, i.2.a/b/c,
i.3.a/b/c, i.4, i.5 all done. Server-side auto-merge resolves
non-overlap concurrent edits cleanly; overlapping edits get diff3
markers written to the client's WC for human resolution.

**Follow-ups (queued, no urgency)**:
- ~~Binary-file drift: today's merge attempt runs diff3 on binary
  paths and produces unusable conflict markers.~~ **DONE in
  `03a5c21`** as MB-I-6. Server detects via git's NUL-in-first-8KB
  heuristic; emits `binary_conflicts:[path,...]` in the 409 body
  alongside `conflicts`; client / wc_commit / cmd_push_ surface as
  exit code 6 ("binary conflict, local file NOT modified") and
  leave the on-disk content alone. avnsync:auto_merge 21/21
  (was 14/14) covers the round-trip.
- ~~A pre-Round-272 vintage `commit_finalise` migration to a
  structured return (vs. signed-int rc).~~ **DONE in `52bdf7b`**.
  `commit_finalise` / `finalise_on_branch_` now return
  `(rev, kind, msg)` matching the avnserver KIND_* pipeline shape;
  3 named kinds (FINALISE_OK / FINALISE_ERR / FINALISE_OUT_OF_DATE)
  replace the sentinel-int `-1 / -12 / N` rc shape. All 4 callers
  in avnserver migrated. Wire shape unchanged.
- ~~`avnsync status` could surface paths with diff3 markers as a
  distinct status (e.g. `C` for conflict). Today they appear as
  modified (M). The marker substring (`^<<<<<<< `) is a reliable
  per-file signal — quick win.~~ **DONE in `962bc6e`** — new
  `has_conflict_markers_` helper plus an extra status-text
  assertion (avnsync:auto_merge 14/14).

Filed for parallel work with AvnSync v1; doesn't block v1's
initial CLI primitives.

## AvnSync v2 — file watching + native GUI (post-v1)

v1 (CLI primitives, commit `8c8e8d8`) is the foundation. v2 adds
the two pieces that were explicitly deferred: file watching and a
real UI. The originally-planned TUI is replaced by a **native GUI**
now that the `aether-ui` framework exists at
`~/scm/AetherThings/aether-ui/` — a tri-platform (GTK4 / AppKit /
Win32) declarative widget DSL with all the widgets AvnSync needs.

### What aether-ui buys us

The widget surface ([README.md table](../aether-ui/README.md))
covers everything the v2 UI would need: vstack/hstack/grid layout,
text/textfield/button/toggle/picker/progressbar/textarea, divider
+ scrollview, plus reactive state cells (`ui_state` /
`ui_get` / `ui_set` / `text_bound`) for auto-rerender on change.
System integration: clipboard, alert dialogs, modal sheets,
dark-mode detection.

Built-in automation surface: aether-ui ships an in-process HTTP
test server (AetherUIDriver) accessible via
`enable_test_server(port, root)` or `AETHER_UI_TEST_PORT` env. The
HTTP API exposes `/widgets`, `/widget/{id}/click | set_text |
toggle`, `/state/{id}/set` etc. That means **driver tests for the
v2 GUI come for free** — same paradigm as the existing
`aether.driver_test` pattern, with `curl`-driven assertions
against a running GUI process. Headless via `AETHER_UI_HEADLESS=1`
for CI.

### Upstream asks landed (2026-05-21)

Both asks shipped in aether-ui (phase 1 cross-backend, plus a
real Linux backend for tray):

- **System tray / status icon** — phase 1 cross-backend DSL +
  AetherUIDriver routes (`e0c704d`), then `c9576e1` "linux tray
  now renders for real" via StatusNotifierItem + DBusMenu over
  GDBus. DSL surface: `tray_icon` / `tray_set_tooltip` /
  `tray_set_menu` / `tray_set_icon_for_state` /
  `tray_set_icon_template` / `tray_seal` / `app_run_headless`.
  GTK4 path is real on Linux (every modern DE that speaks SNI:
  GNOME w/ appindicator extension, KDE Plasma, XFCE, Cinnamon,
  Budgie). Distro-agnostic — only lib dep is GIO (already
  transitive via GTK4). macOS / Win32 registry-only stubs (TODO
  for real native via NSStatusItem / Shell_NotifyIcon); the
  AetherUIDriver routes work on every platform regardless.
- **Desktop notifications** — phase 1 cross-backend +
  AetherUIDriver routes (`e0c704d`). DSL surface: `notify(title,
  body)` / `notify_full(title, body, icon, tag) callback`.
  Linux backend uses real libnotify when
  `pkg-config --exists libnotify` (else registry-only). macOS /
  Win32 registry-only stubs (TODOs for UNUserNotificationCenter
  / `Windows.UI.Notifications`).

aether-ui ships an `install.sh` that lands at `/usr/local/`:
- `/usr/local/share/aether-ui` — pass with `--lib` to aetherc
  so `import aether_ui` resolves
- `/usr/local/lib/aether-ui` — pass with `-I` and link the
  platform sources from there
- `/usr/local/bin/aether-ui-build <your_app>.ae [out]` —
  convenience builder

Verified installed in this session. Linux GUI for AvnSync v2
is now unblocked end-to-end.

### v2 baby-commit plan (sketch — not committed work yet)

  1. **Watch-mode skeleton** — **DONE in `e58d88d`**.
     `avnsync watch <sync-dir> [--interval SEC]` polls cmd_sync_
     at the given cadence (default 30s, capped at 5min via
     exponential backoff on failure). Test:
     avnsync/.tests-watch + test_watch_driver — 3/3 (background
     watcher with --interval 1, write a file, verify the server
     receives it within one cycle). Inotify / kqueue /
     ReadDirectoryChangesW are deferred — std.fs.watch upstream
     ask still open, polling shape covers the canonical workflow.

  2. **GUI binary** — sibling `avnsync_gui/` directory with its
     own `.build.ae` + `main.ae`. Imports `aether_ui` plus the
     shared sync logic refactored out of v1's `main.ae`. First
     pass: window with a single sync-dir's status list (file +
     state column), pull/push/sync buttons, status line.

  3. **Multi-sync-dir** — picker/list of paired dirs at top of the
     window. Each item drills down to the file-list view.

  4. **Tray icon** — **FIRST CUT SHIPPED** (`avnsync_gui/`, commit
     76948f3). Tray-only `app_run_headless` flavour: `tray_icon`
     + `tray_set_menu` with Sync / Pull / Push / Quit; menu items
     + left-click shell out to the `avnsync` binary. Built by
     `avnsync_gui/build.sh` (aether-ui's link line, not aeb — see
     that dir's README). Headless test (`test.sh`) 7/7 via the
     AetherUIDriver. Linux SNI tray real; macOS/Win32 stubs +
     driver routes fire.
     Still queued on top:
       - state-driven icons (`tray_set_icon_for_state` with
         idle/syncing/dirty/conflict) — deferred: the action
         callbacks would capture a `ui_state` int handle alongside
         the string sync_dir/bin, tripping the closure-typer
         int+string mixed-capture bug. Needs a refactor or the
         upstream typer fix first.
       - Pause / Resume menu toggle.
       - Embedded watch loop (today the tray is action-only, no
         background polling — the user clicks Sync/Pull/Push).

  5. **Desktop notifications** — wire `notify_full(title, body,
     icon, tag) { callback }` into the sync events that warrant
     surfacing: push-conflict, pull-conflict, sustained-push-
     failure (after N retries), "first sync complete after
     pause". Use the `tag` slot keyed on `<repo-key>-<event-
     type>` so a follow-up event for the same repo replaces in
     place rather than stacking. Click callback opens the
     conflict pane in the GUI window.
     Linux: real libnotify when `pkg-config --exists libnotify`.
     macOS / Win32: registry-only stubs; AetherUIDriver routes
     fire on every platform for headless testing.

  6. **Live state** — wire the watch daemon's state changes into
     the `ui_state` cells so the file list re-renders on disk
     change without a manual refresh. Cross-wires with step 4
     (tray-icon-for-state) and step 5 (notification on
     conflict transitions).

  7. **AetherUIDriver tests** — same shape as the existing
     `avnsync/test_basic_driver.ae`, but the binary-under-test
     is the GUI process and the assertion mechanism is HTTP to
     `localhost:AETHER_UI_TEST_PORT`. Cases: init flow, file-list
     reflects local edit, push-button triggers commit, conflict
     state surfaces in the row's badge, tray click toggles main
     window, tray menu items fire, notification on conflict
     fires + click opens conflict pane.

  8. **Cross-platform CI** — Linux first (matches v1). macOS and
     Windows are zero-source-change for aether-ui-side code; the
     work is build/CI plumbing. Tray + notification native
     delivery is a known per-backend TODO upstream; the GUI
     itself + AetherUIDriver tests work everywhere.

Out-of-scope for v2 (queued for v3 or upstream-asks):

- macOS / Win32 *native* tray + notifications. Linux works via
  aether-ui's real backends; Mac/Win still registry-only. The
  AetherUIDriver routes work cross-platform so headless tests
  pass everywhere; native delivery is a follow-up the aether-ui
  team has on their TODO.
- Auto-commit-message templating / heuristics.
- GraphQL-style remote query (covered separately in TODO §Q1-3).

Effort: large. v2 is multiple weeks of baby commits — but v1 is
shipping today, so v2 is purely additive. Pick up when there's
appetite.

## MB-H — Server-side merge ledger (replacing `svn:mergeinfo`)

In progress. Migrating merge tracking from the versioned property
(architecturally flawed — see Round 268-269 commit notes and the
TODO MB-G discussion) to a server-side SQLite ledger
(`<repo>/merges.db`) plus a `merged:` field on the rev blob.

Plan (each numbered item is one baby commit):

  1.1 *DONE Round 270*. New `repo_storage/merge_ledger.ae` —
      schema (`merge_event`, `merge_source_rev`), public API
      (`merge_ledger_init_schema`, `merge_ledger_record`,
      `merge_ledger_is_integrated`, `merge_ledger_integrated_set`,
      `merge_ledger_eligible_revs`). Eager schema install in
      `avnadmin/create.ae`'s `create_bare_`. Lazy install on
      first use for older repos. Unit test
      `util/.tests-merge_ledger.ae` (44/44 green). No callers
      yet — surface only.

  1.2 Rev blob carries `merged: <source_branch>:<sha>,...` field.
      `repo_storage/commit_finalise.ae`'s `rev_blob_body` emits;
      `repos/rev_io.ae` parses; `repos_rev_field(repo, rev,
      "merged")` accessor. Round-trip pinned.

  1.3 Wire merge metadata into the txn. `txn_merge_record(t,
      source_branch, source_sha)` setter. `commit_finalise` reads
      the txn's merge list, writes the rev blob's `merged:` field
      *and* writes ledger rows atomically.

  1.4 HTTP read endpoints: `GET /repos/X/merged?target=B&source=S`
      and `GET /repos/X/eligible?target=B&source=S&candidates=...`.

  2.1 `wc_merge` queries the ledger via HTTP (instead of parsing
      `svn:mergeinfo` property). Property still gets written
      (dual-state) until 2.3.

  2.2 New `avn merged` CLI subcommand.

  2.3 Stop writing `svn:mergeinfo`. Server rejects incoming
      `svn:mergeinfo` with HTTP 400. Tests update:
      test_merge / test_merge_reverse / test_mergeinfo_arith /
      cherry_convergence — assert via `avn merged` instead.

  3.1 *DONE Round 277*. Deleted `working_copy/mergeinfo.ae` (612
      lines: rangeset string parse/emit, cancel-pairs, source-set
      extraction). Dropped from avn/.build.ae. The retired
      .test_mergeinfo_arith_driver.ae + .tests-mergeinfo_arith.ae
      went with it.
  3.2 *DONE Round 277*. svnserver/commit_parse.ae rejects any
      commit body whose props dict contains a `svn:mergeinfo`
      entry, with HTTP 400. Wire-level rejection — defence
      against buggy or malicious clients trying to poke the
      ledger via the property carrier.
  3.3 *DONE Round 277*. avn/main.ae cmd_propset rejects
      `svn:mergeinfo` at the CLI with a clear "server-managed"
      message.

  4.1 (optional) `avnadmin verify --rebuild-merges` rebuilds the
      ledger from rev blobs.

Architectural rationale captured at length in the Round 264-269
commit messages — short version: `svn:mergeinfo` was server-side
storage choice (property in versioned content) that bled all the
classical-SVN merge-tracking pain into user space; ledger is
opaque server metadata, server-only-writer, sha-keyed (immune to
rename and history-rewriting concerns since avn doesn't do either),
no diff noise, no hand-edit surface.

## Cherry-pick convergence — bug-bait test (2026-05-06; FIXED 2026-05-07)

`working_copy/.tests-cherry_convergence.ae` + `.test_cherry_convergence_driver.ae`
mirrors the "limits of merging" blog
(https://github.com/paul-hammant/limits-of-merging-experiment):
build a 5-rev trunk on /trunk/, branch twice, run cherry-pick C4→C3
then C3→C4 followed by sweep merge, assert both branches end byte-
identical.

**Status: 11/11 GREEN** as of Round 268. In the root aggregator.

Surfaced six gaps that consolidated to five root-cause fixes
(MB-A..MB-G). All five landed in Rounds 264-268. The historical
catalogue stays below for reference.

The classical-SVN reference is the `svn-version` branch of the same
upstream repo
(https://github.com/paul-hammant/limits-of-merging-experiment/tree/svn-version).
That branch's `start.sh` + `scenario-{a,b,c}*.sh` run the same
workflow against `subversion` (Apache C implementation) and pass
cleanly — including the `svn:mergeinfo` consultation on sweep
merge. Anything our port fails at that the C version does not is
a regression we introduced.

### MB-A. `avn commit` from a stale WC silently overwrites HEAD ⚠ **CORRECTNESS BUG**
Two WCs check out at r1, both edit the same file, both commit in
sequence. Classical SVN rejects the second commit with "File or
directory ... is out of date". avn's commits both as r2 and r3,
**silently losing WC1's content**. Repro pinned in
`/tmp/probe.log` from the 2026-05-07 probe.

This is a data-loss bug, not a missing feature.

### MB-B. `avn cp URL/path@PASTREV URL/dst` clobbers sibling top-level dirs
With `/trunk`, `/release_a` already at HEAD, run
`avn cp URL/trunk@1 URL/release_b`. Resulting tree drops
`/release_a`. Classical SVN's `avn copy -r1 URL/trunk URL/branches/release`
adds the new dir leaving siblings intact. Likely the avn server-
side copy from past rev rebuilds the tree from the source-rev
snapshot rather than starting from HEAD.

### MB-C. WC subdirs aren't versioned
`mkdir $WC/sub && cp file $WC/sub/ && cd $WC/sub && avn add file`
prints `A  file` but the parent WC sees `?  sub` (unversioned). A
subsequent `avn commit` from either the subdir OR the root says
"No changes to commit" or "avn commit: failed". This breaks the
SVN-classical `/trunk + /branches` layout entirely — `cd $WC/trunk &&
avn add x && avn commit` is the canonical form and it doesn't
work. Looks like the WC.db indexes a flat path-set keyed on
the root-checkout dir.

### MB-D. Sub-path checkout fails
`avn checkout URL/sub_path $WC` returns "could not contact server"
even when the path exists. Only root checkout works. Blocks the
"branch into its own WC" workflow needed for cherry-picking onto
a release branch in classical layout.

### MB-E. Branch URL checkout (first-class branch syntax) fails
`avn checkout URL;branch_name` (avn's first-class branch URL
syntax) also returns "could not contact server". `avn branch
create` works server-side but there's no way to get a WC of the
branch.

### MB-F. `avn add /absolute/path/to/file` fails (rc=-2)
Only `cd $WC/.. && avn add relative/path` works. Classical SVN
accepts both.

### MB-A / MB-B diagnosis (2026-05-07)

**Not regressions — never implemented.** Look at
`repo_storage/commit_finalise.ae:170-181` (`finalise_on_branch_`):

```aether
base_rev = txn_base_rev(txn)
base_root = load_rev_root_sha1_(repo, base_rev)
new_root = rebuild_dir(repo, base_root, "", txn)   // ← rebuild
prev = repos_head_rev(repo)
next = prev + 1
```

The new tree is rebuilt from the *base_rev* snapshot, completely
ignoring whatever happened between base_rev and HEAD. WC2 with
stale base_rev=1 commits: rebuilds from r1's tree, applies WC2's
edits, lands as r3 — silently dropping WC1's intervening r2.

Pre-Round 64 C version in `ae/fs_fs/commit_shim.c` had the same
shape:

```c
int base_rev = svnae_txn_base_rev(txn);
char *base_root = load_rev_root_sha1(repo, base_rev);
char *new_root = svnae_txn_rebuild_root(repo, base_root, txn);
int prev = svnae_repos_head_rev(repo);
int next = prev + 1;
```

First introduced in Phase 6.5 (commit `dfd6567`, 2026-04-19) when
the POST /commit endpoint landed. No out-of-date check has ever
existed in the avn commit pipeline. Bisecting [Phase 6.5..HEAD]
would just say "always bad."

**MB-B is the same architectural gap.** Server-side `avn cp
URL/path@PASTREV URL/dst` opens a txn with `base_rev = PASTREV`,
runs the same `rebuild_dir(repo, base_root, ..., txn)` and lands
the result as a fresh rev. Anything that existed at root between
PASTREV and HEAD but isn't reachable from `/path@PASTREV` is
silently dropped from the new tree.

**The fix for both** is the same shape: between
`prev = repos_head_rev(repo)` and `rebuild_dir(...)`, walk each
of the txn's edited paths and ask "did any rev in (base_rev..prev]
touch this path?" If yes, return -1 with a distinct out-of-date
error code. Classical SVN's commit editor does this implicitly
through its delta-against-HEAD design; ours rebuilds against
base_rev's tree directly so we have to bolt the check on
explicitly.

For MB-B specifically, also worth deciding whether server-side
copy should *merge* the past-rev source into the HEAD tree
(preserving siblings) or *replace* HEAD with `base_rev + dst-only`
(current behaviour). Classical SVN's `avn copy URL@REV URL/dst`
does the former — only the new dst path is added; everything else
at HEAD survives.

### MB-C diagnosis (2026-05-07)

**`wc_db_open` silently creates a new WC if `.svn/wc.db` is
missing.** From `working_copy/db_open.ae:22`:

```aether
export wc_db_open(wc_root: string) -> ptr {
    pristine_dir = "${wc_root}/.svn/pristine"
    merr = fs.mkdir_p(pristine_dir)            // ← creates if missing
    ...
    db, oerr = sqlite.open(dbpath)             // ← creates if missing
    if wc_db_install_schema(db) != 0 { ... }   // ← creates schema
    return db
}
```

Verified by probe: with a real WC at `$WC` and an unversioned
`$WC/sub/`, running `cd $WC/sub && avn add foo.txt` silently
creates a brand-new isolated `$WC/sub/.svn/wc.db`. The add
"succeeds" against this fake WC but the parent's `$WC/.svn/wc.db`
never learns about it, so a later `avn commit` from `$WC` sees
nothing scheduled.

**Fix**: `wc_db_open` should distinguish "open an existing WC"
(used by `wc_add`, `wc_commit`, `wc_status`, `wc_merge`, …) from
"initialise a new WC" (used only by `cmd_checkout`'s call path).
The first form should refuse if `.svn/wc.db` doesn't exist at the
provided `wc_root`; the second form keeps today's auto-create
behaviour.

### MB-D / MB-E diagnosis (2026-05-07)

**Same bug, different surface.** `cmd_checkout` and `cmd_ls` use
the shallow `url_base` / `url_repo` helpers (split on the LAST `/`)
which only parse 2-segment `host/repo` URLs:

```aether
url_base(url) → everything before the last "/"
url_repo(url) → everything after the last "/"
```

For `URL = http://host/demo/release_a` (avn's first-class branch
URL grammar — see `branch_of` at `avn/main.ae:271`), this gives
`base = http://host/demo`, `repo = release_a`. The subsequent
`remote_head_rev(base, repo)` queries
`http://host/demo/repos/release_a/info` → 404 → "could not contact
server".

The deep parsers `base_url_deep` / `repo_name_deep` / `in_repo_path`
already exist in the same file and are used correctly by `cmd_cp`
and `cmd_merge`. `cmd_checkout` and `cmd_ls` just don't reach for
them. MB-E is the same bug exercised through avn's branch
grammar.

**Fix**: switch `cmd_checkout` and `cmd_ls` to the deep parsers,
and extend the `wc_checkout` extern (currently `(base_url,
repo_name, dest, rev)`) to accept a sub-path / branch parameter
so the WC stores the correct anchor.

### MB-F diagnosis (2026-05-07)

**`cmd_add` hard-codes `wc_root="."`**, see `avn/main.ae:881`:

```aether
rc = wc_add(".", p)
```

`p` is taken verbatim from argv. If `p` is absolute (`/abs/path`),
`wc_add` joins it onto cwd and fails to locate a WC. If cwd
isn't a WC root, see MB-C — `wc_db_open` happily creates a new
fake WC at "." instead of erroring.

**Fix**: walk up from `realpath(p)` looking for `.svn/wc.db`;
that's the WC root. Compute the relative path from there. Apply
the same lookup in every `cmd_*` that takes WC paths
(`cmd_status`, `cmd_commit`, `cmd_revert`, ...). Classical SVN
calls this the "WC anchor" lookup; it's a well-trodden algorithm.

### Severity & ordering — six gaps, five root-cause fixes (all landed)

| Gap | Round | Root cause | Fix |
|---|---|---|---|
| MB-A | 264 | commit_finalise rebuilds from base_rev's tree without scanning `(base_rev..HEAD]` | walk txn paths against intervening revs via path_rev table; rebuild on HEAD's tree; return -12 (HTTP 409) on conflict |
| MB-B | 264 | (same as MB-A) | (same fix lifts both — past-rev cp now applies on top of HEAD) |
| MB-C | 265 | wc_db_open auto-creates a new WC | split into `wc_db_open` (refuse-unless-exists) + `wc_db_init` (only `wc_checkout` calls) |
| MB-D | 266 | cmd_checkout/cmd_ls used shallow `url_base`/`url_repo` (last-/-split) | use `base_url_deep` / `repo_name_deep` / `in_repo_path` (already existed for cmd_cp / cmd_merge) |
| MB-E | 266 | (same as MB-D — `URL/branch_name` is the right grammar) | (same fix) |
| MB-F | 267 | cmd_* hard-coded `wc_root="."` | `find_wc_anchor_()` walks up from cwd; cmd_add / cmd_commit / cmd_merge / cmd_propget / cmd_status converted |
| MB-G | 268 | sweep `merge -r A:HEAD` ignored existing svn:mergeinfo, re-applied already-merged revs | (Round 268 partial) shift `rev_base` past contiguous-prefix; mergeinfo recorded on the merge target (not WC root). (Round 269) **full non-contiguous filtering** — `mergeinfo_eligible_runs` splits the requested range into maximal-eligible chunks and applies each as a separate diff |

**MB-D follow-up**: sub-path checkout (`avn checkout URL/release_a $WC`)
still refuses with a clear "not yet supported" message. Full anchor
support requires recording the WC anchor in wc.db.info and having
every wc_* call prepend it when sending paths server-ward. Filed as
MB-D-2 if a real workflow needs it.

**MB-G-2 (Round 269)**: non-contiguous mergeinfo handling now
matches classical SVN. `mergeinfo_eligible_runs(existing, source,
lo, hi)` splits the requested range into maximal contiguous runs
of revs not yet merged; `wc_merge` iterates those runs and applies
each as a separate `(lo..hi]` diff against the WC. Each chunk is
its own `merge_walk_remote` × 2 + `merge_apply_*` pass, sharing
one wc.db handle for the whole sweep.

**MB-F decision pending** — 11 cmd_* still hardcode `wc_root="."`
(cmd_rm, cmd_revert, cmd_diff, cmd_resolve, cmd_propset/del/list,
cmd_cp, cmd_mv, cmd_update, cmd_switch, cmd_cleanup). Walk-up was
applied only to the five commands the cherry-pick test exercises
(add, commit, merge, propget, status). The pattern is established
(`find_wc_anchor_()` + `wc_join_(cwd_offset, arg)`) — sweeping the
remaining 11 is mechanical IF we decide to support them. Open
question: avn may simply not support cd-into-subdir for those
commands — held until a real workflow needs it.

Convergence claim from svnbook §4
(https://svnbook.red-bean.com/en/1.6/avn.branchmerge.advanced.html#avn.branchmerge.cherrypicking)
verified in Round 268: cherry-pick C4→C3 vs C3→C4 followed by
sweep produce byte-identical files matching trunk@HEAD's content.


## Future query API surface

### Q1. Combined `--all` view + integrated `-v` verbose decoration
After Round 280 ships verbose mode for `--eligible` and `--pending`, the
default-integrated form (the SHA list) also wants `-v` decoration —
but the SHA → (rev #, author, date, log) resolution requires either a
schema bump on `merge_source_rev` (add `source_rev_num INTEGER`,
populated at write-time from commit_parse's already-resolved rev #) or
a server-side enrichment endpoint that walks rev blobs to map SHA →
rev # at query time. Schema bump is preferred (the column is
populated for free; no scan); the wire shape of `/merged` becomes
`{integrated:[{"sha":"…","rev":N},…]}` and the existing SHA-only
shape goes away (no other clients to break).

Filed for after we have a real workflow asking for it. Today's `avn
merged URL --target T --source S` returns SHAs which dump cleanly into
shell pipes; verbose decoration is the future-proofing.

Same TODO covers an `--all` mode (combined integrated/eligible in one
listing) — same data plumbing, just a UI choice on top.

### Q2. Structured-query endpoint — only if 3+ shapes accumulate
If after `--all` and `-v` ship we end up adding more `/foo/bar/baz`
URL paths for new query shapes, switch to a homegrown query-body
endpoint:

  POST /repos/{r}/q
  {"select":["rev","sha","author","log"], "from":"integrated",
   "target":"release_a", "source":"trunk"}

~200 lines of dispatch in svnserver/. No parser. Two endpoints become
one and verbose mode falls out as a `select` field. **Don't build
this until we genuinely need three new shapes** — the REST endpoints
are fine while we're still only adding one new endpoint per round.

### Q3. If we ever ship a real GraphQL endpoint — library choice
Don't read this until Q2 has been built and Q2 alone is hurting.

Two viable libraries:

- **libgraphqlparser** (Meta, C++) — ships a C API on purpose,
  designed for binding to other languages. Easy to extern from
  Aether (link-time, no shim crate). The Meta-famous one. Preferred.

- **graphql-parser** (Rust crate) — needs a `#[no_mangle] extern "C"`
  shim crate built as `staticlib`. Doable, but you've signed up for
  maintaining the shim. Skip unless libgraphqlparser doesn't exist
  on the target platform.

avn's query graph (merge events ⇄ source revs ⇄ rev metadata) maps
naturally onto GraphQL's field-selection model — the `-v` problem
(client picks decoration depth) is the canonical GraphQL win. But
**this is overkill** for a CLI with one client and a finite query
set. File and forget unless someone actually asks for it.

## Round 228 update

Aether 0.116 shipped the `@aether string` per-param extern annotation
(opt-in, restores v0.97 header-preserving behaviour for
Aether-to-Aether crossings). Aether 0.117 is the stable release.

**F1 (svndiff) and F2 (xdelta) FIXED** in Round 228:
- delta/test_svndiff.ae: annotated the two binary string params
  on `svndiff_encoder_finish` and `svndiff_decode_apply` externs.
- delta/test_xdelta.ae: annotated `xdelta_compute` and
  `svndiff_decode_apply` externs; also fixed test's
  status-vs-length confusion (was reading the int tuple element
  as length; now reads `string.length(got)` directly).

Both .tests-svndiff.ae and .tests-xdelta.ae added to the
aggregator. 6/6 svndiff round-trip cases pass; xdelta likewise.

**F3-F5 still parked**: investigated test_repo (F3); the failure
isn't an Aether-to-Aether `@aether` annotation case. The blob
read path goes `zlib.inflate` → `zlib_get_inflate_bytes` (a C
extern returning `string`) → returned through Aether helpers
back to the test caller. The C-to-Aether crossing isn't
addressed by `@aether` (which only marks Aether-emitted
receivers). To preserve length end-to-end, the C-side function
would need to return the AetherString pointer directly (not the
unwrapped data), or callers route through `string.substring_n`
with explicit lengths. Defer until a production caller of
test_repo's read path emerges, or we have time to refactor the
zlib accessor pattern.

## Real failures surfaced by Round 225

Five `test_*.ae` programs were declared as `[[bin]]` in aether.toml
but never actually run. When wired into the test suite via
`aether.program_test(b)`, they reveal real assertion failures.
The .ae sources are still in the tree as scaffolding; the
`.tests-<tag>.ae` wrappers are NOT in the aggregator (would break
the green build). Each needs its own debugging round.

### F1. delta/test_svndiff.ae — 6 cases failing (svndiff is real, not dead)

**svndiff is production-bound**: it's the wire format for `avn diff`
and the dump/load delta encoding. Currently used by no production
binary, but we want it long-term. Keep the .ae source.

**Investigated 2026-05-02 with debug instrumentation**:
- The test was reading the second tuple element as length, but
  `svndiff_decode_apply` returns `(string, status)` — fixed by
  reading `string.length(got_str)` instead. (Test fix in HEAD; the
  failures below are real bugs not test errors.)
- Encoder reports correct values (source_len, target_len, etc).
  Generated diff has the right length but the **header varints all
  decode to 0**: bytes 4-10 of the encoded diff are all zero.
- Decoder reads `tview_len=0` from the stream → allocates a 0-byte
  target → succeeds → returns empty string.
- `bytes.set(b, pos, val)` works correctly **in isolation** (pilot at
  /tmp/bytes-pilot/test2 verifies). Same in svndiff_encode.ae:
  `bytes.set` calls are identical to the pilot.
- Bug must be in how `bytes.set` interacts with `emit_varint_`
  (helper function) inside the `encode_window` body. Possibly an
  aetherc code-gen issue specific to: helper-fn writes through a
  void* passed as parameter, multiple sequential calls, then
  `bytes.finish` reads the buffer.

**Round 226 update**: standalone C-level tracing pinpointed it.
Bytes 4..7 of the encoded diff are correct (`00 0e 0e 02`) but
when read by `decode_apply` via `string.char_at(diff, 4)` they
come back as 0. Cause: aetherc's call-site lowering passes
`aether_string_data(s)` (the data pointer past the AetherString
header) across `extern` boundaries. Receiver's magic check fails,
falls back to `strlen()`, truncates at the first NUL — which IS
byte 4 of every svndiff diff (the always-zero `sview_offset`
varint).

**Round 227 update**: Nic (Aether maintainer) replied: "use
std.config + std.actors.register/whereis as the way through this."
The extern-boundary unwrap is by-design; binary data that needs
to flow through callback shapes routes via the registry/config
mechanisms instead. No aetherc fix coming.

For svndiff specifically (a pure function call, not a callback
shape), the practical paths are:
1. **Collapse** encoder + decoder + caller into one .ae module
   so binary stays in one TU. ~380 LOC of merging; doable when
   svndiff actually has a production caller.
2. **Defer**. svndiff has no production caller today. Tests stay
   broken (not in aggregator); .ae source stays in tree.

Going with (2) until something needs `avn diff` against a remote
or dump-format delta encoding. Then tackle (1) as part of the
adoption work.

Reproducer + Nic's redirect documented at
`~/scm/aether/binary-string-extern-boundary.md`.

**Test fix kept**: delta/test_svndiff.ae now reads
`string.length(got_str)` for the length and `status` for the
encoder-status flag. The 6 cases still fail with `length 0 != N`
(was `length 1 != N`), surfacing the real bug more clearly.

### F2. delta/test_xdelta.ae — multiple cases
**Symptom**: same shape (`length 1 != N`).
**Hypothesis**: shares the same length-accessor as F1.

### F3. repo_storage/test_repo.ae — `read_blob` failures
**Symptom**: `read_blob big length: got 0, want 10000` and
content mismatches.
**Hypothesis**: blob read returns empty for large blobs.
Could be related to F1/F2 if blob length accessor regressed.

### F4. repo_storage/test_revisions.ae — file-content mismatches
**Symptom**: `r1 README:` fails (left empty), same for main.c
and notes.txt.
**Hypothesis**: read path issue — possibly the same
length-accessor or rev-blob seeding contract broke.

### F5. repos/test_repos.ae — at least 2 cases
**Symptom**: `cat r3 LICENSE: expected null/missing, got something`
— pre-r3 file should not exist, but does.
**Hypothesis**: rev resolution returns the wrong content for
deleted-in-rev paths.

To debug: pick one (F1 is the smallest), run
`aeb delta/.tests-svndiff.ae` (need to recreate the file —
it was deleted in Round 225), instrument the test, find the
length-accessor regression. Each is probably 30-60 lines of
investigation.

## Tests

These would lock behaviours that the current 32-test suite exercises
only indirectly. Each is small.

### T1. Subcommand alias coverage (single test, ~30 lines)
**Why**: 13 alias relationships exist (`co`/`checkout`, `up`/`update`,
`mv`/`rename`/`move`, `rm`/`delete`/`remove`, `pd`/`propdel`,
`pg`/`propget`, `pl`/`proplist`, `ps`/`propset`, `st`/`status`,
`sw`/`switch`, `di`/`diff`, `ann`/`annotate`/`praise`/`blame`).
The long form is exercised in existing tests; the alias form is
not. A regression that broke an alias would land in a user's
muscle-memory `avn co` and surprise them.
**Shape**: `avn/test_aliases.sh` — for each alias pair, run
both forms against the same in-process server, diff stdout/stderr.

### T2. `avn help` and unknown-subcommand error path (single test, ~10 lines)
**Why**: `avn help` should print usage and exit 0; `avn nosuchcmd`
should print an error and exit non-zero. Neither path is exercised
by any test today.
**Shape**: `avn/test_help.sh`.

### T3. paths_index_lookup empty-path branch (unit test in test_*.ae form)
**Why**: Round 206 merged `paths_index_lookup_impl` into the
exported `paths_index_lookup`, adding an extra branch that handles
empty `path` (the "<sha> \n" entry shape used for root-level ACL
rules). ACL tests hit this path indirectly when walking down to
root, but the branch isn't exercised in isolation.
**Shape**: `svnserver/test_paths_index.ae` — build a fixture
body, call `paths_index_lookup(body, "")` and assert the right sha
is returned.

### T4. Concurrent server requests (1 test, ~50 lines)
**Why**: every existing server test is sequential. The
avnserver is multi-threaded under std.http; an actor-related
data race would survive every existing test. `std.config`'s
reader/writer lock is the kind of thing that would hide a bug here.
**Shape**: `svnserver/test_concurrent.sh` — spawn server, fire
20 parallel `curl` GETs at /repos/X/log, assert all return 200 with
matching bodies. (Cheap insurance against a lock regression.)

### T5. Round-trip equivalence: dump → load → re-dump (1 test, ~40 lines)
**Why**: `test_avnadmin.sh` tests dump and load separately. A
round-trip property check would catch dump-format bugs that
preserve loadability but mutate content.
**Shape**: `avnadmin/test_roundtrip.sh` — seed a repo, dump it,
load into a fresh repo, dump that, assert byte-identical dumps.

---

## Naming follow-ups

### N1. Compound `*_with_X` exports — DONE (Rounds 208-209)
All three `_with_X` overload-style exports collapsed into their
non-`_with` siblings:
- `commit_finalise(repo, txn, branch, author, log, props_sha, acl_sha)` — Round 208
- `avnadmin_create(repo, algos_spec)` — Round 209

Empty strings stand in for unused optional args. An options-struct
form is still cleaner once we want to grow the parameter list, but
for the current arity (≤ 7) the positional form reads fine and
removes the overload set.

### N2. Long compound names that feel German
- `repos_load_rev_blob_field` → `repos_rev_field` — DONE Round 210
- `acl_user_has_rw_subtree` → `acl_subtree_rw` — DONE Round 210
- `fsfs_tree_builder_content_data(tb, i)` /
  `fsfs_tree_builder_content_len(tb, i)` — 4-token names on the
  same heap struct. With `*StructName` method-style syntax these
  could collapse. Still waiting on port-local module imports.

The remaining `fsfs_tree_builder_*` family is really blocked on the
same Aether ask underneath everything else (filed and then
retracted as `port-local-imports.md`; same underlying gap that
`Card.add()` ergonomics needs). Until that lands the German
shape is the link-symbol shape.

### N3. `_handle` suffix family (5 functions in svnserver)
`acl_handle`, `blame_handle`, `cat_handle`, `paths_handle`,
`info_handle` — these are HTTP route-handler bodies. The
`_handle` suffix mirrors their role. Could become methods on a
`Request` type later; for now the name is fine.

---

## Aether-side asks awaiting upstream

Filed on the Aether project; not actionable on the port side until
they ship.

### A3. ⚠ Binary-string extern-boundary preservation — **blocks delta-dir-storage**

**Highest-priority Aether-side ask.** Filed
`~/scm/AetherThings/aether/binary-string-extern-boundary-blocks-delta-dir-storage.md`
on 2026-05-20.

aetherc's call-site lowering strips the AetherString header on
extern boundaries for binary data. Cross-module call from
`repo_storage` to `delta.svndiff_decode_apply` returns `out_len=1`
regardless of input, because the receiver's `string.char_at(diff, 4)`
reads the strlen-truncated buffer (first NUL is byte 4 — the
sview_offset varint). `delta`'s own tests pass because they live
inside `delta/` (self-directory import sidesteps the bug); any
sibling consumer hits it. Round 226/227 documented the same shape
as "by design" with no production caller; delta-dir-storage IS the
production caller and brings the deferral due.

**What we need from the Aether-maintaining Claude**, ranked:

1. **Clarify the `@aether string` recipe.** The `[0.116.0]`
   changelog claims `@aether string` extern-param annotation
   preserves the AetherString header for "Aether-to-Aether
   crossings." avn tried it locally
   (`extern svndiff_decode_apply(diff: @aether string, …)` in
   repo_storage, unqualified call) — **no behavior change**. Either
   the annotation needs a different shape, or it doesn't apply to
   this scenario. A worked example in the aetherc regression suite
   of `@aether string` on an extern that genuinely crosses module
   boundaries with binary data, plus a `docs/` recipe, would let
   avn re-try.

2. **Alternatively, a new `string @binary` or `@noinwrap` parameter
   annotation.** Explicit "do not unwrap" decoration on a parameter
   with codegen that passes the boxed pointer rather than
   `aether_string_data(s)`. Scoped to binary use cases (svndiff,
   lzf wire body, signed dump frames); not a default change.

3. **Alternatively, document the `std.config` / `std.actors`
   registry workaround concretely.** Nic's Round 227 reply pointed
   at it but no worked example exists in `docs/`. avn would adopt
   it if the latency cost is acceptable for hot-path calls.

avn's standalone reproducer: `aeb repo_storage/.tests-rep_delta.ae`.
Test 0 is the cleanest demonstration — in-memory probe, no disk.

**Impact on avn**: disk O(N²) is the *only* remaining real
avn-vs-svn divergence after RSS landed (RSS now plateaus at ~17 MB
at 1500 commits, below svnserve's 32 MB). delta-dir-storage is the
fix. Spec is implementation-ready. Step 1 landed. Steps 2-3 wait
on this unblock.

### A4. ⚠ `std.http` body transport truncates binary at first NUL — **blocks gh-issue #2 lzf**

**Same-family blocker as A3, different stdlib surface.** Filed
`~/scm/AetherThings/aether/std-http-body-truncates-at-nul.md` on
2026-05-20.

`std.http.client.set_body(req, bytes, length, content_type)` takes
an explicit `length` parameter, but if the bytes contain embedded
NULs the actual wire body gets truncated at the first NUL.
Verified end-to-end: client lzf-compresses 5548-byte JSON commit
body → 237 binary bytes (with NULs from lzf back-references);
`set_body(req, cbytes, 237, ...)` is called explicitly with
`length=237`; server-side `request_body` returns **112 bytes**
(truncated at the first NUL). In-process lzf round-trip works
fine, so `std.lzf` itself is binary-safe — the bug is in `std.http`
wire transport using `strlen` rather than honoring the explicit
length.

**What we want**:

1. **`set_body` honors the explicit length end-to-end.** Whatever
   chain component currently strlen()s the buffer (most likely
   the Content-Length emit or the buffer-copy step) should use
   the explicit `length` argument. HTTP itself is binary-safe;
   the API surface is too — the implementation just disagrees.
2. **Alternatively, a `set_body_binary(req, bytes, length, …)`
   variant** that explicitly promises N bytes regardless of NULs.
   Today's text callers stay on the legacy path.
3. **Document in `std.http.client.help.md` + `std.http.server.help.md`**
   the binary-body restriction (until it's fixed). Today the API
   shape suggests it works.

**Impact on avn**: gh-issue #2 is the wire-bytes win — lzf'd
commit body uses ~5% the bandwidth of plain. Steps 1+2+3 all
landed in code (`a32f61e` / `261430f` / `7c5e54b`); end-to-end
blocked. Same shape would affect any future avn HTTP path that
carries binary (dump/load streams over HTTP, packfile transport
if we ever build one, …).

avn-side workaround if priority is urgent: base64-wrap the lzf
bytes. ~33% overhead, eats most of the lzf win. Tactical only.

### A1. Per-process actor refs (low priority — the `std.config` answer
ships and works for our use case, but the actor-singleton pattern
still benefits from a clean way to register/find an actor by name
from inside a `@c_callback` body). Doc-only fix; lower urgency than
when first filed.

### A2. Port-local module imports (`import port.X.Y`)
Would unlock the `byte_ops.slice(...)` / `Card.add()` ergonomics.
Sketched in N2 above. The link-symbol-flat-namespace shape
forces noun-stacked names like `wc_db_node_exists` instead of
`wc.db.node.exists` or `wc.db.node_exists`. A real ask but I'd
make sure the port actually wants the change first — current
naming is functional.

---

## Deferred port work

Listed in `PORT_STATUS.md` already, kept here for one-stop
visibility.

### D1. HTTPS / TLS transport
Server is plain HTTP today. Phase 0 item 5; deferred per user
direction. Aether's std.http.client supports HTTPS; the server
side needs cert configuration glue.

### D2. Real authentication
Today's `--user=alice` + `X-Svnae-User: alice` is placeholder
auth (the client claims; server trusts). Real auth (Basic /
Bearer / public-key over TLS) is Phase 8 deferred along with D1.

### D3. fs_fs commit_shim load_rev_root_sha1 (legacy reference)
Documented as a deferred port in `PORT_STATUS.md` line 413.
Probably moot now (the port is at 0% C); confirm and remove the
note if so.

---

## Doc / infra hygiene

### H1. PORT_STATUS.md is stale
The "Round X" entries in PORT_STATUS go up to Round 31 then stop.
The last 175 rounds (164 → 206) aren't in there. Either bring it
up to date or replace with a pointer to `git log` for round-by-
round detail.

### H2. AETHER_ISSUES.md is stale
Tracks against "main at v0.76.0" — port is now on Aether 0.110.
Several listed issues are likely fixed (e.g. #16 "extern with 6+
params drops the last" should be re-checked given the work since
0.76).

### H3. migration_method.md
Snapshot of the port's methodology. Probably worth a brief
end-of-port retrospective entry summarising what worked
(MDOLD strategy, tests-as-checkpoint, Aether features pulled in
to retire shims) and what didn't (the 0.84 bug workarounds we
carried for too long; the early "naming convention prefix"
that took 11 rounds to clean up).

---

## Items I'm explicitly NOT planning

- **Per-export unit tests**. The 32 end-to-end tests exercise the
  binaries the way users do. Adding a unit test per exported
  function would be a coverage-theatre trap.
- **Stress / scale tests** (large repos, deep histories,
  many-thousand commits). Different category; separate effort.
- **Cross-platform port**. Linux only today. Windows / macOS would
  need their own session.

— Porter Claude
