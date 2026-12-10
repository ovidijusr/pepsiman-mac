# PepsiAnim — implementation spec (W2 RE-Anim)

Target: `Sources/Anim/` (module `PepsiAnim`). Wave 3 implementers should not need to read the Ghidra output: every rule here cites the address it was read from.

Tags:
- **RESOLVED (addr)**: read from the decompiled C and, where noted, checked against the raw disassembly of `original/blue pepsi.exe` (`objdump -d --x86-asm-syntax=intel`).
- **ASSET-CHECKED**: confirmed by parsing every shipped asset in `assets/blue pepsi/`.
- **VERIFY**: still open. Each has a concrete probe.

Conventions used throughout:
- All file data is little-endian.
- `f32` = IEEE single precision, `f64` = double.
- `Mat33` = 9 × f32, row-major, element `R[r][c]` at index `3r+c`.
- `Mat34` = `Mat33` followed by `t` (3 × f32), 48 bytes.
- Vectors are **column vectors**: `p_parent = R · p_child + t`.

---

## 0. Function map (Anim lane)

| Addr | Name | Role in this spec |
|---|---|---|
| 004033d0 | CModel::ParseBac | `.bac` header (§1) |
| 00403490 | CModel::ParseHierarchy | push/pop tree → parent table (§1) |
| 00403730 | CModel::LoadBac | file → buffer → ParseBac |
| 0040e510 | CAnim::LoadTRA | file → buffer → ParseTRA |
| 0040e2e0 | CAnim::ParseTRA | `.TRA` layout (§2) |
| 0040e680 | CAnim::BuildTracks | raw keys → key records, fast flag, base matrices (§2.4) |
| 0040ed50 | CAnim::BakeStatic | flat-segment pose cache (§2.6) |
| 0040d8d0 | KeyCurve::Eval | linear key sampling (no cache) (§3.1) |
| 0040df10 | BoneTrack::Sample | 10-channel sample via 0040d8d0 (used only by blend) |
| 0040f350 | CAnim::EvalBoneLocal | channels → local Mat34 (§3) |
| 0040f670 | CAnim::ApplyToModel | for every bone: SetLocal(EvalBoneLocal) (§4) |
| 00401af0 | CNode::SetLocal | copy Mat34 into node+0x08, invalidate caches |
| 00401bd0 / 00401b50 | CNode::ComputeWorld / GetWorld | world = parent·local, including root (§4) |
| 00401e10 / 00401d90 | CNode::ComputeModel / GetModel | same, but the CModel root node is excluded (§4) |
| 004020f0 | Mat33::RotY | root heading |
| 00402160 | Mat33::AxisAngle | Rodrigues formula (not used by animation, listed for completeness) |
| 004025d0 | Mat33::FromAngles | per-bone base matrices A, B |
| 00402710 | Mat33::FromDirTwist ("FromAxisAngleYUp") | bone rotation (§3.3) |
| 00402000 | Mat33::ScaleCols | M·diag(s) |
| 00403980 | Mat33::Mul | a·b |
| 004038d0 | Mat33::Transpose | |
| 00401d30 | Vec3::Dot | |
| 00409e30 | CMotionCtl::ApplyPose | root = RotY(heading), t = 0, then ApplyToModel (§4.3) |
| 0040a230 | CMotionCtl::SetMotion | motion clock reset (§5.3) |
| 00409b60 | CMotionCtl::Step | 3 sub-steps per tick (§5.4) |
| 00409ef0 | CMotionCtl::RequestMotion | transition → blend (§6) |
| 0040f0a0 | CAnim::BuildBlend | 2-key blend clip (§6.2) |
| UNDEF_00408f2a (code 00408f2a..004098f3) | CMotionCtl::Load | `.mot` grammar (§5.1) |
| 0040fef0 (inside UNDEF_0040fe11) | CPepsiApp::OnIdle | tick pacing (§5.5) |
| 0041326a | `_CIfmod` | x87 fmod intrinsic (§6.1) |

---

## 1. `.bac` header and hierarchy

### 1.1 File header (28 bytes): RESOLVED (004033d0), ASSET-CHECKED

`ParseBac` copies `0x1c` bytes into `int hdr[7]` and returns failure unless `hdr[0] == 0x1234567a`. It then calls `AllocParts(hdr[4])`. **No other header word is read by the exe.**

| Word | Offset | Contract field | `pepsiman.bac` | Meaning |
|---|---|---|---|---|
| hdr[0] | 0x00 | `magic` | 0x1234567a | magic (checked) |
| hdr[1] | 0x04 | `unknownU1` | 0 | unused by the exe |
| hdr[2] | 0x08 | `unknownU2` | 0 | unused by the exe |
| hdr[3] | 0x0c | `unknownU3` | 0 | unused by the exe |
| hdr[4] | 0x10 | `unknownU4` | 0x2f = 47 | **part count**; the only word used after the magic (004033d0 → 00403230) |
| hdr[5] | 0x14 | `unknownU5` | 0x1c | file offset of the hierarchy block (= header size). Unused by the exe, which reads sequentially |
| hdr[6] | 0x18 | `unknownU6` | 0x276 | file offset of the first mesh block (= 0x1c + 602-byte hierarchy). Unused by the exe |

ASSET-CHECKED: the hierarchy block is 602 bytes, and `0x1c + 0x25a = 0x276`.

### 1.2 Hierarchy records: RESOLVED (00403490)

Each record is `u32 meshOffset; u8 flag0; u8 flag1; char name[] (NUL-terminated)`, packed with no alignment. The exe reads 6 bytes, then `strlen+1` bytes.

- `headerWord` (u32) is **ignored by the exe**. ASSET-CHECKED: it is the byte offset of this part's mesh block relative to `hdr[6]`. Part 0 = 0, part 1 = 0xf0, …
- `flag0` = **hasChild**. When it is non-zero, the parser recurses, and the records that follow are this part's children.
- `flag1` = **hasNextSibling**. When it is non-zero, the loop continues at the same level. When it is zero, the level returns (pop).
- The exe stores both flags per part in `model+0xa8[i]` (hasChild) and `model+0xac[i]` (hasSibling).

Exact algorithm (the recursion order is the part index order):

```
var counter = 0
func parseLevel(parentIdx: Int) {           // first call: parseLevel(parentIdx: 0)
    repeat {
        let rec = readRecord()
        let i = counter; counter += 1
        parent[i] = (i == 0) ? ROOT : parentIdx  // ROOT = the CModel's own CNode
        // 00401ad0 SetParent(part[i], i==0 ? model : part[parentIdx])
        if rec.flag0 != 0 { parseLevel(parentIdx: i) }
    } while rec.flag1 != 0
}
```

Quirk: a top-level sibling of part 0 would get parent = part 0, because the first call passes `param_2 = 0`. `pepsiman.bac` has no such sibling (part 0 `flag1 = 0`).

### 1.3 Resulting parent table (ASSET-CHECKED against `pepsiman.bac`)

`parentIndex` (nil = ROOT):

| i | name | parent | i | name | parent | i | name | parent |
|---|---|---|---|---|---|---|---|---|
| 0 | not | nil | 16 | l-ub-51 | 7 | 32 | hip | 1 |
| 1 | hara | 0 | 17 | l-ub-52 | 16 | 33 | l-asi1 | 32 |
| 2 | mune | 1 | 18 | cook | 7 | 34 | l-asi2 | 33 |
| 3 | kubi | 2 | 19 | r-ude1 | 2 | 35 | l-asi3 | 34 |
| 4 | atama | 3 | 20 | r-ude2 | 19 | 36 | l-asi4 | 35 |
| 5 | l-ude1 | 2 | 21 | r-ude3 | 20 | 37 | skb | 35 |
| 6 | l-ude2 | 5 | 22 | r-ub11 | 21 | 38 | l-hiz | 33 |
| 7 | l-ude3 | 6 | 23 | r-ub12 | 22 | 39 | r-asi1 | 32 |
| 8 | l-ub-11 | 7 | 24 | r-ub21 | 21 | 40 | r-asi2 | 39 |
| 9 | l-ub-12 | 8 | 25 | r-ub-22 | 24 | 41 | r-asi3 | 40 |
| 10 | l-ub-21 | 7 | 26 | r-ub31 | 21 | 42 | r-asi4 | 41 |
| 11 | l-ub-22 | 10 | 27 | r-ub-32 | 26 | 43 | r-hiz | 39 |
| 12 | l-ub-31 | 7 | 28 | r-ub-41 | 21 | 44 | jidoo | 0 |
| 13 | l-ub-32 | 12 | 29 | r-ub-42 | 28 | 45 | kan | 0 |
| 14 | l-ub-41 | 7 | 30 | r-ub-51 | 21 | 46 | kan-2 | 45 |
| 15 | l-ub-42 | 14 | 31 | r-ub-52 | 30 | | | |

```swift
static let parent: [Int] = [-1,0,1,2,3,2,5,6,7,8,7,10,7,12,7,14,7,16,7,2,19,20,21,22,21,24,21,26,21,28,21,30,
                            1,32,33,34,35,35,33,32,39,40,41,39,0,0,45]
```

The parent always has a lower index than the child, so a single forward pass composes the whole tree (§4.1).

Props that the animations hide with scale 0.01 (ASSET-CHECKED, §2.3): 18 `cook`, 37 `skb`, 44 `jidoo`, 45 `kan` (the child 46 `kan-2` inherits the scale).

### 1.4 Is part 0 `not` rendered? RESOLVED (00404870 → 00404b70)

**Yes, it is rendered.** `CPolyBuffer::TransformModel` (00404870) loops `for i in 0..<model.partCount` and calls `AddPart(part[i])` for every part, including i = 0. `not` is a real mesh: a 4×4×1 box with 8 vertices and 4 quads, all with flags `0xffff`, so they are backface-culled. It is also the hierarchy root that carries the root-motion channels: in `ac1`, `Ty` bounces from 147 down. It is therefore a pivot and a mesh. Do not skip it in the renderer.

### 1.5 Node / part memory layout: RESOLVED (00401a00, 00401a70, 00403140, 00402d80)

`CNode` (0xa0 bytes). `CModel` starts with a CNode, and every part starts with a CNode:

| Off | Type | Field |
|---|---|---|
| +0x00 | CNode* | parent (NULL for the CModel node) |
| +0x04 | int | hasLocal (set to 1 by SetLocal) |
| +0x08 | Mat34 | **local** (9 f32 R, then t at +0x2c/+0x30/+0x34) |
| +0x38 | int | worldValid |
| +0x3c | Mat34 | world cache (written by 00401bd0) |
| +0x6c | int | modelValid |
| +0x70 | Mat34 | model cache (written by 00401e10) |

- `CPart` (0xe0) = CNode (0xa0) + CMesh at +0xa0. In the mesh, +0xa0 = vertex count, +0xa4 = vertices*, +0xa8 = poly count, +0xac = polys*. The mesh fields are owned by RE-Render.
- `CModel`: CNode at +0x00, partCount at +0xa0, parts* at +0xa4 (stride 0xe0), hasChild[] at +0xa8, hasSibling[] at +0xac.

---

## 2. `.TRA` animation format

### 2.1 Binary layout: RESOLVED (0040e2e0, 0040f6c0/d0/e0), ASSET-CHECKED

All 30 shipped `.TRA` files parse to exactly EOF with this layout. Every field is unaligned and packed.

```
u32  magic        = 0x1234567a          (else ParseTRA returns 1 → LoadTRA throws)
s16  frameCount   (nf)                  anim.lastFrame = nf - 1   (int, at CAnim+0)
s16  boneCount    (= 47 in every file)  anim.nBones (CAnim+4)
repeat boneCount:
    f32 base[6]                         base[0..2] → A = FromAngles(base0,base1,base2)
                                        base[3..5] → B = FromAngles(base3,base4,base5)
    repeat 10 (channel c = 0..9, order below):
        s16 nKeys
        repeat nKeys:  s16 frame ; f32 value      (6 bytes per key)
```

The reader reads frames as `s16`, sign-extends them to `int`, and stores them as `s32`. ParseTRA reads each channel into a `RawChannel {int n; s32* frames; f32* values}`, arranged as 10 × 12 bytes from +0x18 inside a 0x90-byte temp record. The offset table at `00448fd8` is `{0x18,0x24,…,0x84}`.

ASSET-CHECKED invariants for the shipped files:
- `nKeys ≥ 1` on every channel. **The exe would read through a NULL pointer if `nKeys == 0`**, so the Swift loader should reject such files.
- The first key is always frame 0, and key frames strictly increase.
- Every `base[]` value is 0.0, so A = B = I for every bone in every file.
- The largest key frame is ≤ nf−1. `ac2` has nf = 68 but keys only up to 64; the pose holds after that.

### 2.2 Channel order and units: RESOLVED (0040e680, 0040f350), ASSET-CHECKED

| c | Stored in file | Internal value (after load) | Meaning | Units / range seen |
|---|---|---|---|---|
| 0 | Tx | `v` | bone origin in parent space, X | model units (−125…73) |
| 1 | Ty | `v` | Y (up) | model units (−286…1000) |
| 2 | Tz | `v` | Z | model units (−476…423) |
| 3 | Sx | `v` | scale of rotation column 0 | 1.0 normally; 0.01 hides a prop; also 2.0, 0.5, … |
| 4 | Sy | `v` | column-1 scale | |
| 5 | Sz | `v` | column-2 scale | |
| 6 | Dx | **`−v`** | direction of the bone's +Y axis in parent space, X | arbitrary length (≈100); normalized at eval |
| 7 | Dy | **`−v`** | Y | |
| 8 | Dz | **`−v`** | Z | |
| 9 | θ | **`−v`** | twist about the bone's own Y axis | **radians** (fsin/fcos are applied directly; values such as ±π/2, π, 10.47 = 10π/3) |

So channels 6..9 are **negated at load time** (0040e680: `local_18 = -*pfVar8`). A rest bone in the file has direction (0, −1, 0), which becomes +Y internally (identity).

There are no Euler angles. Bone rotation uses a **direction + twist** representation (§3.3).

Destination offsets inside the 0xf8 BoneTrack are `{0xa8,0xb0,…,0xf0}` (table `00448fb0`), one 8-byte KeyCurve per channel.

### 2.3 Key records: RESOLVED (0040e680; record layout confirmed by disassembly at 0040d922 `fisub [eax]; fdiv [eax+4]; fmul [eax+0xc]; fadd [eax+8]`)

`KeyCurve = { int n; Key* keys }`. A `Key` is 16 bytes:

```
struct Key { s32 frame; f32 dt; f32 v; f32 dv; }
for i in 0..<n:
    frame = rawFrame[i]
    if i == n-1:  dt = 0; dv = 0
    else:         dt = f32(rawFrame[i+1] - rawFrame[i])                  // int subtract, then fild
    c in 0..5:    v = raw[i];          dv = (i<n-1) ? f32(raw[i+1] - raw[i])         : 0
    c in 6..9:    v = f32(-raw[i]);    dv = (i<n-1) ? f32(-(raw[i+1] + f32(-raw[i]))) : 0
```

KeyCurve::Alloc (0040d880) first fills keys with `{-1,0,0,0}`; every entry is then overwritten.

### 2.4 BoneTrack (0xf8) and the fast-path flag: RESOLVED (0040e680, ctor 0040db00)

| Off | Field |
|---|---|
| +0x00 | `fast` (int) |
| +0x04 | BakeCache `{ +0x04 valid, +0x08 count, +0x0c s32* frame, +0x10 s32* next, +0x14 Mat34* mat }` |
| +0x18 | Mat33 `A` = FromAngles(base0, base1, base2) |
| +0x3c | Mat33 `B` = FromAngles(base3, base4, base5) |
| +0x60 | Mat33 `BA` = Mul(B, A) = B·A |
| +0x84 | Mat33 `At` = Transpose(A) |
| +0xa8 | KeyCurve[10] (8 bytes each) |

The ctor zeroes the bake cache (0040db00 → 0040d970).

`fast = 1` is the starting value. It is cleared to 0 if A ≠ I or B ≠ I (an exact float compare against the identity globals 004585f0..10), or if **any key value of channels 3..5 ≠ 1.0f**.

ASSET-CHECKED: A = B = I everywhere, so `fast == 0` exactly when a bone has any non-1.0 scale key. In `ac16`/`ac11`/`ac1`, 43 of the 47 bones are fast.

### 2.5 FromAngles (004025d0): RESOLVED

This is only needed for non-zero base angles. Every shipped base angle is 0, which gives I. Implement it anyway for generality:

```
func fromAngles(a, b, c) -> Mat33          // all trig in f64, stored f32
    sa=sin a; ca=cos a; sb=sin b; cb=cos b; sc=sin c; cc=cos c
    f2  = cc*cc + sc*sc*ca
    f3  = (1-ca)*sc*cc
    f4  = sc*sa
    r00 = f3*sb + f2*cb ;  r02 = f3*cb - f2*sb
    r10 = sa*cc*sb - f4*cb ;  r12 = sa*cc*cb + f4*sb
    row0 = [r00, f4, r02]
    row1 = [r10, ca, r12]
    row2 = row0 × row1   // [f4*r12 - r02*ca,  r02*r10 - r12*r00,  ca*r00 - f4*r10]
```

FromAngles(0,0,0) = I.

### 2.6 BakeStatic: the flat-segment pose cache. RESOLVED (0040ed50)

This is **behaviour-relevant**: it changes output by up to 0.01 per channel. It runs once per bone at load, after the curves are built and while `cache.valid == 0`:

```
U = sorted union of key.frame over all 10 curves          (merge of sorted lists, duplicates removed)
for each k in U.indices:
    keep[k] = true
    for each curve C with C.n > 1:
        j = first index in 1..<C.n with U[k] < C.keys[j].frame   (j = C.n if none)
        if j < C.n && |C.keys[j-1].v - C.keys[j].v| > 0.01:  keep[k] = false
entries = for each k with keep[k], in order:
    frame = U[k]
    next  = (k < U.count-1) ? U[k+1] : 0x7fffffff
    mat   = EvalBoneLocal(bone, Float(U[k]))   // full evaluation; the cache is not valid yet
cache.valid = 1
```

The comparison uses the internal (negated) values, which give the same magnitudes. The last union frame is always kept, because every curve is past its last key there. So it gives a cached pose that holds for every `ti ≥ maxKeyFrame`.

---

## 3. Bone local pose evaluation: `EvalBoneLocal(bone, t: f32) -> Mat34` (0040f350)

### 3.1 Time handling and the cache: RESOLVED (0040f350, 0040d8d0 disasm at 0040d8d3)

```
if bitPattern(t) > 0x80000000 (as u32) {   // negative, excluding -0.0
    t = 0.0; ti = 0
} else {
    ti = Int(t)                             // __ftol truncates; t ≥ 0
}
if track.cache.valid {
    for e in track.cache.entries (in order) {
        if e.frame <= ti && ti < e.next { return e.mat }   // matrix stored at e.frame
    }
}
for c in 0..<10 { v[c] = sample(curve[c], t, ti) }

func sample(C, t, ti) -> f32 {              // identical math in 0040f350 and 0040d8d0
    var j = 1
    while j < C.n && !(ti < C.keys[j].frame) { j += 1 }   // first key with frame > ti
    if j < C.n {
        let k = C.keys[j-1]
        return f32( ((f64(t) - f64(k.frame)) / f64(k.dt)) * f64(k.dv) + f64(k.v) )
    }
    return C.keys[C.n-1].v                  // hold the last value; also the n == 1 case
}
```

- Interpolation is **linear**. The segment is picked with the truncated `ti`, and the fraction uses the full float `t`.
- Past the last key, the value is **clamped** (held). Nothing wraps: looping is done by the motion clock (§5).
- If `ti < keys[0].frame` (unreachable with the shipped assets), the value is extrapolated linearly from key 0.

### 3.2 Composition: RESOLVED (0040f350)

```
len = f32(sqrt(f64(v6*v6) + f64(v8*v8) + f64(v7*v7)))   // order: x², z², y²
d   = (f32(v6/len), f32(v7/len), f32(v8/len))
Raa = FromDirTwist(d, v9)                                // §3.3
if track.fast != 0 {
    R = Raa
    T = (v0, v1, v2)
} else {
    M = Mul(Mul(BA, Raa), At)            // (B·A) · Raa · Aᵀ
    R = ScaleCols(M, (v3, v4, v5))       // R[r][c] = M[r][c] * s[c]   (= M · diag(s))
    T = (Dot(B.row0, t), Dot(B.row1, t), Dot(B.row2, t))   // T = B · (v0,v1,v2)
}
return Mat34(R, T)
```

Order summary: **scale is applied first** (scales the bone's local axes), then the rotation, then the translation. Equivalently, `local = Translate(T) · R_base · Raa · diag(S)`. With the shipped assets, `local = [Raa·diag(S) | T]`.

### 3.3 FromDirTwist (00402710): RESOLVED; degenerate test confirmed in the disassembly at 0040274c/402761

The test `cmp dword [x²],0; jg` is an integer compare of the f32 bit pattern, so the branch condition is effectively "x² == 0 and z² == 0":

```
func fromDirTwist(d: (x,y,z) unit, th: f32) -> Mat33
    xx = f32(x*x); zz = f32(z*z)
    s = f32(sin th); c = f32(cos th)
    if xx == 0 && zz == 0 {                 // bitwise ≤ 0: covers +0 and -0
        return [[ c, 0, s ],
                [ 0, y, 0 ],
                [ -(s*y), 0, y*c ]]          // y == +1: RotY(th); y == -1: RotX(π)·RotY(th)
    }
    k  = (1 - y) / (zz + xx)
    xz = z * x * k
    a  = xx*k + y
    b  = k*zz + y
    return [[ b*c + s*xz,     x,  s*b - xz*c   ],
            [ s*z - x*c,      y,  -(z*c + s*x) ],
            [ -(s*a + xz*c),  z,  a*c - s*xz   ]]
```

Geometric meaning, checked numerically (error 0 for random unit d and θ):
`FromDirTwist(d, θ) = Align(ŷ→d) · RotY(θ)`, where `Align` is the minimal rotation taking +Y onto `d`. Column 1 of the result is `d`, and the determinant is +1.

Handedness: right-handed. `RotY(θ)` at 004020f0 is `[[c,0,s],[0,1,0],[−s,0,c]]` (a positive θ turns +Z toward +X).

### 3.4 Other math helpers (exact)

- `Mul(a,b)[r][c] = Σk a[r][k]·b[k][c]` (00403980).
- `Transpose` (004038d0).
- `Dot(a,b) = a0b0 + a2b2 + a1b1` (00401d30). The order matters only for f64 rounding.
- `MulVec(M,v) = M·v` (00404aa0).
- `ScaleCols` (00402000).
- `AxisAngle(axis, a)` (00402160) is the standard Rodrigues matrix `cI + (1−c)aaᵀ + s[a]×`. No animation path uses it.

---

## 4. Hierarchy, root and PartTransform

### 4.1 Composition: RESOLVED (00401bd0, 00401e10; precision from the disassembly at 00401c02..00401c57)

```
// ComputeModel (00401e10): excludes the CModel node. A part whose parent is the CModel returns its local.
model[0] = local[0]
for i in 1..<47 (parent[i] < i):
    P = model[parent[i]]
    model[i].R = Mul(P.R, local[i].R)                   // parent · child
    model[i].t.x = f32( Dot(P.row0, local[i].t) + P.t.x )
    model[i].t.y = f32( f32(Dot(P.row1, local[i].t)) + P.t.y )
    model[i].t.z = f32( f32(P.R[2][2]*t.z + t.y*P.R[2][1] + P.R[2][0]*t.x) + P.t.z )

// ComputeWorld (00401bd0): same recursion, but continues up to the CModel node, whose world = its local.
world[i] = Root ∘ model[i]  →  world.R = Root.R · model.R ;  world.t = Root.R · model.t + Root.t
```

- The caches (`+0x38/+0x6c` valid flags, global recompute flag `004585e8`) do not change results. `SetLocal` (00401af0) is called on every bone each tick and invalidates every cache, so a pure forward pass is equivalent.
- Ignore `004585e8` in Swift.

### 4.2 Matrix conventions: RESOLVED

- Column vectors, `p' = R·p + t`. The parent is multiplied on the **left** (`world = parent · local`).
- The exe's Mat34 memory order is `[R00 R01 R02 R10 R11 R12 R20 R21 R22 tx ty tz]` (48 bytes, f32).
- `PartTransform` maps **by element, not by memcpy**:

```
m00=R[0] m01=R[1] m02=R[2] m03=t[0]
m10=R[3] m11=R[4] m12=R[5] m13=t[1]
m20=R[6] m21=R[7] m22=R[8] m23=t[2]
```

The exe order is 9 R values followed by t. `PartTransform` declaration order interleaves t per row.

### 4.3 Root node: RESOLVED (00409e30, 00401f70)

`ApplyPose` does the following:
1. `SetLocal(model, Mat34(RotY(Float(heading)), (G0,G1,G2)))`. `G` = globals 00458618/1c/20, which are written only by the static initializer 00401f70 (all three = 0). **The root translation is always (0,0,0).**
2. `ApplyToModel(currentMotion.anim, model, Float(frame))`.

So the root contributes only the heading yaw. Screen position, `YOffset` and scale are applied by the camera/blit (RE-Render / RE-Behavior), not by the skeleton.

### 4.4 What `PoseSource` should return

Return the **model-space** matrices, `model[i]`. These are exactly what the renderer consumes: `AddPart` (00404b70) calls `GetModel` (00401d90) and pre-multiplies by `view·rootWorld`. The yaw belongs to Behavior (`Effect.setYaw`), and the renderer composes `camera · RotY(yaw) · model[i]`. If a world matrix is ever needed: `world[i] = [RotY(yaw) | 0] ∘ model[i]`.

`ApplyToModel` (0040f670) is simply `for i in 0..<anim.nBones { part[i].SetLocal(EvalBoneLocal(i, t)) }`. TRA bone `i` maps to `.bac` part `i` by index, with no name matching. Both files have 47.

---

## 5. Motion clock: frames, ticks, chaining

### 5.1 `.mot` → CMotion fields: RESOLVED (UNDEF_00408f2a disassembly; ctor 00410810)

The loader makes two passes:
- Pass 1 creates a `CMotion(name)` for every column-0 token (00409109..0040918a).
- Pass 2 parses each record: tokens are scanned with `%lf` / `%s` via the `MotTok_*` tokenizer, and `#` starts a comment.
- The `.TRA` file is `Path + name + ".tra"` (0x4091d7) and loads into `CMotion+8`.
- `[Settings] BaseSpeed` → `ctl+0x08` (0x40905f). `MotorFile`, `Body` and `Path` come from the `.tbd`.

| Record token (in order) | CMotion field | Addr |
|---|---|---|
| name (column 0) | +0x04 CString | 0x409170 |
| speedStart | +0x18 f64 | 0x409259 |
| speedEnd | +0x20 f64 | 0x409298 |
| turnStart | +0x28 f64 | 0x4092d7 |
| turnEnd | +0x30 f64 | 0x409316 |
| maxTurn | +0x38 f64 | 0x409355 |
| **rate** (frames advanced per sub-step) | +0x40 f64 | 0x409394 |
| sound: `-` = none, else a number = delay in frames; the file is `<name>.wav` | CSound +0x48, delay +0x50 f64 | 0x4093ee..0x40944b |
| texture-event lines `" %d %d"` (frame, texIdx), repeated while lines match | CDWordArray +0x84 (data +0x88, count +0x8c); event = {+4 frame, +8 texIdx} | 0x4094d8 |
| next motion name | +0x58 CMotion* | 0x4095af |
| (no token) next start frame | +0x60 f64 = **0.0 always** for parsed motions | ctor |
| transition lines | +0x68 CMapStringToOb: key → TransitionEntry | 0x4095c9..0x409830 |

`TransitionEntry` is a CNamedParam (00404190): `{ +4 CString key, +8 int n, +0xc CMotion* target, +0x10 int mode }`.

A transition line has the form `key  modeTok  [via]`. The key comes from the tokenizer. Then `"%s %s"` is read from the rest of the line.

| modeTok | via given | Result |
|---|---|---|
| `+N` | yes | `{n: atoi("+N") = N, target: via, mode: 1}` (0x409611 → 0x409648 pushes 1) |
| `N` | yes | `{n: N, target: via, mode: 0}` (0x4096c1 pushes ebx = 0) |
| `+N` | no | `{n: N, target: motion[key], mode: 1}` |
| `N` | no | `{n: N, target: motion[key], mode: 0}` |
| `-` | no | **no entry**: requests for `key` are ignored |
| `-` | yes | load error |

Any unknown motion name, or a duplicate key, also aborts the load.

End of load (0x409871..0x409948):
- `x = y = ScreenScale × 100.0` (constant at 00448c08).
- `heading = π/2` (0x3ff921fb54442d18).
- `SetMotion(motion["ac16"], 0.0)` (string at 004550d0).

The MotionGraph contract's `rawMode` → (n, mode) mapping above is the authoritative decode. `specs/behavior.md` should reference it.

### 5.2 CMotionCtl layout (Anim-owned fields): RESOLVED (00408d40, 0040a230, 00409b60)

| Off | Type | Field | Init |
|---|---|---|---|
| +0x04 | CModel* | model | |
| +0x08 | f64 | baseSpeed (`.tbd BaseSpeed`, 1.00) | 1.0 |
| +0x10 / +0x18 | f64 | screen x / y | 100·SS |
| +0x20 | f64 | heading (rad) | π/2 |
| +0x28 | CString | last requested name | "" |
| +0x30 | f64 | steer (from RequestMotion; zeroed after each Step) | 0 |
| +0x38 | CMapStringToOb | motions by name | |
| +0x54 | CMotion* | current motion | |
| +0x60 | f64 | **frame** | |
| +0x68 / +0x70 | f64 | speed / turn (current) | |
| +0x78 / +0x80 | f64 | dSpeed / dTurn per sub-step | |
| +0x88 | f64 | sound countdown (frames) | |
| +0x90 | f64 | texture-event countdown (−1 = none) | −1 |
| +0x98 | int | pending texIdx | |
| +0xa0 | CMotion | the "Interpolation" blend motion (anim at +0xa8; speed +0xb8/+0xc0; turn +0xc8/+0xd0; maxTurn +0xd8; rate +0xe0; next +0xf8; nextStart +0x100; transition map +0x108, always empty) | |

The global `SS` = ScreenScale (f64 at 00455178).

### 5.3 SetMotion(m, start: f64): RESOLVED (0040a230)

```
cur = m;  if m == nil { return }              // a nil next stops all stepping
frame = start
steps  = f64(m.anim.lastFrame) / m.rate
dSpeed = (m.speedEnd - m.speedStart) / steps
dTurn  = (m.turnEnd  - m.turnStart ) / steps
speed  = (start / m.rate) * dSpeed + m.speedStart
turn   = (start / m.rate) * dTurn  + m.turnStart
soundCountdown = m.soundDelay                 // 0.0 for '-' → plays an empty CSound = no-op (00410c90 checks NULL)
texCountdown = -1.0
lastPassed = -1
for ev in m.texEvents (file order):
    if start < f64(ev.frame) { texCountdown = f64(ev.frame) - start; pendingTex = ev.texIdx; break }
    lastPassed = ev.texIdx
if lastPassed >= 0 { SetTexture(lastPassed) }   // 0040d3b0; most motions have "0 0" → texture 0 at start
```

### 5.4 Step: three sub-steps per tick. RESOLVED (00409b60; sub-step count `00455180 = 3`, set by 0040b8e0 via 00403bb0)

```
guard cur != nil
repeat 3 times:
    v = speed * baseSpeed * SS
    x += sin(heading) * v * 2.5
    y += cos(heading) * v * -1.5
    x = max(x, SS*10);  y = max(y, SS*5)
    x = min(x, deskW - SS*10);  y = min(y, deskH - SS*5)      // deskW/H = ints at 00455184/88
    if steer == ±0.0 { dH = turn }
    else { dH = steer + turn; if |dH| > cur.maxTurn { dH = (dH <= 0 ? -1 : 1) * cur.maxTurn } }
    heading += dH
    speed += dSpeed;  turn += dTurn
    frame += cur.rate
    if soundCountdown >= 0 { soundCountdown -= cur.rate; if soundCountdown < 0 { cur.sound.play() } }   // fires once
    if texCountdown >= 0 {
        texCountdown -= cur.rate
        if texCountdown < 0 {
            SetTexture(pendingTex); texCountdown = -1
            for ev in cur.texEvents { if frame < f64(ev.frame) { texCountdown = f64(ev.frame) - frame; pendingTex = ev.texIdx; break } }
        }
    }
    if f64(cur.anim.lastFrame) <= frame {
        behaviorSelector.onMotionEnd(cur.name)                 // 0040b4b0 (Behavior lane)
        if cur.next === cur { behaviorSelector.resetDesire() } // 0040b490
        SetMotion(cur.next, cur.nextStart)                     // frame is RESET to nextStart; the overshoot is discarded
    }
steer = 0
```

Consequences for exact replication:
- `frame` is an **f64 accumulated by repeated addition** of `rate`. Do not compute `k·rate`.
- The pose is evaluated once per tick, **after** the 3 sub-steps, at `Float(frame)` (00409e30 → 0040f670). Frame 0.0 of a motion is shown only when a wrap lands exactly on that tick.
- Example: `ac11`, rate 0.65, lastFrame 19. Rendered frames are 1.95, 3.9, 5.85, …, 17.55, **0.0**, 1.95, … (on the 10th tick the third sub-step hits 19.5 ≥ 19, which resets to 0).
- Example: `ac16`, rate 0.5: 1.5, 3.0, 4.5, …
- Movement is per tick and has no wall-clock dt. Animation speed therefore scales with the tick rate.

### 5.5 Tick rate: RESOLVED formula (0040fef0 = CPepsiApp::OnIdle, inside UNDEF_0040fe11); VERIFY the effective Hz

```
OnIdle(lCount):
    if CWinApp::OnIdle(lCount) { return TRUE }                // 0042e824
    elapsed = ElapsedMs(app+0xe80)                            // 004102c0: timeGetTime() - last (minus 1 extra on wrap)
    app+0xe80 = timeGetTime()
    ms = Int( (2.0 - Double(elapsed) * 0.025) * 30.0 )        // consts 00449218 = 0.025, 00449220 = 2.0, 00449228 = 30.0; __ftol
    if ms > 0 { Sleep(ms) }                                   // KERNEL32 Sleep (IAT 0045e940)
    UpdateTargetPoint(); character.Tick()                     // 00410360, 0040c0b0
    return TRUE
```

- `sleep = trunc(60 − 0.75·elapsed)` ms. This is a damped feedback with fixed point `P = (60 + W)/1.75` ms, where W = work time. Ideal (W = 0): **34.29 ms ≈ 29.2 ticks/s**.
- No `timeBeginPeriod` is imported, so on stock Windows Sleep rounds to the ~15.6 ms scheduler quantum. The W0b probe measured ≈ 21 presents/s.
- Recommendation for the Mac port: a fixed **34.2857 ms** tick (60/1.75) as the deterministic default.

**VERIFY (tick Hz):** on an interactive desktop, have Frida log `timeGetTime()` at every `0040c0b0` entry for 30 s, and report the median and p90 delta. If the median is ≈ 47 ms, consider 21.3 Hz to match the original's look.

Tick pipeline order (0040c0b0):
1. sensors (0040b080)
2. selector (0040b400; may call RequestMotion)
3. **Step** (00409b60)
4. **ApplyPose** (00409e30)
5. RenderAndBlit (0040caa0)

---

## 6. Transitions and blending

### 6.1 RequestMotion(name, steer: f64): RESOLVED (00409ef0; mode≠0 time from the disassembly at 00409fe8..0040a000)

```
if cur != nil, let e = cur.transitions[name] {
    target = e.target
    if e.n > 0 {
        N = e.n * 3                                     // blend length in frames (= sub-steps at rate 1)
        if e.mode == 0 {
            tDst = 0.0
            interp.speedEnd = target.speedStart
            interp.turnEnd  = target.turnStart
            interp.nextStart = 0.0
        } else {
            tDst = fmod(frame + f64(N), f64(target.anim.lastFrame))    // _CIfmod at 0041326a (table 00455f00 names "fmod")
            interp.speedEnd = (target.speedEnd - target.speedStart) / f64(target.anim.lastFrame) + target.speedStart
            interp.turnEnd  = (target.turnEnd  - target.turnStart ) / f64(target.anim.lastFrame) + target.turnStart
            interp.nextStart = tDst                                     // f64 (ctl+0x100)
        }
        BuildBlend(&interp.anim, src: cur.anim, tSrc: Float(frame), dst: target.anim, tDst: Float(tDst), n: N)
        interp.speedStart = speed;  interp.turnStart = turn            // current values
        interp.maxTurn = 2π;  interp.rate = 1.0;  interp.next = target
        SetMotion(interp, 0.0)
    } else {
        SetMotion(target, 0.0)                                         // n == 0: cut
    }
}
lastRequested = name
steer = steerArg                                                       // stored even when there is no entry
```

- While a blend is playing, `cur` is `interp`. Its transition map is empty, so **every request is ignored until the blend ends**. Only `steer` keeps being applied.
- Requesting the current motion is resolved by its own map entry. A self entry is usually `-` (no entry, so nothing happens) or `+2` (a phase-synced blend into itself).

### 6.2 BuildBlend(src, tSrc, dst, tDst, n): RESOLVED (0040f0a0)

```
blend.lastFrame = n - 1;  blend.nBones = src.nBones
for bone b:
    trk = new BoneTrack                     // bake cache invalid (ctor 0040db00)
    trk.fast, A, B, BA, At = copied from src.track[b]      // dst's base matrices and fast flag are NOT used
    s = Sample(src.track[b], tSrc)          // 0040df10 → 0040d8d0: raw linear sampling, NO bake cache
    d = Sample(dst.track[b], tDst)
    normalize s[6..8] and d[6..8] (f32 sqrt of x²+z²+y², divide)
    for c in 0..<10:
        trk.curve[c] = [ Key(frame: 0,   dt: f32(n-1), v: s[c], dv: f32(d[c] - s[c])),
                         Key(frame: n-1, dt: 0,        v: d[c], dv: 0) ]
```

- The blend is a **per-channel lerp**: translation, scale, the (normalized) direction vector and the twist angle, then direction renormalization and FromDirTwist at eval time. It is **not slerp**.
- Because `fast` is copied from src, a bone that is non-fast only in dst (scale ≠ 1 in dst) blends its scale channels without applying them. Scale snaps when dst takes over. With A = B = I, nothing else differs.
- The blend plays at rate 1.0. After `n−1` sub-steps, `frame ≥ lastFrame` chains to `target` at `nextStart`. The end pose of the blend (key 1) is **never rendered**, because the chain happens within the same sub-step.

---

## 7. Numeric precision model

The x87 runs at the Windows default control word 0x027F (53-bit precision, round-to-nearest). **VERIFY-lite:** read the FPU control word in a Frida hook at 0040f350. Expect `0x027F`.

So:
- Every x87 expression evaluates in **f64** and rounds to f32 only where the C stores into a `float`.
- Products of two f32 values are exact in f64.

Swift recipe: do every arithmetic chain in `Double` and convert with `Float(...)` exactly where this spec writes `f32(...)` or assigns into a Mat33/Mat34/Key field.

Rounding points that matter:
- Key `dv`/`dt` (§2.3).
- The curve sample result (§3.1).
- Each Mat33 element (Mul rounds every element once).
- The normalized direction components.
- `sin`/`cos` results (stored as f32 in 00402710 and 004020f0).
- The translation components in §4.1, with the double rounding on y and z as shown.

The motion clock (`frame`, speed, turn, x, y, heading) is entirely f64. Only `Float(frame)` and `Float(heading)` cross into f32.

Expected match with the oracle:
- Bit-exact for most elements.
- Tolerance for tests: |Δ| ≤ 2e-6 on rotation elements, and |Δ| ≤ 1e-3 on translation (magnitudes are up to ~500).

---

## 8. Verification (for the Oracle agent)

### 8.1 Where the data lives at runtime

| What | Address / expression |
|---|---|
| character object | `0x00458820` (CCharacterWnd, embedded in theApp) |
| motion ctl | `ctl = 0x00458820 + 0x130 = 0x00458950` |
| model | `model = *(u32*)(ctl + 0x04)` = `*(u32*)0x00458954` |
| part count / parts | `*(s32*)(model+0xa0)` (47) / `parts = *(u32*)(model+0xa4)`, `part[i] = parts + i*0xe0` |
| local Mat34 | `part[i] + 0x08` (48 B), valid right after `0040f670` returns |
| model Mat34 | `part[i] + 0x70` (48 B), valid after `0040caa0` returns (AddPart → GetModel computes it for all parts) |
| world Mat34 | `part[i] + 0x3c`. **Not** computed by rendering. Call `00401b50(ecx = part, [esp+4] = out48)` or compute `RotY(heading)·model` |
| root local | `model + 0x08` (= RotY(f32 heading), t = 0) |
| frame | `*(f64*)(ctl+0x60)`; the exact f32 passed in is `[esp+8]` at `0040f670` entry (thiscall: ecx = anim, [esp+4] = model, [esp+8] = f32 t) |
| heading | `*(f64*)(ctl+0x20)` |
| current motion / name | `m = *(u32*)(ctl+0x54)`; `name = *(char**)(m+4)`; `m == ctl+0xa0` means a blend ("Interpolation") is playing |
| anim | `m + 8`: lastFrame `+8`, nBones `+0xc`, tracks `+0x10` (stride 0xf8) |

Hook plan:
1. `0040f670` onEnter: record `t` (raw f32 bits) and the motion name.
2. `0040caa0` onLeave: dump the 47 locals (+0x08) and 47 model matrices (+0x70).

Optionally, also hook `0040f350` (ecx = anim, [esp+4] = out, [esp+8] = bone, [esp+0xc] = f32 t) to capture per-bone results, including bake-cache hits.

### 8.2 `poses/<state>/<tick>.bin` format (proposed, little-endian)

```
off  size  field
0    4     magic  'PPOS' (0x534F5050)
4    4     u32 version = 1
8    4     u32 partCount = 47
12   4     f32 t           exact argument of 0040f670 (bit copy)
16   8     f64 heading     ctl+0x20
24   4     u32 flags       bit0 = blend playing (cur == ctl+0xa0)
28   4     u32 reserved = 0
32   47×48 local[i]        raw exe order: R00..R22, tx, ty, tz (f32)
2288 47×48 model[i]        raw exe order
total 4544 bytes
```

Tests should evaluate `EvalPose(state, t)` at the recorded `t`, not at a derived tick. That way, clock-accumulation bugs and pose bugs fail separately. A separate clock test checks the `t` sequence against §5.4.

Suggested `PoseSource` semantics:
- `pose(state:tick:)` = the model matrices after `tick+1` Step calls from `SetMotion(state, 0.0)`, with no requests, chaining through `next` exactly as in §5.4.
- `frameCount(forState:)` = the TRA header `nf`.
- Expose an internal `pose(state:frame: Float)` for oracle replay.

### 8.3 Golden values from a Python reference implementation of this spec

These are spec-derived and **not yet oracle-confirmed**. Each row lists the model-space Mat34 in exe order `R00 R01 R02 R10 R11 R12 R20 R21 R22 tx ty tz`.

| state, t | part | model matrix |
|---|---|---|
| ac16, 1.5 | 0 not | `1 -0 -0 0 1 0.000174533 -0 -0.000174533 1 0 331 0` |
| ac16, 1.5 | 4 atama | `1 0 0 0 1 0.00017453 0 -0.00017453 1 0 470.552 16.9444` |
| ac16, 1.5 | 36 l-asi4 | `0.939549 0.0163997 -0.34202 -0.0173925 0.999849 0.000163997 0.341971 0.00579451 0.939692 73.9914 8.35159 -4.9191` |
| ac16, 1.5 | 45 kan (hidden) | `0.01 0 0 0 0.01 1.74533e-06 0 -1.74533e-06 0.01 0 331 0` |
| ac11, 5.2 | 4 atama | `0.999989 -0.00465669 0.000718815 0.00431197 0.965916 0.25882 -0.00189956 -0.258814 0.965925 -0.440823 455.154 -39.3986` |
| ac1, 33.6 | 0 not | `1 0 -0 0 1 0 0 0 1 0 117.747 0` |
| ac1, 33.6 | 4 atama | `1 -2.52615e-09 3.76003e-09 -2.16616e-09 0.462324 0.886711 -3.97831e-09 -0.886711 0.462324 -4.75169e-07 108.37 -150.785` |

Sanity checks:
- Y is up: the head is at ≈470 and the feet at ≈8.
- At rest, `not` sits at y = 331.
- Bake-cache entry counts: `ac16` 47, `ac11` 48, `ac1` 225.

### 8.4 Swift test checklist

1. `.bac`: header words as in §1.1. Parent table equals §1.3. The parser consumes all 63,036 bytes.
2. `.TRA`: all 30 files parse to EOF. nf / bone counts as in the table below. Channels 6..9 are stored negated.
3. FromDirTwist equals Align·RotY (random unit d) and the degenerate branch is correct for d = (0, ±1, 0).
4. EvalBoneLocal: cache hit vs. full evaluation. For t inside a flat segment, the result equals the pose at the segment start.
5. Composition: the golden values in §8.3 (until the oracle `.bin` files exist).
6. Clock: the ac11 and ac16 sequences in §5.4. A wrap resets to exactly `nextStart`.
7. Blend: mode 0 vs. mode 1 `tDst` (fmod); blend length; interp speed/turn endpoints.

| file | nf | file | nf | file | nf |
|---|---|---|---|---|---|
| ac1 | 148 | ac17 | 60 | ac9 | 20 |
| ac2 | 68 | ac18 | 40 | xac11x10 | 30 |
| ac3 | 110 | ac19 | 129 | xac16x10 | 18 |
| ac4 | 72 | ac10 | 22 | xac16x17 | 78 |
| ac4b | 149 | ac11..ac15 | 20 | xac16x18 | 25 |
| ac5 | 95 | ac16 | 20 | xac16x9 | 22 |
| ac6 | 100 | ac7 | 73 | xac17x16 | 48 |
| ac8 | 60 | | | xac17x18 | 100 |
| xac18x16 | 70 | xac18x17 | 83 | xac9x16 | 51 |

---

## 9. Open items (VERIFY)

1. **Effective tick Hz** (§5.5). Probe: log the deltas between `0040c0b0` entries on an interactive desktop.
2. **FPU control word = 0x027F** (§7). Probe: `fnstcw` from a Frida hook at 0040f350, or read the thread context.
3. **Oracle confirmation of §8.3.** Probe: dump `poses/ac16/*.bin` and `poses/ac11/*.bin` with the §8.1 hook plan. Steer the motion by sending no input; the idle state machine starts in `ac16`.
4. **Blend endpoint with differing `fast` flags** (§6.2). This is spec-derived from the code and not observed. Probe: force `RequestMotion("ac10")` from `ac11`; `ac10` has 2.0 scale keys. Dump per-tick poses through the blend.

Everything else in this document is RESOLVED or ASSET-CHECKED.
