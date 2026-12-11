/** Shape of the asset list build.ts inlines into index.html (#pepsi-manifest). */
import type { PackEntry } from "./pack.ts";

export interface AssetRef {
  /** URL relative to the page, already percent-encoded. */
  url: string;
  /** Uncompressed byte size, used for the progress bar. */
  size: number;
}

/** [clip name (lowercased WAV stem, e.g. "xac16x10"), byte offset, byte length] in the audio pack. */
export type AudioEntry = [name: string, offset: number, length: number];

/**
 * Every UI icon, inlined as a data: URI so the desktop paints without one
 * image request. index.html uses the same strings in its <img> tags.
 */
export interface InlineIcons {
  dcPepsi: string;
  bluePepsi: string;
  active: string;
  inactive: string;
  textFile: string;
  floppy: string;
  shortcutFolder: string;
  warning: string;
  /** Start-menu item icons (the T1U / T12U palette faces). */
  menuPalette: string;
  menuQuit: string;
}

export interface AssetManifest {
  wasm: AssetRef | null;
  /** Every engine data file in one download (src/pack.ts). */
  pack: AssetRef & { entries: PackEntry[] };
  /**
   * Every sound clip (MP3) in one file, fetched once after the first
   * pointer/key/touch; each entry is a complete MP3 decoded on its own.
   */
  audio: AssetRef & { entries: AudioEntry[] };
  /** 384×64 sheet: T1..T12 across, U faces above D faces. */
  paletteSheet: string;
  icons: InlineIcons;
  /** Bytes the progress bar counts: engine + pack. */
  totalBytes: number;
}

export function readInlineManifest(): AssetManifest {
  const el = document.getElementById("pepsi-manifest");
  if (!el?.textContent) throw new Error("asset manifest missing from page");
  return JSON.parse(el.textContent) as AssetManifest;
}
