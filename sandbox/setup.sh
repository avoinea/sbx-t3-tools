#!/bin/sh
# Re-applies the T3 Connect sandbox workaround: DNS shim, 7844 relay, iptables rules, http2 transport.
set -eu

# shellcheck disable=SC1007
CONNECT=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd -P)
BASE=${T3CODE_HOME:-$HOME/.t3}
ENVFILE=${SBX_T3_ENVFILE:-/etc/sandbox-persistent.sh}
ENV_LINE='export TUNNEL_TRANSPORT_PROTOCOL=http2'
LOGDIR=${SBX_T3_LOG_DIR:-$BASE/logs}
mkdir -p "$LOGDIR"

start_root() {
  # shellcheck disable=SC2024
  sudo -n setsid nohup "$@" >> "$LOGDIR/root.log" 2>&1 < /dev/null &
}

if ! pgrep -f "^python3 .*dns-shim\.py$" >/dev/null 2>&1; then
  start_root python3 "$CONNECT/dns-shim.py"
fi

if ! pgrep -f "^python3 .*relay\.py$" >/dev/null 2>&1; then
  setsid nohup python3 "$CONNECT/relay.py" >> "$LOGDIR/relay.log" 2>&1 < /dev/null &
fi

add_rule() {
  if ! sudo -n iptables -t nat -C OUTPUT "$@" 2>/dev/null; then
    sudo -n iptables -t nat -A OUTPUT "$@"
  fi
}

add_rule -p tcp --dport 7844 -j REDIRECT --to-ports 3129
add_rule -p udp --dport 53 -m owner ! --uid-owner 0 -j REDIRECT --to-ports 53
add_rule -p tcp --dport 53 -m owner ! --uid-owner 0 -j REDIRECT --to-ports 53

if ! grep -qxF "$ENV_LINE" "$ENVFILE" 2>/dev/null; then
  if [ -w "$ENVFILE" ]; then
    printf '\n%s\n' "$ENV_LINE" >> "$ENVFILE"
  else
    printf '\n%s\n' "$ENV_LINE" | sudo -n tee -a "$ENVFILE" >/dev/null
  fi
fi

WRAP=$(ls -d "$BASE"/tools/cloudflared/*/* 2>/dev/null | sort -V | tail -1 || true)
if [ -n "$WRAP" ] && [ -x "$WRAP/cloudflared" ] && ! grep -q TUNNEL_TRANSPORT_PROTOCOL "$WRAP/cloudflared" 2>/dev/null; then
  mv -f "$WRAP/cloudflared" "$WRAP/cloudflared.real"
  cat > "$WRAP/cloudflared" <<'EOF'
#!/bin/sh
export TUNNEL_TRANSPORT_PROTOCOL=http2
exec "$(dirname "$0")/cloudflared.real" "$@"
EOF
  chmod +x "$WRAP/cloudflared"
fi

rm -f "$LOGDIR/root.log" "$LOGDIR/relay.log"
rm -rf "$CONNECT/__pycache__"

ENV_STATE=missing
if grep -qxF "$ENV_LINE" "$ENVFILE" 2>/dev/null; then
  ENV_STATE=present
fi

RUNNING=$(pgrep -f "t3 serve --host 127.0.0.1 --port 3773" | head -1 || true)
RUN_ENV="restart required"
if [ -n "$RUNNING" ] && tr '\0' '\n' < "/proc/$RUNNING/environ" 2>/dev/null | grep -qxF 'TUNNEL_TRANSPORT_PROTOCOL=http2'; then
  RUN_ENV=inherited
fi

sleep 1
printf 'dns-shim : %s process(es)\n' "$(pgrep -fc "^python3 .*dns-shim\.py$" 2>/dev/null || echo 0)"
printf 'relay    : %s process(es)\n' "$(pgrep -fc "^python3 .*relay\.py$" 2>/dev/null || echo 0)"
printf 'rules    : %s nat rule(s) on 7844/53\n' "$(sudo -n iptables -t nat -S OUTPUT | grep -cE -- '--dport (7844|53)')"
printf 'env      : %s (%s)\n' "$ENV_STATE" "$RUN_ENV"
if [ -n "$WRAP" ] && grep -q TUNNEL_TRANSPORT_PROTOCOL "$WRAP/cloudflared" 2>/dev/null; then
  echo "wrapper  : http2"
else
  echo "wrapper  : none"
fi
