/**
 * Single-voice sound, like WINMM PlaySound in the original: starting any
 * sound cuts the one that is playing (specs/behavior.md §9).
 *
 * Browsers keep an AudioContext suspended until the first user gesture, so
 * a sound requested before that (start.wav at launch) is held briefly and
 * played on unlock if it is still fresh.
 */
const PENDING_TTL_MS = 2500;

export class SoundBank {
  private ctx: AudioContext | null = null;
  private buffers = new Map<string, AudioBuffer>();
  private current: AudioBufferSourceNode | null = null;
  private pending: { name: string; at: number } | null = null;
  muted = false;

  constructor() {
    const unlock = () => {
      const ctx = this.context();
      if (!ctx || ctx.state === "running") return;
      ctx.resume().then(() => {
        const p = this.pending;
        this.pending = null;
        if (p && performance.now() - p.at < PENDING_TTL_MS) this.play(p.name);
      }, () => {});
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

  async add(name: string, bytes: ArrayBuffer): Promise<void> {
    const ctx = this.context();
    if (!ctx) return;
    try {
      // decodeAudioData detaches its input, so hand it a copy.
      this.buffers.set(name, await ctx.decodeAudioData(bytes.slice(0)));
    } catch (err) {
      console.warn(`[pepsiman] could not decode ${name}.wav`, err);
    }
  }

  play(name: string): void {
    if (this.muted) return;
    const ctx = this.context();
    const buf = this.buffers.get(name);
    if (!ctx || !buf) return;
    if (ctx.state !== "running") {
      this.pending = { name, at: performance.now() };
      return;
    }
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
