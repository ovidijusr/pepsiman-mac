// Verifies the shipped .wasm, not just the native build (wasm uses a different libm).
//
//   bun tests/differential.ts            goldens through the wasm ABI, then wasm against native
//   bun tests/differential.ts --swift    also compare against the Swift reference (macOS)
//
// Build first: cargo build --release --target wasm32-unknown-unknown
// PEPSI_WASM=<path> checks another build of the module instead (e.g. web/dist's wasm-opt output).

import { $ } from "bun";
import { mkdtempSync, readdirSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { inflateSync } from "node:zlib";

const crate = join(import.meta.dir, "..");
const project = join(crate, "..");
const assets = join(project, "assets");
const resources = join(assets, "blue pepsi");

const bytes = async (path: string) => new Uint8Array(await Bun.file(path).arrayBuffer());
const module = await WebAssembly.compile(
  await bytes(process.env.PEPSI_WASM ?? join(crate, "target/wasm32-unknown-unknown/release/pepsi_wasm.wasm")),
);

async function engine(seed: number) {
  const { exports } = await WebAssembly.instantiate(module, {});
  const w = exports as any;
  const memory = () => new Uint8Array(w.memory.buffer);
  const give = <T>(data: Uint8Array, use: (ptr: number, len: number) => T): T => {
    const ptr = w.alloc(data.length) >>> 0;
    memory().set(data, ptr);
    const result = use(ptr, data.length);
    w.dealloc(ptr, data.length);
    return result;
  };
  const check = (code: number, what: string) => {
    if (code !== 0) throw new Error(`${what} failed: ${code}`);
  };
  const load = async (fn: string, path: string, ...head: number[]) =>
    check(give(await bytes(path), (p, n) => w[fn](...head, p, n)), `${fn} ${path}`);

  await load("load_bac", join(resources, "pepsiman.bac"));
  await load("load_bmp", join(resources, "pepsi(blue).bmp"), 0);
  await load("load_bmp", join(resources, "pepsi(blue)2.bmp"), 1);
  await load("load_tbd", join(assets, "blue pepsi.tbd"));
  await load("load_mot", join(resources, "figure.mot"));
  for (const file of readdirSync(resources).filter((f) => f.toLowerCase().endsWith(".tra"))) {
    const name = new TextEncoder().encode(file.slice(0, -4).toLowerCase());
    const data = await bytes(join(resources, file));
    check(give(name, (np, nl) => give(data, (dp, dl) => w.load_tra(np, nl, dp, dl))), file);
  }
  check(w.init_engine(5, seed, 1024, 768), "init_engine");

  const rgba = () => {
    const ptr = w.sprite_rgba_ptr() >>> 0;
    return memory().subarray(ptr, ptr + w.sprite_width() * w.sprite_height() * 4);
  };
  const sound = () => {
    const ptr = w.take_sound_ptr() >>> 0;
    return new TextDecoder().decode(memory().slice(ptr, ptr + w.take_sound_len()));
  };
  return { w, rgba, sound };
}

/** Decoder for the oracle's non-interlaced 8-bit RGBA PNGs. */
async function png(path: string) {
  const file = await bytes(path);
  const view = new DataView(file.buffer);
  let width = 0, height = 0;
  const idat: Uint8Array[] = [];
  for (let at = 8; at < file.length; ) {
    const length = view.getUint32(at);
    const type = new TextDecoder().decode(file.subarray(at + 4, at + 8));
    const data = file.subarray(at + 8, at + 8 + length);
    if (type === "IHDR") {
      [width, height] = [view.getUint32(at + 8), view.getUint32(at + 12)];
      if (data[8] !== 8 || data[9] !== 6 || data[12] !== 0) throw new Error("unsupported PNG");
    }
    if (type === "IDAT") idat.push(data);
    at += length + 12;
  }
  const raw = inflateSync(Buffer.concat(idat));
  const stride = width * 4;
  const out = new Uint8Array(stride * height);
  for (let y = 0; y < height; y++) {
    const filter = raw[y * (stride + 1)];
    for (let x = 0; x < stride; x++) {
      const left = x >= 4 ? out[y * stride + x - 4]! : 0;
      const up = y > 0 ? out[(y - 1) * stride + x]! : 0;
      const corner = x >= 4 && y > 0 ? out[(y - 1) * stride + x - 4]! : 0;
      const p = left + up - corner;
      const [a, b, c] = [Math.abs(p - left), Math.abs(p - up), Math.abs(p - corner)];
      const paeth = a <= b && a <= c ? left : b <= c ? up : corner;
      const add = [0, left, up, (left + up) >> 1, paeth][filter!]!;
      out[y * stride + x] = raw[y * (stride + 1) + 1 + x]! + add;
    }
  }
  return { width, height, rgba: out };
}

// 1. The 300 oracle frames through the ABI.
{
  const { w, rgba } = await engine(1);
  const frames = (await Bun.file(join(project, "oracle/logs/frames.jsonl")).text())
    .trim().split("\n").map((l) => JSON.parse(l));
  let exact = 0, mismatched = 0;
  for (const frame of frames) {
    w.set_input(100000 + (frame.tick - 1) * 40, 0, 1, 1, 0, 0, 0, NaN, NaN, 1024, 768);
    w.step();
    const golden = await png(join(project, `oracle/goldens/${frame.file}.png`));
    const actual = rgba();
    const origin = [w.sprite_origin_x() - frame.bounds[0], w.sprite_origin_y() - frame.bounds[1]];
    if (w.sprite_width() !== golden.width || w.sprite_height() !== golden.height
        || origin[0] !== frame.screen[0] || origin[1] !== frame.screen[1]) {
      throw new Error(`tick ${frame.tick}: size or origin differs`);
    }
    let bad = 0;
    for (let i = 0; i < golden.rgba.length; i += 4) {
      const opaque = golden.rgba[i + 3] !== 0;
      for (let c = 0; c < 4; c++) {
        if (actual[i + c] !== (opaque ? golden.rgba[i + c] : 0)) { bad++; break; }
      }
    }
    mismatched += bad;
    if (bad === 0) exact++;
  }
  console.log(`wasm oracle: ${exact}/${frames.length} frames exact, ${mismatched} mismatched pixels`);
  if (exact !== 300) process.exit(1);
}

// 2. A long scripted run over everything the oracle never reaches. All inputs are integers,
// so every implementation receives identical values.
function script(seed: number, ticks: number): number[][] {
  let state = seed;
  const random = (n: number) => {
    state = (Math.imul(state, 1664525) + 1013904223) >>> 0;
    return (state >>> 8) % n;
  };
  const trick = [..."stbhkwmvc"].map((c) => c.charCodeAt(0));
  const rows: number[][] = [];
  let now = 100000, mode = 0, left = 0, cx = 700, cy = 500, vx = 0, vy = 0;
  let width = 1024, height = 768;
  for (let t = 0; t < ticks; t++) {
    now += 34;
    if (left-- <= 0) {
      mode = random(6); // 0/1 still cursor, 2 moving, 3 inactive, 4 drag, 5 near the character
      left = mode <= 1 ? 100 + random(1200) : mode === 3 ? 200 + random(1500) : 30 + random(200);
      cx = random(width + 200) - 100;
      cy = random(height + 200) - 100;
      vx = random(41) - 20;
      vy = random(41) - 20;
      // Running (ac10) needs a target over 1000 px away, so large desktops must be common.
      if (random(4) === 0) [width, height] = [640 + random(3200), 480 + random(2000)];
    }
    if (mode === 2) { cx += vx; cy += vy; }
    const dragging = mode === 4 ? 1 : 0;
    const moved = dragging && random(4) !== 0;
    rows.push([
      now, mode === 3 ? 0 : 1, mode === 3 ? 0 : 1, cx, cy,
      dragging, moved ? cx + random(30) : NaN, moved ? cy + random(30) : NaN,
      width, height,
      random(150) === 0 ? trick[random(trick.length)]! : 0,
      random(200) === 0 ? (random(2) ? 106 : 120) : 0, // "j" and "x"
      random(500) === 0 ? 1 + random(5) : 0,
    ]);
  }
  return rows;
}

async function wasmTrace(seed: number, rows: number[][]) {
  const { w, rgba, sound } = await engine(seed);
  const bits = new DataView(new ArrayBuffer(8));
  const hex = (v: number) => {
    bits.setFloat64(0, v);
    return bits.getBigUint64(0).toString(16).padStart(16, "0");
  };
  return rows.map((r) => {
    const [now, active, has, cx, cy, drag, dx, dy, width, height, command, char, size] = r as [
      number, number, number, number, number, number, number, number, number, number, number, number, number,
    ];
    if (command) w.push_trick_command(command);
    if (char) w.push_char(char);
    if (size) w.request_size_step(size);
    w.set_input(now >>> 0, 0, active, has, cx, cy, drag, dx, dy, width, height);
    const flags = w.step();
    let hash = 0x811c9dc5;
    for (const b of rgba()) hash = Math.imul(hash ^ b, 0x01000193) >>> 0;
    const name = sound();
    if (!!(flags & 4) !== (name !== "")) throw new Error("sound flag disagrees with sound");
    return `${flags} ${w.sprite_width()}x${w.sprite_height()} ${w.sprite_origin_x()},${w.sprite_origin_y()} `
      + `${hex(w.character_x())} ${hex(w.character_y())} ${hash.toString(16).padStart(8, "0")} `
      + `${w.size_step()} ${name || "-"}`;
  });
}

const temp = mkdtempSync(join(tmpdir(), "pepsi-diff-"));
const references: [string, string[]][] = [];
await $`cargo build --quiet --release --example trace --manifest-path ${join(crate, "Cargo.toml")}`;
references.push(["native", [join(crate, "target/release/examples/trace")]]);
if (process.argv.includes("--swift")) {
  const sources: string[] = [];
  for (const dir of ["Contracts", "Assets", "Anim", "Render", "Behavior", "Pipeline"]) {
    for (const file of readdirSync(join(project, "Sources", dir)).filter((f) => f.endsWith(".swift"))) {
      const text = await Bun.file(join(project, "Sources", dir, file)).text();
      const out = join(temp, `${dir}_${file}`);
      await Bun.write(out, text.replace(/^import Pepsi\w+$/gm, ""));
      sources.push(out);
    }
  }
  const binary = join(temp, "swift_trace");
  await $`swiftc -O -wmo -parse-as-library -o ${binary} ${sources} ${join(import.meta.dir, "swift_trace.swift")}`;
  references.push(["swift", [binary, assets]]);
}

let failed = false;
const covered = new Set<string>();
for (const seed of [1, 7, 12345, 987654321]) {
  const rows = script(seed, 15000);
  const input = [seed, ...rows.map((r) => r.join(" "))].join("\n") + "\n";
  const actual = await wasmTrace(seed, rows);
  for (const line of actual) covered.add(line.split(" ").at(-1)!);
  const traces: [string, string[]][] = [];
  for (const [name, command] of references) {
    const proc = Bun.spawn(command, { stdin: new TextEncoder().encode(input), stdout: "pipe", stderr: "inherit" });
    const expected = (await new Response(proc.stdout).text()).trimEnd().split("\n");
    if ((await proc.exited) !== 0) throw new Error(`${name} trace failed`);
    traces.push([name, expected]);
    const first = actual.findIndex((line, i) => line !== expected[i]);
    const differing = actual.filter((line, i) => line !== expected[i]).length;
    // Everything but the two position doubles: flags, size, origin, frame hash, sound.
    const visible = (line = "") => line.split(" ").filter((_, i) => i !== 3 && i !== 4).join(" ");
    const seen = actual.filter((line, i) => visible(line) !== visible(expected[i])).length;
    console.log(`seed ${seed}: wasm vs ${name}: ${actual.length} ticks, ${differing} differ, ${seen} visibly`);
    if (differing) console.log(`  first at tick ${first + 1}\n  wasm ${actual[first]}\n  ${name} ${expected[first]}`);
    // Wasm's libm may differ from the host's in the last bit of x/y; nothing visible may.
    if (seen || expected.length !== actual.length) failed = true;
  }
  // The two native builds share a libm, so they must agree to the bit.
  const [rust, swift] = traces;
  if (rust && swift) {
    const differing = rust[1].filter((line, i) => line !== swift[1][i]).length;
    console.log(`seed ${seed}: native Rust vs Swift: ${differing} differ`);
    if (differing || rust[1].length !== swift[1].length) failed = true;
  }
}
console.log(`sounds exercised: ${[...covered].filter((s) => s !== "-").sort().join(" ")}`);
rmSync(temp, { recursive: true, force: true });
process.exit(failed ? 1 : 0);
