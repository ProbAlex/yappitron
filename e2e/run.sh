#!/usr/bin/env bash
# Runs the browser end-to-end tests against a real gateway and a throwaway Postgres.
#
# Needs: Docker, a built web app (`just web-app`), and Playwright's Chromium
# (`cd e2e && npm install && npx playwright install chromium`).
# YAP_E2E_CALLS=1 also starts a loopback LiveKit SFU (yap-livekit-e2e-<slot>) and turns calls on.
# YAP_E2E_WEBKIT=1 runs the web tests in WebKit (Playwright's Docker image, iPhone 14 profile).
set -euo pipefail

cd "$(dirname "$0")/.."
ROOT=$(pwd)
# YAP_SLOT lets several checkouts run the suite at the same time without sharing a database or a port.
SLOT=${YAP_SLOT:-0}
PG=yap-e2e-pg-$SLOT
PGPORT=$((54330 + SLOT * 10))
PORT=${E2E_PORT:-$((18090 + SLOT * 10))}
WORK=$(mktemp -d)
MAIL="$WORK/mail.jsonl"
GATEWAY_PID=""
# One secret for every gateway start of this run: the server keeps its OPAQUE setup in the database,
# sealed under this secret, so a restart needs the same value.
SERVER_SECRET=$(openssl rand -base64 48)

stop_gateway() {
  [ -n "$GATEWAY_PID" ] && kill "$GATEWAY_PID" 2>/dev/null || true
  [ -n "$GATEWAY_PID" ] && wait "$GATEWAY_PID" 2>/dev/null || true
  GATEWAY_PID=""
}
LK=yap-livekit-e2e-$SLOT   # only with YAP_E2E_CALLS=1

cleanup() {
  stop_gateway
  docker rm -f "$PG" >/dev/null 2>&1 || true
  docker rm -f "$LK" >/dev/null 2>&1 || true
  rm -rf "$WORK"
}
trap cleanup EXIT

# The gateway's rate limits are in memory, so each native test file gets a fresh gateway (the
# suite would otherwise use up the per-hour sign-up limits of one address).
start_gateway() {
  stop_gateway
  DATABASE_URL=postgres://postgres:e2e@127.0.0.1:$PGPORT/yape2e \
  YAP_BIND=127.0.0.1:$PORT \
  YAP_DOMAIN=127.0.0.1 \
  YAP_SERVER_SECRET="$SERVER_SECRET" \
  YAP_DEV_MAIL_FILE="$MAIL" \
  YAP_CODE_LIMIT_PER_IP=1000 \
  YAP_BLOB_DIR="$WORK/blobs" \
  YAP_DEV_LINK_PREVIEW_PRIVATE=1 \
  YAP_DEV_PUSH_ALLOW_HTTP=1 \
  YAP_WEB_DIR="$ROOT/app/build/web" \
  RUST_LOG=warn \
    ./target/debug/yap-server >"$WORK/gateway.log" 2>&1 &
  GATEWAY_PID=$!
  until curl -fs "http://127.0.0.1:$PORT/healthz" >/dev/null 2>&1; do
    if ! kill -0 "$GATEWAY_PID" 2>/dev/null; then
      echo "the gateway exited during start-up:" >&2
      cat "$WORK/gateway.log" >&2
      exit 1
    fi
    sleep 0.5
  done
}

[ -f app/build/web/index.html ] || { echo "build the web app first: just web-app" >&2; exit 1; }

docker rm -f "$PG" >/dev/null 2>&1 || true
docker run -d --rm --name "$PG" -e POSTGRES_PASSWORD=e2e -e POSTGRES_DB=yape2e \
  -p 127.0.0.1:$PGPORT:5432 --tmpfs /var/lib/postgresql/data postgres:17-alpine >/dev/null
until docker exec "$PG" pg_isready -U postgres -d yape2e >/dev/null 2>&1; do sleep 1; done

cargo build -p yap-server

# Calls (YAP_E2E_CALLS=1): a loopback-only LiveKit SFU with this checkout's slot ports and a fresh
# key pair. Config is the deploy template with this slot's media ports; NODE_IP is 127.0.0.1.
if [ "${YAP_E2E_CALLS:-0}" = 1 ]; then
  LK=$LK
  LK_PORT=$((17880 + SLOT * 10)); LK_TCP=$((LK_PORT + 1)); LK_UDP=$((LK_PORT + 2))
  LK_KEY=APIlocal$(openssl rand -hex 4)
  LK_SECRET=$(openssl rand -hex 32)
  sed -e "s/^  tcp_port: .*/  tcp_port: $LK_TCP/" -e "s/^  udp_port: .*/  udp_port: $LK_UDP/" \
    "$ROOT/deploy/home/livekit/livekit.yaml" > "$WORK/livekit.yaml"
  docker rm -f "$LK" >/dev/null 2>&1 || true
  docker run -d --rm --name "$LK" \
    -p 127.0.0.1:$LK_PORT:7880/tcp -p 127.0.0.1:$LK_TCP:$LK_TCP/tcp -p 127.0.0.1:$LK_UDP:$LK_UDP/udp \
    -e LIVEKIT_KEYS="$LK_KEY: $LK_SECRET" -e NODE_IP=127.0.0.1 \
    -v "$WORK/livekit.yaml:/etc/livekit.yaml:ro,Z" \
    livekit/livekit-server:v1.14.0 --config /etc/livekit.yaml >/dev/null
  until curl -fs "http://127.0.0.1:$LK_PORT/" >/dev/null 2>&1; do sleep 0.5; done
fi
if [ "${YAP_E2E_CALLS:-0}" = 1 ]; then
  export YAP_CALLS=on YAP_LIVEKIT_KEY="$LK_KEY" YAP_LIVEKIT_SECRET="$LK_SECRET"
  export YAP_LIVEKIT_INTERNAL="http://127.0.0.1:$LK_PORT"
fi
# The server's domain must equal the host the browser uses: OPAQUE binds it into the login.
# YAP_CODE_LIMIT_PER_IP is raised because the whole suite signs up more accounts per hour from one
# address than the default of 10 allows.

# E2E_ONLY=web or E2E_ONLY=native runs just one half (extra arguments go to Playwright).
STATUS=0
set +e
if [ "${E2E_ONLY:-all}" != native ]; then
  start_gateway
  if [ "${YAP_E2E_WEBKIT:-0}" = 1 ]; then
    # WebKit (the iPhone 14 profile, see playwright.webkit.config.ts) in Playwright's own image for
    # the version in e2e/package.json. Host network, so the browser reaches this gateway; the e2e
    # folder and the mail file are mounted at the same paths. Runs as this user, so no files change owner.
    PW_VERSION=$(sed -n 's/.*"version": "\([^"]*\)".*/\1/p' e2e/node_modules/@playwright/test/package.json | head -1)
    docker run --rm --network host --ipc=host --user "$(id -u):$(id -g)" -e HOME=/tmp \
      -e E2E_URL="http://127.0.0.1:$PORT" -e E2E_MAIL_FILE="$MAIL" \
      -v "$ROOT/e2e:$ROOT/e2e:Z" -v "$WORK:$WORK:Z" -w "$ROOT/e2e" \
      "mcr.microsoft.com/playwright:v$PW_VERSION-noble" \
      npx playwright test --config playwright.webkit.config.ts "$@" || STATUS=1
  else
    (cd e2e && E2E_URL="http://127.0.0.1:$PORT" E2E_MAIL_FILE="$MAIL" npx playwright test "$@") || STATUS=1
  fi
  stop_gateway
fi
if [ "${E2E_ONLY:-all}" != web ]; then
  # The same flows, driven through the Dart app logic on the VM with the real Rust core over FFI.
  command -v flutter >/dev/null || export PATH="$HOME/dev/flutter/bin:$PATH"
  cargo build -p yap-ffi
  # Each native file owns its database as well as its gateway. Some fixtures simulate older
  # accounts by changing entire tables; sharing the browser or other native fixtures changes
  # those tests' starting state.
  for f in app/test/e2e_*_test.dart; do
    docker exec "$PG" psql -v ON_ERROR_STOP=1 -U postgres -d postgres -c 'DROP DATABASE yape2e WITH (FORCE)' >/dev/null || exit 1
    docker exec "$PG" psql -v ON_ERROR_STOP=1 -U postgres -d postgres -c 'CREATE DATABASE yape2e' >/dev/null || exit 1
    rm -rf "$WORK/blobs"
    : > "$MAIL"
    start_gateway
    (cd app && YAP_E2E_SERVER="http://127.0.0.1:$PORT" YAP_E2E_MAIL_FILE="$MAIL" YAP_E2E_PG="$PG" YAP_E2E_BLOB_DIR="$WORK/blobs" \
      YAP_NATIVE_LIB="$ROOT/target/debug/libyap_ffi.so" flutter test "test/${f#app/test/}") || STATUS=1
    if [ $STATUS -ne 0 ]; then echo "--- gateway log ---"; cat "$WORK/gateway.log"; fi
    stop_gateway
  done
fi
if [ $STATUS -ne 0 ]; then echo "--- gateway log ---"; cat "$WORK/gateway.log"; fi
exit $STATUS
