#!/usr/bin/env bash
# The full local verification, the same steps CI runs. Each stage can be selected:
#
#   scripts/check.sh              everything
#   scripts/check.sh rust app     only those stages
#
# Stages: lint rust server wasm app web e2e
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
  cargo build -p yap-wasm --target wasm32-unknown-unknown --release
  wasm-bindgen --target web --no-typescript --out-dir app/web/yap_wasm target/wasm32-unknown-unknown/release/yap_wasm.wasm
  (cd app && flutter pub get >/dev/null && tool/build_worker.sh && flutter build web --release --no-web-resources-cdn --csp)
  scripts/fetch-web-fonts.sh
fi
if want e2e; then
  step "browser + native end-to-end"
  [ -d e2e/node_modules ] || (cd e2e && npm ci && npx playwright install chromium)
  e2e/run.sh
fi
printf '\nall selected stages passed: %s\n' "${stages[*]}"
