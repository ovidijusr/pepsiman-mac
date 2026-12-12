/**
 * The floating 6×2 "MenuDialog" (resource 262): twelve CBitmapButtons using
 * the original T1..T12 U/D bitmaps (one sprite sheet, see sprite.ts), laid out with no gaps (behavior.md §10.4).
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

/**
 * Cut the sheet back into its 32×32 faces: [column][0 = U, 1 = D]. The buttons
 * stay <img>s because CSS background-position samples neighbouring pixels at
 * fractional zoom (150%), which visibly distorts the bitmaps.
 */
async function sliceSheet(url: string): Promise<[up: string, down: string][]> {
  const sheet = new Image();
  sheet.src = url;
  await sheet.decode();
  const canvas = document.createElement("canvas");
  canvas.width = canvas.height = 32;
  const ctx = canvas.getContext("2d")!;
  const cut = (col: number, row: number) => {
    ctx.clearRect(0, 0, 32, 32);
    ctx.drawImage(sheet, col * 32, row * 32, 32, 32, 0, 0, 32, 32);
    return canvas.toDataURL();
  };
  return PALETTE_BUTTONS.map((_, col) => [cut(col, 0), cut(col, 1)]);
}

interface Face { up: string; down: string; pressed: boolean; flipped: boolean; el: HTMLImageElement }

/** CBitmapButton: holding a button inverts whichever face it is resting on. */
function showFace(f: Face): void {
  const src = f.pressed !== f.flipped ? f.down : f.up;
  if (src) f.el.src = src;
}

export class Palette {
  private faces = new Map<number, Face>();

  constructor(grid: HTMLElement, sheetUrl: string, onAction: (a: PaletteAction, tip: string) => void) {
    for (const spec of PALETTE_BUTTONS) {
      const btn = document.createElement("button");
      btn.type = "button";
      btn.className = "palette-button";
      btn.dataset.tip = spec.tip;
      btn.setAttribute("aria-label", spec.tip);
      const img = document.createElement("img");
      img.width = 32;
      img.height = 32;
      img.alt = "";
      img.draggable = false;
      btn.appendChild(img);
      const face: Face = { up: "", down: "", pressed: false, flipped: false, el: img };
      this.faces.set(spec.index, face);

      // CBitmapButton shows the D face while held and fires on release inside the button.
      const showPressed = (pressed: boolean) => {
        face.pressed = pressed;
        showFace(face);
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
        if (fire && inside) onAction(spec.action, spec.tip);
      };
      btn.addEventListener("pointerup", (e) => release(e, true));
      btn.addEventListener("pointercancel", (e) => release(e, false));
      // Keyboard activation (Enter/Space) arrives as a click with detail 0.
      btn.addEventListener("click", (e) => { if (e.detail === 0) onAction(spec.action, spec.tip); });
      grid.appendChild(btn);
    }
    sliceSheet(sheetUrl).then((cut) => {
      for (const [index, face] of this.faces) {
        [face.up, face.down] = cut[index - 1]!;
        showFace(face);
      }
    }, (err) => console.warn("[pepsiman] could not load the palette bitmaps", err));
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
    showFace(f);
  }
}
