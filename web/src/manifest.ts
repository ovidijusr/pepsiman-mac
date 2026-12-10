/** Shape of the asset list build.ts inlines into index.html (#pepsi-manifest). */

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
  bac: AssetRef;
  bmp: [AssetRef, AssetRef];
  tbd: AssetRef;
  mot: AssetRef;
  tra: NamedAssetRef[];
  wav: NamedAssetRef[];
  menu: Record<string, string>;
  icons: { active: string; inactive: string };
  totalBytes: number;
}

export function readInlineManifest(): AssetManifest {
  const el = document.getElementById("pepsi-manifest");
  if (!el?.textContent) throw new Error("asset manifest missing from page");
  return JSON.parse(el.textContent) as AssetManifest;
}
