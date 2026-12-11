/**
 * Single-voice sound, like WINMM PlaySound in the original: starting any
 * sound cuts the one that is playing (specs/behavior.md §9).
 *
 * Browsers keep an AudioContext suspended until the first user gesture, so
 * a sound requested before that (start.wav at launch) is held briefly and
 * played on unlock if it is still fresh. Clips download lazily, and not at all
 * before that first gesture: a visitor who only looks never fetches them.
 */
const PENDING_TTL_MS = 2500;

export class SoundBank {
  private ctx: AudioContext | null = null;
  private buffers = new Map<string, AudioBuffer>();
  private urls: Map<string, string>;
  private loading = new Map<string, Promise<void>>();
  private current: AudioBufferSourceNode | null = null;
  private pending: { name: string; at: number } | null = null;
  /** True after the first pointer/key/touch; until then nothing is downloaded. */
  private gestured = false;
  private prefetchWanted = false;
  muted = false;

  constructor(clips: { name: string; url: string }[]) {
    this.urls = new Map(clips.map((c) => [c.name, c.url]));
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
    for (const name of this.urls.keys()) void this.load(name);
  }

  private load(name: string): Promise<void> {
    const url = this.urls.get(name);
    const ctx = this.context();
    if (!url || !ctx) return Promise.resolve();
    let job = this.loading.get(name);
    if (!job) {
      job = (async () => {
        const res = await fetch(url);
        if (!res.ok) throw new Error(`HTTP ${res.status}`);
        this.buffers.set(name, await ctx.decodeAudioData(await res.arrayBuffer()));
        this.flush();
      })().catch((err) => {
        this.loading.delete(name); // try again next time it is wanted
        console.warn(`[pepsiman] could not load ${name}.mp3`, err);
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
