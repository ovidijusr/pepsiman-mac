/**
 * pepsi-core.pack: every engine data file concatenated into one download. The
 * index lives in the inline manifest. build.ts imports this module too, so the
 * byte-for-byte check at build time runs the code the browser runs.
 */

/** [name, offset, length]. Names: bac, bmp0, bmp1.delta, tbd, mot, tra:<stem>. */
export type PackEntry = [name: string, offset: number, length: number];

export interface CoreFiles {
  bac: Uint8Array;
  bmp: [Uint8Array, Uint8Array];
  tbd: Uint8Array;
  mot: Uint8Array;
  tra: { name: string; bytes: Uint8Array }[];
}

/** Rebuild a same-sized file from `base` and runs of (u32le offset, u32le length, bytes). */
export function applyDelta(base: Uint8Array, delta: Uint8Array): Uint8Array {
  const out = new Uint8Array(base); // a copy
  const view = new DataView(delta.buffer, delta.byteOffset, delta.byteLength);
  for (let p = 0; p < delta.byteLength;) {
    const offset = view.getUint32(p, true);
    const length = view.getUint32(p + 4, true);
    p += 8;
    out.set(delta.subarray(p, p + length), offset);
    p += length;
  }
  return out;
}

export function unpackCore(pack: Uint8Array, entries: PackEntry[]): CoreFiles {
  const files = new Map<string, Uint8Array>();
  for (const [name, offset, length] of entries) {
    if (offset + length > pack.byteLength) throw new Error(`asset pack is truncated at ${name}`);
    files.set(name, pack.subarray(offset, offset + length));
  }
  const get = (name: string) => {
    const bytes = files.get(name);
    if (!bytes) throw new Error(`asset pack has no ${name}`);
    return bytes;
  };
  const bmp0 = get("bmp0");
  return {
    bac: get("bac"),
    bmp: [bmp0, applyDelta(bmp0, get("bmp1.delta"))],
    tbd: get("tbd"),
    mot: get("mot"),
    tra: entries
      .filter(([name]) => name.startsWith("tra:"))
      .map(([name]) => ({ name: name.slice(4), bytes: get(name) })),
  };
}
