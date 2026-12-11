/**
 * Browser host for pepsi_wasm.wasm (contract: wasm/ABI.md).
 *
 * The engine owns the whole simulation and the software renderer; this file
 * feeds it input once per tick, copies the RGBA sprite onto a tightly sized
 * <canvas>, plays the sounds it asks for, and maps clicks on opaque pixels
 * to Active mode + dragging, as CCharacterWnd did in 1998.
 */
import type { AssetManifest, AssetRef } from "./manifest.ts";
import { unpackCore, type CoreFiles } from "./pack.ts";
import type { SoundBank } from "./audio.ts";

/** 60 / 1.75 ms: the steady-state period of CPepsiApp::OnIdle (specs/behavior.md §1). */
export const TICK_MS = 60 / 1.75;
/** After a stall (background tab, breakpoint) run at most this many catch-up ticks. */
const MAX_TICKS_PER_FRAME = 4;

export const TRICK_KEYS = ["s", "t", "b", "h", "k", "w", "m", "v", "c"] as const;
export type TrickKey = (typeof TRICK_KEYS)[number];

interface PepsiExports {
  memory: WebAssembly.Memory;
  alloc(len: number): number;
  dealloc(ptr: number, len: number): void;
  load_bac(ptr: number, len: number): number;
  load_bmp(slot: number, ptr: number, len: number): number;
  load_tbd(ptr: number, len: number): number;
  load_mot(ptr: number, len: number): number;
  load_tra(namePtr: number, nameLen: number, dataPtr: number, dataLen: number): number;
  init_engine(sizeStep: number, seed: number, screenW: number, screenH: number): number;
  set_input(
    nowLo: number, nowHi: number, active: number, hasCursor: number, cursorX: number, cursorY: number,
    dragging: number, dragX: number, dragY: number, screenW: number, screenH: number,
  ): void;
  push_trick_command(ascii: number): void;
  push_char(ascii: number): void;
  request_size_step(step: number): void;
  step(): number;
  sprite_rgba_ptr(): number;
  sprite_width(): number;
  sprite_height(): number;
  sprite_origin_x(): number;
  sprite_origin_y(): number;
  character_x(): number;
  character_y(): number;
  hit_test(localX: number, localY: number): number;
  size_step(): number;
  take_sound_ptr(): number;
  take_sound_len(): number;
}

const REQUIRED_EXPORTS: (keyof PepsiExports)[] = [
  "memory", "alloc", "dealloc", "load_bac", "load_bmp", "load_tbd", "load_mot", "load_tra", "init_engine",
  "set_input", "push_trick_command", "push_char", "request_size_step", "step", "sprite_rgba_ptr",
  "sprite_width", "sprite_height", "sprite_origin_x", "sprite_origin_y", "character_x", "character_y",
  "hit_test", "size_step", "take_sound_ptr", "take_sound_len",
];

const STEP_RENDERED = 1;
const STEP_MOVED = 2;
const STEP_SOUND = 4;
const STEP_SIZE = 8;

export class EngineMissingError extends Error {
  constructor(detail: string) {
    super(detail);
    this.name = "EngineMissingError";
  }
}

/** Everything fetched once; kept so "Pepsiman" can be relaunched after Quit without re-downloading. */
export interface LoadedAssets extends CoreFiles {
  module: WebAssembly.Module;
}

async function fetchBytes(ref: AssetRef, onBytes: (n: number) => void): Promise<Uint8Array> {
  const res = await fetch(ref.url);
  if (!res.ok) throw new Error(`${decodeURIComponent(ref.url)}: HTTP ${res.status}`);
  if (!res.body) {
    const buf = new Uint8Array(await res.arrayBuffer());
    onBytes(buf.byteLength);
    return buf;
  }
  const reader = res.body.getReader();
  const chunks: Uint8Array[] = [];
  let total = 0;
  for (;;) {
    const { done, value } = await reader.read();
    if (done) break;
    chunks.push(value);
    total += value.byteLength;
    onBytes(value.byteLength);
  }
  const out = new Uint8Array(total);
  let off = 0;
  for (const c of chunks) { out.set(c, off); off += c.byteLength; }
  return out;
}

/**
 * Compile the engine while it downloads. compileStreaming gets the fetch
 * Response itself (not a copy), so the request matches the <link rel=preload>
 * in index.html and browsers that cache compiled code by URL can do so.
 * Without compileStreaming, or when the response is not served as
 * application/wasm (which compileStreaming rejects), it falls back to
 * downloading the bytes and compiling them in one go.
 */
async function compileEngine(ref: AssetRef): Promise<WebAssembly.Module> {
  const res = await fetch(ref.url);
  if (!res.ok) throw new Error(`${decodeURIComponent(ref.url)}: HTTP ${res.status}`);
  const isWasm = (res.headers.get("Content-Type") ?? "").split(";")[0]!.trim().toLowerCase() === "application/wasm";
  if (typeof WebAssembly.compileStreaming === "function" && isWasm) {
    try {
      return await WebAssembly.compileStreaming(res);
    } catch (err) {
      if (err instanceof WebAssembly.CompileError) throw err; // the bytes are bad; compiling them again won't help
      // Anything else (a browser quirk with streaming): fetch again, now from the HTTP cache, and compile whole.
      console.warn("[pepsiman] compileStreaming failed, compiling from bytes instead", err);
      const again = await fetch(ref.url);
      if (!again.ok) throw new Error(`${decodeURIComponent(ref.url)}: HTTP ${again.status}`);
      return WebAssembly.compile(await again.arrayBuffer());
    }
  }
  return WebAssembly.compile(await res.arrayBuffer());
}

/**
 * Compile the engine (streaming) and fetch the asset pack in parallel. Sounds
 * are not part of this: they wait for the first user gesture (audio.ts).
 * `onProgress` gets a 0..1 fraction of the uncompressed bytes in hand: the
 * pack as it streams in, the engine all at once when it has compiled (it is
 * about 6% of the total and usually done long before the pack).
 */
export async function loadAssets(
  manifest: AssetManifest,
  onProgress: (fraction: number, label: string) => void,
): Promise<LoadedAssets> {
  const wasm = manifest.wasm;
  if (!wasm) {
    throw new EngineMissingError("pepsi_wasm.wasm was not part of this build.");
  }
  const total = manifest.totalBytes || wasm.size + manifest.pack.size || 1;
  let packBytes = 0;
  let wasmDone = false;
  const report = () => {
    const got = Math.min(packBytes, manifest.pack.size) + (wasmDone ? wasm.size : 0);
    onProgress(Math.min(got / total, 1), packBytes < manifest.pack.size ? "Pepsiman data" : "pepsi_wasm.wasm");
  };

  const moduleP = compileEngine(wasm).then(
    (module) => { wasmDone = true; report(); return module; },
    (err) => {
      const what = err instanceof WebAssembly.CompileError ? "pepsi_wasm.wasm did not compile: " : "";
      throw new EngineMissingError(`${what}${err instanceof Error ? err.message : String(err)}`);
    },
  );
  const packP = fetchBytes(manifest.pack, (n) => { packBytes += n; report(); });
  const [module, pack] = await Promise.all([moduleP, packP]);
  return { module, ...unpackCore(pack, manifest.pack.entries) };
}

/**
 * The ABI is zero-import, but a debug build of the engine may still pull in an
 * `env` function or two (abort, a panic hook). Stub anything requested so
 * instantiation never fails on that; the stubs log once.
 */
function importStubs(module: WebAssembly.Module): WebAssembly.Imports {
  const imports: Record<string, Record<string, WebAssembly.ImportValue>> = {};
  for (const imp of WebAssembly.Module.imports(module)) {
    if (imp.kind !== "function") continue;
    (imports[imp.module] ??= {})[imp.name] = (...args: unknown[]) => {
      console.warn(`[pepsiman] engine called unimplemented import ${imp.module}.${imp.name}`, args);
      return 0;
    };
  }
  return imports;
}

export interface RuntimeEvents {
  onSizeStep(step: number): void;
  onActiveChange(active: boolean): void;
}

export class PepsiRuntime {
  private ex!: PepsiExports;
  private canvas: HTMLCanvasElement;
  private ctx2d: CanvasRenderingContext2D;
  private image: ImageData | null = null;
  private decoder = new TextDecoder();

  private raf = 0;
  private prefetched = false;
  private lastFrame = 0;
  private acc = 0;

  private originX = 0;
  private originY = 0;
  private spriteW = 0;
  private spriteH = 0;

  /** True once the pointer has been seen; before that there is nothing to chase. */
  hasCursor = false;
  private cursorX = 0;
  private cursorY = 0;
  private dragging = false;
  private grabX = 0;
  private grabY = 0;

  active = false;
  running = false;
  sizeStep = 5;

  constructor(
    private layer: HTMLElement,
    private sounds: SoundBank,
    private events: RuntimeEvents,
  ) {
    this.canvas = document.createElement("canvas");
    this.canvas.className = "pepsi-canvas";
    this.canvas.width = 1;
    this.canvas.height = 1;
    this.canvas.hidden = true;
    const ctx = this.canvas.getContext("2d");
    if (!ctx) throw new Error("2D canvas is not available");
    this.ctx2d = ctx;
    layer.appendChild(this.canvas);

    window.addEventListener("pointermove", (e) => this.trackPointer(e), { passive: true });
    window.addEventListener("pointerdown", (e) => this.trackPointer(e), { passive: true, capture: true });
    document.addEventListener("visibilitychange", () => { this.lastFrame = performance.now(); this.acc = 0; });
  }

  // ---- lifecycle -------------------------------------------------------------------------

  /** Instantiate a fresh engine from already-fetched assets and start ticking. */
  /**
   * `home` stands in for the pointer until a real one is seen. Without it the
   * engine's target starts at (0, 0) and he walks into the top-left corner.
   */
  async start(assets: LoadedAssets, sizeStep: number, home: { x: number; y: number }): Promise<void> {
    if (!this.hasCursor) {
      this.cursorX = home.x;
      this.cursorY = home.y;
      this.hasCursor = true;
    }
    const instance = await WebAssembly.instantiate(assets.module, importStubs(assets.module));
    const ex = instance.exports as unknown as PepsiExports;
    const missing = REQUIRED_EXPORTS.filter((k) => !(k in ex));
    if (missing.length) throw new EngineMissingError(`pepsi_wasm.wasm is missing exports: ${missing.join(", ")}`);
    this.ex = ex;

    this.check("load_bac", this.withBytes(assets.bac, (p, n) => ex.load_bac(p, n)));
    this.check("load_bmp(0)", this.withBytes(assets.bmp[0], (p, n) => ex.load_bmp(0, p, n)));
    this.check("load_bmp(1)", this.withBytes(assets.bmp[1], (p, n) => ex.load_bmp(1, p, n)));
    this.check("load_tbd", this.withBytes(assets.tbd, (p, n) => ex.load_tbd(p, n)));
    this.check("load_mot", this.withBytes(assets.mot, (p, n) => ex.load_mot(p, n)));
    const enc = new TextEncoder();
    for (const t of assets.tra) {
      const rc = this.withBytes(enc.encode(t.name), (np, nn) => this.withBytes(t.bytes, (dp, dn) => ex.load_tra(np, nn, dp, dn)));
      this.check(`load_tra(${t.name})`, rc);
    }
    const { w, h } = this.screenSize();
    const seed = Math.floor(Date.now() / 1000) >>> 0; // srand(time(NULL))
    this.check("init_engine", ex.init_engine(clampStep(sizeStep), seed, w, h));
    this.sizeStep = ex.size_step();
    this.events.onSizeStep(this.sizeStep);

    this.running = true;
    this.canvas.hidden = false;
    this.lastFrame = performance.now();
    this.acc = TICK_MS; // render the first frame immediately
    this.raf = requestAnimationFrame(this.frame);
  }

  /** Ctrl+Q / T12: end.wav, then the character disappears (the tray icon goes with it). */
  quit(): void {
    if (!this.running) return;
    cancelAnimationFrame(this.raf);
    this.running = false;
    this.dragging = false;
    this.canvas.hidden = true;
    this.setActive(false);
    this.sounds.play("end");
  }

  // ---- commands --------------------------------------------------------------------------

  setActive(on: boolean): void {
    if (this.active === on) return;
    this.active = on;
    this.layer.classList.toggle("active", on);
    this.events.onActiveChange(on);
  }

  trick(key: TrickKey): void {
    if (this.running) this.ex.push_trick_command(key.charCodeAt(0));
  }

  char(ch: string): void {
    const code = ch.charCodeAt(0);
    if (this.running && ch.length === 1 && code >= 0x20 && code < 0x7f) this.ex.push_char(code);
  }

  requestSize(step: number): void {
    if (this.running) this.ex.request_size_step(clampStep(step));
  }

  // ---- hit testing and dragging ------------------------------------------------------------

  /** True when the client point lands on an opaque Pepsiman pixel. */
  hitTest(clientX: number, clientY: number): boolean {
    if (!this.running || this.spriteW === 0) return false;
    const r = this.layer.getBoundingClientRect();
    const lx = Math.floor(clientX - r.left - this.originX);
    const ly = Math.floor(clientY - r.top - this.originY);
    if (lx < 0 || ly < 0 || lx >= this.spriteW || ly >= this.spriteH) return false;
    return this.ex.hit_test(lx, ly) === 1;
  }

  /** WM_LBUTTONDOWN on the character: grab = cursor − trunc(x, y) (behavior.md §8.1). */
  beginDrag(e: PointerEvent): void {
    this.trackPointer(e);
    this.grabX = this.cursorX - Math.trunc(this.ex.character_x());
    this.grabY = this.cursorY - Math.trunc(this.ex.character_y());
    this.dragging = true;
    const end = () => {
      this.dragging = false;
      window.removeEventListener("pointerup", end, true);
      window.removeEventListener("pointercancel", end, true);
    };
    window.addEventListener("pointerup", end, true);
    window.addEventListener("pointercancel", end, true);
  }

  // ---- internals ---------------------------------------------------------------------------

  private trackPointer(e: PointerEvent): void {
    const r = this.layer.getBoundingClientRect();
    this.cursorX = e.clientX - r.left;
    this.cursorY = e.clientY - r.top;
    this.hasCursor = true;
  }

  private screenSize() {
    return { w: Math.max(1, this.layer.clientWidth), h: Math.max(1, this.layer.clientHeight) };
  }

  private withBytes<T>(bytes: Uint8Array, fn: (ptr: number, len: number) => T): T {
    const ptr = this.ex.alloc(bytes.byteLength);
    if (ptr === 0) throw new Error(`engine could not allocate ${bytes.byteLength} bytes`);
    new Uint8Array(this.ex.memory.buffer, ptr, bytes.byteLength).set(bytes);
    try {
      return fn(ptr, bytes.byteLength);
    } finally {
      this.ex.dealloc(ptr, bytes.byteLength);
    }
  }

  private check(what: string, rc: number): void {
    if (rc !== 0) throw new Error(`${what} failed with code ${rc}`);
  }

  private frame = (now: number): void => {
    if (!this.running) return;
    this.acc += now - this.lastFrame;
    this.lastFrame = now;
    if (this.acc > TICK_MS * MAX_TICKS_PER_FRAME) this.acc = TICK_MS;
    while (this.acc >= TICK_MS) {
      this.tick();
      this.acc -= TICK_MS;
      // Sounds stay off the boot path: ask for them once something is on screen.
      if (!this.prefetched) {
        this.prefetched = true;
        setTimeout(() => this.sounds.prefetch(), 0);
      }
      if (!this.running) return;
    }
    this.raf = requestAnimationFrame(this.frame);
  };

  private tick(): void {
    const ex = this.ex;
    const nowMs = Date.now();
    const { w, h } = this.screenSize();
    ex.set_input(
      nowMs % 0x1_0000_0000 >>> 0, Math.floor(nowMs / 0x1_0000_0000),
      this.active ? 1 : 0,
      this.hasCursor ? 1 : 0, this.cursorX, this.cursorY,
      this.dragging ? 1 : 0,
      this.dragging ? Math.trunc(this.cursorX) - this.grabX : Number.NaN,
      this.dragging ? Math.trunc(this.cursorY) - this.grabY : Number.NaN,
      w, h,
    );
    const bits = ex.step();

    if (bits & STEP_RENDERED) this.blit();
    if (bits & (STEP_RENDERED | STEP_MOVED)) {
      this.originX = ex.sprite_origin_x();
      this.originY = ex.sprite_origin_y();
      this.canvas.style.transform = `translate(${this.originX}px, ${this.originY}px)`;
    }
    if (bits & STEP_SOUND) {
      const ptr = ex.take_sound_ptr() >>> 0;
      const len = ex.take_sound_len() >>> 0;
      if (len > 0) this.sounds.play(this.decoder.decode(new Uint8Array(ex.memory.buffer, ptr, len)).toLowerCase());
    }
    if (bits & STEP_SIZE) {
      this.sizeStep = ex.size_step();
      this.events.onSizeStep(this.sizeStep);
    }
  }

  private blit(): void {
    const ex = this.ex;
    const w = ex.sprite_width();
    const h = ex.sprite_height();
    this.spriteW = Math.max(0, w);
    this.spriteH = Math.max(0, h);
    if (w <= 0 || h <= 0) {
      this.canvas.style.visibility = "hidden";
      return;
    }
    this.canvas.style.visibility = "";
    if (this.canvas.width !== w || this.canvas.height !== h || !this.image) {
      this.canvas.width = w;
      this.canvas.height = h;
      this.image = this.ctx2d.createImageData(w, h);
    }
    // Fresh view every time: memory.buffer is replaced if the engine grows its heap.
    this.image.data.set(new Uint8Array(ex.memory.buffer, ex.sprite_rgba_ptr() >>> 0, w * h * 4));
    this.ctx2d.putImageData(this.image, 0, 0);
  }
}

function clampStep(step: number): number {
  return Math.min(5, Math.max(1, Math.round(step) || 5));
}
