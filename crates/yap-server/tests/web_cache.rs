//! The web app's files must be revalidated on every load, or a browser can keep showing an old
//! build for days after an update. Needs no database: only `serve_web` is exercised.

use axum::Router;
use axum::body::Body;
use axum::http::{Request, StatusCode, header};
use tower::ServiceExt;
use yap_server::{serve_web, serve_web_for_domain};

fn app_dir() -> std::path::PathBuf {
    let dir = std::env::temp_dir().join(format!("yap-web-cache-{}", uuid::Uuid::new_v4()));
    std::fs::create_dir_all(&dir).unwrap();
    std::fs::write(dir.join("index.html"), "<!doctype html><title>app</title>").unwrap();
    std::fs::write(dir.join("main.dart.js"), "console.log('app')").unwrap();
    dir
}

async fn get(
    app: &Router,
    path: &str,
    extra: Option<(&str, String)>,
) -> axum::http::Response<Body> {
    let mut req = Request::builder().uri(path);
    if let Some((k, v)) = extra {
        req = req.header(k, v);
    }
    app.clone()
        .oneshot(req.body(Body::empty()).unwrap())
        .await
        .unwrap()
}

#[tokio::test]
async fn app_files_are_revalidated_on_every_load() {
    let dir = app_dir();
    let app = serve_web(Router::new(), &dir);

    for path in [
        "/",
        "/index.html",
        "/main.dart.js",
        "/some/route/the/app/handles",
    ] {
        let res = get(&app, path, None).await;
        assert_eq!(res.status(), StatusCode::OK, "{path}");
        assert_eq!(res.headers()[header::CACHE_CONTROL], "no-cache", "{path}");
        let csp = res.headers()[header::CONTENT_SECURITY_POLICY]
            .to_str()
            .unwrap();
        assert!(
            csp.contains("connect-src 'self' blob: wss:;"),
            "{path}: unexpected CSP: {csp}"
        );
    }

    // Revalidation is cheap: an unchanged file answers 304, and keeps the header.
    let first = get(&app, "/main.dart.js", None).await;
    let modified = first.headers()[header::LAST_MODIFIED]
        .to_str()
        .unwrap()
        .to_string();
    let again = get(&app, "/main.dart.js", Some(("if-modified-since", modified))).await;
    assert_eq!(again.status(), StatusCode::NOT_MODIFIED);
    assert_eq!(again.headers()[header::CACHE_CONTROL], "no-cache");

    std::fs::remove_dir_all(&dir).unwrap();
}

#[tokio::test]
async fn csp_connect_src_includes_blob_for_all_domains() {
    let dir = app_dir();

    let prod = serve_web_for_domain(Router::new(), &dir, "yap.example.com");
    let res = get(&prod, "/", None).await;
    let csp = res.headers()[header::CONTENT_SECURITY_POLICY]
        .to_str()
        .unwrap();
    assert!(
        csp.contains("connect-src 'self' blob: wss://yap.example.com;"),
        "unexpected prod CSP: {csp}"
    );

    for host in ["localhost", "127.0.0.1"] {
        let local = serve_web_for_domain(Router::new(), &dir, host);
        let res = get(&local, "/", None).await;
        let csp = res.headers()[header::CONTENT_SECURITY_POLICY]
            .to_str()
            .unwrap();
        assert!(
            csp.contains(&format!(
                "connect-src 'self' blob: wss://{host}:* ws://{host}:*;"
            )),
            "unexpected local CSP for {host}: {csp}"
        );
    }

    std::fs::remove_dir_all(&dir).unwrap();
}

#[tokio::test]
async fn other_routes_keep_their_own_cache_headers() {
    let dir = app_dir();
    let api = Router::new().route(
        "/api/thing",
        axum::routing::get(|| async { ([(header::CACHE_CONTROL, "private, max-age=60")], "x") }),
    );
    let app = serve_web(api, &dir);
    let res = get(&app, "/api/thing", None).await;
    assert_eq!(res.headers()[header::CACHE_CONTROL], "private, max-age=60");
    assert!(res.headers().contains_key(header::CONTENT_SECURITY_POLICY));
    std::fs::remove_dir_all(&dir).unwrap();
}

#[tokio::test]
async fn immutable_assets_and_compression_work_without_breaking_entrypoints() {
    use http_body_util::BodyExt;

    let dir = app_dir();
    std::fs::create_dir_all(dir.join("fonts/s/notosans/v39")).unwrap();
    std::fs::create_dir_all(dir.join("canvaskit")).unwrap();
    std::fs::create_dir_all(dir.join("assets/fonts")).unwrap();
    std::fs::create_dir_all(dir.join("assets/assets/fonts")).unwrap();
    std::fs::create_dir_all(dir.join("assets/packages/cupertino_icons/assets")).unwrap();
    std::fs::create_dir_all(dir.join("yap_wasm")).unwrap();

    let big_js = "console.log('yappitron');\n".repeat(40);
    std::fs::write(dir.join("main.dart.js"), &big_js).unwrap();
    std::fs::write(dir.join("sw.js"), "// service worker\n".repeat(20)).unwrap();
    std::fs::write(dir.join("e2ee.worker.dart.js"), "// worker\n".repeat(20)).unwrap();
    std::fs::write(dir.join("yap_wasm/yap_wasm.wasm"), vec![0u8; 512]).unwrap();

    // Unversioned assets (must be no-cache so updates never serve stale icons/runtimes).
    std::fs::write(dir.join("fonts/Figtree.woff2"), vec![1u8; 256]).unwrap();
    std::fs::write(dir.join("canvaskit/canvaskit.js"), &big_js).unwrap();
    std::fs::write(
        dir.join("assets/fonts/MaterialIcons-Regular.otf"),
        vec![2u8; 256],
    )
    .unwrap();
    std::fs::write(
        dir.join("assets/assets/fonts/Figtree-Regular.ttf"),
        vec![3u8; 256],
    )
    .unwrap();
    std::fs::write(
        dir.join("assets/packages/cupertino_icons/assets/CupertinoIcons.ttf"),
        vec![4u8; 256],
    )
    .unwrap();
    // Invalid fingerprint shapes must stay no-cache too.
    std::fs::write(
        dir.join("assets/fonts/MaterialIcons-Regular.1234567.otf"),
        vec![2u8; 256],
    )
    .unwrap();
    std::fs::write(
        dir.join("assets/fonts/MaterialIcons-Regular.DEADBEEF.otf"),
        vec![2u8; 256],
    )
    .unwrap();
    std::fs::write(
        dir.join("assets/fonts/NotAFont.deadbeef.js"),
        b"console.log(1)",
    )
    .unwrap();

    // Content-addressed / versioned fonts (immutable).
    std::fs::write(
        dir.join("fonts/s/notosans/v39/slice-01.woff2"),
        vec![5u8; 256],
    )
    .unwrap();
    std::fs::write(
        dir.join("assets/fonts/MaterialIcons-Regular.deadbeef.otf"),
        vec![6u8; 256],
    )
    .unwrap();
    std::fs::write(
        dir.join("assets/assets/fonts/Figtree-Regular.01234567.ttf"),
        vec![7u8; 256],
    )
    .unwrap();
    std::fs::write(
        dir.join("assets/packages/cupertino_icons/assets/CupertinoIcons.abcdef0123.ttf"),
        vec![8u8; 256],
    )
    .unwrap();
    std::fs::write(
        dir.join("assets/fonts/Emoji.89abcdef.woff2"),
        vec![9u8; 256],
    )
    .unwrap();

    // Precompressed Brotli sibling is served directly with Vary: accept-encoding.
    std::fs::write(dir.join("canvaskit/canvaskit.js.br"), b"precompressed-br").unwrap();

    let app = serve_web(Router::new(), &dir);

    for path in [
        "/fonts/s/notosans/v39/slice-01.woff2",
        "/assets/fonts/MaterialIcons-Regular.deadbeef.otf",
        "/assets/assets/fonts/Figtree-Regular.01234567.ttf",
        "/assets/packages/cupertino_icons/assets/CupertinoIcons.abcdef0123.ttf",
        "/assets/fonts/Emoji.89abcdef.woff2",
    ] {
        let res = get(&app, path, None).await;
        assert_eq!(res.status(), StatusCode::OK, "{path}");
        assert_eq!(
            res.headers()[header::CACHE_CONTROL],
            "public, max-age=31536000, immutable",
            "{path}"
        );
    }

    let br_pre = get(
        &app,
        "/canvaskit/canvaskit.js",
        Some(("accept-encoding", "br, gzip".into())),
    )
    .await;
    assert_eq!(br_pre.status(), StatusCode::OK);
    assert_eq!(br_pre.headers()[header::CACHE_CONTROL], "no-cache");
    assert_eq!(br_pre.headers()[header::CONTENT_ENCODING], "br");
    assert_eq!(
        br_pre.headers()[header::VARY]
            .to_str()
            .unwrap()
            .to_ascii_lowercase(),
        "accept-encoding"
    );
    assert_eq!(
        br_pre
            .into_body()
            .collect()
            .await
            .unwrap()
            .to_bytes()
            .as_ref(),
        b"precompressed-br"
    );

    // Entrypoints, unversioned fonts/canvaskit/packages, invalid fingerprints, and missing paths
    // under immutable prefixes (falling back to index.html) all stay no-cache.
    for path in [
        "/main.dart.js",
        "/sw.js",
        "/e2ee.worker.dart.js",
        "/yap_wasm/yap_wasm.wasm",
        "/canvaskit/canvaskit.js",
        "/fonts/Figtree.woff2",
        "/assets/fonts/MaterialIcons-Regular.otf",
        "/assets/assets/fonts/Figtree-Regular.ttf",
        "/assets/packages/cupertino_icons/assets/CupertinoIcons.ttf",
        "/assets/fonts/MaterialIcons-Regular.1234567.otf",
        "/assets/fonts/MaterialIcons-Regular.DEADBEEF.otf",
        "/assets/fonts/NotAFont.deadbeef.js",
        "/fonts/s/notosans/v39/missing.woff2",
        "/assets/fonts/Missing.deadbeef.otf",
    ] {
        let res = get(&app, path, None).await;
        assert_eq!(res.status(), StatusCode::OK, "{path}");
        assert_eq!(res.headers()[header::CACHE_CONTROL], "no-cache", "{path}");
    }

    // On-the-fly compression works for gzip, br, and zstd without precompressed siblings.
    for encoding in ["gzip", "br", "zstd"] {
        let res = get(
            &app,
            "/main.dart.js",
            Some(("accept-encoding", encoding.into())),
        )
        .await;
        assert_eq!(res.status(), StatusCode::OK, "{encoding}");
        assert_eq!(
            res.headers()
                .get(header::CONTENT_ENCODING)
                .and_then(|v| v.to_str().ok()),
            Some(encoding),
            "expected {encoding} content-encoding"
        );
        let compressed = res.into_body().collect().await.unwrap().to_bytes();
        assert!(
            compressed.len() < big_js.len(),
            "{encoding} compressed size {} should be smaller than {}",
            compressed.len(),
            big_js.len()
        );
    }

    std::fs::remove_dir_all(&dir).unwrap();
}
