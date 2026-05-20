# Sidecar possibilities around avnserver — design notes

_Status: exploratory. 2026-05-20. Pair-read with
`horizontal-scaling-possibilities.md` (cluster-shape) and
`git_storage.md` (storage backend). This doc is about **auxiliary
processes that run alongside avnserver** to add capabilities without
bloating the core binary._

## Why sidecar instead of in-process

Three honest reasons:

1. **avnserver stays focused.** The current binary does one thing
   well: serve the avn HTTP protocol against a storage layer. Every
   add-on (auth integration, metrics scrape, search index, audit
   log, webhook fan-out) that goes *into* avnserver dilutes that
   contract and adds restart-required updates.
2. **Aether's `std.http` surface is rich enough** that sidecars can
   be small, focused, and composable — `std.http.proxy` for routing,
   `std.http.middleware` for cross-cutting concerns,
   `std.http.script_gateway` for per-request handlers. The pieces
   are there.
3. **Independent failure domains.** A misbehaving audit-log sidecar
   shouldn't take down the commit path. Process boundaries enforce
   this; in-process modules don't.

The exception worth naming: anything on the **commit hot path**
(per-write latency-critical) belongs in-process. Sidecars are for
side-effect concerns — observability, search, integrations,
governance — where a few ms of inter-process hop is acceptable.

## The Aether stdlib pieces that make this cheap

A scan of `/home/paul/scm/AetherThings/aether/std/http`:

- **`std.http.middleware`** — `use_cors`, `use_basic_auth`,
  `use_bearer_auth`, `use_session_auth`, `use_rate_limit`,
  `use_vhost`, `use_gzip`, `use_static_files`, `use_rewrite`,
  `use_error_pages`, `use_real_ip`. Composable middleware stack
  for any `std.http.server.create(port)` handle. Most of the
  "stuff Apache does in front of an app server" already ships.

- **`std.http.proxy`** — `upstream_pool_new` with load-balancing
  algorithms, `upstream_add/remove/drain/undrain`, `rate_limit_set`,
  `pool_set_cookie_name` (cookie-sticky sessions),
  `pool_metrics_text` (Prometheus-shape metrics). Reverse-proxy
  primitive — front-door routing for clusters of avnservers.

- **`std.http.script_gateway`** — CGI-style ergonomics (one `.ae`
  script per route) without fork/exec cost. Scripts compiled to
  shared libs via `aetherc --emit=lib`, `dlopen`'d by the host
  server. ~50× faster than subprocess-spawn. Mentioned by name in
  the script_gateway module's own README. **The natural shape for
  per-request avn-derivative sidecars** (audit emitters, search
  indexers, webhook dispatchers): one `.ae` file per concern,
  loaded once.

- **`std.http.server.vcr`** — record/replay tape for HTTP. Built-in
  test-fixture support: record real traffic, replay against
  sidecars in test. Servirtium-shape.

- **`std.http.server.h2`** — HTTP/2 underpinnings, multiplexed
  streams. Useful for intra-cluster sidecar↔primary RPC.

## Sidecar candidates

Each is a separate process, communicates with avnserver over HTTP
(or local UDS), no avnserver source change beyond exposing the
event/data it needs.

### 1. Auth / SSO sidecar — high value, low cost

**Shape**: front-door `std.http.proxy` instance with
`use_basic_auth` / `use_session_auth` / `use_bearer_auth`
middleware. Translates the external auth (OAuth, SAML, OIDC) into
avn's existing `X-Svnae-User: <name>` header before forwarding to
avnserver.

**Why sidecar**: avnserver's auth today is "trust whatever
`X-Svnae-User` claims" — explicitly a placeholder (see PORT_STATUS
D2). Real auth is one of the biggest near-term gaps. A sidecar
gets us there without changing avnserver — and lets ops swap
auth providers without touching the storage path.

**Effort**: small. One `.ae` driver using `std.http.middleware`
+ `std.http.proxy`. ~200 LOC. The OIDC token-validation logic
is the bulk; the avnserver-pass-through is trivial.

### 2. Audit log sidecar — compliance / debug

**Shape**: a sidecar registered as a post-commit hook (avnserver
emits an event on each successful commit; sidecar consumes via a
local socket or a `POST /events` endpoint). Sidecar appends to a
structured log (JSON-per-line) and/or forwards to a SIEM.

**Why sidecar**: write-path latency must not depend on whether
the audit destination is reachable. Local UDS write is fast and
durable; the sidecar handles the slow remote-forward asynchronously.

**Effort**: small once avnserver exposes the event hook. The
event hook is the one in-process change required — a fan-out at
the end of `handler_commit` that POSTs to a configurable URL
("after-commit-webhook"). Sidecar itself is ~150 LOC.

### 3. Notification / webhook fan-out — integration glue

**Shape**: same event-hook contract as the audit sidecar; this
one dispatches to Slack / Teams / a custom webhook. Per-repo
config in a YAML/JSON file mapping `<branch-pattern> → <hook URL>`.

**Why sidecar**: webhook receivers are flaky. Retry logic
(exponential backoff, dead-letter queue) belongs in a process
isolated from the commit path. Bonus: hook configs change often;
sidecar reloads without restarting avnserver.

**Effort**: small. Uses `std.http.client` for the outgoing
posts. The retry queue is a sqlite table in the sidecar's local
state.

### 4. Cache sidecar — read-acceleration for hot directory blobs

**Shape**: an LRU cache process holding `<sha> → bytes` for
recently-accessed directory blobs. avnserver consults the cache
before `rep_read_blob` via a local-socket `GET /cache/<sha>`;
populates on miss.

**Why sidecar**: hot blobs benefit from in-memory cache, but
sizing it as part of avnserver's heap couples cache lifecycle to
server lifecycle and grows the binary's resident set. A sidecar
with its own (bounded) RSS budget is operationally cleaner.

**Effort**: medium. Needs an in-process cache adapter on
avnserver's side (the `rep_read_blob` consult). Once
`delta-dir-storage-round.md` lands with its `.dircache/` sidecar
files, this caches the *current generation* of those without
their on-disk write. Cache invalidation = the existing `.dircache`
eviction signal.

### 5. Search index sidecar — code search

**Shape**: a continuously-indexed Lucene/Tantivy-style sidecar.
Consumes the same post-commit event as audit/webhook; pulls the
changed files via `GET /cat`; updates its index. Exposes
`GET /search?q=...` on its own port.

**Why sidecar**: code search wants ~GB of index data and
unpredictable query latency. Putting it in avnserver makes both
processes worse. Sidecar can be replaced (Tantivy → MeiliSearch
→ ripgrep-in-a-loop) without touching avnserver.

**Effort**: medium-large. The index choice dominates the cost.
The event consumer + per-file pull is small. Aether doesn't
ship Lucene; the sidecar would link against a real Tantivy
binary or shell out to ripgrep.

### 6. Metrics / Prometheus scrape sidecar — observability

**Shape**: a sidecar exposing `GET /metrics` in Prometheus text
format, derived from `std.http.proxy.pool_metrics_text` (already
ships) plus per-route counters scraped from avnserver's existing
access logs.

**Why sidecar**: keeps the Prometheus exporter independent of
avnserver's logging format; can be swapped for OpenTelemetry or
StatsD by replacing the sidecar.

**Effort**: small. Aether's stdlib already produces Prometheus-
format metrics from the proxy pool; this just exposes them on a
separate port + correlates avnserver's access log.

### 7. Read-replica sidecar — off-host read traffic

**Shape**: covered in `horizontal-scaling-possibilities.md`
Class 1. A read-only avnserver running on the same machine (or
sibling host) sharing the storage. Front-door routes reads to it.

**Why sidecar**: avnserver itself is the sidecar shape here —
multiple processes against the same storage, with a proxy in
front. The story is in the horizontal-scaling doc.

## Composition patterns

The sidecars layer cleanly because Aether's stdlib already provides
the connective tissue:

```
                            ┌──────────────────────────────────┐
   client → std.http.proxy ─┤ avnserver (write)                │
   (basic_auth +            └──────────────────────────────────┘
    rate_limit +                       │ post-commit event
    real_ip +                          ↓
    rewrite)                ┌──────────┬────────────┬──────────┐
        │                   ↓          ↓            ↓          ↓
        ↓               audit-log  webhook       search    metrics
   avnserver (read)                                           │
   replicas (cluster)                                         ↓
                                                          /metrics
                                                          (scrape)
```

The proxy front-door composes auth, rate limit, ip translation, and
load-balancing in one std.http.middleware stack. Post-commit fan-out
to multiple sidecars is via a single configurable webhook list in
avnserver (one event per sidecar configured). Each downstream
sidecar uses `std.http.script_gateway` if it has multiple route
shapes, or a plain `std.http.server.create(port)` if it has one.

## Aspirational deployment shapes

User-asked context: "apache-web-server amazon-lambda within sights."
Reading those as deployment-shape references, not existing examples:

### Apache-style — long-running reverse-proxy + workers
The `std.http.proxy` + `std.http.middleware` combination IS the
in-Aether equivalent of "Apache as front door, app server behind."
Difference: it's the same language and runtime end-to-end, no
mod_proxy or worker config syntax. The deployment shape is the
same — one front-door process, N worker processes (avnserver
instances + sidecars).

### Lambda-style — pay-per-request, scale-to-zero
`std.http.script_gateway`'s per-script-shared-library model is
genuinely close to the AWS Lambda runtime shape. Each route is one
`.ae` file, compiled once, dispatched many times. Stretches further:
a separate process for the "cold" routes (rare webhooks, admin
endpoints) using script_gateway, and a long-running process for the
hot path (commit, log, cat). Closest to Lambda's "warm pool +
new-invocation cold start" runtime.

What's missing for a real Lambda-style deployment:
- An invocation router that maps URLs → script paths (would belong
  in the front-door proxy).
- A scale-to-zero mechanism (script_gateway loads on demand, but
  the parent process is always running).
- Per-invocation isolation (Lambda's container-per-request).
  Aether's sandbox primitives could plausibly cover this — see
  `runtime/aether_spawn_sandboxed.c` — but it's a path that needs
  proving.

Avn isn't a Lambda-shape workload today (the commit hot path
benefits from process residency). But specific add-ons — webhook
dispatch, occasional admin RPCs, batch reindex — could legitimately
run script-gateway-style if we wanted scale-to-zero economics.

## When to start

**Auth sidecar is the highest-leverage first move** — it closes
the biggest near-term gap (placeholder auth → real auth) without
touching the storage / commit path. The next two — audit and
webhook — fall out naturally once avnserver exposes the
post-commit event hook (single ~10-line change in `handler_commit`).

Everything else (cache, search, metrics, read-replica) is real but
deferrable. None block a v1; all become attractive once a
production deployment surfaces the matching need.

## Open follow-up docs

- `post-commit-event-hook.md` — minimal avnserver-side change:
  one configurable webhook URL, POST'd on every successful commit
  with a JSON event payload. Defines the event schema (rev, sha,
  branch, author, paths-changed). All sidecars 2/3/5 depend on this.
- `auth-sidecar-spec.md` — concrete shape of the auth-translation
  sidecar (which providers, header passthrough rules, ACL
  integration).
