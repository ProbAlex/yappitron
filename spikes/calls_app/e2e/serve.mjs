// Test server: serves the Flutter web build with the production-like strict CSP and
// reverse-proxies WebSocket upgrades (signalling, /rtc) to the LiveKit container, so the
// browser sees one origin, as it will behind the real reverse proxy.
// Usage: node serve.mjs <port> [buildDir] ; env CSP overrides the header (for experiments).
import http from 'node:http';
import net from 'node:net';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const here = path.dirname(fileURLToPath(import.meta.url));
const port = Number(process.argv[2] ?? 8080);
const root = path.resolve(process.argv[3] ?? path.join(here, '..', 'build', 'web'));
const lkPort = Number(process.env.LK_PORT ?? 17880);
const DEFAULT_CSP =
  "default-src 'self'; script-src 'self' 'wasm-unsafe-eval'; style-src 'self' 'unsafe-inline'; " +
  "img-src 'self' data: blob:; media-src 'self' blob:; connect-src 'self'; worker-src 'self' blob:";
const CSP = process.env.CSP ?? DEFAULT_CSP;

const types = {
  '.html': 'text/html; charset=utf-8', '.js': 'text/javascript; charset=utf-8',
  '.mjs': 'text/javascript; charset=utf-8', '.wasm': 'application/wasm', '.json': 'application/json',
  '.css': 'text/css', '.png': 'image/png', '.ico': 'image/x-icon', '.otf': 'font/otf',
  '.ttf': 'font/ttf', '.svg': 'image/svg+xml', '.map': 'application/json', '.bin': 'application/octet-stream',
};

const server = http.createServer((req, res) => {
  const urlPath = decodeURIComponent(new URL(req.url, 'http://x').pathname);
  let file = path.join(root, urlPath === '/' ? 'index.html' : urlPath);
  if (!file.startsWith(root) || !fs.existsSync(file) || fs.statSync(file).isDirectory()) {
    file = path.join(root, 'index.html');
  }
  res.writeHead(200, {
    'Content-Type': types[path.extname(file)] ?? 'application/octet-stream',
    'Content-Security-Policy': CSP,
    'Cache-Control': 'no-cache',
  });
  fs.createReadStream(file).pipe(res);
});

// Raw TCP splice for WebSocket upgrades: replay the original request head to LiveKit.
server.on('upgrade', (req, socket, head) => {
  const upstream = net.connect(lkPort, '127.0.0.1', () => {
    const headLines = [`${req.method} ${req.url} HTTP/${req.httpVersion}`];
    for (let i = 0; i < req.rawHeaders.length; i += 2) {
      headLines.push(`${req.rawHeaders[i]}: ${req.rawHeaders[i + 1]}`);
    }
    upstream.write(headLines.join('\r\n') + '\r\n\r\n');
    if (head && head.length) upstream.write(head);
    socket.pipe(upstream).pipe(socket);
  });
  upstream.on('error', () => socket.destroy());
  socket.on('error', () => upstream.destroy());
});

server.listen(port, '127.0.0.1', () => console.log(`serving ${root} on ${port} (LiveKit ${lkPort})`));
