# Closures-with-context builder rollout — RESOLVED (2026-05-23)

## Final resolution — both blockers cleared; avnproxy builder shipped

- **Blocker 1 (E0100): FIXED, 0.179.0** — trailing comma in
  `std.http.proxy`'s `exports(…)` list. Confirmed.
- **Blocker 2: was NOT heap corruption — it was a SILENT SYMBOL
  COLLISION.** The "irreducible heap corruption" was a red herring (the
  earlier "map-misroute resolved it" update below was wrong — avnproxy
  kept crashing after that fix). Root cause: avnproxy's helper
  `proxy_opts_new()` forged the same flat C symbol as the imported
  `proxy.opts_new()` (`proxy`+`opts_new` → `proxy_opts_new`), so every
  `proxy.opts_new()` call silently bound to the user's function (returns
  a `map`, not a proxy-opts), and `mount_match` segfaulted on the
  garbage pointer far from the cause. Renaming the helpers `proxy_*` →
  `px_*` fixed it instantly.
- **Upstream fix landed** (aether, commit 2530892, citing the avn ask
  `user-identifiers-must-not-collide-java-style-scoping.md`): a user
  function forging an imported export's mangled symbol is now rejected
  at compile time with **`error[E1001]`** (names both symbols + the
  fix). The silent multi-session footgun is now a 5-second compile
  error. Full Java-style internal-symbol qualification is the deferred
  follow-on.
- **avnproxy builder shipped**: `px_opts_new` / `px_serve_opts` +
  `listen` / `primary` / `replica` setters + `builder proxy_serve`.
  Builds clean, valgrind-clean, avnproxy:proxy **5/5**. The
  closures-with-context **block form is proven** at runtime —
  `serve(null) { listen(9999); primary(…) }` populates `_builder` and
  the workhorse reads it back (the first builder block actually
  *invoked* in the avn tree; call syntax needs the explicit ctx arg:
  `proxy_serve(null) { … }`).

_(Everything below is the superseded investigation trail, kept for the record.)_

---

# Closures-with-context builder rollout — blockers (updated for aether 0.180.0)

_Status: Blocker 1 FIXED (0.179.0); **Blocker 2 RESOLVED** — see the
2026-05-22 (aether-side) update below. Both blockers are now clear; the
avnproxy / avnsync-watch builder rollout can proceed. Context: we wanted
every server-side piece (avnproxy, avnsync watch, …) configurable/startable
via the same closures-with-context `builder` block-DSL avnserver
exposes (`builder serve { repo(...); port(...) }`)._

## Update — 2026-05-22, aether-side investigation (Blocker 2 RESOLVED)

Investigated upstream against aether `main` @ 0.180.0 (the
`map_put_raw → map_put_string_owned` misroute fix is in tree). **Blocker
2 does not reproduce.** It was the same misroute as the "related
map-ownership bug" noted below — not a separate bug. The earlier
conclusion that the two were unrelated was wrong; the misroute fix
closes both.

Evidence:
- Built the proxy stack + reproducers against an ASan-instrumented
  `build/asan/libaether.a` (the recommended next step below).
- Reconstructed avnproxy's full opts-map shape three ways — faithful
  reconstruction, eager-pools-in-map, and an aggressive variant that
  forces the `mount_match` internal pool-rebind path (`opts->pool !=
  pool`, the exact frame the backtrace aborted in) — with heap-concat
  URLs, pool pointers stored in / retrieved from a `std.map`, and
  `map.free` teardown. **All run clean under ASan: no abort, no
  invalid free, no use-after-free, no double-free.**
- Why it looked irreducible before: the misroute corrupted the heap
  only when a borrowed/non-heap map value happened to alias state the
  proxy lib later touched, so the invalid free surfaced far from its
  cause (inside `mount_match`). Once the value classification was
  fixed, the alias never goes bad. (Blocker 1 was itself a
  stale/nondeterministic-build artifact, which primed the earlier
  session to read this as another phantom — but this one was real and
  is now fixed.)

Locked in upstream by `tests/regression/test_proxy_opts_map_mount.ae`
(aether), which reproduces avnproxy's startup sequence and runs clean
under `make test-asan`.

**Action for avn**: the avnproxy / avnsync-watch builder/opts-map
conversion is unblocked. Re-attempt the `proxy_serve { listen; primary;
replica }` form. One unrelated caveat surfaced during the dig (does NOT
block the rollout): putting a *heap* string value (`string.from_int`,
`string.concat`) into a `std.map` and freeing the map leaks the
caller's reference — a steady leak, not a crash, masked because
`make test-ae` isn't leak-gated. Filed upstream as
`heap-temp-into-owned-map-leak.md`. Avoid stashing freshly-minted heap
strings as long-lived map values until that lands, or clone-and-own at
a layer that outlives the map.

_(Superseded sections below kept for the record.)_

## Update — 2026-05-22, on aether 0.180.0

- **Blocker 1 (E0100): FIXED in 0.179.0.** Root cause was a trailing
  comma in `std.http.proxy`'s `exports (…)` list tripping the parser;
  the error mis-located onto the importer's file and recovered to
  exit 0, so it looked nondeterministic. Confirmed fixed: 0 E0100 over
  repeated clean rebuilds of avnproxy. (CHANGELOG 0.179.0 credits this
  doc.)
- **A related map-ownership bug WAS fixed** (CHANGELOG: non-heap
  string into a `std.map`/`std.list` no longer `free()`s a `.rodata`
  literal at teardown; credited to `map-put-raw-rewritten-to-owned.md`)
  — but it is **not** the bug below.
- **Blocker 2 still reproduces on 0.180.0**, and is now characterised
  as **irreducible** (see below). avnproxy's builder/opts conversion
  was attempted twice (URL-strings-in-map, then eager-pools-in-map);
  both abort identically. Reverted again to imperative.

## Blocker 2 — irreducible heap corruption: opts-map → proxy-lib → `mount_match` `free(): invalid pointer`

Any avnproxy variant that funnels its config through a `std.map` opts
context and then into the proxy lib aborts at startup:

```
free(): invalid pointer
#8  aether_proxy_use_reverse_proxy_match ()   ← proxy.mount_match
#9  proxy_serve_opts ()
#10 main ()
```

valgrind on the full binary localises it precisely: `mount_match`
calls an internal `aether_proxy_pool_free` on a bad pointer
(`Address 0x168 is not stack'd, malloc'd or free'd`) — i.e. a pool
struct is corrupted before the mount, and the corruption surfaces as
an invalid free during mount.

**The bug is irreducible from the outside.** Eleven structural
reductions — each isolating one avnproxy trait — all pass valgrind
**clean** (`0 errors`):

| reduction | result |
|---|---|
| `pool_new + upstream_add("literal") + mount_match` | clean |
| same with heap url (`string.copy`) | clean |
| two pools, shared url, `mount_match` + 2×`mount_methods` | clean |
| full opts-map (`map.new/put/get/has`, `from_int`) w/ literals | clean |
| pool ptr stored in map, retrieved, mounted (all in `main`) | clean |
| pool created in helper fn, escapes via returned map, mounted | clean |
| 2 pools from helper + same pool mounted twice | clean |
| `upstream_add` inside a setter that `map.get`s the pool | clean |
| `nrep` int-string in map + separate `work()` workhorse fn | clean |
| argv url (`aether_args_get`) through a setter into the pool | clean |
| (real avnproxy, all of the above combined) | **ABORTS** |

So no single trait triggers it — only the full combination does,
which points to a heap-layout / allocation-count threshold
interaction in the runtime's heap tracking of map-stored pointers
crossing the proxy FFI, or a latent invalid-free in
`aether_proxy_use_reverse_proxy_match`'s pool refcount path that only
becomes fatal under avnproxy's specific allocation pattern (the
single-pool/single-mount reductions never make it fatal).

**To nail it needs an ASan build** of `libaether.a` (specifically
`std/http/proxy/aether_proxy_middleware.c` +
`aether_proxy_pool.c`) + avnproxy — ASan will report the exact
allocation site of the freed pointer and the write that corrupts it,
which black-box valgrind-on-an-optimised-build cannot. Recommended
upstream next step.

## Current state / decision (unchanged)

- **avnproxy reverted** to the imperative CLI — proven, tested
  (avnproxy:proxy 5/5). No opts map.
- **avnsync watch** builder conversion not attempted — same map→FFI
  shape risk.
- The closures-with-context *design* is sound (and avnserver's
  `serve` builder demonstrates the shape, though it is itself never
  invoked as a block — only the opts→`serve_opts` path via `main()`
  is exercised). Rollout stays gated on Blocker 2.

---

## Original filing (Blocker 1 detail, kept for the record)

## What we were building

avnserver already has the substrate: an opts map + setters
(`repo`, `port`, `read_only`, …) + a `serve_opts` workhorse + a
`builder serve(_ctx) -> int { return serve_opts(_builder) }` block.
Its CLI `main()` drives the same opts → `serve_opts` path and is
well tested (avnserver:server 50/50).

The plan: give avnproxy the identical shape —
`proxy_opts_new` + setters `listen` / `primary` / `replica` +
`proxy_serve_opts` + `builder proxy_serve` — so a deployment could
eventually read:

```
avnproxy.proxy_serve {
    listen(8080)
    primary("http://127.0.0.1:9000")
    replica("http://127.0.0.1:9001")
}
```

The refactor was straightforward and mirrors avnserver line-for-line.
It does not work, for two independent reasons.

## Blocker 1 — nondeterministic `E0100` parse error on rebuild

`aetherc` (0.178.0) intermittently fails to compile `avnproxy/main.ae`
with:

```
error[E0100]: Expected IDENTIFIER, got RIGHT_PAREN
```

…with **no source change** between a failing and a succeeding build.
A retry loop shows it firing on roughly 1 in 2 clean builds:

```
rm -f avnproxy/main_generated.c target/avnproxy/bin/avnproxy
aeb avnproxy        # build 1: E0100
rm -f ...; aeb avnproxy   # build 2: clean
```

Key findings:
- It is **not** specific to the builder/opts code — it reproduces on
  the plain *imperative* `avnproxy/main.ae` too (the reverted, working
  file). So it is a general aetherc parser nondeterminism, surfaced by
  this file, not by the builder syntax.
- The error never points at a real syntactic problem; a clean rebuild
  of the identical bytes succeeds. This smells like a parser
  data-structure race or a hash/ordering-dependent code path in
  aetherc, not a grammar issue.
- It made every test iteration unreliable this session — the `aeb`
  test-driver build chain would hit E0100, fail to rebuild the binary,
  and silently run a stale one. (That is also what made the
  avnsync:watch_fastpath suite appear to "wedge" earlier, until we
  realised builds were intermittently not happening.)

Repro is simply: build `avnproxy/main.ae` in a loop and watch ~half
fail. Needs an aetherc-side investigation (parser determinism).

## Blocker 2 — heap corruption when argv strings flow argv → map → proxy-lib FFI

With the builder/opts refactor, avnproxy aborts at startup:

```
free(): invalid pointer
```

gdb backtrace puts the abort **inside the proxy library's C code**:

```
#8  aether_proxy_use_reverse_proxy_match ()   ← proxy.mount_match
#9  proxy_serve_opts ()
#10 main ()
```

i.e. `proxy.mount_match` frees an invalid pointer. Bisection with
flushing `io.stderr_write` markers localised the abort to exactly the
`mount_match` call — but isolated reproducers do **not** crash:

- minimal `pool_new + upstream_add("literal") + mount_match` → OK
- same with a heap url (`string.copy("…")`) → OK
- two pools, shared url, `mount_match` + 2×`mount_methods` → OK
- full opts-map layer (`map.new/put/get/has`, `from_int`, `copy`)
  with **literal** values → OK

The crash only appears in the real avnproxy, where the pool URLs
originate from `aether_args_get(i)` (a raw argv `char*`, **not** a
magic-tagged AetherString) and are stored into / retrieved from a
`std.map` opts context before being handed to `upstream_add`. The
signature is heap corruption detected far from its cause (the invalid
free surfaces in `mount_match`, but the corruption is written
earlier). Two plausible roots, not yet disentangled:

1. **`aether_proxy_upstream_add` retains the caller's `base_url`
   pointer instead of `strdup`-ing it.** Then an Aether-runtime free
   of that string (it is heap-tracked once it's an argv-derived value
   through `string.copy` / interpolation) leaves the pool with a
   dangling pointer that `mount_match` later frees again. avnserver
   dodges this because `svnserver_register_repo` copies its args.
2. **Aether heap-tracking of `map.get` return values / argv-derived
   strings** double-manages a pointer across the FFI boundary
   (related to the known "tuple-destructured names" tracking
   weakness).

avnserver's identical opts→map→C path works because it (a) passes
freshly `string.substring`-extracted values, and (b) hands them to a
C function that copies. avnproxy's proxy-lib FFI does neither, so the
same pattern that is safe in avnserver corrupts here.

## Current state / decision

- **avnproxy reverted** to the imperative CLI — proven, tested
  (avnproxy:proxy 5/5). No builder block.
- **avnserver** keeps its existing `serve` builder (defined; note it
  is not actually invoked as a block anywhere — only the opts→
  `serve_opts` path via `main()` is exercised).
- **avnsync watch** builder conversion **not attempted** — it would
  pass argv/string state through the same map→FFI shape and almost
  certainly hit Blocker 2, plus Blocker 1 affects every rebuild.

The closures-with-context *design* is sound and is what we want; the
rollout is gated on:

1. aetherc parser determinism (Blocker 1) — file upstream.
2. Either `aether_proxy_upstream_add` doing a defensive `strdup`
   (most likely the real fix), or clarifying the ownership contract
   for strings passed across the std FFI + the runtime's handling of
   argv-derived / map-stored strings (Blocker 2) — file upstream,
   ideally with the gdb backtrace + the "isolated reproducers pass
   but the integrated one aborts" evidence above.

Until both clear, server pieces keep their imperative `main()`
entry points (all tested), and the block-DSL form is deferred.
