# Horizontal scaling possibilities for avn — design notes

_Status: exploratory. 2026-05-20. Pair-read with `git_storage.md`
(storage sharding) and `sidecar-possibilities.md` (auxiliary
services). This doc is about scaling **request-serving and the
write path** across machines, not just storage._

## The Perforce → Piper analog

Google ran on Perforce for years — one monolithic vertically-scaled
server. The flip to **Piper** (their in-house source-control system)
in the late 2000s was driven by Perforce's vertical-scale ceiling:
even on the biggest server they could buy, the single Perforce
process couldn't keep up with the commit rate of 25k+ engineers and
multi-GB-per-day write traffic.

Piper's answer was **horizontal** — many small servers, sharded
storage, a consistent-but-distributed control plane. The model
relevant to us:

- **Write throughput** — many simultaneous commits across the
  monorepo, no single bottleneck. Pre-Piper, every commit went
  through one Perforce process.
- **Read scaling** — read traffic dominated. Spread it across
  read-replicas keyed by content hash so they don't need
  cross-shard consistency for reads.
- **Spatial locality** — engineers in dc/EU/SF read from replicas
  in their region; central writes get pushed out.

Avn is nowhere near that scale today. But the architecture decisions
we make now (or don't make) shape whether we *could* go that way
later without a rewrite. This doc is the exploration.

## Current avn shape (vertical only)

- One `avnserver` process per repo, one repo per dir.
- Worker-thread pool serves HTTP concurrently; per-branch commits
  serialise via `finalise_on_branch_`.
- Storage: local filesystem (`.rep` files + `rep-cache.db` +
  `merges.db`).
- No federation. No replication. No multi-write.

Bench-verified: 5000 commits at ~10/s mean throughput, RSS plateau
~17 MB post the Aether tuple-destructure fix. Disk O(N²), pending
`delta-dir-storage-round.md`.

The cardinal vertical limits, once we hit them:

1. **Single-host commit throughput.** With per-branch serialisation,
   the max write rate on one branch = 1/(commit latency). Today
   ~10/s. Cross-branch commits parallelise across worker threads,
   so total write rate scales with branch count up to the worker
   pool's contention limit.
2. **Read fanout.** A read-heavy workload (CI farms, code search,
   blame walkers) bottlenecks on disk IOPS and HTTP-worker count.
3. **Single point of failure.** The avnserver process dies → service
   is down. No standby.

## Three classes of horizontal move, ordered by lift

### Class 1 — Read replicas (lowest lift, highest near-term win)

Add **read-only replicas** that share storage with the write
primary. Reads (`avn log`, `avn cat`, `avn blame`, `avn list`)
route to replicas; writes still hit the primary.

How:
- The `.rep` files are immutable once written. A replica can
  `inotify(7)` on the repo dir (or just periodically poll) and
  serve reads from the same files as the primary.
- `rep-cache.db` and `merges.db` are SQLite — open them with
  `journal_mode=WAL` and replicas read the WAL alongside the
  primary's writes. SQLite has well-trodden read-replica patterns.
- Replicas are stateless beyond their open file handles; spin up
  / tear down trivially.
- Use `std.http.proxy` to front the whole cluster — write methods
  (`POST /commit`, `POST /copy`, `POST /branch_create`) route to
  the primary; idempotent reads (`GET /log`, `/cat`, `/blame`)
  load-balance across replicas.

Consistency model: reads are **slightly stale** by the inotify /
poll lag. Acceptable for `avn log` / `avn blame`; not acceptable
for `avn info` returning the head rev to a client about to commit
(would race). The compromise: `GET /info` always hits the primary,
everything else hits replicas.

Effort: low. Mostly an `std.http.proxy.upstream_pool_new` config
in a sidecar, plus a `--read-only` flag on avnserver. No storage
change. No protocol change.

### Class 2 — Branch-shard cluster (medium lift)

When a single primary can't keep up with write traffic, **shard
branches across multiple write primaries**. Each branch has one
authoritative primary; cross-branch operations (merge, copy)
coordinate between two primaries.

How:
- Front-door `std.http.proxy` reads the branch from the request
  URL or body, consults a branch → primary map, routes.
- Per-primary storage stays local (no shared filesystem).
- Cross-branch merge: the merging primary fetches source-branch
  blobs from the source primary via avn's own HTTP API (`GET
  /cat`, `GET /paths`), recomputes locally, commits. Idempotent
  on retry. Same blob hashes everywhere so dedup still works
  across primaries — bonus.
- The branch → primary map lives in a coordination layer:
  - Small scale: an etcd-style KV (Aether doesn't have an etcd
    client today; could add one or use the simpler approach…)
  - Smaller scale: a config file on a shared NFS mount; primaries
    re-read on SIGHUP.
- New branch creation = pick a primary (round-robin or
  weighted), update the map atomically.
- Branch deletion = drain → flush → remove from map.

Failure modes: if a primary dies, its branches are unwritable
until either (a) a hot-standby promotes (needs replication of
local storage, which we don't have), or (b) the branches re-shard
to another primary (loses any in-flight commit). Class 2 alone
doesn't solve high-availability.

Effort: moderate. Adds the coordination layer; the avn protocol
itself doesn't change.

### Class 3 — Content-shard cluster + write-coordinator (heaviest lift, true Piper-shape)

Beyond branch-level sharding, **shard the storage itself by
content hash** (cf. `git_storage.md` §4.1). A commit touches
multiple shards (commit object, tree object, each touched blob);
a coordinator process accepts the commit, decomposes it into
per-shard writes, and uses a two-phase-commit-style protocol to
make the new revision atomic.

Components:
- **Coordinator nodes** — accept client commits, validate ACLs,
  decompose into shard writes, run 2PC.
- **Storage shards** — content-addressed key/value, one per
  hash-prefix partition. Blob writes are idempotent (write same
  content again → no-op via `rep_cache_has`).
- **Meta shard** — branch heads, ACLs, merge ledger. Smaller,
  hot, gets its own replication.
- **Quorum / consensus** — for the meta shard, since branch-head
  updates need strict ordering. Raft or Paxos. Aether stdlib
  doesn't ship one today; would need to add `std.consensus` or
  pull in an external library.

Read path: client → nearest coordinator → reads metadata locally
→ fetches blobs from the right shards (parallel). The cost is
per-blob latency × shard count for a large read; for `avn cat`
of a single file, one shard hop.

Effort: large. This is "build Piper-shape" — months. Worth
specifying only if (a) the workload reasonably forecast goes
beyond class 2's branch-sharding ceiling, or (b) high-availability
becomes a hard requirement.

## Spatial topology — replicas across regions

Cross-DC reads / writes are the next axis. The relevant patterns:

- **Single-master + global read replicas** — writes funnel to one
  region; reads from anywhere. Class 1 generalised. Read latency
  good, write latency bad for non-primary-region clients.
- **Multi-master with conflict resolution** — every region accepts
  writes, asynchronously reconciles. Avn's serialise-per-branch
  semantics make this *hard* — multi-region same-branch commit is
  a strict ordering violation. Workable only if branches partition
  by region (e.g. `eu/main` is only writable from the EU primary).
- **Region-as-shard (Class 2 generalisation)** — each region is a
  write primary for "its" branches. Cross-region operations are
  cross-shard merges. Same machinery as the single-DC Class 2,
  just with WAN-latency cost factored in.

For avn's likely audience (one-DC SVN-shaped use), regional
replication is over-engineering. Worth mentioning so the
single-DC simplifications we lock in don't preclude it later.

## When to flip — workload signals

We should be paying attention if any of these start showing up in
the bench:

| Signal | Implies | Class to apply |
|---|---|---|
| 1 primary at ~80% CPU under steady commit load | write throughput ceiling near | Class 2 |
| `GET /log` p99 latency creeping past ~1 s on multi-thousand-commit history | read-side disk-bound | Class 1 |
| Single-host unavailability becomes a real operational complaint | HA gap | Class 1 (sync replicas) or Class 3 (Raft) |
| Total repo size approaching ~50 GB on disk | per-shard gc/repack overhead starts to bite | `git_storage.md` §4 sharding (still 1-DC) |
| Sustained > 50 commits/s | single-primary serialisation saturated | Class 2 + reconsider per-branch lock granularity |
| > 100 GB → 1 TB | single-host storage exhausted | Class 3 + storage sharding |

Today we're at none of these. The doc exists so the design lens
is set if any of them surface.

## Aether-side opportunities

Two stdlib pieces lower the cost of these moves:

- **`std.http.proxy`** — already ships the upstream pool, weighted
  load-balancing, drain/undrain, rate limit, cookie sessions. The
  front door for Class 1 / Class 2 is built. We'd add an avn-aware
  routing rule on top — read /info → primary; everything else →
  whatever.
- **`std.actors`** (Aether actor model) — Piper-shape coordinator
  ↔ shard messaging is the textbook actor-model use case. Each
  shard = actor; coordinator multicasts a 2PC prepare/commit to
  the touched actors. The h2-server side already underpins the
  http stack, so actor messages can be carried as h2 streams if we
  want low-latency intra-cluster RPC.

A `std.consensus` (Raft) library would be the one missing piece.
Worth filing against aether-lang-org if Class 3 is ever on the
roadmap.

## Class-1 implementation plan (concrete baby commits)

Plan-review pass 2026-05-21 — moves the recommendation from "file
and remember" toward "the Class-1 primitive is wired". The smallest
useful unit shipped today; the rest is queued in baby-commit
shape so a future workload signal triggers immediate action.

### Step 1 — `--read-only` flag on avnserver ✅ LANDED

The minimum-viable scale-out primitive. A replica process is just
"another avnserver with this flag set, pointed at the same on-disk
repo". Implementation (commit at end of this section):

- `read_only(opts, 1)` setter in `avnserver/module.ae`'s opts
  pipeline, mirroring the `no_compress` shape.
- `--read-only` argv flag in `avnserver/main.ae`, sets
  `AVN_READ_ONLY=1` in env before serving.
- `svnserver_dispatch` early-gates POST / PUT / DELETE: if env says
  read-only, respond with HTTP 405 + `Allow: GET, HEAD` + message
  body `"server is read-only (--read-only); route writes to the
  write primary"`.
- GET / HEAD pass through unchanged. Every existing read endpoint
  (`/info`, `/rev/N/info`, `/rev/N/cat/...`, `/rev/N/list/...`,
  `/log`, `/path/...` GET, `/merged/...`, `/merge_runs/...`,
  `/branches/...` GET, etc.) works on a `--read-only` replica.

Test coverage: `avnserver/.tests-read_only.ae` —
`test_read_only_driver.ae` — 7/7. Asserts both the pass-paths
(GET /info → 200, GET /rev/3/cat/README → 200) and the reject-
paths (POST /commit → 405 with "read-only" body, PUT and DELETE
on /path/... → 405, Allow header carries GET).

### Step 2 — shared-storage WAL probe ✅ LANDED

Multiple avnserver processes pointed at the **same** repo dir on
local disk. Default SQLite journal mode is "delete" — only one
writer can be attached at a time. A replica process trying to
open the same DB while the primary holds an exclusive lock fails
or blocks.

Switched both `rep-cache.db` (admin_db_init_schema) and
`merges.db` (ledger_open_) to **WAL mode** at schema-init time:

```sql
PRAGMA journal_mode = WAL;
```

WAL persists in the file header — set once at create-time,
subsequent opens auto-use. Idempotent, so legacy repos that
re-run schema-init pick it up automatically. `.rep` blob files
are already write-once + immutable; no synchronization needed
for replica reads.

**Test coverage**: `avnserver/.tests-replica.ae` —
`test_replica_driver.ae` — 7/7. Spins TWO avnserver processes
against the SAME fixture repo (primary + `--read-only` replica)
and asserts:

  - Primary's commit lands cleanly.
  - Primary's `GET /info` reports the new HEAD.
  - Replica's `GET /info` reports the SAME HEAD (WAL-attach works
    — replica reads through the lock the primary holds during
    rep_write_blob + rev_pointer_write).
  - Replica's `GET /log` shows the new commit's log message.
  - Replica's `GET /rev/N/cat/<path>` serves the new content.
  - Replica's `POST /commit` still gets 405 (--read-only intact).

This is the proof point that the Class-1 deployment shape works —
shared storage + multiple processes + WAL-mediated concurrent
access. The rest is wire-routing (step 3).

**Migration story**: existing repos with delete-journal
`rep-cache.db` keep working unchanged. To convert, re-run
`admin_db_init_schema` (idempotent) or open once with any
process and issue `PRAGMA journal_mode=WAL;` — persists in the
file header thereafter. Not surfacing this as required today
since no one is running replicas yet.

### Step 3 — `std.http.proxy` front-door ⚠ BLOCKED on upstream

The Class-1 deployment shape wants this front door:

```
                     ┌─────────────────────────┐
client ─────HTTP────▶│ std.http.proxy front │
                     │                         │
                     │  routes:                │
                     │   GET /repos/*/info   ──┼─▶ primary
                     │   GET *               ──┼─▶ {replica-1, replica-2, …}
                     │   * (writes)          ──┼─▶ primary
                     └─────────────────────────┘
                              │  │  │
                              ▼  ▼  ▼
                         primary  replica-1  replica-2
                           writes  --read-only --read-only
                           (one)
```

**Blocker (found 2026-05-22)**: `std.http.proxy.mount` routes by
**path prefix only** — no HTTP-method awareness, no per-request
upstream selector. Every avn endpoint lives under `/repos/`, and
the read/write discriminator is the *method* (GET vs POST/PUT/
DELETE), not the path. So a single `/repos/` mount can't split
reads from writes:

- pool = {primary, replicas} → writes hit a `--read-only` replica
  → 405.
- pool = {primary only} → reads don't fan out → no scaling.

The basic client helpers (`http_get_raw` / `http_post_raw` / …)
could hand-roll a method-aware forwarder, but they don't forward
arbitrary request headers (`X-Svnae-User`, `Svn-Branch`,
`Svn-Based-On`, `Content-Encoding: x-lzf`) — which avn writes
depend on. The reverse-proxy middleware forwards headers
correctly but only routes by prefix. Neither path gives
method-aware routing **and** header preservation.

Filed upstream as
`aether/std-http-proxy-method-aware-routing-needed.md` with three
option shapes; preferred fix is a **per-request upstream-selector
callback** (`mount_with_selector`) so the avn-side selector can
express the full table (method split + `GET .../info` carve-out)
in one host function while header-forwarding stays the
middleware's job.

**Degenerate fallback available today**:
`proxy.mount_simple(server, "/", primary_url, timeout)` — a
single-upstream pass-through to the primary. Correct + header-
preserving, gives a stable front-door endpoint, but no read
fanout. Build it only if someone needs the single entry point
before the selector lands; it delivers none of the Class-1
read-scaling value on its own, so it's not worth a commit yet.

When the selector ships: one ~40-line `avnproxy/main.ae` —
two pools (primary, replica-RR), one selector function
(`method ∈ {POST,PUT,DELETE} or path ends "/info" → primary;
else replica pool`), one `mount_with_selector`. No changes to
avn itself.

### Step 4 — replica-staleness SLA doc (`replica-staleness-bound.md`)

Once steps 2 + 3 land, formalise the read-staleness contract.
The expected SLA:

- **Bound**: any rev N committed to the primary becomes visible
  to a replica's `GET /log` / `/rev/N/info` within
  `T_wal_checkpoint + T_fs_coherency`. On Linux ext4 with
  SQLite WAL default checkpoint cadence (1000 pages) and a local-
  disk replica, that's typically < 10 ms.
- **Ordering**: per-branch strict prefix of the primary's commit
  ordering (replicas never observe a later commit before an
  earlier one). Cross-branch ordering is not guaranteed
  (consistent with the primary's per-branch serialise-only
  contract).
- **What breaks the bound**: NFS / SMB shared storage (file-
  system-coherency loose); cross-DC replication via async copy
  (the bound becomes the copy-lag). Both deferred to Class-2 /
  Class-3.

### Step 5 — workload-signal trigger

Wire `avnserver:metrics` (the existing Prometheus surface in
`std.http`) to surface the four signals from §"When to flip":

| Metric | Signal it fires |
|---|---|
| `avnserver_commit_rate{branch="..."}` | Sustained > 50/s → Class 2 |
| `avnserver_request_latency_p99{route="GET /log"}` | > 1 s → Class 1 reads |
| `avnserver_uptime_seconds` post-crash | unavailability → HA gap |
| `repo_disk_bytes{repo="..."}` | > 50 GB / 100 GB → storage sharding |

A small dashboard JSON + alerting glue. Effort: low. Defer until
either the proxy is in production or a signal actually starts
trending.

## Recommendation

**Class-1 steps 1 + 2 have landed** (`--read-only` flag, SQLite
WAL mode on both DBs; replica-attach verified with 7/7 driver
test). The Class-1 deployment shape is now actually deployable:
one primary, N read replicas behind a proxy. Steps 3–5 (proxy
config example, staleness SLA doc, metrics-driven trigger) stay
queued in baby-commit shape.

None of the workload signals are firing yet, so we don't sprint
to deploy — but the primitive is no longer a paper exercise.
When a workload surfaces (read p99 creeping past 1 s on a busy
mirror; HA pressure; bench commit rate brushing the per-branch
ceiling), the Class-1 → Class-2 → Class-3 ladder is the design
language we already share, and the first two rungs are in code.

**File and remember.** Keep this doc current. The "two-stage
migration" trap (jumping straight from one-host to Piper-shape
without the Class 1 / Class 2 intermediate) is the failure mode
this doc is meant to prevent.

## Open follow-up docs to write

- `consensus-needs.md` — if Class 3 ever looks real, lay out the
  exact synchronous-quorum needs (branch head update, ACL change,
  merge-ledger insert) so we know what shape of consensus library
  to require.
- ~~`replica-staleness-bound.md` — for Class 1, formalise the SLA
  on read staleness.~~ **DONE** — see
  [`replica-staleness-bound.md`](./replica-staleness-bound.md).
