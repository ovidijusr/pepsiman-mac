"""Sanity-check a capture (stdlib only): python3 verify.py <dir> [<second run dir to compare>]"""
import json, math, struct, sys, zlib
from pathlib import Path

root = Path(sys.argv[1])
frames = [json.loads(l) for l in (root / 'logs' / 'frames.jsonl').read_text().splitlines()]
bad = []

def png_rgba(path):
    d = path.read_bytes(); pos, idat = 8, b''
    while pos < len(d):
        n, tag = struct.unpack_from('>I4s', d, pos)
        if tag == b'IHDR': w, h, depth, ctype = struct.unpack_from('>IIBB', d, pos + 8)
        if tag == b'IDAT': idat += d[pos + 8:pos + 8 + n]
        pos += 12 + n
    assert (depth, ctype) == (8, 6), 'not RGBA8'
    raw, stride, out, prev = zlib.decompress(idat), w * 4, bytearray(), bytearray(w * 4)
    for y in range(h):
        f, row = raw[y * (stride + 1)], bytearray(raw[y * (stride + 1) + 1:(y + 1) * (stride + 1)])
        for i in range(stride):
            a, b, c = row[i - 4] if i >= 4 else 0, prev[i], prev[i - 4] if i >= 4 else 0
            p = a + b - c
            paeth = min((abs(p - a), 0, a), (abs(p - b), 1, b), (abs(p - c), 2, c))[2]
            row[i] = (row[i] + (0, a, b, (a + b) // 2, paeth)[f]) & 255
        out += row; prev = row
    return w, h, out

def compose(r, m):  # r * m, both row-major 3x4
    return [sum(r[i * 4 + k] * m[k * 4 + j] for k in range(3)) + (r[i * 4 + 3] if j == 3 else 0)
            for i in range(3) for j in range(4)]

worst_ortho = worst_compose = 0.0; scaled = {}; moving = set(); first = None
for f in frames:
    name = f['file']
    w, h, px = png_rgba(root / 'goldens' / f'{name}.png')
    if (w, h) != (f['w'], f['h']): bad.append(f'{name}: size')
    alpha = px[3::4]
    if set(alpha) - {0, 255}: bad.append(f'{name}: partial alpha')
    if alpha.count(255) != f['opaque'] or not f['opaque']: bad.append(f'{name}: opaque count')
    if any(px[i:i + 3] != b'\0\0\0' for i in range(0, len(px), 4) if px[i + 3] == 0): bad.append(f'{name}: colour under alpha 0')
    mats = {}
    for kind, suffix in (('world', ''), ('local', '.local'), ('model', '.model')):
        raw = (root / 'poses' / f'{name}{suffix}.bin').read_bytes()
        if len(raw) != 47 * 48: bad.append(f'{name}{suffix}: {len(raw)} bytes'); continue
        v = struct.unpack('<564f', raw)
        if not all(map(math.isfinite, v)): bad.append(f'{name}{suffix}: non-finite')
        mats[kind] = [v[i * 12:i * 12 + 12] for i in range(47)]
    for i, m in enumerate(mats['world']):
        if not any(m): bad.append(f'{name}: part {i} all zero')
        # A valid game matrix is a rotation times a uniform scale (hidden props use 0.01).
        axes = [(m[c], m[4 + c], m[8 + c]) for c in range(3)]
        lengths = [math.hypot(*v) for v in axes]
        scale = sum(lengths) / 3
        if scale < 1e-6: bad.append(f'{name}: part {i} singular'); continue
        for p in range(3):
            for q in range(3):
                dot = sum(x * y for x, y in zip(axes[p], axes[q])) / scale ** 2
                worst_ortho = max(worst_ortho, abs(dot - (p == q)))
        det = sum(axes[0][k] * (axes[1][(k + 1) % 3] * axes[2][(k + 2) % 3] - axes[1][(k + 2) % 3] * axes[2][(k + 1) % 3])
                  for k in range(3))
        if det <= 0: bad.append(f'{name}: part {i} mirrored')
        if abs(scale - 1) > 1e-3: scaled.setdefault(i, set()).add(round(scale, 3))
        worst_compose = max(worst_compose, max(abs(a - b) for a, b in zip(compose(f['root'], mats['model'][i]), m)))
        if first is None: continue
        if any(abs(a - b) > 1e-4 for a, b in zip(first[i], mats['local'][i])): moving.add(i)
    if first is None: first = mats['local']

sizes = [(f['w'], f['h']) for f in frames]
print(f'frames={len(frames)} png={len(list((root / "goldens").rglob("*.png")))} bin={len(list((root / "poses").rglob("*.bin")))}')
print(f'width {min(s[0] for s in sizes)}..{max(s[0] for s in sizes)}  height {min(s[1] for s in sizes)}..{max(s[1] for s in sizes)}')
print(f'world rotations: max deviation from scale*orthonormal={worst_ortho:.2e}  scaled parts={ {i: sorted(v) for i, v in scaled.items()} }')
print(f'max |root*model - world|={worst_compose:.2e}  parts whose local changed={len(moving)}')
if worst_ortho > 1e-3: bad.append('world rotations are not scale*orthonormal')
if len(sys.argv) > 2:
    other = Path(sys.argv[2])
    files = lambda d: {p.relative_to(d).as_posix(): p for sub in ('goldens', 'poses') for p in (d / sub).rglob('*') if p.is_file()}
    a, b = files(root), files(other)
    diff = [k for k in a.keys() | b.keys() if k not in a or k not in b or a[k].read_bytes() != b[k].read_bytes()]
    for extra in ('frames.jsonl', 'info.json', 'palette.bgrx'):
        if (root / 'logs' / extra).read_bytes() != (other / 'logs' / extra).read_bytes(): diff.append(extra)
    print(f'determinism: {len(a)} golden/pose files, {len(diff)} differences')
    if diff: bad.append(f'runs differ: {sorted(diff)[:5]}')
print('FAIL ' + '; '.join(bad[:8]) if bad else 'PASS')
sys.exit(bool(bad))
