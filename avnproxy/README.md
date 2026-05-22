# avnproxy

The Class-1 horizontal-scaling **front door** for avnserver. One
listen port fans a repo's traffic across a write **primary** and N
read **replicas** (each a `--read-only` avnserver sharing the
primary's on-disk repo via SQLite WAL — see
[`../horizontal-scaling-possibilities.md`](../horizontal-scaling-possibilities.md)
and [`../replica-staleness-bound.md`](../replica-staleness-bound.md)).

Apache 2.0, same as the rest of avn (it's infrastructure, not the
MIT-licensed avnsync subtree).

## Routing

Built on `std.http.proxy`'s method-aware routing (aether v0.177.0:
`mount_match` + `mount_methods`). Mounts are first-match-wins:

| Request | Routed to | Why |
|---|---|---|
| `GET /repos/:repo/info` | **primary** | `head_rev` gates the client's next-commit R286 CAS — must be the freshest value, never a stale replica |
| `GET` / `HEAD` (everything else) | **replica pool** (load-balanced, least-conn) | logs, cats, blames, listings, blobs — SLA-stale reads are fine |
| `POST` / `PUT` / `DELETE` | **primary** | all writes serialise at the one write master |

The `/info` carve-out is registered *before* the general
`GET → replica` mount so it wins for that one path.

## Usage

```
avnproxy <listen-port> <primary-url> [replica-url ...]

# one primary, two replicas, front door on :8080
avnproxy 8080 http://10.0.0.1:9000 \
              http://10.0.0.2:9000 \
              http://10.0.0.3:9000

# clients then point at the proxy as if it were a normal avnserver:
avn checkout http://proxy-host:8080/demo wc
```

With **no** replica URLs, reads fall back to the primary — a
correct but degenerate single-upstream pass-through (no read
fan-out). avnproxy prints a notice in that mode.

## Deployment shape

```
                ┌──────────────────────────────────┐
   client ─────▶│ avnproxy :8080                    │
                │   GET /repos/:r/info ─┐           │
                │   POST/PUT/DELETE  ───┼──▶ primary │
                │   GET/HEAD (rest)  ───┼──▶ replicas│
                └───────────────────────┼───────────┘
                          │             │
                  ┌───────▼──────┐  ┌───▼─────────┐
                  │ primary      │  │ replica 1..N│
                  │ avnserver    │  │ avnserver   │
                  │  (write)     │  │ --read-only │
                  └──────┬───────┘  └───┬─────────┘
                         └── same on-disk repo ──┘
                              (SQLite WAL)
```

The primary and replicas share one repo dir on local disk; the
replicas attach in WAL mode and serve reads while the primary
commits. Read staleness is single-digit milliseconds on local
disk — see `../replica-staleness-bound.md` for the SLA.

## Build & test

```bash
aeb avnproxy                  # → target/avnproxy/bin/avnproxy
aeb avnproxy/.tests-proxy.ae  # 5-case integration test (also in the top-level `aeb` run)
```

`.tests-proxy.ae` spins all three backends (primary + replica +
avnproxy) against one seeded repo and drives an avn client through
the proxy: checkout (reads), commit (write), then verifies the
write landed on the primary and is readable back through the proxy.

## What it doesn't do (yet)

- **TLS termination** — plain HTTP today, like avnserver. Front a
  TLS terminator (or wait for avnserver TLS) if you need it.
- **Dynamic pool membership** — replicas are fixed at launch
  (argv). `std.http.proxy` supports drain/undrain + health checks;
  a future version could reload the pool on SIGHUP or expose an
  admin endpoint.
- **Cross-DC / Class-2+** — this is single-DC, single-write-master.
  Region sharding and multi-master are Class-2 / Class-3 (not yet
  designed).
- **Automatic failover** — if the primary dies, writes fail until
  it's back. Class-1 is one write master by design; HA is Class-3.
