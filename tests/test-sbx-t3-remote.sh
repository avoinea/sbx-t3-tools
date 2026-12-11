#!/usr/bin/env bash
# Reproducible mock end-to-end test suite for bin/sbx-t3-remote.
#
# Stubs tailscale and ssh in a temporary directory on PATH and verifies:
#   1. Refusal when remote t3 serve is down and --start-server is omitted
#   2. Refusal to overwrite an existing Tailscale Serve route without --force
#   3. start --force restoring a replaced simple Serve proxy on exit
#   4. stop without a state file refusing to touch unmanaged Serve routes
#   5. stop --force removing an unmanaged Serve route explicitly
#   6. Repeatable --scope forwarding in pair
#   7. Fail-fast on initial SSH tunnel failure
#   8. kill -9 crash recovery: stop kills orphaned ssh matching exact -L spec and cleans state

set -euo pipefail

# shellcheck disable=SC1007
SCRIPT_DIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd -P)"
TARGET="${SCRIPT_DIR}/../bin/sbx-t3-remote"
WORK_TMP="$(mktemp -d)"

# Remove the temporary mock environment on exit.
cleanup_tmp() {
  rm -rf "$WORK_TMP"
}
trap cleanup_tmp EXIT

export TMPDIR="$WORK_TMP"

cat > "${WORK_TMP}/tailscale" <<EOF
#!/usr/bin/env bash
echo "tailscale \$*" >> "${WORK_TMP}/calls.log"
if [ "\$1" = "status" ] && [ "\${2:-}" = "--json" ]; then
  echo '{"Self":{"DNSName":"macbook.tailnet.ts.net."}}'
  exit 0
fi
if [ "\$1" = "serve" ] && [ "\${2:-}" = "status" ] && [ "\${3:-}" = "--json" ]; then
  if [ -f "${WORK_TMP}/port_busy" ]; then
    echo '{"TCP":{"8449":{"HTTPS":true}},"Web":{"macbook.tailnet.ts.net:8449":{"Handlers":{"/":{"Proxy":"http://127.0.0.1:9999"}}}}}'
  else
    echo '{}'
  fi
  exit 0
fi
exit 0
EOF

cat > "${WORK_TMP}/ssh" <<EOF
#!/usr/bin/env bash
echo "ssh \$*" >> "${WORK_TMP}/calls.log"
if [ "\$1" = "-N" ]; then
  if [ -f "${WORK_TMP}/fail_ssh" ]; then
    exit 255
  fi
  python3 -c 'import socket, time; s=socket.socket(); s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1); s.bind(("127.0.0.1", 13779)); s.listen(1); time.sleep(60)' &
  PY_PID=\$!
  trap 'kill \$PY_PID 2>/dev/null || true; exit 0' INT TERM
  wait \$PY_PID
  exit 0
fi
REMOTE_CMD="\${!#}"
if echo "\$REMOTE_CMD" | grep -q "pairing"; then
  echo "CMD: \$REMOTE_CMD"
  echo "Pair URL: https://macbook.tailnet.ts.net:8449/pair#token=fake-token"
  exit 0
fi
if [ -f "${WORK_TMP}/remote_down" ]; then
  echo "t3 serve is not listening on 127.0.0.1:3773" >&2
  exit 1
fi
exit 0
EOF

chmod +x "${WORK_TMP}/tailscale" "${WORK_TMP}/ssh"
export PATH="${WORK_TMP}:$PATH"

# Wait until a file contains a marker string or time out.
wait_for_marker() {
  local file="$1"
  local marker="$2"
  local attempt=0
  while [ "$attempt" -lt 25 ]; do
    if grep -Fq "$marker" "$file" 2>/dev/null; then
      return 0
    fi
    attempt=$((attempt + 1))
    sleep 0.2
  done
  return 1
}

bash -n "$TARGET"
if grep -nE '^[[:space:]]+#' "$TARGET"; then
  echo "FAIL: inline comments found in ${TARGET}" >&2
  exit 1
fi

touch "${WORK_TMP}/remote_down"
if "$TARGET" start demo-box --https-port 8449 --local-port 13779 >"${WORK_TMP}/t1.out" 2>&1; then
  echo "FAIL: Test 1 should refuse when remote t3 serve is down" >&2
  exit 1
fi
rm -f "${WORK_TMP}/remote_down"
echo "PASS 1: refuses when remote t3 serve is down without --start-server"

touch "${WORK_TMP}/port_busy"
if "$TARGET" start demo-box --https-port 8449 --local-port 13779 >"${WORK_TMP}/t2.out" 2>&1; then
  echo "FAIL: Test 2 should refuse overwriting existing Serve route" >&2
  exit 1
fi
grep -Fq "already has a route" "${WORK_TMP}/t2.out"
echo "PASS 2: refuses overwriting existing Tailscale Serve route without --force"

: > "${WORK_TMP}/calls.log"
"$TARGET" start demo-box --https-port 8449 --local-port 13779 --force >"${WORK_TMP}/t3.out" 2>&1 &
FORCE_PID=$!
wait_for_marker "${WORK_TMP}/t3.out" "Ready: https://macbook.tailnet.ts.net:8449"
kill -TERM "$FORCE_PID"
wait "$FORCE_PID" 2>/dev/null || true
grep -Fq "tailscale serve --bg --https=8449 http://127.0.0.1:9999" "${WORK_TMP}/calls.log"
if grep -Fq "tailscale serve --https=8449 off" "${WORK_TMP}/calls.log"; then
  echo "FAIL: Test 3 should restore previous proxy instead of turning route off" >&2
  exit 1
fi
rm -f "${WORK_TMP}/port_busy"
echo "PASS 3: start --force saves and restores previous simple Serve proxy on exit"

: > "${WORK_TMP}/calls.log"
if "$TARGET" stop --https-port 8449 >"${WORK_TMP}/t4.out" 2>&1; then
  echo "FAIL: Test 4 stop without state file should refuse to remove unmanaged route" >&2
  exit 1
fi
if grep -Fq "tailscale serve --https=8449 off" "${WORK_TMP}/calls.log"; then
  echo "FAIL: Test 4 stop touched Tailscale Serve without state file" >&2
  exit 1
fi
echo "PASS 4: stop without state file refuses to touch unmanaged Serve route"

"$TARGET" stop --https-port 8449 --force >"${WORK_TMP}/t5.out" 2>&1
grep -Fq "tailscale serve --https=8449 off" "${WORK_TMP}/calls.log"
echo "PASS 5: stop --force removes Serve route explicitly"

"$TARGET" pair demo-box --https-port 8449 --scope orchestration:read --scope orchestration:operate >"${WORK_TMP}/t6.out"
grep -Fq "orchestration:read" "${WORK_TMP}/t6.out"
grep -Fq "orchestration:operate" "${WORK_TMP}/t6.out"
echo "PASS 6: repeatable --scope forwarded cleanly"

touch "${WORK_TMP}/fail_ssh"
if "$TARGET" start demo-box --https-port 8449 --local-port 13779 >"${WORK_TMP}/t7.out" 2>&1; then
  echo "FAIL: Test 7 should fail fast on initial SSH error" >&2
  exit 1
fi
grep -Fq "initial SSH tunnel" "${WORK_TMP}/t7.out"
rm -f "${WORK_TMP}/fail_ssh"
echo "PASS 7: fail-fast on initial SSH tunnel error"

: > "${WORK_TMP}/calls.log"
"$TARGET" start demo-box --https-port 8449 --local-port 13779 --pair >"${WORK_TMP}/t8.out" 2>&1 &
START_PID=$!
wait_for_marker "${WORK_TMP}/t8.out" "Ready: https://macbook.tailnet.ts.net:8449"
STATE_FILE="${WORK_TMP}/sbx-t3-remote-8449.state"
test -f "$STATE_FILE"
grep -Fq "SSH_MATCH=127.0.0.1:13779:127.0.0.1:3773" "$STATE_FILE"
ORPHAN_SSH_PID="$(sed -n 's/^SSH_PID=//p' "$STATE_FILE")"
kill -9 "$START_PID"
wait "$START_PID" 2>/dev/null || true
kill -0 "$ORPHAN_SSH_PID"
"$TARGET" stop --https-port 8449 >"${WORK_TMP}/t8-stop.out" 2>&1
if kill -0 "$ORPHAN_SSH_PID" 2>/dev/null; then
  echo "FAIL: Test 8 orphan ssh still alive after stop" >&2
  exit 1
fi
test ! -f "$STATE_FILE"
grep -Fq "tailscale serve --https=8449 off" "${WORK_TMP}/calls.log"
echo "PASS 8: kill -9 crash recovery stops exact orphan ssh and removes owned Serve route"

echo "ALL 8 TESTS PASSED"
