/**
 * Build-time only: stitch the 4-bit palette-button BMPs into one lossless
 * indexed PNG, T1..T12 left to right, U faces on the top row, D on the bottom.
 */
import { crc32, deflateSync } from "node:zlib";

const CELL = 32;

/** Pixels of an uncompressed 4bpp bottom-up 32×32 BMP as 0xRRGGBB, top row first. */
function readBmp(b: Buffer, name: string): number[] {
  if (b.toString("latin1", 0, 2) !== "BM" || b.readInt32LE(18) !== CELL || b.readInt32LE(22) !== CELL ||
      b.readUInt16LE(28) !== 4 || b.readUInt32LE(30) !== 0) {
    throw new Error(`${name}: expected an uncompressed 4-bit ${CELL}×${CELL} BMP`);
  }
  const table = 14 + b.readUInt32LE(14);
  const data = b.readUInt32LE(10);
  const stride = CELL / 2;
  const out: number[] = [];
  for (let y = 0; y < CELL; y++) {
    const row = data + (CELL - 1 - y) * stride;
    for (let x = 0; x < CELL; x++) {
      const byte = b[row + (x >> 1)]!;
      const i = x & 1 ? byte & 15 : byte >> 4;
      out.push(b.readUIntLE(table + i * 4, 3)); // stored B, G, R
    }
  }
  return out;
}

function chunk(type: string, data: Buffer): Buffer {
  const body = Buffer.concat([Buffer.from(type, "latin1"), data]);
  const out = Buffer.alloc(body.length + 8);
  out.writeUInt32BE(data.length, 0);
  body.copy(out, 4);
  out.writeUInt32BE(crc32(body), body.length + 4);
  return out;
}

/** `rows[r][c]` is the BMP file shown at column c of row r. */
export function spriteSheet(rows: { name: string; bmp: Buffer }[][]): Buffer {
  const width = rows[0]!.length * CELL;
  const height = rows.length * CELL;
  const colours: number[] = [];
  const scanlines = Buffer.alloc((width + 1) * height); // each line starts with filter 0
  rows.forEach((row, r) => row.forEach(({ name, bmp }, c) => {
    readBmp(bmp, name).forEach((rgb, p) => {
      let i = colours.indexOf(rgb);
      if (i < 0) i = colours.push(rgb) - 1;
      if (i > 255) throw new Error("palette bitmaps use more than 256 colours");
      scanlines[(r * CELL + (p / CELL | 0)) * (width + 1) + 1 + c * CELL + (p % CELL)] = i;
    });
  }));
  const header = Buffer.alloc(13);
  header.writeUInt32BE(width, 0);
  header.writeUInt32BE(height, 4);
  header.set([8, 3, 0, 0, 0], 8); // 8-bit, indexed
  const plte = Buffer.alloc(colours.length * 3);
  colours.forEach((rgb, i) => plte.writeUIntBE(rgb, i * 3, 3));
  return Buffer.concat([
    Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]),
    chunk("IHDR", header),
    chunk("PLTE", plte),
    chunk("IDAT", deflateSync(scanlines, { level: 9 })),
    chunk("IEND", Buffer.alloc(0)),
  ]);
}
