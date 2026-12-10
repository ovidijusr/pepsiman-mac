# PepsiRender spec: camera, painter sort, 8-bit rasteriser, texture and palette

Wave 2 / RE-Render. Target: `Sources/Render/`. Written so the Wave 3 implementers never need the Ghidra C.

Sources used: `re/exe/funcs_00.c` (decompiled), `objdump -d` of `original/blue pepsi.exe` wherever Ghidra dropped `__ftol` arguments or FPU stack order, the `.rdata` constants read from the PE, the accelerator and menu resources in `.rsrc`, and the asset files in `assets/blue pepsi/`. Cross-checked against `specs/anim.xcheck.md` (matrix conventions agree).

Legend: `RESOLVED (addr)` = read directly from code at that address. `VERIFY` = inferred, with a probe that would settle it.

---

## 0. One-paragraph summary

The model always sits at the world origin, rotated about world Y by `heading`. A fixed perspective camera looks at it from (0, 600, 3000), toward (0, 600, 0), with a 100° horizontal FOV over a virtual 700·scale-pixel-wide screen. Vertices are projected to integer pixels **relative to the camera axis** by truncation. Each polygon gets a depth key `(minZ+maxZ)/2` and goes into one of 5000 one-unit buckets. Buckets are drawn far→near, LIFO within a bucket, by an affine 16.16 fixed-point rasteriser that copies raw 8-bit texels: no lighting, no shading, no filtering. Texels are read from a palette-remapped copy of the BMP with a 2-pixel zero border. The integer bounding box of all projected vertices gives the sprite size. Its screen position is `(trunc(x), trunc(y) + trunc(YOffset·scale))` plus the box's top-left. Index 0 in the output is transparent. The character's screen position only translates the sprite; it never changes the perspective.

---

## 1. Object layouts the renderer touches

### 1.1 `CCharacterWnd` render fields (`this` = `DAT_00458820`)
| Offset | Type | Meaning | Source |
|---|---|---|---|
| +0x3c | `CCamera` (CNode 0xa0 + 0x14) | camera node | `RESOLVED (0040b520, 0040b8e0)` |
| +0xf0 | `CPolyBuffer` | depth buckets + poly heap | `RESOLVED (0040b520)` |
| +0x120..+0x12c | `RECT` | **bbox** = polybuf+0x30..0x3c: minX, minY, maxX, maxY (camera-pixel space) | `RESOLVED (00404870, 0040caa0)` |
| +0x134 | `CModel*` | model root (`CModel` = root CNode carrying RotY(heading)) | `RESOLVED (0040caa0)` |
| +0x140 / +0x148 | `double` | CMotionCtl x / y (screen pixels, written by Anim/Behavior) | `RESOLVED (0040caa0 @40cc69/40cc7d)` |
| +0x2c0 | int | DIB width `W` (multiple of 4) | `RESOLVED (0040bfd0)` |
| +0x2c4 | int | DIB height `H` | `RESOLVED (0040bfd0)` |
| +0x2c8 / +0x2cc | int | scaled screen offset X / Y = `trunc(0x2d0·s)`, `trunc(0x2d4·s)` | `RESOLVED (0040bfd0)` |
| +0x2d0 / +0x2d4 | int | unscaled X offset (always 0) / `YOffset` from `.tbd` (= −60) | `RESOLVED (0040b8e0)` |
| +0x2d8 | int | texture count (−1 = none) | `RESOLVED (0040b8e0)` |
| +0x2dc | `CTexture*` | texture array (stride 0x418) | `RESOLVED (0040b8e0)` |
| +0x2e0 | `CTexture*` | **current** texture | `RESOLVED (0040d3b0)` |
| +0x2e4 | `CTexture*` | texture the remap buffer was built from | `RESOLVED (0040c110)` |
| +0x2e8 | `u8*` | remapped, bordered texture buffer | `RESOLVED (0040c110, 0040c930)` |
| +0x2ec | int | full-redraw countdown (10 after load, 1 forces background re-grab) | `RESOLVED (0040b8e0, 0040c100, 0040caa0)` |
| +0x2f4 | int | palette-mode cache: −1 = hi-colour, >0 = 8-bit palette device, 0 = rebuild | `RESOLVED (0040c110, 0040c800, 0040bfd0)` |
| +0x308/+0x318 | HBITMAP / bits | sprite DIB (8bpp, top-down, W×H) | `RESOLVED (0040c110, 0040c9c0)` |
| +0x30c/+0x31c | HBITMAP / bits | mask DIB (same format) | same |
| +0x310, +0x314 | HBITMAP | back buffer, saved background (Win32 only) | `RESOLVED (0040c110)` |
| +0x320/+0x324 | int | previous origin X/Y | `RESOLVED (0040caa0)` |
| +0x328 | u8 | transparent key index (0 in hi-colour mode) | `RESOLVED (0040c800)` |
| +0x329..+0x728 | `RGBQUAD[256]` | DIB colour table | `RESOLVED (0040c800, 0040c9c0)` |
| +0x729..+0x828 | `u8[256]` | texture-index → DIB-index LUT | `RESOLVED (0040c800, 0040c930)` |

### 1.2 `CCamera` (CNode + extras, 0xb4 B) `RESOLVED (00407310)`
| Offset | Meaning | Ctor default | After `.tbd` load |
|---|---|---|---|
| +0x00..+0x9f | CNode (parent=NULL, local=LookAt) | | eye (0,600,3000) → target (0,600,0) |
| +0xa0 | `focal` (float) | 320/tan(0.3316126) = 929.3475 | `0.5·width / tan(0.5·fov)` |
| +0xa4 | `fov` (float rad) | 0x3f29c91f = 0.6632251 | **1.7453293** (100°) `RESOLVED (0040b8e0)` |
| +0xa8 | `width` (float px) | 640.0 | `trunc(700·scale)` |
| +0xac | ortho flag | 0 | never set (no writer outside the ctor) |
| +0xb0 | ortho scale | 1.0 | unused |

`SetFOV(rad)` `RESOLVED (00407370)`: `fov = rad; focal = Float(Float80(width)·0.5 / tan(rad·0.5))`.
`SetWidth(px)` `RESOLVED (004073a0)`: `width = Float(px); focal = Float(width·0.5 / tan(fov·0.5))`.

### 1.3 `CPart` / `CMesh` (part stride 0xe0; mesh at part+0xa0) `RESOLVED (00404b70, 00402f60, 00402fa0)`
| Mesh offset | Part offset | Meaning |
|---|---|---|
| +0x00 | +0xa0 | vertex count |
| +0x04 | +0xa4 | `float[3]` vertices |
| +0x08 | +0xa8 | polygon count |
| +0x0c | +0xac | polygon records, stride 0x28 |
| +0x34 | +0xd4 | texture base pointer (set every frame to the bordered buffer) |
| +0x38 | +0xd8 | texture pitch (= BMP pitch + 4) |
| +0x3c | +0xdc | texture height (= BMP height + 4; never read by the rasteriser) |

Polygon record (0x28 B) `RESOLVED (00402f60, 00403580)`:
```
+0x00 int   n            // 3 or 4
+0x04 int   flags        // = sign-extended ~(raw s16 from file)
+0x08 + 8k  int   vidx   // k = 0..n-1
+0x0c + 8k  s16   u
+0x0e + 8k  s16   v
```
- `flags & 1` = **double-sided** (skip backface cull). `flags & 2` = **keyed** (texel 0 transparent). `RESOLVED (00404b70)`
- Quads: the loader **swaps corners 2 and 3**, so file order `(a,b,c,d)` is stored as `(a,b,d,c)`. `RESOLVED (00403580)`
- Shipped `pepsiman.bac`: all 1,640 faces have raw flag word `0xFFFF`, so `flags = 0`: every face is **single-sided and opaque**. 1,137 quads + 503 tris; u ∈ [1, 794], v ∈ [1, 1896]. (Checked by parsing the asset.) The keyed rasteriser therefore never runs on shipped data, but implement it anyway.

### 1.4 `CTexture` (0x418 B) `RESOLVED (004070f0)`
```
+0x004 u8*  pixels (top-down after load)
+0x008 u8[4][256] palette, stored B,G,R,0 (file RGBQUAD order)
+0x408 int  paletteCount = biClrUsed, or 256 if 0
+0x40c int  width  (biWidth)
+0x410 int  height (|biHeight|)
+0x414 int  pitch = (width & ~3) + ((width & 3) ? 4 : 0)
```
Only 8 bpp with `BI_RGB` is accepted. A bottom-up file (biHeight > 0) is flipped in place to top-down `RESOLVED (004072a0)`.
Assets: both BMPs are 834×1936, pitch 836, `biClrUsed = 224`, identical palettes, and **no pixel uses index 0**. Palette[0] = white `FFFFFF`.

---

## 2. Per-frame order (what the renderer must reproduce)

`CCharacterWnd::Tick` `RESOLVED (0040c0b0)`:
1. `EnsureSurfaces` (0040c110): (re)build colour table and DIBs if needed. **If `current texture ≠ remapped texture`, reallocate and re-remap the bordered texture.**
2. Sensors, behaviour select (Behavior lane).
3. `CMotionCtl::Step` (00409b60): may call `SetTexture(idx)` (0040d3b0) from `.mot` texture events.
4. `ApplyPose` (00409e30): root local = `(RotY(heading), (0,0,0))`, then per-bone locals.
5. `RenderAndBlit` (0040caa0).

⇒ **A texture swap shows up one tick late.** The frame rendered in the same tick as the `SetTexture` still samples the old remapped buffer, because the remap only happens in step 1 of the next tick. `RESOLVED (0040c0b0 order + 0040c110 @LAB_0040c400)`. (At the same time 0040caa0 already passes the new texture's pitch/height, but the two BMPs have equal dimensions, so nothing changes.)

`RenderAndBlit` `RESOLVED (0040caa0)`:
```
for each part p: p.mesh.setTexture(base: remapBuf, pitch: cur.pitch + 4, height: cur.height + 4)
oldRect = bbox                                // previous frame's bbox (camera px)
polyBuf.clear()                               // 00404850
polyBuf.transformModel(model, camera)         // 00404870 → bbox updated
r = bbox                                      // new rect, camera px
if fullRedraw == 1 { oldRect = empty }
Raster_SetDest(dibBits − W·r.top − r.left, pitch: W)    // 004057a0
Raster_SetClip(y0: r.top, y1: r.top + H, x0: r.left, x1: r.left + W)   // 00405770
w = r.right − r.left;  h = r.bottom − r.top
originX = int(+0x2c8) + trunc(x)              // x = double @+0x140
originY = int(+0x2cc) + trunc(y)              // y = double @+0x148
newScreen = r offset by (originX, originY)
oldScreen = oldRect offset by (prevOriginX, prevOriginY);  prevOrigin = origin
window    = UnionRect(newScreen, oldScreen)
… Win32 background save-under (§9.3) …
fill sprite DIB bytes [0, min(h,H)·W) with key (0)
polyBuf.drawBuckets()                         // 00404ed0
for row in 0..<min(h,H), col in 0..<min(w,W):  // mask build
    if sprite[row][col] == key { mask = 0xFF; sprite = 0 } else { mask = 0 }
BitBlt(back, newScreen − window.origin, w×h, maskDIB, SRCAND  0x8800C6)
BitBlt(back, same,                       w×h, spriteDIB, SRCPAINT 0xEE0086)
MoveWindow(window); BitBlt(windowDC ← back, SRCCOPY)
```

---

## 3. Camera, view and projection

### 3.1 Camera setup at `.tbd` load `RESOLVED (0040b8e0)`
```
eye    = (0, 600, 3000)        // local_30 = {0.0, 600.0, 0x453b8000 = 3000.0}
target = (0, 600, 0)           // {0, 0x44160000 = 600.0, 0}
camera.local = LookAt(eye, target, roll: 0)   // 00402270
camera.SetFOV(1.7453293)                      // 00407370  (float literal; = 100°)
polyBuf.InitBuckets(5000, 1000.0, 6000.0)     // 004047e0
```
`LookAt` (00402270) with this input reduces **exactly** (all intermediate values are exact ±1/0) to
```
R_cam = [[-1, 0, 0],
         [ 0, 1, 0],
         [ 0, 0,-1]]      t_cam = (0, 600, 3000)
```
That is RotY(π): the camera's local +Z points down world −Z, and the projection divides by +Z. The generic LookAt formula only matters if someone changes eye/target. For completeness: `d = normalize(target − eye)`; if `d.x² + d.z² ≤ 1e-5` it takes the degenerate branch; otherwise `k = 1/sqrt(d.x²+d.z²)` and
`rows = [(d.z·k, −d.y·d.x·k, d.x), (0, (d.x²+d.z²)·k, d.y), (−d.x·k, −d.z·d.y·k, d.z)]`, then optional roll `AxisAngle(d, roll)·R` (00402160 · 00403980).

### 3.2 View transform `RESOLVED (00404870)`
All matrices are row-major `Mat33 R` + `Vec3 t` acting on column vectors (same convention as `anim.xcheck.md` §4 and `Contracts.PartTransform`).
```
C   = camera.GetWorld()                     // 00401b50; camera has no parent ⇒ = local
V.R = transpose(C.R)                        // 004038d0
V.t = V.R · (−C.t)                          // 00404aa0
Mroot = model.GetWorld()                    // CModel root = (RotY(heading), 0)
VM.R = V.R · Mroot.R                        // 00403980
VM.t = V.R · Mroot.t + V.t                  // 00404aa0 then 00402580
for each part i:                            // 00404b70
    PM   = part[i].GetModel()               // 00401d90 (excludes root heading)
    F.t  = (dot(VM.row0, PM.t), dot(VM.row1, PM.t), dot(VM.row2, PM.t)) + VM.t   // 00401d30 ×3
    F.R  = VM.R · PM.R
    project(F, part[i].vertices)
```
Since V is exactly `diag(−1,1,−1)` with `V.t = (0, −600, 3000)`, a world point maps to **`Xv = −X`, `Yv = Y − 600`, `Zv = 3000 − Z`**. Implementers can keep the general multiply (bit-exact) or use this shortcut (equal up to float rounding of the translation add).

**Heading.** `RotY(a) = [[cos a,0,sin a],[0,1,0],[−sin a,0,cos a]]` (004020f0) is the root's local rotation (00409e30, `a = Float(heading double @CMotionCtl+0x20)`). Heading turns the model about world Y. Because the camera is mirrored in X (`Xv = −X`), positive heading shows on screen as a clockwise turn seen from above, mirrored left-right. Root translation `DAT_00458618..20` is constantly (0,0,0) (anim.xcheck.md §3.3).

### 3.3 `ProjectVerts(F, in, out, n)` `RESOLVED (004073f0, disasm 4073f0–4074fb)`
Exact x87 operation order (`m[k]` = `F.R` row-major float `k`, `t = F.t`). The CRT `__ftol` at `004126fc` sets RC = chop: **truncation toward zero**.
```
X = Float( ((m1·y + m2·z) + m0·x) + t0 )
Y = Float( ((m5·z + m3·x) + m4·y) + t1 )
Z = Float( ((m6·x + m7·y) + m8·z) + t2 )
s = Float( focal / Z )                 // ortho flag @+0xac is 0 ⇒ always this branch
out.x =  trunc(s · X)                  // s·X evaluated in x87 (exact product of two floats)
out.y = −trunc(s · Y)                  // NOTE: negate AFTER truncation (same as trunc(−sY))
out.z =  Z                             // float, kept for the depth key
```
- Screen x/y are **relative to the camera axis**: (0,0) = where the axis meets the image plane. No centring, no YOffset, no viewport here.
- There is no near-plane clip and no z ≤ 0 guard. Shipped data stays near Z ≈ 3000.
- Swift: do the sums in `Double` (products of two floats are exact in Double; with PC53, x87 also rounds to double), store `X, Y, Z, s` as `Float`, and compute `Int32(Double(s) * Double(X))` with Swift's truncating `Int(...)`.

### 3.4 Size steps (ScreenScale) `RESOLVED (0040bfd0, disasm 40bfd0–40c098)`
`CCharacterWnd::SetScale(s: Double)`. It applies only when `s > 0` (strict).
```
camera.SetWidth( trunc(s · 700.0) )                   // .rdata 00448ec0 = 700.0
W = (trunc(s · 320.0) + 3) & ~3                        // 00448ec8 = 320.0
H =  trunc(s · 200.0)                                  // 00448ed0 = 200.0
offX = trunc(Double(0)       · s)  = 0                 // +0x2d0
offY = trunc(Double(YOffset) · s)                      // +0x2d4 = −60
SetScreenScale(s)            // 00403b40: global DAT_00455178 (read by other lanes); also refreshes desktop size
paletteMode(+0x2f4) = 0      // forces EnsureSurfaces to rebuild DIBs (and colour table) next tick
SetWindowPos(… SWP_NOSIZE|SWP_NOMOVE|SWP_NOZORDER)
```
`SetScale(−1.0)` from `OnDisplayChange` (004040d0) only refreshes the desktop size and forces the surface rebuild.

Five steps. Each handler writes the profile string `[Global Settings] ScreenScale`, calls SetScale, then calls the menu dialog's vfunc +0xe8:

| Step | ScreenScale | Command / key | Menu label (rsrc) | Handler | trunc(700s) | focal (float) | W | H | offY |
|---|---|---|---|---|---|---|---|---|---|
| 1 (min) | 1.4 | 0x8012 · **Ctrl+S** (accel) · Ctrl+M (dialog 004086b0) | サイズ最小(Ctrl+S) | `RESOLVED (0040ffe0)` | 979 | 410.73926 | 448 | 280 ᵛ | −84 ᵛ |
| 2 | 1.8 | 0x801d (menu only) | サイズ中（小） | `RESOLVED (004107d0)` | 1260 | 528.63275 | 576 | 360 | −108 |
| 3 | 2.0 | 0x801c (menu only) | サイズ中（中） | `RESOLVED (00410790)` | 1400 | 587.36975 | 640 | 400 | −120 |
| 4 | 2.2 | 0x801b (menu only) | サイズ中（大） | `RESOLVED (00410750)` | 1540 | 646.10669 | 704 | 440 | −132 |
| 5 (max, **default**) | 2.5 | 0x8011 · **Ctrl+L** (accel) | サイズ最大(Ctrl+L) | `RESOLVED (0040ffa0)` | 1750 | 734.21216 | 800 | 500 | −150 |

- Default: both `InitInstance` (0040f9a0) and `.tbd` Load (0040b8e0 @40bc52 pushes `"2.5"` @00455254) read the profile with default `"2.5"`. Accelerators: `FVIRTKEY|FNOINVERT|FCONTROL` + `'L'`→0x8011, `'S'`→0x8012 (found in `.rsrc`). The menu dialog's own PreTranslateMessage maps Ctrl+L→0x8011 and Ctrl+M→0x8012 (plain M → 0x800e). `RESOLVED (004086b0)`.
- Probe 0b saw an "800x500 back buffer", which matches step 5. ✔
- ᵛ Step 1 depends on x87 precision control. With the Windows default PC=53 (double), `1.4·200 = 280` and `1.4·−60 = −84`. With PC=64 they would be 279 / −83. The other columns are equal under both. **VERIFY**: Frida, after sending 0x8012, read `*(int*)(DAT_00458820+0x2c4)` and `+0x2cc`, or hook 0040bfd0 and `fnstcw`. Implement with Double arithmetic (PC53).
- Also: the Contract `Camera.sizeStep` default is `3`, but the original default is **step 5 (2.5)**. Flag this for the integrator. The contract file is read-only for this lane.

### 3.5 Bounding box and screen placement `RESOLVED (00404870, 00404f20, 0040caa0)`
- The bbox starts each frame at `minX = minY = 0x7fff`, `maxX = maxY = −0x8000`. `InsertPoly` widens it with **every vertex of every polygon that was actually inserted**: after backface culling, and only when the depth key is in range. It does not use rasterised pixels.
- If nothing was inserted (`maxX == −0x8000`), the bbox becomes `(−100, −100, −99, −99)`, a 1×1 rect.
- Sprite size `w = maxX − minX`, `h = maxY − minY` (right/bottom exclusive). The rasteriser can never write column ≥ maxX or row ≥ maxY (§5), so w×h covers every written pixel.
- Screen top-left of the sprite:
  `screenX = trunc(x) + 0        + minX`
  `screenY = trunc(y) + offY(s)  + minY`, with `offY = trunc(−60·s)`.
  So `(trunc(x), trunc(y) + offY)` is the screen position of the camera axis (world height Y = 600). World (0,0,0), the feet, projects to py = +146 at s = 2.5, so `(x, y)` is roughly the foot point on screen (y − 4 at default scale).
- `DIB pixel (dx, dy)` ↔ camera pixel `(minX + dx, minY + dy)` ↔ screen `(screenX + dx, screenY + dy)`.
- The raster clip is `[minX, minX + W) × [minY, minY + H)`, so a sprite larger than W×H gets cropped at right/bottom. The visible region is `min(w,W) × min(h,H)`.

---

## 4. Painter's algorithm

### 4.1 `CPolyBuffer` `RESOLVED (00404700, 004047e0, 00404850)`
```
+0x00 vertScratchCap  +0x04 vertScratch (int[3] per vertex: x, y, zBits)
+0x08 heapCap  +0x0c heapUsed  +0x10 heap (records, grows via realloc + pointer fix-up 00404780)
+0x14 bucketCount = 5000   +0x18 buckets (record* heads)
+0x1c zMin = 1000.0   +0x20 zMax = 6000.0   +0x24 step = Float((zMax−zMin)/count) = 1.0
+0x30 minX +0x34 minY +0x38 maxX +0x3c maxY
```
`Clear` resets `heapUsed = 0` and every bucket head to NULL.

### 4.2 `AddPart` (per part, in part order 0..46) `RESOLVED (00404b70)`
```
P = ProjectVerts(F, part.vertices)                     // §3.3
for poly in part.polys (file order):
    if (poly.flags & 1) == 0:                          // single-sided ⇒ cull test
        A = P[poly.v[0]], B = P[poly.v[1]], C = P[poly.v[2]]    // stored order (quads already a,b,d)
        cross = (A.y − B.y)·(C.x − B.x) + (C.y − B.y)·(B.x − A.x)  // Int32, screen y-down
        if cross <= 0: continue                         // culled (zero area culled too)
    zMinP = +FLT_MAX; zMaxP = −FLT_MAX
    for k in 0..<n: z = P[poly.v[k]].z; zMinP = min; zMaxP = max   // strict < / > updates
    zKey = Float((zMinP + zMaxP) · 0.5)
    InsertPoly(zKey, n, tex: mesh.texBase, pitch: mesh.texPitch,
               keyed: poly.flags & 2, xy: [P[v[k]].x, P[v[k]].y], uv: [u_k, v_k])
```
- `cross` equals `cross2D(C − B, A − B)`. **Front faces wind clockwise on screen (y down).** Check: A(0,0), B(1,0), C(0,1) gives +1 and is drawn.
- Only vertices 0,1,2 of a quad are tested.

### 4.3 `InsertPoly` `RESOLVED (00404f20, disasm 404f20–404f5d)`
```
if zKey >= zMin && zKey < zMax:           // FPU compares: z < 1000 or z >= 6000 ⇒ DROPPED (not drawn, no bbox)
    bucket = trunc((zKey − zMin) / step)  // = trunc(zKey − 1000), 0…4999
else: return
rec = heap.append(0x14 + 16n bytes)
rec.type  = keyed ? 3 : 2
rec.n, rec.tex, rec.pitch
rec.xy[k] = xy[k];  rec.uv[k] = uv[k];  bbox ∪= xy[k]
rec.next = buckets[bucket]; buckets[bucket] = rec        // PREPEND (LIFO)
```

### 4.4 `DrawBuckets` `RESOLVED (00404ed0)`
```
for b in (0..<5000).reversed():          // far (large Zv) → near
    for rec in list(buckets[b]):         // head → tail = newest insert first
        type 2 → DrawPolyOpaque(rec), type 3 → DrawPolyKeyed(rec)   // other types skipped
```
**Tie-break:** inside one 1-unit bucket, the polygon inserted **last** is drawn **first**. Parts are inserted in part order and faces in file order, so for equal buckets the **earlier** part/face ends up on top.

### 4.5 Polygon → triangles `RESOLVED (00405070, 004057c0, 00405800)`
```
set texBase = rec.tex, texPitch = rec.pitch   // DAT_00458640 / DAT_00458634
if n == 4:  Tri(xy[0],xy[1],xy[2]; uv[0..2]);  Tri(xy[1],xy[2],xy[3]; uv[1..3])
else:       Tri(xy[0],xy[1],xy[2]; uv[0..2])
```
In file order a quad `(a,b,c,d)` becomes triangles **(a,b,d)** and **(b,d,c)**, split along the **b–d diagonal**, first triangle first.

---

## 5. Affine triangle rasteriser `RESOLVED (00405840 opaque, 004063f0 keyed)`

Globals: clip `cx0 = DAT_00455210, cx1 = DAT_00455214, cy0 = DAT_00455218, cy1 = DAT_0045521c` (half-open). `dst(y) = DAT_00458638 + y·DAT_0045863c` (screen-space row pointer). `tex = DAT_00458640`, `texPitch = DAT_00458634`.

All arithmetic is **Int32 with two's-complement wrap**. Division is C `/` (signed `idiv`, truncate toward 0). `>>` is arithmetic (`sar`). The disasm has 11× `idiv`, 0× `div`, 33× `sar`, 0× `shr`. In Swift use `Int32` with `&+ &- &* &<<` and `/`.

The keyed version is instruction-for-instruction the same structure (structural diff of both decompilations). The only difference: each pixel is written **only if texel ≠ 0**.

```swift
func rasterTri(_ p: [(x: Int32, y: Int32)], _ t: [(u: Int32, v: Int32)], keyed: Bool) {
    // 1. Outcodes (trivial reject only; clipped and fast paths produce identical pixels)
    func oc(_ q) -> Int { (q.x < cx0 ? 1 : q.x >= cx1 ? 2 : 0) | (q.y < cy0 ? 4 : q.y >= cy1 ? 8 : 0) }
    if oc(p[0]) & oc(p[1]) & oc(p[2]) != 0 { return }

    // 2. Sort by y — EXACT tie rules
    let (y0,y1,y2) = (p[0].y, p[1].y, p[2].y)
    var top, mid, bot: Int
    if !(y1 < y0 || y2 < y0) { top = 0; if y2 < y1 { bot = 1; mid = 2 } else { bot = 2; mid = 1 } }
    else if y2 < y1          { top = 2; if y0 <= y1 { bot = 1; mid = 0 } else { mid = 1; bot = 0 } }
    else                     { top = 1; if y0 <= y2 { bot = 2; mid = 0 } else { mid = 2; bot = 0 } }

    var y = p[top].y
    if p[bot].y == y { return }                                  // zero height

    // 3. Long edge top→bot
    let H   = p[bot].y - y
    let dxL = ((p[bot].x - p[top].x) << 16) / H
    var xL  = (p[top].x << 16) + 0x8000
    let duL = ((t[bot].u - t[top].u) << 16) / H
    let dvL = ((t[bot].v - t[top].v) << 16) / H
    var uL  = (t[top].u << 16) + 0x8000
    var vL  = (t[top].v << 16) + 0x8000

    // 4. Constant horizontal gradients, measured at the mid row
    let Hu = p[mid].y - y
    var ex = (p[mid].x - p[top].x) << 16
    var eu = (t[mid].u - t[top].u) << 16
    var ev = (t[mid].v - t[top].v) << 16
    var w  = (ex - dxL * Hu + 0x8000) >> 16                      // signed width at mid row, rounded
    if w == 0 { return }                                          // WHOLE triangle skipped
    w = abs(w); if w < 5 { w = 4 }                                // |w| ≤ 4 ⇒ 4  (gradient clamp)
    let dudx = (eu - duL * Hu) / w
    let dvdx = (ev - dvL * Hu) / w

    // 5. Upper half: rows [y, p[mid].y)
    if Hu > 0 {
        let dxS = ex / Hu, duS = eu / Hu, dvS = ev / Hu
        var xS = xL
        if dxL < dxS {                    // long edge LEFT: texture walks from long edge, +gradient
            for _ in 0..<Hu {             // rows y..<p[mid].y
                if y >= cy0 && y < cy1 { span(y, from: xL >> 16, to: xS >> 16, u: uL, v: vL, sign: +1) }
                y += 1; xL += dxL; xS += dxS; uL += duL; vL += dvL
            }
        } else {                          // long edge RIGHT: texture walks from short edge, −gradient
            var uS = uL, vS = vL          // NOTE uL/vL are NOT advanced in this branch
            for _ in 0..<Hu {
                if y >= cy0 && y < cy1 { span(y, from: xS >> 16, to: xL >> 16, u: uS, v: vS, sign: -1) }
                y += 1; xL += dxL; xS += dxS; uS += duS; vS += dvS
            }
        }
    }

    // 6. Lower half: rows [y, p[bot].y)
    let H2 = p[bot].y - p[mid].y
    if H2 != 0 {
        let dxS2 = ((p[bot].x - p[mid].x) << 16) / H2
        var xS2  = (p[mid].x << 16) + 0x8000
        if dxS2 < dxL {                   // long edge LEFT: continue long-edge u/v from upper half
            while y < p[bot].y {
                if y >= cy0 && y < cy1 { span(y, from: xL >> 16, to: xS2 >> 16, u: uL, v: vL, sign: +1) }
                y += 1; xL += dxL; xS2 += dxS2; uL += duL; vL += dvL
            }
        } else {                          // long edge RIGHT: restart short-edge u/v at the mid vertex
            let duS2 = ((t[bot].u - t[mid].u) << 16) / H2
            let dvS2 = ((t[bot].v - t[mid].v) << 16) / H2
            var uS2 = (t[mid].u << 16) + 0x8000, vS2 = (t[mid].v << 16) + 0x8000
            while y < p[bot].y {
                if y >= cy0 && y < cy1 { span(y, from: xS2 >> 16, to: xL >> 16, u: uS2, v: vS2, sign: -1) }
                y += 1; xL += dxL; xS2 += dxS2; uS2 += duS2; vS2 += dvS2
            }
        }
    }
}

func span(_ y: Int32, from xl0: Int32, to xr0: Int32, u u0: Int32, v v0: Int32, sign: Int32) {
    var xl = xl0, u = u0, v = v0
    if xl < cx0 { let k = cx0 - xl; u += sign * dudx * k; v += sign * dvdx * k; xl = cx0 }
    let xr = min(xr0, cx1)
    guard xl < xr else { return }
    for x in xl..<xr {
        let texel = tex[Int(v >> 16) * texPitch + Int(u >> 16)]   // no wrap, no clamp (see §6.2)
        if !keyed || texel != 0 { dst[y][x] = texel }
        u += sign * dudx; v += sign * dvdx
    }
}
```
Equivalence notes (why this single-loop form is bit-exact):
- The original has an unclipped fast path (all outcodes 0) and a clipped path. The clipped path jumps rows with `acc += n·step` and columns with `u += k·dudx`. Under 32-bit wrap that equals n repeated additions, so "advance every row, draw only rows in [cy0, cy1)" gives the same pixels. In the original, when the upper half is cut off at `cy1` (`ym > cy1`), the lower half also draws nothing. The loop above has the same effect because every lower row is ≥ cy1.
- Keep the **asymmetry in step 5**: in the long-right upper branch the original never advances `uL/vL`. If rounding made the lower half pick long-left after an upper long-right (possible only for near-degenerate slopes), the lower half would sample from stale top-vertex u/v. The code above reproduces that.

Fill convention (falls out of the math):
- Rows: `yTop ≤ y < yBot`. The bottom vertex row is **never** drawn. The x edges are taken at the integer row (no vertical half-pixel offset).
- Columns: `floor(xLeftEdge + 0.5) ≤ x < floor(xRightEdge + 0.5)` (via the +0x8000 bias): a top-left-like rule with rounding.
- Texture: the span starts at the **edge's** (u, v), with no sub-pixel correction for where the span starts. Sample = `floor` of the 16.16 value, which carries a +0.5 bias from the vertex values.
- Affine only (no perspective correction). No lighting, shading, dithering or filtering; the texel byte is copied as-is. Palette remapping happened earlier, in the texture (§6.2).

---

## 6. Textures and palette

### 6.1 Loading and selection `RESOLVED (0040b8e0, 004070f0, 0040d3b0)`
- `[Settings] Texture=pepsi(blue).bmp,pepsi(blue)2.bmp` is split on `,`. `count = commas + 1`. Each file loads from `Path + name` (`Path=blue pepsi\`). Any load failure fails the whole character load.
- At load, `current = textures[0]`.
- `SetTexture(idx)` (0040d3b0): `if idx < count { current = &textures[idx] }`. There is **no lower bound check**: a negative idx would index before the array; shipped `.mot` events only use 0 and 1. Only the `.mot` texture events call it: scheduled in `SetMotion` 0040a230, fired in `Step` 00409b60 (Anim lane, e.g. `ac8` "punch": frame 0 → tex 0, frame 20 → tex 1).
- The two BMPs differ only in these regions (top-down coordinates, 8-px clustering, 2,434 px in total). Useful for `TextureAtlas8.alternatePatches`:

| x | y | w | h | changed px |
|---|---|---|---|---|
| 0 | 0 | 16 | 15 | 164 |
| 187 | 20 | 2 | 387 | 774 |
| 470 | 68 | 57 | 60 | 1280 (the face/expression) |
| 187 | 615 | 2 | 120 | 216 |

### 6.2 Remapped, bordered texture buffer `RESOLVED (0040c110 @LAB_0040c400, 0040c930)`
Rebuilt whenever `current ≠ lastRemapped` (and only then):
```
P  = cur.pitch (836);  P4 = P + 4 (840);  H4 = cur.height + 4 (1940)
buf = new u8[H4 · P4]                         // operator new, NOT explicitly cleared
for y in 0..<cur.height, x in 0..<cur.width:  // width 834, not pitch
    s = cur.pixels[y·P + x]
    buf[(y + 2)·P4 + (x + 2)] = (s == 0) ? 0 : LUT[s]
```
The meshes get `texBase = buf` (the buffer start, **not** `buf + 2·P4 + 2`) and `texPitch = P4`. So:

> **Effective sampling: a `.bac` UV `(u, v)` reads source texel `(u − 2, v − 2)`.** The rows/columns `u ∈ {0,1}` or `v ∈ {0,1}` (and anything past the source edge) hit the 2-pixel border.

- The border is never written. The buffer is ~1.6 MB, so the VC5 CRT/NT heap hands it out as fresh `VirtualAlloc` pages, which are **zero**. Border texels are therefore 0, and the opaque rasteriser writes 0 there, i.e. a **transparent** pixel (§7). Shipped UV min is (1, 1), so some edge samples land in the border. **VERIFY** (two probes): (a) Frida: after load, dump `*(u8**)(DAT_00458820+0x2e8)` rows 0–1 and columns 0–1 and expect all 0. (b) Render one golden pose with offset −2 vs 0 and diff against the oracle SRCPAINT capture (`oracle/probe_frames`); expect −2 to match.
- Out-of-buffer reads are possible in theory (affine overshoot past the border). In Swift, return **0** for any index outside `[0, H4·P4)`.

### 6.3 Colour table and LUT: hi-colour path (the one the port reproduces) `RESOLVED (0040c800)`
It is taken when the display is **not** a ≤256-colour palette device (`RC_PALETTE` clear or `BITSPIXEL > 8`, 0040c110). That is every modern desktop.
```
n = min(paletteCount, 254)                          // 224 for the shipped BMPs
table[0]        = (0,0,0)                           // black
table[1...n]    = bmpPalette[0..<n]                 // (B,G,R) copied, reserved 0
table[n+1..254] = (0,0,0)
table[255]      = (255,255,255)                     // white; used by the mask DIB
LUT[i] = i + 1           for i in 0..<n
LUT[i] = LUT[n−1] = n    for i in n...255           // over-range indices → colour bmpPalette[n−1]
key (+0x328) = 0
fullRedraw = 1
```
The colour table is rebuilt only when the surfaces are rebuilt: at load, on a scale change, on a display change. **Not on a texture swap.** It uses whichever texture is current at that moment. Both shipped palettes are identical, so this does not matter.

**Net colour rule (hi-colour):** source texel `s` → DIB index `LUT[s]` → RGB `table[LUT[s]]` = `bmpPalette[s]` for `1 ≤ s < n`, and **transparent** for `s = 0`. The DIB colour table is `DIB_RGB_COLORS` (CreateDIB8 0040c9c0: `biWidth = W`, `biHeight = −H` top-down, 8 bpp).

### 6.4 8-bit palette-device path (legacy, do not port) `RESOLVED (0040c490)`
`n = min(paletteCount, 236)`. Logical palette = 10 static system colours, then BMP colours at 10…10+n−1, black up to 245, then the 10 upper static colours (246–255). `SelectPalette` + `RealizePalette` via `CMainWnd::SetPalette` 00404090. `LUT[i] = GetNearestPaletteIndex(rgb(i))`; key = the smallest byte value **not** present in `LUT`. DIBs use `DIB_PAL_COLORS`. Here, texel 0 maps to DIB 0, which is generally *not* the key, so it would render as an opaque colour. Only relevant on 8-bit displays; the Mac port ignores it.

---

## 7. Compositing and transparency `RESOLVED (0040caa0)`
- The sprite DIB is cleared to the key (0) before drawing. After drawing, every DIB byte equal to the key is **transparent** (mask 0xFF, sprite forced to 0) and every other byte is **opaque**.
- So index 0 is transparent **whoever wrote it**:
  - Keyed triangles (`flags & 2`) **skip** texel 0, so what is behind shows through.
  - Opaque triangles **write** texel 0, which punches a hole through everything behind, down to the desktop. With shipped data this only happens through the 2-px border (§6.2), because no BMP pixel uses index 0.
- Win32 blend: `back = (back AND mask) OR sprite`. This is exact binary alpha, since table[0] is black and mask white = 0xFF.

### 7.1 Mapping to `Contracts.FrameBuffer8` / `Presenter`
```
width  = min(w, W);  height = min(h, H)              // w,h from bbox §3.5
indices[dy·width + dx] = DIB[dy][dx]                 // LUT-mapped index; 0 = transparent
mask[i]  = indices[i] != 0 ? 255 : 0                 // NB: the Win32 mask DIB is the inverse (0xFF = transparent)
palette  = table (§6.3, 256 entries, BGRA with a = 255)
anchor   = (trunc(x) + minX, trunc(y) + trunc(YOffset·s) + minY)   // screen px, y-down, desktop space
```
Note: `TextureAtlas8` should keep **source** indices plus the BMP palette. The renderer applies `LUT` and the −2 border offset at sample time, or pre-bakes the bordered buffer exactly as in §6.2.

### 7.2 Win32 save-under (reference only; not needed with a transparent NSPanel) `RESOLVED (0040caa0, 0040d470)`
- **fullRedraw == 1:** `RefreshUnder` (0040d470) briefly hides the window (MoveWindow to 0×0), `EnumWindows` + `UpdateWindow` the windows intersecting `union(old,new,lastWindowRect)`, waits 5 ms, restores it, then BitBlts the clean desktop from the window DC.
- **Otherwise:** copy the current window area, paste the saved background (`+0x314`) over the old sprite rect, save the new rect's clean background into `+0x314`, then composite.
- `fullRedraw > 1` counts down by one each frame.

---

## 8. Swift implementation guide (`Sources/Render/`)

1. **Transforms in.** Per part, `PartTransform` must be **world** = `RotY(heading) · GetModel(part)` (anim.xcheck.md §4). The renderer then applies the fixed view `V = (diag(−1,1,−1), (0,−600,3000))` and the §3.3 projection. For bit-exactness, compose `VM = V·Mroot` first and then `VM·PM` (§3.2), which needs the root and model matrices separately. Otherwise accept float-rounding differences of 1 ulp in the translation.
2. **Camera contract.** Inputs: `scale` (one of the 5 values), `YOffset` (−60), heading (only through the transforms). Derived per §3.4: `focal = Float(Float(trunc(700s))·0.5 / tan(Float(1.7453293)·0.5))` (compute `tan` in Double, store Float); `W, H, offY`.
3. **Per frame:**
   - project all parts
   - AddPart (cull, z-key, InsertPoly with bbox)
   - if the bbox is empty, use (−100,−100,−99,−99)
   - allocate `min(w,W)×min(h,H)` and clear to 0
   - set dest/clip per §2
   - draw buckets 4999→0, each LIFO
   - build the mask; hand `FrameBuffer8` + anchor to the Presenter.

   A dictionary/array of 5000 small arrays (append, then iterate reversed) reproduces LIFO.
4. **Integer types.** `BACCorner.u/v` are `UInt16` in the contract, but the file has `s16`. Convert to `Int32` via `Int16(bitPattern:)` before the rasteriser. Vertex indices are `s16` too.
5. **Texture swap timing.** Apply `SetTexture` immediately to "current", but rebuild the sampled buffer only at the start of the next tick (§2). Easiest: the renderer samples from `lastRemappedTexture`, refreshed when Tick begins.
6. **Tests to write (golden, exact):** §9 checkpoints; quad split order; the LIFO tie-break; the `w == 0` whole-triangle skip; the `|w| ≤ 4 → 4` gradient clamp; a long-right triangle (−dudx walk); clipping equivalence (clipped vs unclipped render of the same triangle shifted under the clip must match pixel-for-pixel in the overlap).

---

## 9. Numeric checkpoints (scale 2.5, focal = 734.212158203125, heading 0, root at origin)
Computed with float32 storage and double intermediates per §3.3:

| World (X,Y,Z) | View (Xv,Yv,Zv) | s = focal/Zv | px | py | bucket |
|---|---|---|---|---|---|
| (0, 0, 0) | (0, −600, 3000) | 0.24473739 | 0 | 146 | 2000 |
| (100, 1000, 200) | (−100, 400, 2800) | 0.26221862 | −26 | −104 | 1800 |
| (−37.5, 612.25, −80) | (37.5, 12.25, 3080) | 0.23838057 | 8 | −2 | 2080 |

Size-step table: §3.4. Bucket of `zKey` = `trunc(zKey − 1000)`.

---

## 10. Open items (VERIFY) with probes
| # | Item | Probe |
|---|---|---|
| V1 | x87 precision for scale 1.4 (H 280/279, offY −84/−83) | Frida: after Ctrl+S, read `+0x2c4`, `+0x2cc` of `DAT_00458820`; or log `fnstcw` inside 0040bfd0. Expect 280 / −84 (PC53). |
| V2 | Border bytes of the remap buffer are 0 | Frida: dump `*(u8**)(DAT_00458820+0x2e8)`, first 2 rows (840 B each) and first/last 2 bytes of rows 2..1937. Expect all 0. |
| V3 | Effective UV offset −2 visible in output | Render a golden frame with offset −2 vs 0 and diff against the SRCPAINT capture at the same pose (dump the pose with the 0040f670 recipe in MAP.md). |
| V4 | Rasteriser fidelity end-to-end | Hook 0040caa0 onLeave: dump sprite bits `+0x318` (W×H) plus bbox `+0x120..0x12c` and the part matrices. Feed the same matrices to the Swift renderer; expect byte-identical output. |

Everything else in this document is `RESOLVED` from code at the cited addresses.
