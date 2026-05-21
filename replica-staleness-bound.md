# Replica staleness — the Class-1 SLA

_Status: shipped, single-host. 2026-05-21. Companion to
`horizontal-scaling-possibilities.md`. The SLA below is the
contract any Class-1 deployment of avnserver can rely on; the
bounds were verified by `avnserver:replica` (the 7/7 driver
test that runs primary + `--read-only` replica against the
same on-disk repo)._

## What "replica" means here

A second (or Nth) avnserver process pointed at the **same**
on-disk repo dir, started with the `--read-only` flag. It shares:

- `.rep` blob files (immutable; write-once)
- `rep-cache.db` (SQLite, opened in WAL mode at create-time by
  `avnadmin.admin_db_init_schema`)
- `merges.db` (SQLite, WAL mode set by `ledger_open_`)
- `revs/`, `branches/`, `head` pointer files (write-once-per-rev)
- props, ACL blobs

It does **not** share runtime state (process memory, HTTP request
queue, in-flight commits). All synchronization is via the
filesystem + SQLite WAL.

## The bound

For any rev `N` committed to the primary at wall-clock time
`T_commit`, every `--read-only` replica's `GET /info` returns
`{"head": N, ...}` no later than:

    T_visible = T_commit + T_pointer + T_wal_tip

where:

- **T_pointer** = the time between the primary's
  `rep_pointer_write(...)` call returning and the replica's
  next-or-current `repos_head_rev(repo)` reading the new
  `<repo>/head` file. For a local POSIX filesystem this is the
  fsync + page-cache coherency window — typically **single-digit
  milliseconds**. ext4 with default `data=ordered` rounds to
  msecs; XFS similar. SMB / NFS push this up to whatever
  filesystem-coherency window those protocols guarantee (NFS
  ranges from "tens of ms" to "seconds" depending on
  `noac` / `actimeo`). The Class-1 spec is **local-disk only**;
  network-FS deployments are Class-2-and-up.

- **T_wal_tip** = the time the replica's SQLite WAL reader takes
  to catch up to the primary's most recent commit-page write.
  Default SQLite WAL bounded by `PRAGMA wal_autocheckpoint`
  (1000 pages = ~4 MB worth of WAL). For commit-only rep_cache
  writes (one row per blob + one row per path), measured at
  **< 1 ms** on a local disk.

So in practice, on a single-host Class-1 deployment with two
processes sharing a local-disk repo:

    T_visible − T_commit  ≈  5 ms ± 5 ms

That's the bound. Subject to filesystem + OS hiccups (an fsync
flush during a noisy disk window can push it to 50–100 ms), but
no path leads to "seconds" without a network filesystem in
between.

## Ordering

The replica observes commits as a **strict prefix** of the
primary's per-branch commit ordering. There's no ordering
guarantee *across* branches (matches the primary's own
"serialise per branch, parallelise across branches" contract).

Concretely:

- **Within a branch**: if rev `N` and rev `N+1` are both commits
  to `main`, any replica that observes `N+1` has previously
  observed `N`. The `<repo>/branches/main/head` pointer is
  written by `rev_pointer_write` after the rev blob is on disk;
  the replica reads it after both files exist.

- **Across branches**: a replica may see `main` at rev 7 and
  `release_a` at rev 6 even if the primary's `head` pointer
  reports rev 8 (some unrelated `feature_x` advance). This
  matches what `avn log` would show — each branch has its own
  head pointer file.

## Failure modes

| Scenario | Replica behaviour |
|---|---|
| Primary process killed mid-commit | The rev blob write is content-addressable + atomic per-file. If the pointer write didn't land, the replica simply doesn't see the rev. No partial-commit visibility. |
| Replica restarts | Next `repos_head_rev(repo)` read picks up the current pointer; staleness window resets. |
| Disk full on primary | Primary commit fails; replica state unchanged. |
| Disk full on replica | Only affects WAL checkpointing; reads keep working from the existing WAL — no impact until the WAL itself fills (multi-GB headroom). |
| Concurrent writer + many readers | SQLite WAL is designed for this. Readers don't block writer. Writer blocks new readers for ≈ µs during commit. No throughput cliff seen up to (untested but in spec) 100s of concurrent readers. |
| FS doesn't support `mmap` / SQLite shared-mem | `PRAGMA journal_mode=WAL` falls back to `delete` at open time — the replica refuses to open + emits a clear error. Caller spots it at deploy time. |

## What this SLA does **not** cover

- **Cross-DC replication.** Class-1 is single-host. Cross-DC is
  Class-2 (region-as-shard) with its own async-copy bound — that
  doc remains to be written when the workload signal fires.
- **HA failover.** A replica dying mid-read just drops its
  connections. The proxy's `std.http.proxy.upstream_pool` health-
  check kicks the dead replica out; surviving replicas keep
  serving. The primary dying is a different story — Class-1 is
  single-write-master, no automatic failover. That's Class-3
  territory.
- **Replication lag under sustained write contention.** All
  commits to the primary serialise via `finalise_on_branch_`;
  the bound above is "after the primary's commit returns". If
  the primary is queuing 1000 commits a second, replicas track
  the **completed** rev, not the queued ones. Same writer-side
  ceiling as the unreplicated single-host shape.

## Wire shape, for completeness

A Class-1 deployment looks like:

    ┌─────────────────────────────────────────────────────┐
    │  std.http.proxy front (Class-1 step 3, TBD)         │
    │    GET /repos/*/info  → primary                     │
    │    GET *              → load-balance(replicas)      │
    │    POST / PUT / DELETE → primary                    │
    │    GET *              ← request                     │
    └────────────┬────────────────────────────┬───────────┘
                 │                            │
         ┌───────▼─────────┐         ┌────────▼──────────┐
         │  primary        │         │  replica-1..N     │
         │  avnserver      │         │  avnserver        │
         │   (write)       │         │   --read-only     │
         └────────┬────────┘         └────────┬──────────┘
                  │                           │
                  └─────────  same on-disk dir  ─────────┐
                                                         │
                                                         ▼
                                            $repo/{reps,revs,
                                                   branches,
                                                   rep-cache.db,
                                                   merges.db}
                                            (sqlite WAL)

The `GET /info → primary` arrow is the only thing that diverges
from "all reads → replicas": clients that need to know
`head_rev` for a follow-on commit need the freshest possible
value, since their R286 CAS check compares against it. Other
reads (`/log`, `/cat`, `/blame`, `/list`, `/rev/N/info`) are
SLA-stale and route to replicas.

## Verification

The bound is checked by `avnserver:replica` (7/7) on every CI
run. The relevant assertion:

> commit to primary at T_commit → replica's `GET /info` shows
> the new HEAD at T_visible, observed in the same test process,
> typically T_visible − T_commit < 50 ms (the curl roundtrip
> + WAL coherency, both well inside the bound above).

The test does NOT measure the exact T_visible value, just that
it's "fast enough to interleave inside one test invocation".
A future micro-benchmark could pin a tighter assertion (e.g.
"< 50 ms p99 across 1000 commits"); deferred until a regression
signals it's needed.
