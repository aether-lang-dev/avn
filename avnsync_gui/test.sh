#!/bin/bash
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Paul Hammant
#
# Headless integration smoke for avnsync-tray. Builds the tray
# binary, points its AVNSYNC_BIN at a stub recorder, runs it
# headless with the AetherUIDriver enabled, drives each menu item
# via the driver's /menu/activate route, and asserts the matching
# `avnsync <verb> <dir>` shell-out fired.
#
# Standalone (not aeb-driven) because the tray binary is built by
# build.sh, not aeb — see README.md. Exits 0 on pass, 1 on any
# failure. Run from anywhere.
set -u

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
TRAY_BIN="/tmp/avnsync_tray_test_bin"
STUB="/tmp/avnsync_tray_stub.sh"
CALLS="/tmp/avnsync_tray_calls.log"
TRAY_LOG="/tmp/avnsync_tray_test.log"
PORT=9242
SYNC_DIR="/tmp/avnsync_tray_test_dir"
FAILS=0

pass() { echo "  ok   $1"; }
fail() { echo "  FAIL $1"; FAILS=$((FAILS+1)); }

# --- build ---
echo "building avnsync-tray…"
if ! AETHER_UI_HEADLESS=1 "$SCRIPT_DIR/build.sh" "$TRAY_BIN" >/tmp/avnsync_tray_build.log 2>&1; then
    echo "BUILD FAILED — see /tmp/avnsync_tray_build.log"
    tail -5 /tmp/avnsync_tray_build.log
    exit 1
fi
pass "build"

# --- stub recorder ---
cat > "$STUB" <<'EOF'
#!/bin/bash
echo "$1 $2" >> /tmp/avnsync_tray_calls.log
exit 0
EOF
chmod +x "$STUB"
rm -f "$CALLS"

# --- run headless ---
AETHER_UI_HEADLESS=1 AETHER_UI_TEST_PORT="$PORT" AVNSYNC_BIN="$STUB" \
    "$TRAY_BIN" "$SYNC_DIR" >"$TRAY_LOG" 2>&1 &
TRAY_PID=$!
sleep 1.5

# --- driver probes ---
TRAY_JSON="$(curl -s "http://127.0.0.1:$PORT/tray")"
echo "$TRAY_JSON" | grep -q '"name":"avnsync"' \
    && pass "tray registered" || fail "tray registered (got: $TRAY_JSON)"
echo "$TRAY_JSON" | grep -q "$SYNC_DIR" \
    && pass "tooltip carries sync dir" || fail "tooltip carries sync dir"

# Activate each menu item; the stub appends "<verb> <dir>" per call.
curl -s -X POST "http://127.0.0.1:$PORT/tray/1/menu/activate?label=Sync" >/dev/null
curl -s -X POST "http://127.0.0.1:$PORT/tray/1/menu/activate?label=Pull" >/dev/null
curl -s -X POST "http://127.0.0.1:$PORT/tray/1/menu/activate?label=Push" >/dev/null
# Left-click also triggers a sync.
curl -s -X POST "http://127.0.0.1:$PORT/tray/1/click" >/dev/null
sleep 0.4

kill "$TRAY_PID" 2>/dev/null; wait "$TRAY_PID" 2>/dev/null

# --- assertions on the recorded shell-outs ---
grep -q "^sync $SYNC_DIR\$" "$CALLS" 2>/dev/null \
    && pass "Sync menu item shelled out 'avnsync sync <dir>'" \
    || fail "Sync menu item shell-out"
grep -q "^pull $SYNC_DIR\$" "$CALLS" 2>/dev/null \
    && pass "Pull menu item shelled out 'avnsync pull <dir>'" \
    || fail "Pull menu item shell-out"
grep -q "^push $SYNC_DIR\$" "$CALLS" 2>/dev/null \
    && pass "Push menu item shelled out 'avnsync push <dir>'" \
    || fail "Push menu item shell-out"
# Left-click + Sync menu = 2 sync calls total.
SYNC_COUNT="$(grep -c "^sync $SYNC_DIR\$" "$CALLS" 2>/dev/null || echo 0)"
[ "$SYNC_COUNT" -ge 2 ] \
    && pass "left-click also triggered a sync (count=$SYNC_COUNT)" \
    || fail "left-click sync (count=$SYNC_COUNT, want >=2)"

echo ""
if [ "$FAILS" -eq 0 ]; then
    echo "avnsync-tray: all checks passed"
    exit 0
fi
echo "avnsync-tray: $FAILS check(s) failed"
exit 1
