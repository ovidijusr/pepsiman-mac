/**
 * A small Win95 window manager: z-order, focus (navy vs grey title bars),
 * dragging by the title bar, minimise/maximise/close, and taskbar buttons.
 */

export interface WinRect { left: number; top: number; width?: number; height?: number }

export interface Win {
  name: string;
  el: HTMLElement;
  tool: boolean;
  minimized: boolean;
  maximized: boolean;
  restore?: { left: string; top: string; width: string; height: string };
  placed: boolean;
}

export interface WmEvents {
  onFocus(win: Win): void;
  onClose(win: Win): void;
  place(win: Win, desk: { w: number; h: number }): WinRect;
}

const Z_BASE = 100;

export class WindowManager {
  private wins = new Map<string, Win>();
  private stack: Win[] = [];
  private focused: Win | null = null;

  constructor(private desk: HTMLElement, private taskButtons: HTMLElement, private events: WmEvents) {
    for (const el of desk.querySelectorAll<HTMLElement>(".window[data-window]")) {
      const win: Win = {
        name: el.dataset.window!,
        el,
        tool: el.hasAttribute("data-tool"),
        minimized: false,
        maximized: false,
        placed: false,
      };
      this.wins.set(win.name, win);
      this.wire(win);
      if (!el.hidden) this.stack.push(win);
    }
    window.addEventListener("resize", () => this.keepOnScreen());
  }

  get(name: string): Win | undefined { return this.wins.get(name); }
  isOpen(name: string): boolean { const w = this.wins.get(name); return !!w && !w.el.hidden; }
  get focusedWindow(): Win | null { return this.focused; }

  /** Lay out windows that are visible in the static HTML (the ReadMe). */
  placeInitial(): void {
    for (const w of this.stack) this.placeIfNeeded(w);
    this.restack();
    this.renderTaskbar();
  }

  open(name: string, { focus = true }: { focus?: boolean } = {}): Win | undefined {
    const win = this.wins.get(name);
    if (!win) return;
    win.el.hidden = false;
    win.minimized = false;
    win.el.classList.remove("minimized");
    this.placeIfNeeded(win);
    if (!this.stack.includes(win)) this.stack.push(win);
    if (focus) this.focus(win); else { this.restack(); this.renderTaskbar(); }
    return win;
  }

  close(name: string): void {
    const win = this.wins.get(name);
    if (!win || win.el.hidden) return;
    win.el.hidden = true;
    this.stack = this.stack.filter((w) => w !== win);
    if (this.focused === win) this.setFocused(null);
    this.restack();
    this.renderTaskbar();
    this.events.onClose(win);
  }

  /** Hide without the close semantics (palette toggle via menu, behavior.md §10.1). */
  hide(name: string): void {
    const win = this.wins.get(name);
    if (!win || win.el.hidden) return;
    win.el.hidden = true;
    this.stack = this.stack.filter((w) => w !== win);
    if (this.focused === win) this.setFocused(null);
    this.restack();
    this.renderTaskbar();
  }

  focus(win: Win): void {
    if (win.minimized) { win.minimized = false; win.el.classList.remove("minimized"); }
    this.stack = this.stack.filter((w) => w !== win);
    this.stack.push(win);
    this.setFocused(win);
    this.restack();
    this.renderTaskbar();
    this.events.onFocus(win);
  }

  /** Something outside every window (desktop, Pepsiman, tray) took focus. */
  blurAll(): void {
    this.setFocused(null);
    this.renderTaskbar();
  }

  minimize(win: Win): void {
    win.minimized = true;
    win.el.classList.add("minimized");
    if (this.focused === win) this.setFocused(null);
    this.renderTaskbar();
  }

  toggleMaximize(win: Win): void {
    const s = win.el.style;
    if (win.maximized) {
      Object.assign(s, win.restore);
      win.maximized = false;
    } else {
      win.restore = { left: s.left, top: s.top, width: s.width, height: s.height };
      Object.assign(s, { left: "0px", top: "0px", width: `${this.desk.clientWidth}px`, height: `${this.desk.clientHeight}px` });
      win.maximized = true;
    }
    win.el.classList.toggle("maximized", win.maximized);
  }

  // ---- internals -------------------------------------------------------------------------

  private setFocused(win: Win | null): void {
    this.focused = win;
    for (const w of this.wins.values()) w.el.classList.toggle("focused", w === win);
  }

  private restack(): void {
    this.stack.forEach((w, i) => { w.el.style.zIndex = String(Z_BASE + i); });
  }

  private placeIfNeeded(win: Win): void {
    if (win.placed) return;
    const r = this.events.place(win, { w: this.desk.clientWidth, h: this.desk.clientHeight });
    const s = win.el.style;
    if (r.width !== undefined) s.width = `${Math.round(r.width)}px`;
    if (r.height !== undefined) s.height = `${Math.round(r.height)}px`;
    // Measure after sizing so centred dialogs use their real height.
    const w = r.width ?? win.el.offsetWidth;
    const h = r.height ?? win.el.offsetHeight;
    s.left = `${Math.round(r.left < 0 ? (this.desk.clientWidth - w) / 2 : r.left)}px`;
    s.top = `${Math.round(r.top < 0 ? Math.max(8, (this.desk.clientHeight - h) / 2.4) : r.top)}px`;
    win.placed = true;
  }

  private keepOnScreen(): void {
    const W = this.desk.clientWidth, H = this.desk.clientHeight;
    for (const w of this.wins.values()) {
      if (w.maximized) {
        Object.assign(w.el.style, { width: `${W}px`, height: `${H}px` });
        continue;
      }
      if (!w.placed) continue;
      const left = parseFloat(w.el.style.left) || 0;
      const top = parseFloat(w.el.style.top) || 0;
      w.el.style.left = `${clamp(left, 40 - w.el.offsetWidth, W - 40)}px`;
      w.el.style.top = `${clamp(top, 0, H - 20)}px`;
    }
  }

  private wire(win: Win): void {
    const el = win.el;
    el.addEventListener("pointerdown", () => {
      if (this.focused !== win || this.stack[this.stack.length - 1] !== win) this.focus(win);
      else this.events.onFocus(win);
    });
    el.addEventListener("click", (e) => {
      const btn = (e.target as Element).closest<HTMLElement>("[data-action]");
      if (!btn || !el.contains(btn)) return;
      const action = btn.dataset.action;
      if (action === "close") this.close(win.name);
      else if (action === "minimize") this.minimize(win);
      else if (action === "maximize") this.toggleMaximize(win);
    });

    const bar = el.querySelector<HTMLElement>(".titlebar");
    if (!bar) return;
    bar.addEventListener("dblclick", (e) => {
      if (el.hasAttribute("data-maximizable") && !(e.target as Element).closest("button")) this.toggleMaximize(win);
    });
    bar.addEventListener("pointerdown", (e) => {
      if (e.button !== 0 || (e.target as Element).closest("button") || win.maximized) return;
      e.preventDefault();
      bar.setPointerCapture(e.pointerId);
      const startX = e.clientX, startY = e.clientY;
      const left0 = el.offsetLeft, top0 = el.offsetTop;
      const W = this.desk.clientWidth, H = this.desk.clientHeight;
      const move = (ev: PointerEvent) => {
        el.style.left = `${clamp(left0 + ev.clientX - startX, 40 - el.offsetWidth, W - 40)}px`;
        el.style.top = `${clamp(top0 + ev.clientY - startY, 0, H - 20)}px`;
      };
      const up = () => {
        bar.removeEventListener("pointermove", move);
        bar.removeEventListener("pointerup", up);
        bar.removeEventListener("pointercancel", up);
      };
      bar.addEventListener("pointermove", move);
      bar.addEventListener("pointerup", up);
      bar.addEventListener("pointercancel", up);
    });
  }

  private renderTaskbar(): void {
    const frag = document.createDocumentFragment();
    for (const win of this.wins.values()) {
      if (win.tool || win.el.hidden) continue;
      const b = document.createElement("button");
      b.type = "button";
      b.className = "task-button";
      if (this.focused === win && !win.minimized) b.classList.add("pressed");
      const icon = win.el.dataset.taskIcon;
      if (icon) {
        const img = document.createElement("img");
        img.src = icon; img.width = 16; img.height = 16; img.alt = "";
        b.appendChild(img);
      }
      const span = document.createElement("span");
      span.textContent = win.el.querySelector(".titlebar-text")?.textContent ?? win.name;
      b.appendChild(span);
      b.addEventListener("click", () => {
        if (this.focused === win && !win.minimized) this.minimize(win);
        else this.focus(win);
      });
      frag.appendChild(b);
    }
    this.taskButtons.replaceChildren(frag);
  }
}

function clamp(v: number, lo: number, hi: number): number {
  return Math.min(Math.max(v, lo), Math.max(lo, hi));
}
