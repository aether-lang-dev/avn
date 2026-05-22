# AvnSync

A filesystem-sync client for [avnserver](../README.md) — Dropbox-shape
rather than Subversion-shape. Pair a local directory with a server
branch, and AvnSync keeps the two in lockstep: every local change can
be pushed; every remote change can be pulled; concurrent non-overlap
edits get auto-merged server-side.

This subtree is **MIT-licensed**, copyright 2026 Paul Hammant —
distinct from the rest of avn (Apache 2.0). See [LICENSE](./LICENSE).

## What it is, what it isn't

AvnSync is **not** a working copy in the classical SVN sense. There's
no `.svn` dir, no per-file mtime / pristine cache, no `svn:ignore`,
no branching ergonomics. The single `.avnsync/state.db` records what
the local tree last looked like; status compares disk-to-DB; push
sends the local-vs-DB delta.

| Use case | Reach for |
|---|---|
| Edit code, branch, merge, blame, three-way diff on conflicts | **avn** (the CLI) |
| Drop files in a folder and have them mirrored to the server | **avnsync** |
| Pair a folder with a branch, walk away, come back to a synced state | **avnsync watch** |
| A daemon that auto-resolves text conflicts via diff3 | **avnsync watch** (relies on the server's MB-I auto-merge) |

The two clients share avnserver and the wire protocol; you can mix
them against the same repo. An avn `commit` and an avnsync `push`
land equivalently on the server.

## Commands

```
avnsync init <url> --branch <name> <local-dir>
                Pair a local directory with a server branch. Fetches
                HEAD into <local-dir>, creates .avnsync/state.db.

avnsync status <local-dir>
                Local-only check — what's drifted since last sync?
                Surfaces files as one of:
                    (blank)  clean
                    M        modified locally
                    C        modified locally AND contains diff3 markers
                             (resolve in place before re-pushing)
                    D        present in state DB, absent on disk
                    ?        present on disk, not in state DB (new)
                No network calls.

avnsync pull <local-dir>
                Fetch server-side changes since last sync. Locally-
                modified files are skipped and flagged as conflicts.

avnsync push <local-dir> --author <name> --log <msg>
                Upload locally-modified files to the server. If
                concurrent edits drifted the server past your
                base_rev, the server attempts auto-merge:
                  - non-overlap text edits → cleanly merged, your
                    local file gets the merged bytes back
                  - overlapping text edits → diff3 conflict markers
                    written to the local file; exit code 5; resolve
                    and re-push
                  - binary content (NUL byte in first 8 KB of any
                    of BASE/OURS/THEIRS) → "binary conflict" surface,
                    local file untouched, exit code 6

avnsync sync <local-dir>
                Convenience: pull then push. Conflicts during pull
                short-circuit before push.

avnsync watch <local-dir> [--interval SEC]
                Daemon mode. Runs `sync` on a loop (default 30s,
                --interval to override). Exponential backoff on
                failure, capped at 5 min, resets on success. Ctrl-C
                to stop.

avnsync help
                This list.
```

## Quickstart

```bash
# One-time pairing
avnsync init http://localhost:8080/demo --branch main ~/my-sync

# Drop a file in
echo "hello" > ~/my-sync/notes.txt

# Push it
avnsync push ~/my-sync --author paul --log "first note"

# Or hands-off: leave a watcher running and forget about it
avnsync watch ~/my-sync --interval 5 &
echo "another" > ~/my-sync/more.txt
# (within 5 seconds, more.txt lands on the server)

# Check what's drifted right now
avnsync status ~/my-sync

# Inspect the state DB by hand if you want
sqlite3 ~/my-sync/.avnsync/state.db "SELECT path, sha, local_hash FROM files"
```

## State DB

`<local-dir>/.avnsync/state.db` is the only state AvnSync keeps.
SQLite, two tables:

```sql
-- per-file tracking
CREATE TABLE files (
  path        TEXT PRIMARY KEY,
  sha         TEXT,        -- content sha at last sync (server-side)
  local_hash  TEXT,        -- sha of bytes on disk at last sync
  is_dir      INTEGER,     -- 1 for directories, 0 for files
  status      TEXT         -- "clean" / "pulled" / "pushed" / ...
);

-- KV for the sync session
CREATE TABLE meta (
  key   TEXT PRIMARY KEY,
  value TEXT
);
-- known meta keys: url, base_url, repo, branch, parent_rev, parent_sha
```

If `state.db` is missing, AvnSync treats the directory as unpaired
and every command fails with "not a sync dir?". If it's corrupted,
the failure surfaces from `sqlite.open`.

## Conflict handling — the MB-I auto-merge surface

A push that drifts past server HEAD on text files goes through the
server's 3-way merge (`srv_text_3way_merge`). Outcomes:

- **Non-overlap edits** — both edits land cleanly. Server response
  carries the merged bytes; AvnSync writes them back to your local
  file before returning success.
- **Overlapping text edits** — diff3 conflict markers
  (`<<<<<<< OURS / ======= / >>>>>>> THEIRS`) get written to your
  local file. Exit code 5. `avnsync status` shows the file as `C`,
  not just `M`. Resolve in place + re-push.
- **Binary content** — the server detects NUL bytes via git's
  first-8-KB heuristic, skips diff3 entirely (running it would
  produce garbage marker bytes interleaved with binary), and
  returns a `binary_conflicts` list. AvnSync surfaces this as
  exit code 6 and **does not modify the local file**. You pull
  the server's version manually (`avnsync pull` into a sidecar
  copy) and reconcile by hand.

This is what makes AvnSync workable for collaborative editing
without surfacing every concurrent-but-non-conflicting edit as a
manual conflict.

## Watch mode

`avnsync watch` is the typical AvnSync invocation. Hybrid
long-poll + polling loop:

1. Run `avnsync sync` (pull + push).
2. On success: long-poll the server's `/await-change?since=R&timeout=N`
   endpoint with `timeout=interval`. The server wakes the client
   within ~250 ms when a new commit lands, OR returns
   `moved=0` at the timeout — either way the next sync fires.
3. On `cmd_sync_` failure: exponential-backoff sleep up to a
   5-minute cap; reset on next success.
4. On long-poll transport error (pre-await-change server,
   network hiccup, SIGTERM): 1-second retry sleep, then loop.
   Never worse than pure polling.

Net effect: a remote commit propagates to a watcher in **under
a second**, not at the configured `--interval`. The interval
becomes a *worst-case* — useful only as a fallback when the
long-poll fails or as a forced re-sync for local edits the
server can't see yet.

Cycle output is whatever `pull` + `push` already print:

```
$ avnsync watch ~/dir --interval 30
avnsync watch: /home/paul/dir (interval 30s, long-poll fast-path; Ctrl-C to stop)
avnsync pull: at rev 7 — nothing new.
avnsync push: 0 modified, 0 deleted, 0 new — building commit.
  nothing to push.
…                          # (long-poll quietly waits here)
avnsync pull: at rev 8 — 1 file updated.    # ~ms after the remote commit lands
avnsync push: 0 modified, 0 deleted, 0 new — building commit.
  nothing to push.
…
```

Pre-await-change servers (or any transport failure) drop
gracefully back to plain polling at the configured `--interval`.

## Tests

```bash
aeb avnsync/.tests-basic.ae            # CLI primitives: init / status / pull / push / sync (8 cases)
aeb avnsync/.tests-auto_merge.ae       # MB-I round-trip: clean merge + text conflict + binary conflict (21 cases)
aeb avnsync/.tests-watch.ae            # Watch-mode polling loop (3 cases)
aeb avnsync/.tests-watch_fastpath.ae   # Long-poll fast-path (3 cases) — proves sub-second wake-up on commits
```

All three are in the top-level `aeb` aggregator — `aeb` from the
repo root runs them along with the rest of the avn suite.

## Roadmap

Tracked in the main avn [TODO.md](../TODO.md) under "AvnSync v2".

- v1 — CLI primitives (init / status / pull / push / sync): **shipped**
- v1.x — MB-I auto-merge / conflict markers / binary safety: **shipped**
- v2 step 1 — `avnsync watch` polling loop: **shipped**
- v2 step 1.b — long-poll fast path via server `/await-change`: **shipped**
- v2 step 4 — tray icon (Sync / Pull / Push / Quit menu, shells
  out to the avnsync binary): **first cut shipped** — see
  [../avnsync_gui/](../avnsync_gui/README.md). State-driven icon,
  pause/resume, and an embedded watch loop are queued on top.
- v2 step 2 — full GUI window (status list + per-file state): **queued**
- v2 step 5 — desktop notifications via libnotify: **queued**

## Licensing

MIT, copyright 2026 Paul Hammant. See [LICENSE](./LICENSE).

The rest of the avn project (avn, working_copy, repo_storage, repos,
client, util, delta, ffi/openssl, avnserver, avnadmin) stays under
Apache 2.0. AvnSync is the one subtree under MIT — it imports avn's
client and working_copy modules under their Apache 2.0 terms, which
the MIT license is compatible with.
