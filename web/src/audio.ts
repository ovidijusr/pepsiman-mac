/**
 * Single-voice sound, like WINMM PlaySound in the original: starting any
 * sound cuts the one that is playing (specs/behavior.md §9).
 *
 * Browsers keep an AudioContext suspended until the first user gesture, so
 * a sound requested before that (start.wav at launch) is held briefly and
 * played on unlock if it is still fresh. The clips live in one file (the audio
 * pack, see build.ts), which is not fetched before that first gesture: a
 * visitor who only looks never downloads it. After it, the pack is fetched
 * once and each clip is cut out and decoded the first time it is wanted.
 */
import type { AssetManifest } from "./manifest.ts";

const PENDING_TTL_MS = 2500;

export class SoundBank {
  private ctx: AudioContext | null = null;
  private buffers = new Map<string, AudioBuffer>();
  private packUrl: string;
  /** Clip name → [offset, length] in the pack. */
  private clips: Map<string, [number, number]>;
  private pack: Promise<Uint8Array> | null = null;
  private loading = new Map<string, Promise<void>>();
  private current: AudioBufferSourceNode | null = null;
  private pending: { name: string; at: number } | null = null;
  /** True after the first pointer/key/touch; until then nothing is downloaded. */
  private gestured = false;
  private prefetchWanted = false;
  muted = false;

  constructor(audio: AssetManifest["audio"]) {
    this.packUrl = audio.url;
    this.clips = new Map(audio.entries.map(([name, offset, length]) => [name, [offset, length]]));
    const unlock = () => {
      if (!this.gestured) {
        this.gestured = true;
        if (this.prefetchWanted) this.prefetch();
        else if (this.pending) void this.load(this.pending.name);
      }
      const ctx = this.context();
      if (!ctx || ctx.state === "running") return;
      ctx.resume().then(() => this.flush(), () => {});
    };
    for (const type of ["pointerdown", "keydown", "touchend"] as const) {
      window.addEventListener(type, unlock, { capture: true, passive: true });
    }
  }

  private context(): AudioContext | null {
    if (this.ctx) return this.ctx;
    const Ctor = window.AudioContext ?? (window as unknown as { webkitAudioContext?: typeof AudioContext }).webkitAudioContext;
    if (!Ctor) return null;
    this.ctx = new Ctor();
    return this.ctx;
  }

  /** Download and decode every clip in the background, once the visitor has interacted. */
  prefetch(): void {
    if (!this.gestured) { this.prefetchWanted = true; return; }
    for (const name of this.clips.keys()) void this.load(name);
  }

  /** The whole audio pack, downloaded once however many clips ask for it. */
  private fetchPack(): Promise<Uint8Array> {
    this.pack ??= (async () => {
      const res = await fetch(this.packUrl);
      if (!res.ok) throw new Error(`${decodeURIComponent(this.packUrl)}: HTTP ${res.status}`);
      return new Uint8Array(await res.arrayBuffer());
    })().catch((err) => {
      this.pack = null; // a later play() tries again
      throw err;
    });
    return this.pack;
  }

  private load(name: string): Promise<void> {
    const clip = this.clips.get(name);
    const ctx = this.context();
    if (!clip || !ctx) return Promise.resolve();
    let job = this.loading.get(name);
    if (!job) {
      job = (async () => {
        const pack = await this.fetchPack();
        const [offset, length] = clip;
        if (offset + length > pack.byteLength) throw new Error("audio pack is truncated");
        // decodeAudioData detaches the ArrayBuffer it is given, so it gets its own copy of the clip,
        // never a view of the shared pack.
        const bytes = pack.slice(offset, offset + length).buffer;
        this.buffers.set(name, await ctx.decodeAudioData(bytes));
        this.flush();
      })().catch((err) => {
        this.loading.delete(name); // try again next time it is wanted
        console.warn(`[pepsiman] could not load sound ${name}`, err);
      });
      this.loading.set(name, job);
    }
    return job;
  }

  play(name: string): void {
    if (this.muted) return;
    this.stop();
    this.pending = { name, at: performance.now() };
    if (this.buffers.has(name)) this.flush();
    else if (this.gestured) void this.load(name);
  }

  /** Start the pending sound once it is both downloaded and allowed to play. */
  private flush(): void {
    const p = this.pending;
    const ctx = this.context();
    if (!p || !ctx) return;
    if (performance.now() - p.at >= PENDING_TTL_MS) { this.pending = null; return; }
    const buf = this.buffers.get(p.name);
    if (!buf || ctx.state !== "running") return;
    this.pending = null;
    this.stop();
    const src = ctx.createBufferSource();
    src.buffer = buf;
    src.connect(ctx.destination);
    src.onended = () => { if (this.current === src) this.current = null; };
    src.start();
    this.current = src;
  }

  stop(): void {
    try { this.current?.stop(); } catch { /* already ended */ }
    this.current = null;
  }

  setMuted(m: boolean): void {
    this.muted = m;
    if (m) { this.stop(); this.pending = null; }
  }
}
