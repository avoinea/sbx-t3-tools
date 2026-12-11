# sbx-t3-tools

Remote access to a [T3 Code](https://t3.codes) server running inside a
[Docker Sandbox](https://docs.docker.com/ai/sandboxes/) (`sbx`).

Two halves, one goal — reaching the sandbox from a phone or another machine:

| Half | Runs on | What it does |
|------|---------|--------------|
| `bin/sbx-t3-remote` | your host | Exposes the sandbox's `t3 serve` over Tailscale Serve through an SSH local port forward |
| `sandbox/` | inside the sandbox | *(planned)* makes T3 Connect's own tunnel work through the `sbx` egress proxy, opt-in per sandbox |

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
make test    # mock end-to-end suite: stubs tailscale and ssh, no real tunnel
make lint    # bash -n + shellcheck
```

## License

MIT — see [LICENSE](LICENSE).
