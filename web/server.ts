/**
 * Static server for web/dist (run `bun run web/build.ts` first).
 *
 *   bun run web/server.ts            → http://127.0.0.1:4195
 *   PORT=8080 HOST=0.0.0.0 bun run web/server.ts
 *
 * Serves pre-compressed .br / .gz siblings when the client accepts them, sends
 * application/wasm for the engine, and caches hashed files for a year.
 * Production serves the same files with the same headers from web/deploy/Caddyfile.
 */
import { extname, join, normalize, resolve, sep } from "node:path";
import { IMMUTABLE_ASSET } from "./config.ts";

const DIST = resolve(import.meta.dir, "dist");
const PORT = Number(process.env.PORT ?? 4195);
const HOST = process.env.HOST ?? "127.0.0.1";

const TYPES: Record<string, string> = {
  ".html": "text/html; charset=utf-8",
  ".js": "text/javascript; charset=utf-8",
  ".css": "text/css; charset=utf-8",
  ".json": "application/json",
  ".map": "application/json",
  ".svg": "image/svg+xml",
  ".xml": "application/xml; charset=utf-8",
  ".txt": "text/plain; charset=utf-8",
  ".wasm": "application/wasm",
  ".ico": "image/x-icon",
  ".bmp": "image/bmp",
  ".png": "image/png",
  ".mp3": "audio/mpeg",
  ".bin": "application/octet-stream",
};

function cacheControl(path: string): string {
  if (IMMUTABLE_ASSET.test(path)) return "public, max-age=31536000, immutable";
  // The page names every hashed file, so a short TTL is all a deploy has to wait out.
  if (path.endsWith(".html") || path.endsWith(".xml") || path.endsWith(".txt")) return "public, max-age=60, stale-while-revalidate=600";
  return "public, max-age=86400"; // unhashed icons and og.png
}

if (!(await Bun.file(join(DIST, "index.html")).exists())) {
  console.error("web/dist/index.html not found. Run `bun run web/build.ts` first.");
  process.exit(1);
}

const server = Bun.serve({
  port: PORT,
  hostname: HOST,
  async fetch(req) {
    if (req.method !== "GET" && req.method !== "HEAD") return new Response("Method Not Allowed", { status: 405 });
    const url = new URL(req.url);
    let rel: string;
    try {
      rel = decodeURIComponent(url.pathname);
    } catch {
      return new Response("Bad Request", { status: 400 });
    }
    if (rel.endsWith("/")) rel += "index.html";
    const path = normalize(join(DIST, rel));
    if (path !== DIST && !path.startsWith(DIST + sep)) return new Response("Forbidden", { status: 403 });

    const file = Bun.file(path);
    if (!(await file.exists())) {
      return new Response(Bun.file(join(DIST, "404.html")), {
        status: 404,
        headers: { "Content-Type": TYPES[".html"]!, "Cache-Control": "no-cache" },
      });
    }

    const headers = new Headers({
      "Content-Type": TYPES[extname(path).toLowerCase()] ?? file.type,
      "Cache-Control": cacheControl(path),
      "Vary": "Accept-Encoding",
      "X-Content-Type-Options": "nosniff",
    });
    let body: Blob = file;
    const accept = req.headers.get("accept-encoding") ?? "";
    for (const [token, ext] of [["br", ".br"], ["gzip", ".gz"]] as const) {
      if (!new RegExp(`\\b${token}\\b`).test(accept)) continue;
      const sibling = Bun.file(`${path}${ext}`);
      if (await sibling.exists()) {
        body = sibling;
        headers.set("Content-Encoding", token);
        break;
      }
    }
    headers.set("Content-Length", String(body.size));
    return new Response(req.method === "HEAD" ? null : body, { headers });
  },
});

console.log(`Pepsiman desktop on http://${server.hostname}:${server.port}`);
