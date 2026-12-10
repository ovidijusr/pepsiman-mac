/**
 * The floating 6×2 "MenuDialog" (resource 262): twelve CBitmapButtons using
 * the original T1..T12 U/D bitmaps, laid out with no gaps (behavior.md §10.4).
 */
import type { TrickKey } from "./pepsi-runtime.ts";

export type PaletteAction =
  | { kind: "trick"; key: TrickKey }
  | { kind: "size"; step: number }
  | { kind: "quit" };

interface ButtonSpec { index: number; tip: string; action: PaletteAction }

export const PALETTE_BUTTONS: ButtonSpec[] = [
  { index: 1, tip: "Shuwaa! pose (S)", action: { kind: "trick", key: "s" } },
  { index: 2, tip: "Backflip (T)", action: { kind: "trick", key: "t" } },
  { index: 3, tip: "Snowboard (B)", action: { kind: "trick", key: "b" } },
  { index: 4, tip: "Training 1 (H)", action: { kind: "trick", key: "h" } },
  { index: 5, tip: "Training 2 (K)", action: { kind: "trick", key: "k" } },
  { index: 6, tip: "Training 3 (W)", action: { kind: "trick", key: "w" } },
  { index: 7, tip: "Vending machine 1 (M)", action: { kind: "trick", key: "m" } },
  { index: 8, tip: "Vending machine 2 (V)", action: { kind: "trick", key: "v" } },
  { index: 9, tip: "Turn into a can (C)", action: { kind: "trick", key: "c" } },
  { index: 10, tip: "Largest size (Ctrl+L)", action: { kind: "size", step: 5 } },
  { index: 11, tip: "Smallest size (Ctrl+S)", action: { kind: "size", step: 1 } },
  { index: 12, tip: "Quit (Ctrl+Q)", action: { kind: "quit" } },
];

export class Palette {
  private faces = new Map<number, { up: string; down: string; flipped: boolean; el: HTMLImageElement }>();

  constructor(grid: HTMLElement, menu: Record<string, string>, onAction: (a: PaletteAction) => void) {
    for (const spec of PALETTE_BUTTONS) {
      const btn = document.createElement("button");
      btn.type = "button";
      btn.className = "palette-button";
      btn.dataset.tip = spec.tip;
      btn.setAttribute("aria-label", spec.tip);
      const img = document.createElement("img");
      const up = menu[`T${spec.index}U`] ?? "";
      const down = menu[`T${spec.index}D`] ?? up;
      img.src = up;
      img.width = 32;
      img.height = 32;
      img.alt = "";
      img.draggable = false;
      btn.appendChild(img);
      const face = { up, down, flipped: false, el: img };
      this.faces.set(spec.index, face);

      // CBitmapButton shows the D face while held and fires on release inside the button.
      const showPressed = (pressed: boolean) => {
        img.src = pressed !== face.flipped ? face.down : face.up;
      };
      btn.addEventListener("pointerdown", (e) => {
        if (e.button !== 0) return;
        btn.setPointerCapture(e.pointerId);
        btn.classList.add("held");
        showPressed(true);
      });
      btn.addEventListener("pointermove", (e) => {
        if (!btn.classList.contains("held")) return;
        const r = btn.getBoundingClientRect();
        const inside = e.clientX >= r.left && e.clientX < r.right && e.clientY >= r.top && e.clientY < r.bottom;
        showPressed(inside);
      });
      const release = (e: PointerEvent, fire: boolean) => {
        if (!btn.classList.contains("held")) return;
        btn.classList.remove("held");
        const r = btn.getBoundingClientRect();
        const inside = e.clientX >= r.left && e.clientX < r.right && e.clientY >= r.top && e.clientY < r.bottom;
        showPressed(false);
        if (fire && inside) onAction(spec.action);
      };
      btn.addEventListener("pointerup", (e) => release(e, true));
      btn.addEventListener("pointercancel", (e) => release(e, false));
      // Keyboard activation (Enter/Space) arrives as a click with detail 0.
      btn.addEventListener("click", (e) => { if (e.detail === 0) onAction(spec.action); });
      grid.appendChild(btn);
    }
  }

  /**
   * Size-button faces (00407df0 → 00408000): step 5 flips T10, step 1 flips
   * T11, so the selected extreme shows as pressed; any middle size shows both up.
   */
  setSizeStep(step: number): void {
    this.flip(10, step === 5);
    this.flip(11, step === 1);
  }

  private flip(index: number, flipped: boolean): void {
    const f = this.faces.get(index);
    if (!f) return;
    f.flipped = flipped;
    f.el.src = flipped ? f.down : f.up;
  }
}
