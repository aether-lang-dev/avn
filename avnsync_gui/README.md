# avnsync-tray

A system-tray companion for the [AvnSync](../avnsync/README.md)
daemon — AvnSync v2 step 4 (first cut). MIT-licensed, copyright
2026 Paul Hammant (same as the avnsync subtree).

Built on [aether-ui](../../aether-ui/)'s tray surface: a real
StatusNotifierItem on Linux, registry-only stubs on macOS / Win32
today (the same DSL + AetherUIDriver routes work everywhere, so
the headless test passes cross-platform regardless of native
backend).

## What it does

A tray icon with a right-click menu:

| Item | Action |
|---|---|
| **Sync** | `avnsync sync <dir>` |
| **Pull** | `avnsync pull <dir>` |
| **Push** | `avnsync push <dir>` |
| **Quit** | exit |

Left-clicking the tray icon also triggers a sync. The companion
shells out to the `avnsync` binary (rather than linking avnsync's
sync logic) — avnsync's commands live in its `main.ae`, not a
library module, and the shell-out keeps this decoupled. The binary
is found via `$AVNSYNC_BIN` (default: `avnsync` on `PATH`).

```bash
./build.sh                          # → ./avnsync-tray
AVNSYNC_BIN=/path/to/avnsync ./avnsync-tray ~/my-sync-dir
```

Menu labels are single words (`Sync`, not `Sync now`) so the
AetherUIDriver's `/menu/activate?label=…` route — which doesn't
URL-decode the query value — can drive them in headless tests.

## Why not aeb?

Every other avn binary (`avn`, `avnserver`, `avnadmin`, `avnsync`)
is built by `aeb`. This one isn't, because aeb's `aether.program`
builder doesn't model aether-ui's link requirements:

- aetherc needs `--lib /usr/local/share/aether-ui` so
  `import aether_ui` resolves (aether_ui is a system-installed
  library module, not a sibling-dir module that `regen_with`
  handles).
- gcc needs GTK4 pkg-config cflags + the platform sources
  (`aether_ui_gtk4.c`, `aether_ui_sni.c`,
  `aether_ui_system_extras.c`) on the link line, with their own
  include flags — `aether.program`'s `extra_source` adds files
  but applies one uniform cflag set, no per-file pkg-config.

So `build.sh` wraps aether-ui's own `aether-ui-build` helper,
which handles platform detection + the full link line. (If aeb
grows external-lib + per-source-cflags support, this could fold
back in — not worth the aeb change for one binary today.)

## Build prerequisites

- aether-ui installed (`cd ~/scm/AetherThings/aether-ui && ./install.sh`),
  which puts `aether-ui-build` on `PATH`, `aether_ui.ae` under
  `/usr/local/share/aether-ui`, and the platform sources under
  `/usr/local/lib/aether-ui`.
- GTK4 dev libraries (`libgtk-4-dev` / `gtk4-devel`). Optional:
  libnotify for desktop notifications (a future step).

## Test

```bash
./test.sh
```

Standalone (not in the `aeb` aggregator, since the binary is
built outside aeb). It builds the tray, points `$AVNSYNC_BIN` at
a stub recorder, runs the tray headless with the AetherUIDriver
enabled, drives each menu item + the left-click via the driver's
HTTP routes, and asserts the matching `avnsync <verb> <dir>`
shell-out fired. 7 checks; exits 0 on pass.

The headless mode (`AETHER_UI_HEADLESS=1`) means no real GTK
window/tray is created — the AetherUIDriver exposes the tray
record + menu over HTTP for the test to introspect and drive.

## Roadmap

This is the first cut — a functional tray that shells out. Queued:

- **State-driven icon** — `tray_set_icon_for_state` with
  idle / syncing / dirty / conflict glyphs, driven by a
  `ui_state` cell the sync actions update. (Deferred to avoid
  the aetherc closure-typer's int-handle + string mixed-capture
  bug in the action callbacks; needs a refactor or an upstream
  fix first.)
- **Pause / Resume** — a menu toggle that suspends the
  background watch loop.
- **Embedded watch loop** — today the tray is action-only (manual
  Sync/Pull/Push); a future version runs the `avnsync watch`
  loop in-process and reflects live state in the icon.
- **Desktop notifications** — `notify_full` on conflict /
  sustained-failure, via the libnotify backend aether-ui ships.

## Licensing

MIT, copyright 2026 Paul Hammant — see [../avnsync/LICENSE](../avnsync/LICENSE).
