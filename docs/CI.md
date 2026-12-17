# Continuous integration

Workflow: `.github/workflows/ci.yml`. It runs on every pull request and on every push to `main` and
`preproduction`. Each stage is its own job, so they run in parallel:

| Job | What it runs | Local equivalent |
|---|---|---|
| `lint` | `cargo fmt --check`, `cargo clippy -D warnings`, `flutter analyze` | `scripts/check.sh lint` |
| `rust` | `cargo test --workspace` | `scripts/check.sh rust` |
| `server` | `yap-server` integration tests against a Postgres 17 service container | `scripts/check.sh server` |
| `wasm` | core tests inside WebAssembly under Node | `scripts/check.sh wasm` |
| `app` | `yap-ffi` built, then `flutter test` over FFI | `scripts/check.sh app` |
| `e2e` | web app build, then `e2e/run.sh` (Playwright + native Dart e2e) | `scripts/check.sh web e2e` |

Toolchain versions are pinned in the workflow `env` block: Rust 1.99.0 and Flutter 3.50.0 (the
versions used on the dev machine). `wasm-bindgen-cli` is installed at the exact version in
`Cargo.lock`. Caches: Swatinem/rust-cache per job, and the Flutter and npm caches.

Runs for the same branch cancel the older run when a pull request is updated. Runs on `main` and
`preproduction` are never cancelled. The e2e job retries failed Playwright tests twice (CI only);
retries are recorded in the log as `retry #1`. Failed e2e runs upload `playwright-results` (traces,
screenshots, report) as an artifact.

## Running the same checks locally

```sh
scripts/check.sh               # everything
scripts/check.sh rust app      # selected stages
YAP_SLOT=1 scripts/check.sh server   # its own Postgres container and port
```

## Adding a test

- Rust unit tests: add a `#[test]` in the crate. They run in the `rust` job.
- Server integration tests: add a file under `crates/yap-server/tests/`. Use the helpers in
  `tests/common/mod.rs`; they read `TEST_DATABASE_URL` and skip with a notice if it is unset.
- Core tests in WebAssembly: add to `crates/yap-core/tests/wasm.rs`.
- Dart tests: add a file under `app/test/`. `flutter test` runs everything there.
- Browser tests: add a file under `e2e/tests/` (Playwright, `e2e/run.sh` starts the gateway).
