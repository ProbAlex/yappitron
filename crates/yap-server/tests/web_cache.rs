//! The web app's files must be revalidated on every load, or a browser can keep showing an old
//! build for days after an update. Needs no database: only `serve_web` is exercised.

use axum::Router;
use axum::body::Body;
use axum::http::{Request, StatusCode, header};
use tower::ServiceExt;
use yap_server::serve_web;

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
        // The security headers are still there.
        assert!(
            res.headers().contains_key(header::CONTENT_SECURITY_POLICY),
            "{path}"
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
