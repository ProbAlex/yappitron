#!/usr/bin/env bash
# The full local verification, the same steps CI runs. Each stage can be selected:
#
#   scripts/check.sh              everything
#   scripts/check.sh rust app     only those stages
#
# Stages: lint rust server wasm app web e2e calls webkit
# `webkit` (not in the default list) runs the iPhone media spec in WebKit, in Docker; it needs the web stage first.
# `calls` (not in the default list) runs the call specs against a real LiveKit SFU with headed Chromium
# on a virtual X display, so it needs Docker and Xvfb (see docs/CALLS.md).
# YAP_SLOT=n gives this checkout its own Postgres containers and ports, so several checkouts
# can run the suite at the same time.
set -euo pipefail
cd "$(dirname "$0")/.."
export PATH="$HOME/dev/flutter/bin:$HOME/.cargo/bin:$PATH"
stages=("$@"); [ ${#stages[@]} -gt 0 ] || stages=(lint rust server wasm app web e2e)
want() { local s; for s in "${stages[@]}"; do [ "$s" = "$1" ] && return 0; done; return 1; }
step() { printf '\n=== %s ===\n' "$*"; }

if want lint; then
  step "cargo fmt + clippy"; cargo fmt --all -- --check; cargo clippy --workspace --all-targets -- -D warnings
  step "flutter analyze"; (cd app && flutter pub get >/dev/null && flutter analyze)
fi
if want rust; then step "cargo test"; cargo test --workspace; fi
if want server; then step "server integration tests"; just_test_server() {
    local slot=${YAP_SLOT:-0} pg port
    pg=yap-test-pg-$slot; port=$((54329 + slot * 10))
    docker rm -f "$pg" >/dev/null 2>&1 || true
    docker run -d --rm --name "$pg" -e POSTGRES_PASSWORD=test -e POSTGRES_DB=yaptest -p 127.0.0.1:$port:5432 --tmpfs /var/lib/postgresql/data postgres:17-alpine >/dev/null
    trap 'docker rm -f "$pg" >/dev/null 2>&1 || true' RETURN
    until docker exec "$pg" pg_isready -U postgres -d yaptest >/dev/null 2>&1; do sleep 1; done
    TEST_DATABASE_URL=postgres://postgres:test@127.0.0.1:$port/yaptest cargo test -p yap-server
  }; just_test_server; fi
if want wasm; then step "core tests inside WASM"; cargo test -p yap-core --target wasm32-unknown-unknown --test wasm; fi
if want app; then
  step "dart tests (real core over FFI)"
  cargo build -p yap-ffi
  (cd app && YAP_NATIVE_LIB="$(pwd)/../target/debug/libyap_ffi.so" flutter test)
fi
if want web; then
  step "web app"
  cargo build -p yap-wasm --target wasm32-unknown-unknown --profile release-wasm
  wasm-bindgen --target web --no-typescript --out-dir app/web/yap_wasm target/wasm32-unknown-unknown/release-wasm/yap_wasm.wasm
  (cd app && flutter pub get >/dev/null && tool/build_worker.sh && flutter build web --release --no-web-resources-cdn --csp)
  scripts/fetch-web-fonts.sh
  find app/build/web -type f \( -name '*.js' -o -name '*.wasm' -o -name '*.json' -o -name '*.svg' -o -name '*.html' \) -exec gzip -9 -k -f {} +
fi
if want e2e; then
  step "browser + native end-to-end"
  [ -d e2e/node_modules ] || (cd e2e && npm ci && npx playwright install chromium)
  e2e/run.sh
fi
if want webkit; then
  step "webkit: iPhone media in WebKit (iPhone 14 profile, Playwright's Docker image)"
  command -v docker >/dev/null || { echo "stage webkit needs Docker (see docs/CALLS.md, iPhone media)" >&2; exit 1; }
  [ -f app/build/web/index.html ] || { echo "stage webkit needs the web app: run stage web first" >&2; exit 1; }
  [ -d e2e/node_modules ] || (cd e2e && npm ci)
  YAP_E2E_WEBKIT=1 E2E_ONLY=web e2e/run.sh tests/iphone-media.spec.ts
fi
if want calls; then
  step "calls: browser calls through a real LiveKit SFU"
  command -v Xvfb >/dev/null || { echo "stage calls needs Xvfb (apt install xvfb)" >&2; exit 1; }
  [ -f app/build/web/e2ee.worker.dart.js ] && [ -f app/build/web/index.html ] || (cd app && flutter pub get >/dev/null && tool/build_worker.sh && flutter build web --release --no-web-resources-cdn --csp)
  [ -d e2e/node_modules ] || (cd e2e && npm ci && npx playwright install chromium)
  # A display of its own per slot, so checkouts do not share one. Wayland is kept out of the browser.
  DISPLAY_NUM=$((100 + ${YAP_SLOT:-0}))
  Xvfb ":$DISPLAY_NUM" -screen 0 2560x1000x24 -nolisten tcp >/dev/null 2>&1 &
  XVFB_PID=$!
  trap 'kill $XVFB_PID 2>/dev/null || true' EXIT
  sleep 1
  env -u WAYLAND_DISPLAY -u XDG_SESSION_TYPE DISPLAY=":$DISPLAY_NUM" YAP_E2E_CALLS=1 E2E_ONLY=web e2e/run.sh tests/calls.spec.ts
fi
printf '\nall selected stages passed: %s\n' "${stages[*]}"
