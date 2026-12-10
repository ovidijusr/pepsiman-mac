/** Shape of the asset list build.ts inlines into index.html (#pepsi-manifest). */
import type { PackEntry } from "./pack.ts";

export interface AssetRef {
  /** URL relative to the page, already percent-encoded. */
  url: string;
  /** Uncompressed byte size, used for the progress bar. */
  size: number;
}

export interface NamedAssetRef extends AssetRef {
  /** Lowercased file stem, e.g. "ac16" or "xac16x10". */
  name: string;
}

export interface AssetManifest {
  wasm: AssetRef | null;
  /** Every engine data file in one download (src/pack.ts). */
  pack: AssetRef & { entries: PackEntry[] };
  /** Fetched in the background after the first frame. */
  audio: NamedAssetRef[];
  /** 384×64 sheet: T1..T12 across, U faces above D faces. */
  paletteSheet: string;
  icons: { active: string; inactive: string };
  /** Bytes the progress bar counts: engine + pack. */
  totalBytes: number;
}

export function readInlineManifest(): AssetManifest {
  const el = document.getElementById("pepsi-manifest");
  if (!el?.textContent) throw new Error("asset manifest missing from page");
  return JSON.parse(el.textContent) as AssetManifest;
}
