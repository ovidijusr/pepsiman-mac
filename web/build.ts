/**
 * Static build → web/dist/
 *
 *   bun run web/build.ts
 *
 * Bundles src/main.ts (no source maps in production) and src/styles.css
 * (inlined into index.html), packs the engine data into one file, transcodes
 * the sounds to MP3 (needs ffmpeg) and packs them into a second one, stitches
 * the palette sprite sheet, copies pepsi_wasm.wasm if it has been built
 * (shrunk with wasm-opt when that is on PATH), writes index.html (SEO +
 * JSON-LD, inline CSS, every UI icon as a data: URI), robots.txt, sitemap.xml
 * and 404.html, then pre-compresses text and binary files as .br and .gz
 * siblings for server.ts and deploy/Caddyfile.
 *
 * Everything the page fetches by URL from the manifest (JS, engine, data pack,
 * audio pack, palette sheet) carries a content hash in its name and matches
 * IMMUTABLE_ASSET, so it can be cached for a year anywhere.
 */
import { mkdir, readdir, rm, stat } from "node:fs/promises";
import { basename, dirname, extname, join, relative, resolve } from "node:path";
import { brotliCompressSync, constants as zlib } from "node:zlib";
import { config, IMMUTABLE_ASSET } from "./config.ts";
import { spriteSheet } from "./sprite.ts";
import type { AssetManifest, AssetRef, AudioEntry, InlineIcons } from "./src/manifest.ts";
import { unpackCore, type PackEntry } from "./src/pack.ts";
import { renderPixelIcons, svgDataUri } from "./src/pixel-icons.ts";
import { jsonLd, renderIndexHtml } from "./src/template.ts";

const WEB = import.meta.dir;
const ROOT = resolve(WEB, "..");
const ASSETS = join(ROOT, "assets");
const DIST = join(WEB, "dist");
const WASM_SRC = process.env.PEPSI_WASM ? resolve(process.env.PEPSI_WASM) : join(ROOT, "wasm/target/wasm32-unknown-unknown/release/pepsi_wasm.wasm");
const COMPRESS_EXT = new Set([".html", ".js", ".css", ".svg", ".json", ".xml", ".txt", ".wasm", ".bmp", ".ico", ".bin"]);
/**
 * index.html.br must arrive in the first round trip: a new TCP connection may
 * send 10 segments (~14.6 KB) before the first ACK, and TLS records plus the
 * HTTP response headers take part of that.
 */
const HTML_BR_BUDGET = 12 * 1024;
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
// In memory (no outdir): the script is written below under its hashed name, the CSS goes into
// index.html. No source maps: production would otherwise ship ~95 KB of them next to the script.
const bundle = await Bun.build({
  entrypoints: [join(WEB, "src/main.ts"), join(WEB, "src/styles.css")],
  target: "browser",
  format: "esm",
  minify: true,
  sourcemap: "none",
  naming: { entry: "[name]-[hash].[ext]", asset: "[name]-[hash].[ext]" },
});
if (!bundle.success) {
  for (const log of bundle.logs) console.error(log);
  fail("bundling failed");
}
// Bun reports the JS entry as "entry-point" and the CSS entry as "asset"; anything else would be a
// chunk or a referenced file that this build does not write.
const entryOut = (ext: string) => bundle.outputs.find((o) => o.path.endsWith(ext)) ?? fail(`no ${ext} entry output`);
const extra = bundle.outputs.filter((o) => o !== entryOut(".js") && o !== entryOut(".css"));
if (extra.length) fail(`unexpected bundle outputs (chunks or assets are not written): ${extra.map((o) => o.path).join(", ")}`);
const scriptUrl = basename(entryOut(".js").path);
const script = await entryOut(".js").text();
await Bun.write(join(DIST, scriptUrl), script);
const css = (await entryOut(".css").text()).trim();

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

// Sounds: each WAV becomes a mono MP3, and all of them one file the page fetches once, after the
// first gesture. The WAVs are 1998 SFX: the 22 kHz ones hold nothing above 11 kHz, so 48 kbps is
// plenty; the 44.1 kHz ones keep their highs to ~15 kHz at 56 kbps (48 cuts them from ~12 kHz).
const AUDIO = ["ac1", "ac4b", "ac8", "end", "pusyu", "start", "xac16x10"];
const audioClips: [string, Buffer][] = [];
const audioTmp = join(DIST, ".audio.tmp.mp3");
for (const name of AUDIO) {
  const src = pepsiFiles.find((f) => f.toLowerCase() === `${name}.wav`) ?? fail(`missing WAV: ${name}`);
  const probe = Bun.spawnSync(["ffprobe", "-v", "error", "-select_streams", "a:0", "-show_entries", "stream=sample_rate",
    "-of", "csv=p=0", join(PEPSI, src)]);
  const rate = Number(probe.stdout.toString().trim());
  if (!probe.success || !rate) fail(`ffprobe could not read ${src}: ${probe.stderr.toString().trim()}`);
  const kbps = rate <= 24000 ? 48 : 56;
  const ff = Bun.spawnSync(["ffmpeg", "-v", "error", "-y", "-i", join(PEPSI, src),
    "-codec:a", "libmp3lame", "-b:a", `${kbps}k`, "-ac", "1", "-map_metadata", "-1", "-fflags", "+bitexact", audioTmp]);
  if (!ff.success) fail(`ffmpeg failed on ${src}: ${ff.stderr.toString().trim()}`);
  audioClips.push([name, await load(audioTmp)]);
}
await rm(audioTmp);
let audioOffset = 0;
const audioEntries = audioClips.map(([name, bytes]): AudioEntry => {
  const entry: AudioEntry = [name, audioOffset, bytes.length];
  audioOffset += bytes.length;
  return entry;
});
const audioBytes = Buffer.concat(audioClips.map(([, bytes]) => bytes));
const audioPack = await writeHashed("", "pepsi-audio", "bin", audioBytes);

// The favicon stays a real file for crawlers and bookmarks; everything the page shows is inlined.
await copy(join(ASSETS, "dc_pepsi.ico"), "assets/dc_pepsi.ico");
const dataUri = async (path: string, type: string) => `data:${type};base64,${(await load(path)).toString("base64")}`;
const pixelIcons = renderPixelIcons();
const icons: InlineIcons = {
  dcPepsi: await dataUri(join(ASSETS, "dc_pepsi.ico"), "image/x-icon"),
  bluePepsi: await dataUri(join(ASSETS, "bluepepsi.ico"), "image/x-icon"),
  active: await dataUri(join(ASSETS, "active.ico"), "image/x-icon"),
  inactive: await dataUri(join(ASSETS, "inactive.ico"), "image/x-icon"),
  textFile: svgDataUri(pixelIcons.textFile),
  floppy: svgDataUri(pixelIcons.floppy),
  shortcutFolder: svgDataUri(pixelIcons.shortcutFolder),
  warning: svgDataUri(pixelIcons.warning),
  menuPalette: await dataUri(join(ASSETS, "menu", "T1U.bmp"), "image/bmp"),
  menuQuit: await dataUri(join(ASSETS, "menu", "T12U.bmp"), "image/bmp"),
};

const faces = (face: "U" | "D") => Promise.all(Array.from({ length: 12 }, async (_, i) => {
  const name = `T${i + 1}${face}.bmp`;
  return { name, bmp: await load(join(ASSETS, "menu", name)) };
}));
// A separate request, made when main.js builds the palette: it is not needed for the first paint,
// and as a data: URI it would put ~3.5 KB of incompressible PNG into index.html (see HTML_BR_BUDGET).
const sheet = await writeHashed("assets/menu", "palette-sheet", "png", spriteSheet([await faces("U"), await faces("D")]));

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

// ---- 5. public/ ---------------------------------------------------------------------------------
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
  audio: { ...audioPack, entries: audioEntries },
  paletteSheet: sheet.url,
  icons,
  totalBytes: pack.size + (wasm?.size ?? 0),
};

if (/<\/style/i.test(css)) fail("the CSS contains </style, which would end the inline <style> early");
const html = renderIndexHtml({ config, scriptUrl, css, manifest, hasOgImage });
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
const immutable = [scriptUrl, pack.url, audioPack.url, sheet.url, ...(wasm ? [wasm.url] : [])];
const notImmutable = immutable.filter((u) => !IMMUTABLE_ASSET.test(u));
checks.push([`every manifest asset has a hashed name (${immutable.length} files)${notImmutable.length ? `: not ${notImmutable.join(", ")}` : ""}`, notImmutable.length === 0]);

// Inlined shell: one stylesheet in <style>, no <link rel=stylesheet>, and every <img> / task icon a data: URI.
checks.push(["CSS inlined in <style>, no stylesheet request", html.includes(`<style>${css}</style>`) && !/<link[^>]+rel="stylesheet"/.test(html)]);
const imgSrcs = [...html.matchAll(/<img[^>]*\ssrc="([^"]*)"/g), ...html.matchAll(/data-task-icon="([^"]*)"/g)].map((m) => m[1]!);
const fetchedImgs = imgSrcs.filter((u) => !u.startsWith("data:"));
checks.push([`${imgSrcs.length} <img>/task icons in index.html are data: URIs${fetchedImgs.length ? `: not ${fetchedImgs.join(", ")}` : ""}`,
  imgSrcs.length > 0 && fetchedImgs.length === 0]);
const iconUrls = Object.entries(manifest.icons).filter(([, u]) => !u.startsWith("data:")).map(([k]) => k);
const strayRefs = script.match(/["'`](?:assets|icons)\/[^"'`]*\.(?:ico|svg|bmp)["'`]/g) ?? [];
checks.push([`manifest.icons all data: URIs, main.js names no icon file${iconUrls.length || strayRefs.length ? `: ${[...iconUrls, ...strayRefs].join(", ")}` : ""}`,
  iconUrls.length === 0 && strayRefs.length === 0]);
checks.push(["favicon <link> still points at assets/dc_pepsi.ico (kept in dist)",
  html.includes('<link rel="icon" href="assets/dc_pepsi.ico"') && (await Bun.file(join(DIST, "assets/dc_pepsi.ico")).exists())]);
const preloads = wasm ? [
  `<link rel="preload" href="${wasm.url}" as="fetch" type="application/wasm" crossorigin>`,
  `<link rel="preload" href="${pack.url}" as="fetch" crossorigin>`,
] : [];
// as="fetch" + crossorigin is a cors-mode, same-origin-credentials request: what fetch(url) sends, so the
// runtime's fetches reuse the preloaded responses instead of downloading twice.
checks.push(["engine + data preloads match fetch() (as=fetch, crossorigin)", preloads.every((l) => html.includes(l))]);

let mapFiles = 0;
for await (const p of walk(DIST)) if (p.endsWith(".map")) mapFiles++;
checks.push(["no source maps shipped", mapFiles === 0 && !/sourceMappingURL/.test(script)]);

// Audio pack: contiguous entries, and each slice is byte for byte the MP3 ffmpeg wrote.
const audioOk = audioEntries.every(([name, off, len], i) =>
  (i === 0 ? off === 0 : off === audioEntries[i - 1]![1] + audioEntries[i - 1]![2]) &&
  Buffer.compare(audioBytes.subarray(off, off + len), audioClips[i]![1]) === 0 && audioClips[i]![0] === name) &&
  audioOffset === audioBytes.length && audioEntries.length === AUDIO.length;
checks.push([`audio pack: ${audioEntries.length} clips, offsets contiguous, slices verified`, audioOk]);

const htmlBr = Bun.file(join(DIST, "index.html.br")).size;
checks.push([`index.html.br ${(htmlBr / 1024).toFixed(1)} KB (≤${HTML_BR_BUDGET / 1024} KB, first round trip)`, htmlBr > 0 && htmlBr <= HTML_BR_BUDGET]);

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
const kb = (n: number) => `${(n / 1024).toFixed(1)} KB`;
console.log(`built web/dist in ${Math.round(performance.now() - t0)} ms`);
console.log(`  ${distFiles} files, ${mb(distBytes)} (engine payload ${mb(manifest.totalBytes)}; siblings save ${mb(brSaved)} as .br, ${mb(gzSaved)} as .gz)`);
console.log(`  ${scriptUrl} (no source map), CSS inline (${kb(css.length)}), ${Object.keys(icons).length} icons inline (${kb(Object.values(icons).join("").length)} as data: URIs)`);
console.log(`  ${decodeURIComponent(pack.url)} (${pairs.length} files, verified byte for byte; bmp2 patch ${delta.length} bytes)`);
console.log(`  ${decodeURIComponent(audioPack.url)}: ${audioClips.length} MP3 in one file, ${kb(audioPack.size)}, after the first gesture`);

// ---- 10. critical path: every request the page makes before Pepsiman can draw ----------------------
/** Bytes on the wire for a dist file: the .br sibling when there is one (what browsers get), else the file. */
async function wire(rel: string): Promise<{ rel: string; raw: number; br: number }> {
  const p = join(DIST, decodeURIComponent(rel));
  const b = Bun.file(`${p}.br`);
  return { rel: decodeURIComponent(rel), raw: Bun.file(p).size, br: (await b.exists()) ? b.size : Bun.file(p).size };
}
const critical = await Promise.all(["index.html", scriptUrl, ...(wasm ? [wasm.url] : []), pack.url, sheet.url].map(wire));
const later = await Promise.all(["assets/dc_pepsi.ico", audioPack.url].map(wire));
console.log("  critical path (file bytes, no HTTP headers):");
for (const f of critical) console.log(`    ${f.rel.padEnd(42)} ${kb(f.br).padStart(9)} on the wire (${kb(f.raw)} raw)`);
console.log(`    = ${critical.length} requests, ${kb(critical.reduce((n, f) => n + f.br, 0))} brotli, ${kb(critical.reduce((n, f) => n + f.raw, 0))} raw`);
console.log(`  off the critical path: ${later.map((f) => `${f.rel} ${kb(f.br)}`).join(", ")} (favicon by the browser; audio on first gesture)`);
console.log(`  engine: ${wasm ? `${decodeURIComponent(wasm.url)} (${kb(wasm.size)})${wasmNote}` : "MISSING"}`);
for (const [label, ok] of checks) console.log(`  ${ok ? "ok  " : "FAIL"} ${label}`);
for (const n of notes) console.log(`  note: ${n}`);
if (checks.some(([, ok]) => !ok)) process.exit(1);
