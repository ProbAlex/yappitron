# Home server deployment

Two ways to run the backend, both built from the same image (`crates/yap-server/Dockerfile`):

1. **`compose.yml`** in this folder: Caddy (TLS) + gateway + Postgres, for a server that is
   reachable directly or through a TCP-passthrough VPS (see `../vps`).
2. **Add the services to an existing Docker Compose stack** that already has its own tunnel and
   proxy. You need three services: Postgres, the gateway, and (if you tunnel through a VPS with
   [frp](https://github.com/fatedier/frp)) an `frpc` that maps the gateway's port 8080 to a
   remote port on the VPS. Nothing needs to be published on a host port.

## Gateway settings

All settings are environment variables (see `.env.example`). The ones that matter:

| Variable | Notes |
|---|---|
| `YAP_DOMAIN` | The public hostname. It must equal the host people browse to: OPAQUE binds it into every login. |
| `YAP_SERVER_SECRET` | 32+ random bytes, base64. **Back it up separately from the database**: without it nobody can log in. |
| `YAP_WEB_DIR` | Serve the built web app (`just web-app`) from the gateway. |
| `SMTP_*` | A real SMTP relay for signup and reset codes. A relay that only accepts hardware alerts or a fixed recipient will not work. |

## What the reverse proxy in front of the gateway must do

The gateway speaks plain HTTP (and WebSocket on `/ws`) and expects something in front of it to
provide TLS. That proxy must:

- **Append the real client address to `X-Forwarded-For` from a trusted hop only.** The gateway uses
  the LAST entry, only for in-memory rate limits. If the header is missing, every visitor shares one
  rate-limit bucket (so a few signups lock everyone out). When Caddy sits behind HAProxy on the VPS
  over TCP passthrough, enable `proxy_protocol` restricted to the WireGuard subnet (as in
  `caddy/Caddyfile`) so Caddy sees the true client IP directly. When Caddy sits behind an L7 reverse
  proxy instead, configure Caddy's global `servers { trusted_proxies static <proxy-ip-or-cidr> }`
  option so Caddy trusts `X-Forwarded-For` only from that proxy and rejects spoofed client headers.
  Never forward an untrusted `{http.request.header.X-Forwarded-For}` header directly with
  `header_up`.
- **Pass WebSocket upgrades** on `/ws` and allow long-lived connections (live typing and
  delivery run over it).
- **Not log requests.** The server keeps no metadata logs; a proxy that does defeats that.
- Send HSTS (the gateway sets the other security headers itself).
- **Leave `Cache-Control` alone.** The gateway sends `Cache-Control: no-cache` with the web app's
  files, so browsers ask for a new version on every load (a cheap 304 when nothing changed). The app
  files have no version in their names, so a proxy that adds `max-age` or `immutable` would keep old
  builds on people's phones for days after an update.

## Push notifications (optional)

Push needs outbound HTTPS from the gateway to the push services: the browser vendors' push hosts
(Mozilla, Google and Apple, depending on the browser), and for the native apps `fcm.googleapis.com`
and `oauth2.googleapis.com`. Nothing else is needed, and nothing inbound. The gateway's container
must be able to resolve those names. Pushes are never logged. Setup, including the Firebase service
account for the apps, is in [PUSH.md](../../docs/PUSH.md).

## Group calls (optional)

Calls run on a LiveKit SFU (`livekit/livekit-server:v1.14.0`, the `livekit` compose service). It
forwards media that the clients encrypt themselves, so it needs no keys from you. Calls are off
until you turn them on. To enable them:

1. Generate a key pair: a key of letters and digits, and a secret of at least 32 characters (for
   example `openssl rand -hex 32`). Put both in `.env` as `YAP_LIVEKIT_KEY` and
   `YAP_LIVEKIT_SECRET`, with `YAP_CALLS=on`.
2. Set `LIVEKIT_NODE_IP` to the address clients dial for media: the public address of the VPS
   when frp fronts the server, or this server's own public address otherwise. Clients connect to
   it directly, so it must be reachable from the internet and must not be a private address.
3. Forward the media ports (see below) and start the stack with the profile:
   `docker compose -f compose.yml --env-file .env --profile calls up -d --build`.

The web app reaches the SFU only through the gateway (`/rtc` and `/rtc/validate` on the same
origin, which Caddy routes to the gateway). Nothing else of the SFU is exposed: its signalling
port stays inside the compose network.

### Ports

| Port | Protocol | Where | Why |
|---|---|---|---|
| 7881 | TCP | this server, forwarded from the VPS | ICE over TCP, for networks that block UDP |
| 7882 | UDP | this server, forwarded from the VPS | all media (preferred) |

Both must be open on the path from the internet to this server, and the same numbers must be
forwarded on the VPS. `LIVEKIT_NODE_IP` is the address clients use, so it is the VPS address when
frp is in front.

### frp example (VPS and home side)

These lines are an EXAMPLE only. `../vps` runs HAProxy for port 443, which cannot carry UDP, so the
media ports need frp (or another UDP-capable forwarder). Adapt them to your setup. Home (`frpc.toml`), one proxy per port and per protocol:

```toml
[[proxies]]
name = "livekit-tcp"
type = "tcp"
localIP = "127.0.0.1"
localPort = 7881
remotePort = 7881

[[proxies]]
name = "livekit-udp"
type = "udp"
localIP = "127.0.0.1"
localPort = 7882
remotePort = 7882
```

Also open 7881/tcp and 7882/udp in the VPS firewall. Media over frp is relayed through a TCP tunnel
for UDP, so loss there costs more than on a direct connection. TCP alone is the fallback that was
tested on the spike; it works.

### Privacy

- The SFU logs at `warn` only (`livekit.yaml`). The config has no webhooks and no participant or room
  logging. Do not raise the level: info and debug lines name participants.
- Nothing about calls is stored: no room list, no participant list, no call record. The gateway
  keeps rate-limit counters in memory only.
- The SFU sees who connects to a room, by device id, and the address they connect from. Media is
  encrypted end to end. See [THREAT_MODEL.md](../../docs/THREAT_MODEL.md).
- The SFU's signalling port is not published and the gateway does not log requests (as before).

