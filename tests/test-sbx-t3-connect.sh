#!/usr/bin/env bash
# Mock test suite for sandbox/sbx-t3-connect.
#
# Stubs sudo, pgrep, pkill, curl and t3 in a temporary directory, runs the tool
# against a copy of sandbox/ whose setup.sh is replaced by a marker writer, and
# verifies the command contract without touching iptables, /etc or the network.
set -euo pipefail

# shellcheck disable=SC1007
SCRIPT_DIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd -P)"
SRC_DIR="${SCRIPT_DIR}/../sandbox"
WORK_TMP="$(mktemp -d)"
FAILURES=0

cleanup_tmp() {
  rm -rf "$WORK_TMP"
}
trap cleanup_tmp EXIT

pass() {
  printf 'PASS %s\n' "$1"
}

fail() {
  printf 'FAIL %s\n' "$1" >&2
  if [ -n "${2:-}" ]; then
    printf '%s\n' "$2" >&2
  fi
  FAILURES=$((FAILURES + 1))
}

check_contains() {
  if grep -Fq "$2" "$3"; then
    pass "$1"
  else
    fail "$1" "$(cat "$3")"
  fi
}

check_exit() {
  if [ "$2" -eq "$3" ]; then
    pass "$1"
  else
    fail "$1" "expected exit $3, got $2"
  fi
}

export HOME="${WORK_TMP}/home"
export T3CODE_HOME="${HOME}/.t3"
export SBX_T3_ENVFILE="${WORK_TMP}/sandbox-persistent.sh"
SANDBOX="${WORK_TMP}/sandbox"
STUB="${WORK_TMP}/stub"
CALLS="${WORK_TMP}/calls.log"
mkdir -p "$HOME" "$T3CODE_HOME" "$STUB" "$SANDBOX"
cp "$SRC_DIR"/* "$SANDBOX"/
: > "$SBX_T3_ENVFILE"
: > "$CALLS"

cat > "$SANDBOX/setup.sh" <<EOF
#!/bin/sh
echo "setup \$*" >> "${CALLS}"
EOF
chmod +x "$SANDBOX/setup.sh"
TARGET="${SANDBOX}/sbx-t3-connect"

cat > "${STUB}/sudo" <<EOF
#!/usr/bin/env bash
echo "sudo \$*" >> "${CALLS}"
if [ "\${1:-}" = "-n" ] && [ "\${2:-}" = "tee" ]; then
  cat > "\$3"
  exit 0
fi
if [ "\${2:-}" = "iptables" ]; then
  shift 2
  case "\${3:-}" in
    -S)
      cat "${WORK_TMP}/rules" 2>/dev/null || true
      ;;
  esac
fi
exit 0
EOF

cat > "${STUB}/pgrep" <<EOF
#!/usr/bin/env bash
count=\$(cat "${WORK_TMP}/shim_count" 2>/dev/null || echo 0)
relay=\$(cat "${WORK_TMP}/relay_count" 2>/dev/null || echo 0)
case "\$*" in
  *dns-shim*) echo "\$count"; [ "\$count" -gt 0 ] ;;
  *relay*.py*) echo "\$relay"; [ "\$relay" -gt 0 ] ;;
  *"t3 serve"*) [ -f "${WORK_TMP}/server_pid" ] && cat "${WORK_TMP}/server_pid"; [ -f "${WORK_TMP}/server_pid" ] ;;
  *) exit 1 ;;
esac
EOF

cat > "${STUB}/pkill" <<EOF
#!/usr/bin/env bash
echo "pkill \$*" >> "${CALLS}"
exit 0
EOF

cat > "${STUB}/curl" <<EOF
#!/usr/bin/env bash
echo "curl \$*" >> "${CALLS}"
exit 0
EOF

cat > "${STUB}/t3" <<EOF
#!/usr/bin/env bash
echo "t3 \$*" >> "${CALLS}"
case "\$1 \$2" in
  "connect status") echo "Environment link: linked";;
  "connect link") echo "pairing url: https://relay.t3.codes/pair";;
  "connect unlink") echo "unlinked";;
esac
exit 0
EOF

chmod +x "${STUB}/sudo" "${STUB}/pgrep" "${STUB}/pkill" "${STUB}/curl" "${STUB}/t3"
export PATH="${STUB}:$PATH"

set_fake() {
  printf '%s' "$1" > "${WORK_TMP}/shim_count"
  printf '%s' "$2" > "${WORK_TMP}/relay_count"
}

set_rules() {
  local count=$1 i=1 out=""
  while [ "$i" -le "$count" ]; do
    out="${out}-A OUTPUT -p tcp -m tcp --dport 7844 -j REDIRECT --to-ports 3129
"
    i=$((i + 1))
  done
  printf '%s' "$out" > "${WORK_TMP}/rules"
}

run() {
  shift
  local status=0
  "$@" > "${WORK_TMP}/out.txt" 2>&1 || status=$?
  printf '%s' "$status"
}

enable_http2_wrapper() {
  local dir="${T3CODE_HOME}/tools/cloudflared/1.0.0/linux-amd64"
  mkdir -p "$dir"
  printf 'TUNNEL_TRANSPORT_PROTOCOL=http2 wrapper\n' > "$dir/cloudflared"
  printf 'real binary\n' > "$dir/cloudflared.real"
  chmod +x "$dir/cloudflared" "$dir/cloudflared.real"
}

set_rules 0
set_fake 0 0
: > "$CALLS"
status=$(run help "$TARGET" --help)
check_exit "help exits 0" "$status" 0
check_contains "help lists the three commands" "disable" "${WORK_TMP}/out.txt"
if [ -s "$CALLS" ]; then
  fail "help runs nothing" "$(cat "$CALLS")"
else
  pass "help runs nothing"
fi

status=$(run noargs "$TARGET")
check_exit "no command exits 2" "$status" 2

status=$(run bogus "$TARGET" bogus)
check_exit "unknown command exits 2" "$status" 2
check_contains "unknown command is named" "unknown command: bogus" "${WORK_TMP}/out.txt"

status=$(run clean "$TARGET" status)
check_exit "status on a clean sandbox exits 1" "$status" 1
check_contains "clean status reports nothing running" "dns-shim : 0 process(es)" "${WORK_TMP}/out.txt"
check_contains "clean status says how to enable" "run \`sbx-t3-connect enable\`" "${WORK_TMP}/out.txt"

set_rules 3
set_fake 1 1
printf '%s\n' 'export TUNNEL_TRANSPORT_PROTOCOL=http2' > "$SBX_T3_ENVFILE"
status=$(run healthy "$TARGET" status)
check_exit "status on an enabled sandbox exits 0" "$status" 0
check_contains "healthy status reports the link" "Environment link: linked" "${WORK_TMP}/out.txt"

printf '%s\n' 'export TUNNEL_TRANSPORT_PROTOCOL=http2' > "$SBX_T3_ENVFILE"
set_rules 0
set_fake 1 1
status=$(run partial "$TARGET" status)
check_exit "status with the nat rules gone exits 1" "$status" 1

: > "$CALLS"
set_rules 3
set_fake 1 1
status=$(run reenable "$TARGET" enable --no-wait)
check_exit "enable --no-wait exits 0" "$status" 0
check_contains "enable states the exposure" "publishes this sandbox through the T3 cloud" "${WORK_TMP}/out.txt"
check_contains "enable re-applies when already healthy" "Already enabled" "${WORK_TMP}/out.txt"
check_contains "enable triggers the tunnel approvals" "clerk.t3.codes:443" "$CALLS"
check_contains "enable triggers the bootstrap approvals" "release-assets.githubusercontent.com:443" "$CALLS"
check_contains "enable runs the setup" "setup" "$CALLS"
check_contains "enable links the environment" "connect link --base-dir" "$CALLS"
check_contains "enable tells you to restart T3" "restart T3 WITHOUT stopping the helpers" "${WORK_TMP}/out.txt"

mkdir -p "${WORK_TMP}/bin"
ln -sf "$TARGET" "${WORK_TMP}/bin/sbx-t3-connect"
: > "$CALLS"
status=$(run symlink "${WORK_TMP}/bin/sbx-t3-connect" enable --no-wait)
check_exit "enable through a symlink exits 0" "$status" 0
check_contains "enable through a symlink finds its helpers" "setup" "$CALLS"

: > "$CALLS"
printf '%s\n' 'export TUNNEL_TRANSPORT_PROTOCOL=http2' > "$SBX_T3_ENVFILE"
enable_http2_wrapper
status=$(run disable "$TARGET" disable)
check_exit "disable exits 0" "$status" 0
check_contains "disable unlinks the environment" "connect unlink --base-dir" "$CALLS"
check_contains "disable warns that sessions drop" "any phone session using T3 Connect drops now" "${WORK_TMP}/out.txt"
check_contains "disable deletes the 7844 rule" "iptables -t nat -C OUTPUT -p tcp --dport 7844" "$CALLS"
check_contains "disable stops the dns shim" "pkill -f ^python3 .*dns-shim" "$CALLS"
check_contains "disable stops the relay" "pkill -f ^python3 .*relay" "$CALLS"
if grep -qxF 'export TUNNEL_TRANSPORT_PROTOCOL=http2' "$SBX_T3_ENVFILE"; then
  fail "disable removes the http2 export" "$(cat "$SBX_T3_ENVFILE")"
else
  pass "disable removes the http2 export"
fi
if grep -q TUNNEL_TRANSPORT_PROTOCOL "${T3CODE_HOME}/tools/cloudflared/1.0.0/linux-amd64/cloudflared"; then
  fail "disable restores the managed cloudflared" "$(cat "${T3CODE_HOME}/tools/cloudflared/1.0.0/linux-amd64/cloudflared")"
else
  pass "disable restores the managed cloudflared"
fi

printf '\n'
if [ "$FAILURES" -gt 0 ]; then
  printf '%s test(s) FAILED\n' "$FAILURES" >&2
  exit 1
fi
printf 'ALL SANDBOX TESTS PASSED\n'
