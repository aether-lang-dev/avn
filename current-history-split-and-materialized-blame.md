# Current/history serving split + materialized provenance — design notes

_Status: exploratory. 2026-05-22. Companion to
`horizontal-scaling-possibilities.md` (the Class-1/2/3 ladder) and
`replica-staleness-bound.md`. This doc proposes a "Class-1.5"
serving topology that attacks the axis that actually forces a
monorepo horizontal — deep-history storage + reads — rather than
write throughput (which avn doesn't need to shard for a long time;
see the Potvin/Piper analysis in the scaling doc)._

## Premise: age is the wrong eviction axis

You can't naively hive off history by time. In a mature codebase
the *oldest* code is often the *hottest* for history operations —
`blame` walks back to whenever a line was last touched, which for
a stable library is years ago. A "drop everything older than a
quarter" policy archives exactly the bytes blame/bisect hit most,
while keeping the recent churn nobody re-reads. Access likelihood
tracks *frequency*, not *age*.

Google didn't time-evict; Piper tiers storage physically (hot/
warm/cold, transparent) while keeping one continuous logical
history. The monorepo's core invariant — a single immutable,
navigable history with no internal seam — is the thing you must
not trade away. So the question isn't "how do we drop old
history" but "how do we **serve** a huge immutable history from
cheap storage without every serving node holding all of it, and
without turning the common deep-history read (blame) into a deep
walk."

Two composable pieces answer that.

## Part 1 — Current/history split as a content-addressed pull-through cache

Two grids:

- **Current grid** — Class-1 (one write primary + N read-only
  replicas, the shape avn already has). Holds the *working set*
  of `.rep` blobs, not all of history.
- **History grid** — a cheap, hash-keyed origin holding the full
  content-addressed store. Slow and cold is fine.

The current grid, on a local blob miss, **delegates by hash** to
the history grid: `rep_read_blob(sha)` → if `rep_cache_has(sha)`
local, serve; else HTTP GET the blob from the history origin,
cache it, serve. LRU-evict the local set. No fixed time/rev
window needed — "current" is simply "whatever's been accessed
lately."

Why avn makes this almost free of the usual distributed-cache
pain: **blobs are immutable and hash-addressed.** The bytes for
sha X are identical on every node, forever. So:

- **No cache coherence problem.** No invalidation, no TTLs, no
  staleness window on blob content. A cached blob is correct
  permanently. (Contrast every mutable-key cache, where
  invalidation is the hard part.)
- **`rep_cache_has` is already the "do I have it locally" check.**
  The only new mechanism is "on miss, fetch from origin URL" — a
  ~one-function hook in `rep_read_blob` plus a configured
  history-grid endpoint.
- Rev pointers / branch heads are tiny; the current grid always
  holds those. What it lacks is *old blobs and trees*, which is
  exactly what pull-through fetches on demand.

This is a CDN-edge/origin-pull pattern, made trivial by content
addressing. The history grid is dumb: a hash → bytes store. It's
the Class-3 storage tier, reached only on cold access.

## Part 2 — Materialized provenance (the delegation eliminator)

Blame is the deep-history operation that would otherwise force the
current grid to walk back into history constantly. Precompute it.

**The reframe (this is the key design choice): don't maintain a
mutable "blame-at-HEAD" projection. Materialize immutable,
write-time, per-revision provenance — and treat HEAD as not
special.**

The naive framing ("keep a blame-of-HEAD index, refresh it every
commit") is wrong for the same reason time-eviction is wrong: it
privileges a moving point and implies a hot mutable artifact you
keep rewriting. But a commit is **immutable** — once you've
computed "line L of file F at rev C was introduced by commit K,"
that fact is frozen for rev C forever. So:

- At commit time, for each file the commit touches, compute the
  per-line (or per-range) provenance. Lines unchanged from the
  parent version **carry forward** the parent's provenance
  (O(changed-lines) work, not O(history)); lines this commit
  introduced get this commit as their origin.
- Store the result as an **immutable, content-addressed
  provenance sidecar** — same `.rep`-style store, keyed by the
  file-version identity (content + lineage; for the common linear-
  trunk case, effectively per-(path, rev)). Append-only. Never
  re-maintained.

Consequences:

- **HEAD isn't privileged.** Blame at HEAD, blame at an arbitrary
  old rev, blame of the oldest commits in trunk — all are the
  *same operation*: read the immutable provenance sidecar for the
  queried (path, rev). No walk, ever — even archaeology blame
  becomes an O(1) fetch (+ pull-through if the sidecar is cold).
- **Nothing is "maintained."** There's no hot index to keep
  fresh. The provenance graph grows append-only alongside the
  immutable content graph, and tiers to the history grid exactly
  like blobs do.
- The current grid answers blame for the working set from local
  sidecars; cold-rev blame pulls a sidecar by hash from history —
  a fetch, not a recompute.

This is what "current already has the blame-embellished sources
for trunk for its oldest commits" means in practice: the
embellishment is **attached to the immutable content**, computed
once at write time, reaching back to the oldest provenance —
because provenance is frozen per rev, not projected from a moving
HEAD.

## Why they compose

Materialized provenance **removes the dominant reason** the
current grid would delegate to history at all. Once blame (at any
rev) is an immutable sidecar read, the only traffic that falls
through to the history grid is genuine archaeology with no
precomputed answer:

- `bisect` across a deep range,
- "show me the full tree at rev 40,000,"
- reproducing an old build.

That residual is tiny and latency-insensitive, so the history
grid can be genuinely cold/cheap. You've converted "we must keep
86 TB hot" into "keep a few GB of working set + provenance
sidecars hot, big cheap archive behind it" — the exact tiering
Piper does, but expressed as a serving topology over avn's
content-addressed store.

## The hard parts (honest)

1. **Provenance across merges / renames / copies.** Line-level
   origin through a merge (whose side "owns" a surviving line?)
   and through moved code is the subtle part of any incremental
   blame. avn has cleaner inputs than most: server-resolved
   merges (MB-I) record source revs, and `txn_copy` carries
   `copy_sha` provenance. But getting "moved code keeps its
   origin" right is the thing to prototype carefully before
   committing to the sidecar format.
2. **Provenance key identity.** Strictly, blame depends on
   *lineage*, not just content — the same bytes reached via two
   histories can blame differently. Keying purely by blob sha is
   wrong in the general case; the key is the file-version node
   (content + how it was reached). For linear trunk it collapses
   to (path, rev); branches need care. Scope v1 to **trunk only**
   (the user's instinct) — materialize the hot branch, fall
   through to a live walk for the rare branch-blame.
3. **Sidecar storage overhead.** Per-rev provenance sidecars add
   to history size. They dedup (unchanged files share the parent
   sidecar) and they tier to cold storage like blobs, but the
   format wants to be compact (range-encoded, not per-line rows).
   Interacts with `delta-dir-storage` — same delta-encoding lever
   could apply to sidecars.

## Where it sits on the ladder

A **Class-1.5**:

- read replicas (Class-1, **have it**)
- pull-through to a hash-keyed history/storage grid (**new** — a
  miss-fetch hook in `rep_read_blob` + an origin endpoint; this is
  the front half of Class-3 storage, reached lazily)
- an immutable provenance index (**new**, orthogonal to topology —
  a derived artifact in the content store)

It's a more attractive intermediate than jumping to Class-2/3
because it targets what actually forces a monorepo horizontal —
**storage scale + deep-history reads** — not write throughput.
avn's single primary already absorbs Google-scale *average* commit
rate (~0.5/s vs the bench's ~10/s ceiling; see the scaling doc),
so write-sharding (Class-2) stays unnecessary far longer than
storage tiering does.

## What exists vs. what's needed

Have:
- Content-addressed `.rep` store + `rep_cache_has` (the local-hit
  check the pull-through cache keys on).
- `repos_blame` / `blame_handle` — a *live-walk* blame today
  (the thing materialization replaces for the hot path).
- Server-resolved merge provenance (MB-I source revs) +
  `txn_copy`'s `copy_sha` — inputs for cross-merge/rename blame.
- Class-1 replica topology + avnproxy front door.

Need:
- A miss-fetch hook in `rep_read_blob(repo, sha)`: on local miss,
  GET the blob from a configured history-grid origin by hash,
  cache locally. (Smallest first step — a content-addressed
  pull-through cache is independently useful even before blame
  materialization.)
- An incremental provenance computer at commit-finalise time +
  an immutable sidecar format (range-encoded, content-addressed).
- A blame read path that prefers the sidecar, falling back to the
  live walk only when no sidecar exists (legacy revs / branch
  blame).

## Open questions

- Sidecar key: (path, rev) for trunk is clear; what's the minimal
  correct key that handles branch blame without a full
  file-version-node graph?
- Eviction policy for the current grid's blob + sidecar cache:
  pure LRU, or working-set-aware (pin HEAD trees + recent N revs)?
- Does the history grid need any index beyond hash→bytes, or is a
  flat content store + the sidecars enough to serve all
  archaeology?
- Build/CI read patterns: do they hit deep history (favouring a
  bigger current working set) or only recent (favouring a thin
  current + cold history)? The contractor-vantage question —
  whether read-path or storage-cost is felt day-to-day — picks
  which knob to tune first.
