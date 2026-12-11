/**
 * 32×32 Win95-style pixel icons for the things the 1998 assets don't cover
 * (a text file, a floppy, a shortcut folder, a warning sign). Drawn into a grid
 * with the 16-colour VGA palette and emitted as crisp SVG at build time.
 */

const C = {
  k: "#000000",
  w: "#ffffff",
  s: "#c0c0c0",
  g: "#808080",
  n: "#000080",
  b: "#0000ff",
  y: "#ffff00",
  o: "#808000",
  r: "#ff0000",
  m: "#800000",
} as const;
type Colour = keyof typeof C;

class Grid {
  px: (Colour | null)[][];
  constructor(readonly size = 32) {
    this.px = Array.from({ length: size }, () => Array<Colour | null>(size).fill(null));
  }
  set(x: number, y: number, c: Colour) {
    if (x >= 0 && y >= 0 && x < this.size && y < this.size) this.px[y]![x] = c;
  }
  rect(x: number, y: number, w: number, h: number, c: Colour) {
    for (let j = y; j < y + h; j++) for (let i = x; i < x + w; i++) this.set(i, j, c);
  }
  frame(x: number, y: number, w: number, h: number, c: Colour) {
    this.rect(x, y, w, 1, c);
    this.rect(x, y + h - 1, w, 1, c);
    this.rect(x, y, 1, h, c);
    this.rect(x + w - 1, y, 1, h, c);
  }
  /** One <path> per colour, one "M x yh w v1 h-w z" run per row segment: the same pixels as a rect per run, at a fraction of the bytes. */
  toSvg(): string {
    const runs = new Map<Colour, string>();
    for (let y = 0; y < this.size; y++) {
      let x = 0;
      while (x < this.size) {
        const c = this.px[y]![x];
        if (!c) { x++; continue; }
        let run = 1;
        while (x + run < this.size && this.px[y]![x + run] === c) run++;
        runs.set(c, `${runs.get(c) ?? ""}M${x} ${y}h${run}v1h-${run}z`);
        x += run;
      }
    }
    let body = "";
    for (const [c, d] of runs) body += `<path fill="${C[c]}" d="${d}"/>`;
    return `<svg xmlns="http://www.w3.org/2000/svg" width="${this.size}" height="${this.size}" viewBox="0 0 ${this.size} ${this.size}" shape-rendering="crispEdges">${body}</svg>`;
  }
}

function textFile(): Grid {
  const g = new Grid();
  g.rect(9, 4, 18, 26, "g"); // drop shadow
  g.rect(7, 3, 18, 26, "w");
  g.frame(7, 3, 18, 26, "k");
  g.rect(8, 4, 16, 3, "s"); // binding strip
  for (let x = 9; x < 24; x += 3) { g.set(x, 2, "k"); g.set(x, 3, "k"); g.set(x, 4, "g"); }
  for (let y = 10; y <= 25; y += 3) g.rect(10, y, y === 25 ? 7 : 12, 1, "n");
  return g;
}

function floppy(): Grid {
  const g = new Grid();
  g.rect(6, 6, 23, 23, "g");
  g.rect(4, 4, 23, 23, "n");
  g.frame(4, 4, 23, 23, "k");
  g.rect(9, 4, 13, 8, "s"); // metal shutter
  g.frame(9, 4, 13, 8, "k");
  g.rect(17, 5, 3, 6, "n");
  g.rect(8, 15, 15, 12, "w"); // label
  g.frame(8, 15, 15, 12, "k");
  for (let y = 18; y <= 24; y += 3) g.rect(10, y, 11, 1, "g");
  g.rect(5, 24, 2, 2, "k");
  return g;
}

function shortcutFolder(): Grid {
  const g = new Grid();
  // folder back + tab
  g.rect(3, 6, 10, 3, "o");
  g.frame(3, 6, 10, 3, "k");
  g.rect(3, 8, 26, 19, "o");
  g.frame(3, 8, 26, 19, "k");
  // front flap
  g.rect(4, 12, 26, 15, "y");
  g.frame(4, 12, 26, 15, "k");
  g.rect(5, 13, 24, 1, "w");
  // shortcut badge
  g.rect(1, 19, 11, 11, "w");
  g.frame(1, 19, 11, 11, "k");
  // curved arrow pointing up-right
  g.rect(4, 26, 2, 2, "k");
  g.rect(4, 24, 2, 2, "k");
  g.rect(5, 23, 2, 2, "k");
  g.rect(6, 22, 3, 2, "k");
  g.rect(6, 21, 4, 1, "k");
  g.rect(8, 22, 2, 2, "k");
  g.set(9, 20, "k"); g.set(9, 24, "k");
  return g;
}

function warning(): Grid {
  const g = new Grid();
  const top = 3, bottom = 28, cx = 16;
  for (let y = top; y <= bottom; y++) {
    const half = Math.floor(((y - top) / (bottom - top)) * 14);
    g.rect(cx - half - 1, y, half * 2 + 2, 1, "k");
    if (y > top + 1 && y < bottom) g.rect(cx - half + 1, y, Math.max(half * 2 - 2, 0), 1, "y");
  }
  g.rect(15, 10, 3, 10, "k");
  g.rect(15, 23, 3, 3, "k");
  return g;
}

export function renderPixelIcons() {
  return {
    textFile: textFile().toSvg(),
    floppy: floppy().toSvg(),
    shortcutFolder: shortcutFolder().toSvg(),
    warning: warning().toSvg(),
  };
}

/**
 * SVG as a data: URI that is safe inside a double-quoted HTML attribute and in
 * JSON: quotes swapped to ', and only the characters URLs forbid escaped, so
 * the text stays readable to brotli (base64 would hide the repetition).
 */
export function svgDataUri(svg: string): string {
  return `data:image/svg+xml,${svg.replace(/"/g, "'").replace(/[%#<>]/g, encodeURIComponent)}`;
}
