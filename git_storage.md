# Hidden git-backed storage for avnserver — design hypothesis

_Status: exploratory. Not on the roadmap. Write-up to test the shape
before committing to one. 2026-05-20._

## Premise

avnserver's on-disk format is our own design (R/Z blobs + rep-cache.db
+ revision files). Conceptually nothing stops the storage layer from
being **replaced wholesale with a git-backed implementation** —
clients still speak the avn HTTP protocol, the wire is unchanged, but
server-side every blob/tree/commit lives in a real git repository,
hidden from clients.

Why consider this?

- **Decades of optimisation.** git's `.pack` format, delta chains,
  pack-bitmap reachability, and `gc --aggressive` semantics have been
  hardened against vastly larger workloads than avn will ever see in
  testing. Inheriting them costs us only an integration layer.
- **Merkle-tree alignment.** git is also a content-addressed Merkle
  store. The conceptual mapping is one-to-one — see §3 below.
- **Operational tooling.** `git fsck`, `git gc`, `git repack`,
  `git prune`, `git bundle`, `git fast-export` all become available
  to ops without us writing them.
- **Inter-tooling.** Anything that reads git (a web UI, a CI scanner,
  an audit log walker) can read the storage without an avn-side
  adapter, *if we expose it deliberately*.
- **The disk O(N²) problem (delta-dir-storage round) is solved for
  free.** git tree objects are delta-compressed in packs.

## 1. Hidden, not exposed

Critical: **clients still speak avn's HTTP protocol.** They never see
`.git/`, never `git clone`, never `git push`. The avn UX is unchanged.
The git backend is purely a server-side storage choice.

Why hidden:
- avn's wire protocol carries information git doesn't (per-rev ACLs,
  branch ledgers, server-managed `merged:` metadata). Exposing the
  raw git would lose those.
- The semantic contract avn promises (strict per-branch serialisation,
  no rebase, no force-push, ACL-gated reads) is enforced by avnserver
  — not by git. A git client bypassing avnserver could violate the
  contract.
- Tactical reversibility: if the git backend doesn't pan out, the
  HTTP API gives us a clean substitution boundary for the next
  storage choice.

## 2. Wire ↔ git mapping

| avn concept | git equivalent | notes |
|---|---|---|
| file content blob | git blob object | identity = `hash(content)`; trivial |
| directory blob (listing) | git tree object | git's tree already delta-compresses in packs |
| revision blob | git commit object | parent links, author, log message — direct fit |
| branch head | git ref under `refs/avn-branches/<name>` | atomic update via `git update-ref` |
| `merges.db` | git notes under `refs/notes/avn-merges` | (or stays sqlite — see §5) |
| rep-cache.db | replaced by pack-bitmap / git-index | git's own indices fill the same role |
| ACL blob | git blob, referenced from a sidecar ref `refs/avn-acls/<branch>` | not in the commit DAG; avn-server-only |
| primary/secondary hash algos | `core.repositoryFormatVersion` extension; primary = SHA-256 native | git supports SHA-256 since 2.42; avn has no SHA-1 |

The Merkle structure is identical: file → tree → commit, each
identified by its own content hash. avn's `verify` walks the same
shape git's `fsck` already exercises.

## 3. Hash-algorithm alignment

avn currently writes a primary hash plus N secondaries (sec-table in
rep-cache.db) — fan-out lookup by any configured algo. git natively
supports SHA-1 and SHA-256, one per repo (not both). Options:

(a) **Pick one per repo** — initialise as a SHA-256 git repo (avn's
primary is always SHA-256 now; it has no SHA-1). Lose the multi-algo
property entirely; avn's secondary-hash compatibility (clients
speaking the old algo) needs a translation table maintained
out-of-band.

(b) **Translation table** — keep a `refs/avn-hash-map/<algo>`
key-value (notes-on-blobs) that maps secondary-hash → primary-hash.
avn's lookup-by-secondary walks this once at startup or per query.
Adds a write per blob; preserves the multi-algo feature.

(c) **Drop the secondaries** — admit the multi-algo support was for
SVN compatibility we no longer need. Simpler, but a one-way door.

(b) is the conservative pick for the design. (c) is the right answer
if avn never ships in an environment where the secondary algo matters.

## 4. Google-scale: 1 TB of repo history → sharding

git's single-repo scaling tops out before 1 TB. The Linux kernel repo
(~5 GB pack, ~1M commits) is the upper edge of where git's daily
operations (`status`, `log`, `blame`) stay snappy. Beyond ~50 GB, even
`git gc` becomes a planned operation, not a cron.

For Google-scale (1 TB), single-pack-file storage fails. Three
plausible sharding axes:

### 4.1 Hash-prefix sharding (loose-object analog)

Partition blobs/trees/commits by the first N nibbles of their content
hash. Shard count = `16^N`; pick N for desired balance (N=2 → 256
shards, N=3 → 4096). Each shard is its own git repo with its own
packs. avnserver maintains a hash-prefix → shard-path map at startup
and routes reads/writes.

**Pros**: uniform distribution from cryptographic-hash entropy; no
hotspots; trivially parallelised reads.

**Cons**: a single commit touches many shards (one for the commit
object, one for the tree, multiple for blobs touched). Cross-shard
writes need coordination; not atomic per shard without extra
machinery.

### 4.2 Branch-shard

Each branch lives in its own git repo. A monorepo with N branches is
N git repos. Branches that share history (most do) duplicate the
shared blobs across shards unless we use git's `alternates` mechanism
(which lets a repo reference objects in a sibling repo's object dir).

**Pros**: maps to avn's per-branch serialisation; one writer per shard;
atomic per-branch commits stay atomic.

**Cons**: cross-branch operations (merge, cherry-pick, copy) traverse
two shards; high-churn branches still grow without bound; the
"branch" cardinality at Google-scale (millions of dev branches) makes
this impractical without a second-level merge.

### 4.3 Time-window sharding

Shard by commit timestamp — recent commits in a hot shard, older
commits in cold storage (S3-class). The hot shard is small (~GB);
cold shards are write-once, read-rarely.

**Pros**: matches access pattern (recent commits read 1000× more than
ancient); cold storage is cheap per-byte; gc/repack runs only on the
hot shard.

**Cons**: cross-shard reads on `log` / `blame` of long-lived files;
moving a commit from hot to cold needs careful pack rewriting;
old-commit lookup latency spikes.

### 4.4 Recommended composition

For 1 TB: **hash-prefix shards (N=2, 256 shards) over time-windowed
storage tiers** (hot = local NVMe, warm = local HDD, cold = object
store). Per-shard gc/repack runs in parallel during quiet hours
(see §6). Branch-shard avoided — its per-branch atomic-commit appeal
is already provided by avnserver's `finalise_on_branch_` lock; we
don't need to repeat the partition at storage.

## 5. The non-blob state — branches, ACLs, merge ledger

git stores everything keyed by content hash. avn has *mutable*
server-only state that doesn't fit:

- **Branch heads** — natural fit as git refs (`refs/avn-branches/<n>`).
  `git update-ref --create-reflog` for the audit trail. The reflog
  becomes the branch history.
- **ACLs** — per-branch ACL blobs, written by `avn acl` calls. A
  sidecar ref `refs/avn-acls/<branch>` pointing at a blob whose
  content is the JSON ACL spec. New ACL = new blob + ref update.
  History via reflog.
- **Merge ledger** (`merges.db`) — has structured queries
  (eligibility, integrated-set), so wedging it into git notes hurts
  query latency. Keep it as sqlite alongside; the git storage
  doesn't need to absorb everything.
- **rep-cache.db** — *deletes itself*. git's own object index +
  pack-bitmap give us O(1) "does this content already exist" via
  `git cat-file -e` or `git rev-parse --verify`.

## 6. On-demand repack / gc — the quiet-hour pattern

Once the format change lands, **storage can be rewritten safely
post-write**, because:
- The avn API contract is content-addressed: `rep_read_blob(sha)`
  returns the bytes for that sha regardless of how they're stored.
- git's `gc` / `repack` rewrite packs without changing object
  identity. Already-issued shas keep working.

This lets avnserver maintain a **two-tier write pattern**:
1. **Hot-path write** — store the new blob as a loose object
   (`.git/objects/ab/cdef…`), O(1), no compression negotiation.
   Worst case for disk amplification but best for commit latency.
2. **Background consolidation** — a sweeper goroutine (or
   per-shard cron) coalesces loose objects into packs during quiet
   periods, applies delta compression, and prunes. Configurable
   threshold ("when loose-object count > 1000, repack").

The "quiet moment" detection can be plumbed via
`std.http.proxy.pool_metrics_text` (request-rate) — when sustained
RPS drops below a threshold for some window, kick the sweeper.

## 7. Compatibility migration

avn → git-backed migration: a one-shot `avnadmin convert-to-git`
that walks every `(sha, R/Z body)` pair in `.rep` files and
`git hash-object -w` each → reconstructs trees/commits from rev
blobs → writes the refs. Read-back equivalence verified via
end-to-end `avn dump` byte-equality before / after.

git-backed → avn: the reverse converter (`avnadmin convert-from-git`)
is symmetric and slightly easier (git's plumbing already does the
walking).

Both should ship together so the choice is truly reversible.

## 8. Open questions

- **Atomicity of multi-blob commits.** avn currently `finalise_on_branch_`
  serialises per-branch; the rep-cache insert + `.rep` write + revs file
  write are not transactionally atomic but are recoverable via fsck.
  With git, `git update-ref` is atomic per ref; multi-blob writes
  before the ref bump can be done in `incoming/` pack staging. Same
  recoverability story.
- **`avn merge` ledger queries via reflog vs sqlite.** Reflog walking
  is O(reflog-depth); sqlite query is O(log N). Keep sqlite.
- **Performance regression risk.** git's `cat-file --batch` for many
  blobs is faster than per-blob system calls; avn's current per-blob
  `fs.read_binary` would need a batch path or a long-lived
  `cat-file --batch` subprocess. The same shape as the script_gateway
  trick: spawn once, dispatch many.
- **Cross-shard atomic commits** (§4) — needs either a two-phase
  commit protocol or a coordinator shard. Worth its own design doc
  if §4.4 sharding is chosen.

## 9. Why this is exploratory, not committed

avn's existing storage works. The disk O(N²) is solvable in-place
via `delta-dir-storage-round.md` without inheriting git's complexity.
Adopting git-backed storage is justified only when:

1. The 1 TB / multi-shard scale becomes a real requirement (not yet).
2. The operational tooling (gc, fsck, web UI) is worth the
   integration cost (depends on deployment).
3. We're willing to maintain the avn-API → git-plumbing translation
   layer permanently.

If none of those, ship `delta-dir-storage-round.md` and keep the
custom format.
