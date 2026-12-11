# sbx-t3-tools

Remote access to a [T3 Code](https://t3.codes) server running inside a
[Docker Sandbox](https://docs.docker.com/ai/sandboxes/) (`sbx`).

Two halves, one goal — reaching the sandbox from a phone or another machine:

| Half | Runs on | What it does |
|------|---------|--------------|
| `bin/sbx-t3-remote` | your host | Exposes the sandbox's `t3 serve` over Tailscale Serve through an SSH local port forward |
| `sandbox/` | inside the sandbox | Makes T3 Connect's own cloudflared tunnel work through the `sbx` egress proxy, opt-in per sandbox |

Use the first when you want the sandbox reachable **inside your tailnet** and nothing more. The
second publishes the sandbox server through T3's cloud, which is a different trade-off — see
[Security notes](#security-notes).

## `sbx-t3-remote`

Expose a `t3 serve` instance running inside Docker Sandbox (`sbx`) to your phone over
**Tailscale Serve** and an **SSH local port forward** on the host, without loosening the sandbox's
`deny-by-default` network policy or storing T3 Connect credentials inside the container.

```text
Phone (Tailscale enabled)
  │  HTTPS + WebSocket (private to your tailnet)
  ▼
Host — Tailscale Serve (https://<host>.<tailnet>.ts.net:<https-port>)
  │  Local HTTP proxy (preserves Host & X-Forwarded-Proto)
  ▼
Host — 127.0.0.1:<local-port>  ──(ssh -N -L)──▶  Sandbox — 127.0.0.1:3773 (t3 serve)
```

Key properties:

- **Zero sandbox egress changes**: no extra domains or ports are added to `sbx policy`.
- **Compatible with T3 Desktop**: `t3 serve` stays bound to `127.0.0.1:3773` inside the sandbox
  (matching `ssh-launch`). By default `start` refuses to spawn a second `t3 serve` so it cannot
  race the desktop launcher; pass `--start-server` explicitly only when you want a detached
  server launched headlessly.
- **Multi-sandbox safe**: leaves host ports `:443` and `:3773` untouched, refuses to overwrite an
  already-configured Tailscale Serve port (unless `--force` is passed), and assigns each sandbox
  its own `--https-port` / `--local-port` pair.
- **Safe lifecycle & cleanup**: tracks tunnel PIDs in a per-port state file so `stop` terminates
  orphaned `ssh -N -L` processes as well as removing the Tailscale Serve route. Initial SSH
  failures fail fast; post-connect drops reconnect with capped exponential backoff.
- **Works with any sandbox**: the sandbox name is an argument, so `pi-*`, `agy-*` or any other
  `sbx` sandbox works the same way.

### Supported platforms

`macOS` and `Linux` are supported and tested in CI. Windows is not supported: the tool is bash,
and while `sbx` runs natively on Windows 11, WSL2 has no nested KVM for local sandboxes, so a
WSL port would cover cloud sandboxes only. A PowerShell port is not planned.

### Prerequisites

1. **Tailscale** installed and signed in on both the host (macOS/Linux) and your phone.
2. **MagicDNS** and **HTTPS Certificates** enabled in the Tailscale admin console (DNS settings).
3. **Docker Sandbox SSH** configured on the host (`sbx setup ssh`) so `ssh <sandbox>.sbx` connects
   without extra setup.
4. A running `t3 serve` in the sandbox — open the sandbox once in T3 Desktop so `ssh-launch`
   starts it, or pass `--start-server`.
5. *(Optional)* Terminal QR code output on macOS: `brew install qrencode`.

### Install

Symlink the script into a directory on your `PATH`. The symlink points at the checkout, so
`git pull` is the update:

```sh
make install                 # -> ~/.local/bin/sbx-t3-remote
make install BIN_DIR=/usr/local/bin
```

### Usage

#### Start the bridge for a sandbox

```sh
sbx-t3-remote start <sandbox> --pair --caffeinate
```

- Bare sandbox names automatically resolve to `<sandbox>.sbx`. You can also pass an explicit SSH
  target such as `agent@<sandbox>.sbx`.
- `--pair` mints a one-time `/pair#token=...` URL (and renders a QR code if `qrencode` is
  installed) as soon as the tunnel is ready.
- `--caffeinate` prevents macOS idle/display sleep (`caffeinate -di -w $$`) while the tunnel is
  running and releases the assertion on exit. Note: `caffeinate -di` does not prevent lid-close
  sleep (which also suspends the local Docker Sandbox microVM).
- Press `Ctrl+C` (or run `sbx-t3-remote stop --https-port <port>`) to stop the SSH tunnel and
  remove the Tailscale Serve route.

#### Expose multiple sandboxes at the same time

Give each sandbox a distinct `--https-port` and `--local-port`:

```sh
sbx-t3-remote start sandbox-a --https-port 8443 --local-port 13773 --pair
sbx-t3-remote start sandbox-b --https-port 8444 --local-port 13774 --pair
```

#### Mint another pairing link (with optional narrower scopes)

```sh
sbx-t3-remote pair <sandbox> --https-port 8443 --label iphone --ttl 10m
sbx-t3-remote pair <sandbox> --https-port 8443 --label iphone --scope orchestration:read --scope orchestration:operate
```

#### Inspect or stop a route and tunnel

```sh
sbx-t3-remote status
sbx-t3-remote stop --https-port 8443
```

#### Options reference

| Flag | Default | Applies to | Description |
| --- | --- | --- | --- |
| `--https-port <port>` | `8443` | `start`, `pair`, `stop` | Tailscale Serve HTTPS port on the host |
| `--local-port <port>` | `13773` | `start` | Host loopback port forwarded over SSH |
| `--remote-port <port>` | `3773` | `start` | `t3 serve` loopback port inside the sandbox |
| `--pair` | off | `start` | Print a one-time pairing link (and QR) once ready |
| `--scope <scope>` | T3 default | `start`, `pair` | Repeatable authorization scope forwarded to `t3 auth pairing create` |
| `--start-server` | off | `start` | Start a detached `t3 serve` if port is closed inside the sandbox |
| `--force` | off | `start`, `stop` | On `start`: replace an existing Serve route (restoring simple `/` proxies on exit/stop, or leaving complex routes untouched with a warning). On `stop`: remove the Serve route even without a state file. |
| `--caffeinate` | off | `start` | Prevent macOS idle/display sleep while running |
| `--label <name>` | `phone` | `start`, `pair` | Label stored on the pairing credential |
| `--ttl <duration>` | `10m` | `start`, `pair` | Pairing token lifetime (e.g. `5m`, `15m`, `1h`) |

### Pairing from your phone

1. Enable **Tailscale** on your phone.
2. Scan the terminal QR code (if `qrencode` is installed) or open/copy the printed URL
   (`https://<host>.<tailnet>.ts.net:<https-port>/pair#token=...`):
   - **Mobile browser**: open the URL directly.
   - **T3 Code mobile app (iOS/Android)**: paste the full `/pair#token=...` URL directly into the
     **Host** field and leave the manual pairing code field empty (this avoids formatting
     mismatches on manual hyphenated codes).

## `sbx-t3-connect`

T3 Connect is the second way to reach the sandbox: instead of a tunnel you own, T3's managed
cloudflared tunnel publishes the server through T3's cloud. Inside a Docker Sandbox it does not
work out of the box — cloudflared honours neither `HTTPS_PROXY` nor the sandbox resolver, and
QUIC/UDP egress is blocked — so this tool supplies three pieces and asks for the egress it needs:

1. `dns-shim.py` (root, `127.0.0.1:53`) answers `_v2-origintunneld._tcp.argotunnel.com` with the
   Cloudflare edge hostnames and forwards every other query to the upstreams in
   `/etc/resolv.conf`.
2. `relay.py` listens on `127.0.0.1:3129` and opens `CONNECT region1.v2.argotunnel.com:7844`
   (falling back to `region2`) through the sandbox proxy.
3. iptables redirects port `7844` to the relay and DNS from non-root users to the shim, and
   `TUNNEL_TRANSPORT_PROTOCOL=http2` is exported through `/etc/sandbox-persistent.sh` because
   QUIC over UDP is blocked.

Nothing runs until you ask for it. `enable` is the only command that changes the sandbox.

### Commands

```sh
sbx-t3-connect enable [--no-wait]   # approvals → helpers → t3 connect link
sbx-t3-connect status               # processes, nat rules, env, wrapper + t3 connect status
sbx-t3-connect disable              # unlink, stop, remove rules/env, restore cloudflared
```

- `enable` prints the egress hosts, fires a request at each so `sbx` raises the approval prompt,
  runs the setup, and links the environment. It does **not** restart `t3 serve`: that server belongs
  to T3 Desktop's `ssh-launch`, so restarting it from the CLI is a race. Restart T3 yourself once
  the helpers are up, wait about a minute, then check `status`.
- `status` exits 0 only when all four pieces are in place, so it is safe to use in scripts.
- `disable` unlinks the environment (any phone session drops immediately), deletes the nat rules
  it added, stops the helpers, removes the http2 export and puts the managed `cloudflared` back.
  The `sbx` network grants stay: remove them on the host with `sbx policy ls` and
  `sbx policy rm network --id <id>`.

### Install

Already part of the images built from
[`sbx-ollama-pi`](https://github.com/avoinea/sbx-ollama-pi) and
[`sbx-gemini-agy`](https://github.com/avoinea/sbx-gemini-agy) at `/opt/t3-connect`, linked as
`/usr/local/bin/sbx-t3-connect`. For any other sandbox, run the installer there:

```sh
sh sandbox/install.sh                     # /opt/t3-connect + /usr/local/bin
sh sandbox/install.sh --prefix ~/.t3-connect --bin ~/.local/bin
```

### Why the tunnel needs approvals

```text
clerk.t3.codes:443        device authorization
relay.t3.codes:443        environment link
region1.v2.argotunnel.com:7844
region2.v2.argotunnel.com:7844
h2.cftunnel.com:7844      no DNS record: only the TLS SNI can be approved
github.com:443, release-assets.githubusercontent.com:443
                          only while T3 downloads cloudflared
```

`h2.cftunnel.com` has no DNS record, so the `curl` that raises the prompts cannot reach it; its
approval appears when cloudflared first dials it. Approve what the TUI lists and re-run `enable`
if the first pass ends up short.

### When it stops working

- **Recreation loses the state**: `/home/agent/.t3` is on the container overlay. A restart keeps
  it, `sbx rm` does not. After a recreation run `enable`, then `t3 connect link --headless` once the
  helpers are up, then restart T3.
- **`removed from T3 Connect` or `pending server startup`**: the link was invalidated while the
  tunnel was down. Run `enable` again and restart T3 **without** stopping the helpers.
- **Reachability 403 or timeout**: the sandbox proxy is blocking the server's own probe to the
  tunnel hostname. The phone connects outside the proxy, so the tunnel can still work — approve the
  public hostname when `sbx` lists it, or restart T3 after restoring the helpers.
- **After a container restart without recreation**: the nat rules are gone. `status` says so; run
  `enable` again, and restart T3 only if the link reports a problem.

### Pausing it

```sh
sbx-t3-connect disable   # full revert, keeps the stored T3 authorization
sbx-t3-connect enable    # bring it back, then restart T3
```

`t3 connect logout` clears the authorization instead — do not use it for a temporary pause.

## Security notes

- Tailscale Serve exposes the configured HTTPS port to devices on your tailnet that are allowed by
  your Tailscale ACLs. On a shared/team tailnet, restrict access to that port via Tailscale ACLs
  and consider issuing narrower `--scope` values for mobile sessions instead of the full default
  set (which includes `filesystem:write` and `terminal:operate`).
- Pairing tokens expire after `--ttl`, but the authenticated mobile session persists until revoked.
  Inspect or revoke sessions and tokens inside the sandbox:

```sh
t3 auth session list --base-dir ~/.t3
t3 auth session revoke <session-id> --base-dir ~/.t3

t3 auth pairing list --base-dir ~/.t3
t3 auth pairing revoke <token-id> --base-dir ~/.t3
```

- The sandbox's own network policy is untouched. Whatever the agent inside the sandbox can reach
  stays exactly as before.
- The two halves are **not** equivalent. `sbx-t3-remote` stays inside your tailnet. `sbx-t3-connect`
  publishes the sandbox server through T3's cloud, reachable from anywhere while the environment is
  linked, guarded by a pairing token. On a sandbox holding credentials, prefer the former, or run
  `sbx-t3-connect disable` when you stop for the day.

## Troubleshooting

- **`tailscale CLI not found`**: the script checks `PATH` and
  `/Applications/Tailscale.app/Contents/MacOS/Tailscale`. Make sure the Tailscale app is installed
  and running.
- **`Tailscale MagicDNS hostname is empty`**: enable **MagicDNS** and **HTTPS Certificates** in
  your Tailscale admin console, then verify `tailscale status --json` shows a non-empty
  `Self.DNSName`.
- **`t3 serve is not listening`**: open the sandbox once in T3 Desktop so `ssh-launch` starts the
  server cleanly, or pass `--start-server` if you want a headless detached server.
- **`Tailscale Serve already has a route`**: pick another `--https-port`, run `sbx-t3-remote
  status`, or pass `--force` to intentionally replace the existing route.
- **Orphaned SSH tunnel after a forced kill (`kill -9`)**: run `sbx-t3-remote stop --https-port
  <port>` to terminate the tracked SSH process and remove the Tailscale Serve route.

## Development

```sh
make test    # mock end-to-end suites: stubs tailscale, ssh, sudo, iptables, pgrep, t3
make lint    # py_compile, bash -n, shellcheck
```

## License

MIT — see [LICENSE](LICENSE).
