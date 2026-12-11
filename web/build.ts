/**
 * Static build → web/dist/
 *
 *   bun run web/build.ts
 *
 * Bundles src/main.ts + src/styles.css, packs the engine data into one file,
 * transcodes the sounds to MP3 (needs ffmpeg), stitches the palette sprite
 * sheet, copies pepsi_wasm.wasm if it has been built (shrunk with wasm-opt
 * when that is on PATH), writes index.html (SEO + JSON-LD), robots.txt,
 * sitemap.xml and 404.html, then pre-compresses text and binary files as .br
 * and .gz siblings for server.ts and deploy/Caddyfile.
 *
 * Everything the page fetches by URL from the manifest (engine, data pack,
 * sounds, palette sheet, JS, CSS) carries a content hash in its name and
 * matches IMMUTABLE_ASSET, so it can be cached for a year anywhere.
 */
import { mkdir, readdir, rm, stat } from "node:fs/promises";
import { basename, dirname, extname, join, relative, resolve } from "node:path";
import { brotliCompressSync, constants as zlib } from "node:zlib";
import { config, IMMUTABLE_ASSET } from "./config.ts";
import { spriteSheet } from "./sprite.ts";
import type { AssetManifest, AssetRef, NamedAssetRef } from "./src/manifest.ts";
import { unpackCore, type PackEntry } from "./src/pack.ts";
import { renderPixelIcons } from "./src/pixel-icons.ts";
import { jsonLd, renderIndexHtml } from "./src/template.ts";

const WEB = import.meta.dir;
const ROOT = resolve(WEB, "..");
const ASSETS = join(ROOT, "assets");
const DIST = join(WEB, "dist");
const WASM_SRC = process.env.PEPSI_WASM ? resolve(process.env.PEPSI_WASM) : join(ROOT, "wasm/target/wasm32-unknown-unknown/release/pepsi_wasm.wasm");
const COMPRESS_EXT = new Set([".html", ".js", ".css", ".svg", ".json", ".xml", ".txt", ".wasm", ".bmp", ".ico", ".map", ".bin"]);
/** wasm-opt needs the features rustc enables by default for wasm32 (the stripped module no longer lists them). */
const WASM_FEATURES = ["bulk-memory", "mutable-globals", "multivalue", "nontrapping-float-to-int", "reference-types", "sign-ext"];

const t0 = performance.now();
const notes: string[] = [];
const fail = (msg: string): never => { console.error(`build: ${msg}`); process.exit(1); };

/** Percent-encode each path segment ("blue pepsi/pepsi(blue).bmp" → "blue%20pepsi/pepsi(blue).bmp"). */
const urlOf = (rel: string) => rel.split("/").map(encodeURIComponent).join("/");

async function copy(src: string, destRel: string): Promise<AssetRef> {
  const file = Bun.file(src);
  if (!(await file.exists())) fail(`missing asset ${relative(ROOT, src)}`);
  const dest = join(DIST, destRel);
  await mkdir(dirname(dest), { recursive: true });
  await Bun.write(dest, file);
  return { url: urlOf(destRel), size: file.size };
}

// ---- 1. clean ----------------------------------------------------------------------------------
await rm(DIST, { recursive: true, force: true });
await mkdir(DIST, { recursive: true });

// ---- 2. bundle JS + CSS -------------------------------------------------------------------------
const bundle = await Bun.build({
  entrypoints: [join(WEB, "src/main.ts"), join(WEB, "src/styles.css")],
  outdir: DIST,
  target: "browser",
  format: "esm",
  minify: true,
  sourcemap: "linked",
  naming: { entry: "[name]-[hash].[ext]", asset: "[name]-[hash].[ext]" },
});
if (!bundle.success) {
  for (const log of bundle.logs) console.error(log);
  fail("bundling failed");
}
const entryOut = (ext: string) =>
  bundle.outputs.find((o) => o.kind !== "sourcemap" && o.path.endsWith(ext)) ?? fail(`no ${ext} entry output`);
const scriptUrl = basename(entryOut(".js").path);
const styleUrl = basename(entryOut(".css").path);

// ---- 3. runtime assets ---------------------------------------------------------------------------
const PEPSI = join(ASSETS, "blue pepsi");
const pepsiFiles = (await readdir(PEPSI)).sort();
const stem = (f: string) => basename(f, extname(f)).toLowerCase();
const load = async (path: string): Promise<Buffer> => {
  const file = Bun.file(path);
  if (!(await file.exists())) fail(`missing asset ${relative(ROOT, path)}`);
  return Buffer.from(await file.arrayBuffer());
};
/** Write `bytes` as <name>.<content hash>.<ext>, which server.ts caches forever. */
async function writeHashed(dir: string, name: string, ext: string, bytes: Buffer): Promise<AssetRef> {
  const hash = new Bun.CryptoHasher("sha256").update(bytes).digest("hex").slice(0, 10);
  const rel = join(dir, `${name}.${hash}.${ext}`);
  await mkdir(join(DIST, dir), { recursive: true });
  await Bun.write(join(DIST, rel), bytes);
  return { url: urlOf(rel), size: bytes.byteLength };
}

/** Runs of (u32le offset, u32le length, bytes) that turn `base` into `target`. */
function makeDelta(base: Buffer, target: Buffer): Buffer {
  if (base.length !== target.length) fail("the two body textures differ in size, so the delta patch cannot be used");
  const parts: Buffer[] = [];
  for (let i = 0; i < target.length; i++) {
    if (base[i] === target[i]) continue;
    let end = i + 1;
    // A new run costs 8 header bytes, so carry gaps shorter than that inside this one.
    for (let j = end; j < target.length && j - end < 8; j++) if (base[j] !== target[j]) end = j + 1;
    const head = Buffer.alloc(8);
    head.writeUInt32LE(i, 0);
    head.writeUInt32LE(end - i, 4);
    parts.push(head, target.subarray(i, end));
    i = end - 1;
  }
  return Buffer.concat(parts);
}

const bac = await load(join(PEPSI, "pepsiman.bac"));
const bmp0 = await load(join(PEPSI, "pepsi(blue).bmp"));
const bmp1 = await load(join(PEPSI, "pepsi(blue)2.bmp"));
const mot = await load(join(PEPSI, "figure.mot"));
const tbd = await load(join(ASSETS, "blue pepsi.tbd"));
const tra: { name: string; bytes: Buffer }[] = [];
for (const f of pepsiFiles) {
  if (extname(f).toLowerCase() === ".tra") tra.push({ name: stem(f), bytes: await load(join(PEPSI, f)) });
}
if (tra.length !== 30) notes.push(`expected 30 .TRA clips, found ${tra.length}`);

const delta = makeDelta(bmp0, bmp1);
const packed: [string, Buffer][] = [
  ["bac", bac], ["bmp0", bmp0], ["bmp1.delta", delta], ["tbd", tbd], ["mot", mot],
  ...tra.map((t): [string, Buffer] => [`tra:${t.name}`, t.bytes]),
];
let offset = 0;
const entries = packed.map(([name, bytes]): PackEntry => {
  const entry: PackEntry = [name, offset, bytes.length];
  offset += bytes.length;
  return entry;
});
const packBytes = Buffer.concat(packed.map(([, bytes]) => bytes));
// ".bin" because Cloudflare caches that extension at the edge by default (it does not cache ".pack").
const pack = await writeHashed("", "pepsi-core", "bin", packBytes);

// Unpack with the browser's own code and require every file back byte for byte.
const back = unpackCore(packBytes, entries);
const pairs: [string, Uint8Array | undefined, Buffer][] = [
  ["pepsiman.bac", back.bac, bac],
  ["pepsi(blue).bmp", back.bmp[0], bmp0],
  ["pepsi(blue)2.bmp", back.bmp[1], bmp1],
  ["blue pepsi.tbd", back.tbd, tbd],
  ["figure.mot", back.mot, mot],
  ...tra.map((t, i): [string, Uint8Array | undefined, Buffer] => [`${t.name}.TRA`, back.tra[i]?.bytes, t.bytes]),
];
for (const [name, got, want] of pairs) {
  if (!got || Buffer.compare(got, want) !== 0) fail(`pack round trip changed ${name}`);
}

const AUDIO = ["ac1", "ac4b", "ac8", "end", "pusyu", "start", "xac16x10"];
const audio: NamedAssetRef[] = [];
await mkdir(join(DIST, "assets/audio"), { recursive: true });
for (const name of AUDIO) {
  const src = pepsiFiles.find((f) => f.toLowerCase() === `${name}.wav`) ?? fail(`missing WAV: ${name}`);
  const tmp = join(DIST, "assets/audio", `${name}.tmp.mp3`);
  const ff = Bun.spawnSync(["ffmpeg", "-v", "error", "-y", "-i", join(PEPSI, src),
    "-codec:a", "libmp3lame", "-b:a", "96k", "-ac", "1", "-map_metadata", "-1", "-fflags", "+bitexact", tmp]);
  if (!ff.success) fail(`ffmpeg failed on ${src}: ${ff.stderr.toString().trim()}`);
  const ref = await writeHashed("assets/audio", name, "mp3", await load(tmp));
  await rm(tmp);
  audio.push({ name, ...ref });
}

for (const ico of ["active.ico", "inactive.ico", "bluepepsi.ico", "dc_pepsi.ico"]) {
  await copy(join(ASSETS, ico), `assets/${ico}`);
}

const faces = (face: "U" | "D") => Promise.all(Array.from({ length: 12 }, async (_, i) => {
  const name = `T${i + 1}${face}.bmp`;
  return { name, bmp: await load(join(ASSETS, "menu", name)) };
}));
const sheet = await writeHashed("assets/menu", "palette-sheet", "png", spriteSheet([await faces("U"), await faces("D")]));
// The Start menu uses two of the faces as item icons; they load only when it opens.
for (const f of ["T1U.bmp", "T12U.bmp"]) await copy(join(ASSETS, "menu", f), `assets/menu/${f}`);

// ---- 4. engine ---------------------------------------------------------------------------------
let wasm: AssetRef | null = null;
let wasmNote = "";
if (await Bun.file(WASM_SRC).exists()) {
  let bytes = await load(WASM_SRC);
  if (Bun.which("wasm-opt")) {
    // -Oz output was checked with wasm/tests/differential.ts: the same traces, 300/300 oracle frames exact.
    const out = join(DIST, ".pepsi_wasm.opt.wasm");
    const opt = Bun.spawnSync(["wasm-opt", "-Oz", ...WASM_FEATURES.map((f) => `--enable-${f}`), WASM_SRC, "-o", out]);
    if (!opt.success) fail(`wasm-opt failed: ${opt.stderr.toString().trim()}`);
    const smaller = await load(out);
    await rm(out);
    wasmNote = ` (wasm-opt -Oz: ${bytes.length} -> ${smaller.length} bytes)`;
    bytes = smaller;
  } else {
    notes.push("wasm-opt not on PATH: shipping the cargo output as is (brew install binaryen to shrink it a little)");
  }
  wasm = await writeHashed("", "pepsi_wasm", "wasm", bytes);
} else {
  notes.push(`pepsi_wasm.wasm not found at ${relative(ROOT, WASM_SRC)}: the page builds, and shows a "not available yet" dialog instead of Pepsiman`);
}

// ---- 5. pixel icons + public/ ------------------------------------------------------------------
for (const [name, svg] of Object.entries(renderPixelIcons())) {
  await Bun.write(join(DIST, "icons", name), svg);
}
const PUBLIC = join(WEB, "public");
async function copyTree(dir: string): Promise<void> {
  for (const entry of await readdir(dir, { withFileTypes: true })) {
    if (entry.name.startsWith(".")) continue;
    const src = join(dir, entry.name);
    if (entry.isDirectory()) await copyTree(src);
    else await copy(src, relative(PUBLIC, src));
  }
}
await copyTree(PUBLIC);
const hasOgImage = await Bun.file(join(PUBLIC, config.ogImagePath)).exists();
if (!hasOgImage) notes.push(`no web/public/${config.ogImagePath}: og:image/twitter:image omitted (add a 1200×630 screenshot to enable)`);

// ---- 6. manifest + HTML ------------------------------------------------------------------------
const manifest: AssetManifest = {
  wasm,
  pack: { ...pack, entries },
  audio,
  paletteSheet: sheet.url,
  icons: { active: "assets/active.ico", inactive: "assets/inactive.ico" },
  totalBytes: pack.size + (wasm?.size ?? 0),
};

const html = renderIndexHtml({ config, scriptUrl, styleUrl, manifest, hasOgImage });
await Bun.write(join(DIST, "index.html"), html);

await Bun.write(join(DIST, "404.html"), `<!doctype html>
<html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
<title>Not found — ${config.siteName}</title><meta name="robots" content="noindex">
<style>body{margin:0;min-height:100vh;display:grid;place-items:center;background:#000080;color:#fff;font:16px/1.5 "Lucida Console",Monaco,monospace}main{max-width:36em;padding:24px}a{color:#fff}h1{display:inline-block;margin:0 0 1em;padding:0 6px;background:#c0c0c0;color:#000080;font-size:inherit}</style>
</head><body><main><h1>Pepsiman</h1>
<p>A fatal exception 404 has occurred: this page does not exist.</p>
<p>Press any link to continue. <a href="/">Back to the desktop</a></p></main></body></html>
`);

// ---- 7. robots + sitemap -----------------------------------------------------------------------
const today = new Date().toISOString().slice(0, 10);
await Bun.write(join(DIST, "robots.txt"), `User-agent: *\nAllow: /\n\nSitemap: ${config.siteUrl}/sitemap.xml\n`);
await Bun.write(join(DIST, "sitemap.xml"), `<?xml version="1.0" encoding="UTF-8"?>
<urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9">
  <url>
    <loc>${config.siteUrl}/</loc>
    <lastmod>${today}</lastmod>
  </url>
</urlset>
`);

// ---- 8. pre-compress ------------------------------------------------------------------------------
async function* walk(dir: string): AsyncGenerator<string> {
  for (const e of await readdir(dir, { withFileTypes: true })) {
    const p = join(dir, e.name);
    if (e.isDirectory()) yield* walk(p);
    else yield p;
  }
}
let gzSaved = 0, brSaved = 0;
for await (const p of walk(DIST)) {
  if (!COMPRESS_EXT.has(extname(p).toLowerCase())) continue;
  const raw = new Uint8Array(await Bun.file(p).arrayBuffer());
  const gz = Bun.gzipSync(raw, { level: 9 });
  if (gz.byteLength < raw.byteLength * 0.9) {
    await Bun.write(`${p}.gz`, gz);
    gzSaved += raw.byteLength - gz.byteLength;
  }
  const br = brotliCompressSync(raw, {
    params: { [zlib.BROTLI_PARAM_QUALITY]: 11, [zlib.BROTLI_PARAM_LGWIN]: 24, [zlib.BROTLI_PARAM_SIZE_HINT]: raw.byteLength },
  });
  if (br.byteLength < raw.byteLength * 0.9) {
    await Bun.write(`${p}.br`, br);
    brSaved += raw.byteLength - br.byteLength;
  }
}

// ---- 9. self-checks ----------------------------------------------------------------------------------
const checks: [string, boolean][] = [];
const unescape = (s: string) => s.replace(/&quot;/g, '"').replace(/&lt;/g, "<").replace(/&gt;/g, ">").replace(/&amp;/g, "&");
const title = unescape(/<title>([^<]*)<\/title>/.exec(html)?.[1] ?? "");
const desc = unescape(/<meta name="description" content="([^"]*)"/.exec(html)?.[1] ?? "");
checks.push([`title ${[...title].length} chars (≤60)`, [...title].length > 0 && [...title].length <= 60]);
checks.push([`description ${[...desc].length} chars (≤155)`, [...desc].length > 0 && [...desc].length <= 155]);
checks.push(["canonical link", html.includes(`<link rel="canonical" href="${config.siteUrl}/">`)]);

const ldMatch = /<script type="application\/ld\+json">([\s\S]*?)<\/script>/.exec(html);
let ldOk = false;
try {
  const parsed = JSON.parse(ldMatch?.[1] ?? "");
  ldOk = JSON.stringify(parsed) === JSON.stringify(jsonLd(config)) &&
    parsed["@graph"].some((n: { "@type": string }) => n["@type"] === "WebSite") &&
    parsed["@graph"].filter((n: { "@type": string }) => n["@type"] === "SoftwareApplication").length === 2;
} catch { /* reported below */ }
checks.push(["JSON-LD parses (WebSite + SoftwareSourceCode + 2× SoftwareApplication)", ldOk]);

const manMatch = /<script type="application\/json" id="pepsi-manifest">([\s\S]*?)<\/script>/.exec(html);
let manOk = false;
try { manOk = JSON.parse(manMatch?.[1] ?? "").pack.entries.length === packed.length; } catch { /* reported below */ }
checks.push(["inline asset manifest parses", manOk]);
checks.push(["<main> with <h1> in ReadMe", /<main[^>]*>[\s\S]*<h1>[\s\S]*<\/main>/.test(html)]);
checks.push(["repo + download links in <main>", (() => {
  const main = /<main[\s\S]*<\/main>/.exec(html)?.[0] ?? "";
  return main.includes(`href="${config.repoUrl}"`) && main.includes(`href="${config.macDownloadUrl}"`);
})()]);
const immutable = [scriptUrl, styleUrl, pack.url, sheet.url, ...(wasm ? [wasm.url] : []), ...audio.map((a) => a.url)];
const notImmutable = immutable.filter((u) => !IMMUTABLE_ASSET.test(u));
checks.push([`every manifest asset has a hashed name (${immutable.length} files)${notImmutable.length ? `: not ${notImmutable.join(", ")}` : ""}`, notImmutable.length === 0]);
const sitemap = await Bun.file(join(DIST, "sitemap.xml")).text();
checks.push(["sitemap.xml has one <loc> = canonical", /<urlset xmlns="http:\/\/www\.sitemaps\.org\/schemas\/sitemap\/0\.9">/.test(sitemap) && sitemap.includes(`<loc>${config.siteUrl}/</loc>`)]);
const robots = await Bun.file(join(DIST, "robots.txt")).text();
checks.push(["robots.txt allows all + sitemap", robots.includes("Allow: /") && robots.includes(`Sitemap: ${config.siteUrl}/sitemap.xml`)]);

let distBytes = 0, distFiles = 0;
for await (const p of walk(DIST)) {
  if (p.endsWith(".gz") || p.endsWith(".br")) continue;
  distBytes += (await stat(p)).size;
  distFiles++;
}

const mb = (n: number) => `${(n / 1024 / 1024).toFixed(2)} MB`;
console.log(`built web/dist in ${Math.round(performance.now() - t0)} ms`);
console.log(`  ${distFiles} files, ${mb(distBytes)} (engine payload ${mb(manifest.totalBytes)}; siblings save ${mb(brSaved)} as .br, ${mb(gzSaved)} as .gz)`);
console.log(`  ${scriptUrl}, ${styleUrl}, ${decodeURIComponent(pack.url)} (${pairs.length} files, verified byte for byte; bmp2 patch ${delta.length} bytes)`);
console.log(`  ${audio.length} MP3 (${(audio.reduce((n, a) => n + a.size, 0) / 1024).toFixed(0)} KB, lazy), ${decodeURIComponent(sheet.url)} (${sheet.size} bytes)`);

// ---- 10. critical path: what the page requests before Pepsiman can draw ------------------------------
async function sizes(paths: string[]): Promise<{ n: number; raw: number; wire: number; br: number }> {
  let raw = 0, wire = 0, br = 0;
  for (const p of paths) {
    const size = Bun.file(p).size;
    const gz = Bun.file(`${p}.gz`);
    const b = Bun.file(`${p}.br`);
    raw += size;
    wire += (await gz.exists()) ? gz.size : size;
    br += (await b.exists()) ? b.size : size;
  }
  return { n: paths.length, raw, wire, br };
}
const kb = (n: number) => `${(n / 1024).toFixed(0)} KB`;
const shell = ["index.html", scriptUrl, styleUrl, ...(wasm ? [decodeURIComponent(wasm.url)] : []),
  "assets/dc_pepsi.ico", "assets/active.ico", "assets/inactive.ico",
  "icons/text-file.svg", "icons/floppy.svg", "icons/shortcut-folder.svg"].map((f) => join(DIST, f));
// "before" = the unpacked layout this build replaces, sized from the original files.
const oldData = [
  ...["pepsiman.bac", "pepsi(blue).bmp", "pepsi(blue)2.bmp", "figure.mot"].map((f) => join(PEPSI, f)),
  join(ASSETS, "blue pepsi.tbd"),
  ...pepsiFiles.filter((f) => /\.(tra|wav)$/i.test(f)).map((f) => join(PEPSI, f)),
  ...(await faces("U")).map((f) => join(ASSETS, "menu", f.name)),
];
let oldRaw = 0, oldWire = 0;
for (const p of oldData) {
  const bytes = await load(p);
  oldRaw += bytes.length;
  const gz = Bun.gzipSync(new Uint8Array(bytes), { level: 9 }).byteLength;
  oldWire += !/\.wav$/i.test(p) && gz < bytes.length * 0.9 ? gz : bytes.length;
}
const now = await sizes([...shell, join(DIST, decodeURIComponent(pack.url)), join(DIST, decodeURIComponent(sheet.url))]);
const base = await sizes(shell);
console.log("  critical path (file bytes, no HTTP headers):");
console.log(`    before: ${base.n + oldData.length} requests, ${kb(base.raw + oldRaw)} raw, ${kb(base.wire + oldWire)} gzipped`);
console.log(`    after:  ${now.n} requests, ${kb(now.raw)} raw, ${kb(now.wire)} gzipped, ${kb(now.br)} brotli`);
console.log(`  engine: ${wasm ? `${decodeURIComponent(wasm.url)} (${(wasm.size / 1024).toFixed(0)} KB)${wasmNote}` : "MISSING"}`);
for (const [label, ok] of checks) console.log(`  ${ok ? "ok  " : "FAIL"} ${label}`);
for (const n of notes) console.log(`  note: ${n}`);
if (checks.some(([, ok]) => !ok)) process.exit(1);
