# Animation & Skeleton Blind Cross-Check (`anim.xcheck.md`)

Independently derived from `/Users/ovi/projects/pepsiman-mac/re/exe/funcs_00.c`, `/Users/ovi/projects/pepsiman-mac/original/blue pepsi.exe` (`.rdata` tables & `.text` branch checks), and `/Users/ovi/projects/pepsiman-mac/assets/blue pepsi/` (`pepsiman.bac`, `ac1.TRA`, `ac10.TRA`, and all 30 `.TRA` files).

Every resolved claim cites its exact hex address in `blue pepsi.exe`.

---

## Executive Summary (4 Highest-Risk Details)

| # | Area | Ground-Truth Finding | Status |
|---|---|---|---|
| 1 | `.bac` tree flags (`flag0`, `flag1`) | `flag0` (`+4`) = `hasChild`, `flag1` (`+5`) = `hasSibling`. DFS pre-order recursion (`00403490`): recurse into children first if `flag0 != 0`, then loop for next sibling (same parent) if `flag1 != 0`, else return. **Subtlety:** `part[0]` (`not`) has `parent = &CModel` (NOT `NULL`), where `CModel` is the root `CNode` carrying `RotY(heading)`. Verified 47 valid anatomical nodes and 0 leftover bytes on `pepsiman.bac`. | `RESOLVED (004033d0, 00403490)` |
| 2 | `.TRA` channel layout | Single-key and multi-key channels share the **exact same** binary encoding: `s16 nKeys` followed by `nKeys × (s16 frame, f32 value)` (6 B/key). Channel order `0..9` is strictly ascending (`tx, ty, tz, sx, sy, sz, ax, ay, az, angle`) per `.rdata` tables `DAT_00448fd8` / `DAT_00448fb0`. Channels `6..9` are **negated** on load (`0040e680`). Verified 0 leftover bytes on `ac1.TRA`, `ac10.TRA`, and all 30 `.TRA` files. | `RESOLVED (0040e2e0, 0040e680, 0040f350)` |
| 3 | Rotation parameterization, order & sign | **CRITICAL:** Per-bone animated rotation (`00402710`) is **NOT Euler and NOT Rodrigues axis-angle** — it is **Swing-Twist from `+Y`**: `R_sw(u, a) = Swing((0,1,0) -> u) * Ry(a)` where `u = normalize(lerp(-ch6..8))` and `a = lerp(-ch9)`. Base-angle helper `004025d0(p2, p3, p4)` is `Ry(-p4) * Rx(-p2) * Ry(p4 - p3) = SwingTwistY((sin(p4)sin(p2), cos(p2), -cos(p4)sin(p2)), -p3)` (unused in shipped assets: all 6 base angles are `0.0` across all 30 `.TRA` files). Root heading `004020f0` is standard right-handed `Ry(a)`. | `RESOLVED (004020f0, 004025d0, 00402710, 0040f350)` |
| 4 | Parent × Local composition | **Row-major** `Mat33` (`m[r*3+c]`) + `Vec3 t` (`Mat34`, 48 B) acting on **column vectors** (`p' = R*p + t`). World composition (`00401bd0`) is `R_world = R_parent * R_local`, `t_world = R_parent * t_local + t_parent` (i.e. `M_world = M_parent * M_local`). `ComputeModel` (`00401e10`) uses the same formula but stops at `part[0]`, excluding `CModel`'s root heading. | `RESOLVED (00401bd0, 00401e10, 00403980, 00404aa0)` |

---

## 1. `.bac` Hierarchy & Tree Flags (`004033d0`, `00403490`)

### 1.1 File Header (`004033d0`)
`CModel::ParseBac` (`004033d0`) reads a 28-byte (`0x1c`) header via `ReadBytes` (`004038a0`):

| Offset | Type | Value in `pepsiman.bac` | Usage in `004033d0` | Status |
|---|---|---|---|---|
| `+0x00` | `u32` | `0x1234567a` | Magic check (fails with return `1` if mismatch) | `RESOLVED (004033d0)` |
| `+0x04` | `u32` | `0` | Unused by parser | `RESOLVED (004033d0)` |
| `+0x08` | `u32` | `0` | Unused by parser | `RESOLVED (004033d0)` |
| `+0x0c` | `u32` | `0` | Unused by parser | `RESOLVED (004033d0)` |
| `+0x10` | `u32` | `47` (`0x2f`) | `partCount` (`local_c`), passed to `CModel::AllocParts` (`00403230`) | `RESOLVED (004033d0)` |
| `+0x14` | `u32` | `28` (`0x1c`) | Hierarchy section file offset (unused by parser; sequential read) | `RESOLVED (004033d0)` |
| `+0x18` | `u32` | `630` (`0x276`) | Mesh section file offset (unused by parser; sequential read) | `RESOLVED (004033d0)` |

### 1.2 Hierarchy Record & Algorithm (`00403490`)
Immediately at offset `0x1c`, `CModel::ParseHierarchy(this, &nextIdx, parentIdx=0, &cursor)` (`00403490`) parses variable-length records in DFS pre-order. Each record is:

| Offset | Type | Field | Meaning |
|---|---|---|---|
| `+0x00` | `u32` | `headerWord` (`local_108`) | Byte offset of this part's mesh relative to mesh section start (`0x276`); ignored by `00403490` |
| `+0x04` | `u8` | `flag0` (`local_104`) | `hasChild` (`0` or `1`); stored to `CModel+0xa8[i]` |
| `+0x05` | `u8` | `flag1` (`local_103`) | `hasSibling` (`0` or `1`); stored to `CModel+0xac[i]` |
| `+0x06` | `char[]` | `name` | NUL-terminated ASCII string (`strlen + 1` bytes consumed) |

**Exact parent-linking rule (`00403490`):**
- If `i == 0`, `parts[0].node.SetParent(this)` — **its parent is `&CModel`** (the model's embedded root `CNode` at `this+0x00`), NOT `NULL`.
- If `i > 0`, `parts[i].node.SetParent(&parts[parentIdx])`.
- Recurse first on `flag0 != 0` with `parentIdx = i`; then loop for next sibling (keeping the **same** `parentIdx`) while `flag1 != 0`; return when `flag1 == 0`.

**Implementation-ready pseudocode (exact iterative stack equivalent of `00403490`):**
```swift
// Exact iterative equivalent of CModel::ParseHierarchy (00403490).
// parentIndex == nil represents &CModel (the model's root CNode).
var pendingSiblingParents: [Int?] = []
var currentParent: Int? = nil

for i in 0..<partCount {
    let headerWord = readU32(&cur)   // mesh offset relative to 0x276 (unused at runtime)
    let flag0      = readU8(&cur)    // hasChild
    let flag1      = readU8(&cur)    // hasSibling
    let name       = readCString(&cur)

    let parentIndex: Int? = (i == 0) ? nil : currentParent
    // record part[i] with (name, flag0, flag1, parentIndex, headerWord)

    if flag0 != 0 {
        if flag1 != 0 {
            pendingSiblingParents.append(currentParent)
        }
        currentParent = i
    } else if flag1 != 0 {
        // Next node is a sibling: keep currentParent unchanged
    } else if let resumedParent = pendingSiblingParents.popLast() {
        currentParent = resumedParent
    } else {
        break // Tree complete
    }
}
```
*(Edge-case note: if `i == 0` ever had `flag1 != 0`, `00403490` starts with `param_2 = 0` so a root sibling would get `parent = &parts[0]`. In `pepsiman.bac`, `part[0]` has `flag0 = 1, flag1 = 0`, so this cannot occur.)*

### 1.3 Mesh Section Verification (`00403580`)
After `ParseHierarchy` returns (cursor at `0x276` on `pepsiman.bac`), `004033d0` calls `ParsePartMesh(i)` (`00403580`) for `i = 0..<partCount`:
- 32-byte (`0x20`) header: `+0x00 u32 magic (0x1234567a)`, `+0x14 u32 nVerts`, `+0x1c u32 nPolys`.
- `nVerts × 12 B`: `(f32 x, f32 y, f32 z)`.
- `nPolys × (4 + 6*nv) B`: `s16 nv`, `u16 rawFlags` (decoded via bitwise NOT: `flags = ~rawFlags`, bit 0 = double-sided, bit 1 = color-key transparent per `00404b70`), then `nv × (s16 vidx, s16 u, s16 v)`. For quads (`nv == 4`), corners 2 and 3 are swapped (`[0, 1, 2, 3] -> [0, 1, 3, 2]`) at `00403580`.

### 1.4 Verification on `assets/blue pepsi/pepsiman.bac`
- File size: **63,036 bytes**; cursor after parsing 47 hierarchy nodes + 47 part meshes: **63,036 bytes (0 leftover bytes)**.
- Total geometry: **47 parts**, **1,500 vertices**, **1,640 polygons**.
- Recursive `00403490` and iterative stack pseudocode produce bit-identical parent arrays across all 47 nodes:

| Idx | Name | Parent | `f0` (child) | `f1` (sib) | Depth | Verts | Polys | Anatomy / Prop |
|---:|---|---:|---:|---:|---:|---:|---:|---|
| 0 | `not` | `-1` (`CModel`) | 1 | 0 | 0 | 8 | 4 | Root dummy |
| 1 | `hara` | 0 | 1 | 1 | 1 | 42 | 48 | Belly / waist |
| 2 | `mune` | 1 | 1 | 1 | 2 | 58 | 74 | Chest |
| 3 | `kubi` | 2 | 1 | 1 | 3 | 44 | 51 | Neck |
| 4 | `atama` | 3 | 0 | 0 | 4 | 97 | 102 | Head |
| 5 | `l-ude1` | 2 | 1 | 1 | 3 | 69 | 73 | Left upper arm |
| 6 | `l-ude2` | 5 | 1 | 0 | 4 | 61 | 65 | Left forearm |
| 7 | `l-ude3` | 6 | 1 | 0 | 5 | 29 | 33 | Left hand |
| 8..17 | `l-ub-11`..`l-ub-52` | `7→8`, `7→10`, `7→12`, `7→14`, `7→16` | 1/0 | 1/0 | 6–7 | 10–13 | 9–13 | 5 left fingers (2 phalanges each) |
| 18 | `cook` | 7 | 0 | 0 | 6 | 34 | 40 | Left-hand prop (can/cup) |
| 19 | `r-ude1` | 2 | 1 | 0 | 3 | 69 | 73 | Right upper arm |
| 20 | `r-ude2` | 19 | 1 | 0 | 4 | 61 | 65 | Right forearm |
| 21 | `r-ude3` | 20 | 1 | 0 | 5 | 29 | 33 | Right hand |
| 22..31 | `r-ub11`..`r-ub-52` | `21→22`, `21→24`, `21→26`, `21→28`, `21→30` | 1/0 | 1/0 | 6–7 | 10–13 | 9–13 | 5 right fingers (2 phalanges each) |
| 32 | `hip` | 1 | 1 | 0 | 2 | 37 | 41 | Pelvis / hips |
| 33 | `l-asi1` | 32 | 1 | 1 | 3 | 61 | 65 | Left thigh |
| 34 | `l-asi2` | 33 | 1 | 1 | 4 | 42 | 48 | Left shin |
| 35 | `l-asi3` | 34 | 1 | 0 | 5 | 40 | 49 | Left foot |
| 36 | `l-asi4` | 35 | 0 | 1 | 6 | 21 | 24 | Left toe |
| 37 | `skb` | 35 | 0 | 0 | 6 | 103 | 85 | Skateboard (attached to left foot) |
| 38 | `l-hiz` | 33 | 0 | 0 | 4 | 24 | 26 | Left knee cap |
| 39 | `r-asi1` | 32 | 1 | 0 | 3 | 61 | 65 | Right thigh |
| 40 | `r-asi2` | 39 | 1 | 1 | 4 | 42 | 48 | Right shin |
| 41 | `r-asi3` | 40 | 1 | 0 | 5 | 40 | 49 | Right foot |
| 42 | `r-asi4` | 41 | 0 | 0 | 6 | 21 | 24 | Right toe |
| 43 | `r-hiz` | 39 | 0 | 0 | 4 | 24 | 26 | Right knee cap |
| 44 | `jidoo` | 0 | 0 | 1 | 1 | 61 | 67 | Vending machine prop |
| 45 | `kan` | 0 | 1 | 0 | 1 | 62 | 72 | Pepsi can prop |
| 46 | `kan-2` | 45 | 0 | 0 | 2 | 38 | 48 | Pepsi can lid / pull-tab |

---

## 2. `.TRA` Multi-Key Channel Layout (`0040e2e0`, `0040e680`, `0040f350`)

### 2.1 Exact Binary Layout (`0040e2e0`)
All integers and IEEE-754 floats are little-endian (`ReadU32` `0040f6c0`, `ReadS16` `0040f6d0`, `ReadF32` `0040f6e0`). No padding exists anywhere in the file.

```text
TRAFile:
  u32   magic          // must equal 0x1234567a
  s16   frameCount     // CAnim.lastFrame = frameCount - 1
  s16   boneCount      // 47 in all shipped files
  Bone  bones[boneCount]

Bone:
  f32      baseAngles[6]    // [a0, a1, a2, b0, b1, b2] -> R0 = FromAngles(a0..2), R1 = FromAngles(b0..2)
  Channel  channels[10]     // strictly ordered 0..9 (verified from .rdata tables)

Channel:                    // IDENTICAL layout for single-key (nKeys == 1) and multi-key (nKeys > 1)!
  s16      nKeys            // number of keyframes in this channel
  Key      keys[nKeys]

Key (6 bytes):
  s16      frame            // integer keyframe index (sign-extended to int32)
  f32      value            // float channel value
```

**Single-key vs Multi-key:** `0040e2e0` has **no special/compact encoding** for single-key channels.
- Single-key (`nKeys == 1`): `2 + 6 = 8` bytes (`s16(1), s16(frame0), f32(val0)`).
- Multi-key (`nKeys == K`): `2 + 6*K` bytes (`s16(K), (s16(f_0), f32(v_0)), ..., (s16(f_{K-1}), f32(v_{K-1}))`).

### 2.2 Channel Index Table & Load-Time Sign Negation (`0040e680`, `.rdata`)
Verified directly from `original/blue pepsi.exe` `.rdata`:
- `DAT_00448fd8` (10× `u32`, `RawBone` source offsets, stride `0x0c`): `[0x18, 0x24, 0x30, 0x3c, 0x48, 0x54, 0x60, 0x6c, 0x78, 0x84]`
- `DAT_00448fb0` (10× `u32`, `BoneTrack` dest offsets, stride `0x08`): `[0xa8, 0xb0, 0xb8, 0xc0, 0xc8, 0xd0, 0xd8, 0xe0, 0xe8, 0xf0]`

Both tables are strictly ascending (no permutation). `CAnim::BuildTracks` (`0040e680`) converts each channel into a `KeyCurve` (`nKeys` × 16-byte segments `{ int32 frame, float len, float value, float delta }`):

| Ch | `BoneTrack` Off | Role | Load-Time Sign (`0040e680`) | Notes |
|---:|---:|---|---|---|
| 0 | `+0xa8` | `tx` | `+v` (unchanged) | Local translation X |
| 1 | `+0xb0` | `ty` | `+v` (unchanged) | Local translation Y |
| 2 | `+0xb8` | `tz` | `+v` (unchanged) | Local translation Z |
| 3 | `+0xc0` | `sx` | `+v` (unchanged) | Local scale X; any key `!= 1.0` clears `isSimple` |
| 4 | `+0xc8` | `sy` | `+v` (unchanged) | Local scale Y; any key `!= 1.0` clears `isSimple` |
| 5 | `+0xd0` | `sz` | `+v` (unchanged) | Local scale Z; any key `!= 1.0` clears `isSimple` |
| 6 | `+0xd8` | `ax` | **`-v` (NEGATED)** | Swing direction X (unnormalized in file; norm `1..100`) |
| 7 | `+0xe0` | `ay` | **`-v` (NEGATED)** | Swing direction Y (raw values typically `-100..0` -> negated to `0..+100`) |
| 8 | `+0xe8` | `az` | **`-v` (NEGATED)** | Swing direction Z |
| 9 | `+0xf0` | `angle` | **`-v` (NEGATED)** | Twist angle around local `+Y` in radians |

**CRITICAL:** Negation happens to `value` AND `delta` (`val[k] = -raw[k]`, `delta[k] = (-raw[k+1]) - (-raw[k]) = -(raw[k+1] - raw[k])`), and for channels `6..8` normalization happens **AFTER** linear interpolation (`0040f350`), NOT before! Because raw direction vector lengths vary across keys (e.g. `1.0` to `100.0` in `ac1.TRA` bone 0), normalizing keys at load time would alter in-between poses. (By contrast, `BuildBlend` `0040f0a0` explicitly normalizes the start and end direction vectors before creating a 2-key transition blend.)

### 2.3 Curve Evaluation & `BakeStatic` (`0040d8d0`, `0040ed50`, `0040f350`)
`KeyCurve::Eval(t)` (`0040d8d0`, inlined into `0040f350`):
```swift
func evalCurve(_ keys: [KeySeg], t rawT: Float) -> Float {
    // x86 check at 0040d8d3 / 0040f371: cmp dword ptr [t], 0x80000000; jbe non_neg
    // Clamps strictly negative t (< 0.0) to 0.0; truncates toward zero via __ftol.
    let t: Float = rawT < 0.0 ? 0.0 : rawT
    let iFrame: Int = rawT < 0.0 ? 0 : Int(t) // truncation toward zero

    let n = keys.count
    var k = 1
    while k < n {
        if iFrame < keys[k].frame { break }
        k += 1
    }
    if k < n {
        let seg = keys[k - 1]
        // seg.len = Float(keys[k].frame - keys[k - 1].frame)
        // seg.delta = keys[k].value - keys[k - 1].value
        return ((t - Float(seg.frame)) / seg.len) * seg.delta + seg.value
    } else {
        // Covers n == 1 (single-key) and iFrame >= keys[n - 1].frame (clamp to last key)
        return keys[k - 1].value
    }
}
```

**`BakeStatic` cache (`0040ed50`) — subtle `0.01` snapping:**
After `BuildTracks`, `0040e680` calls `BakeStatic(bone)` (`0040ed50`):
1. Forms the sorted, deduplicated union `U[0..<M]` of all keyframe numbers across all 10 channels of the bone.
2. For each interval `[U[m], U[m+1])` (last interval `[U[M-1], INT32_MAX)`), checks every channel's active segment at `f = U[m]`: if ANY channel has `k < nKeys && abs(keys[k-1].value - keys[k].value) > 0.01`, the interval is dynamic; otherwise ALL 10 channels have `|dv| <= 0.01`, so `BakeStatic` pre-evaluates `EvalBoneLocal(bone, Float(U[m]))` and caches that constant `Mat34` for any `t` with `U[m] <= Int(t) < U[m+1]`.
3. **Empirical impact across all 30 `.TRA` files:** `max(|dv|)` on baked-static segments is `0.009994` (0 snapped non-zero segments on `ac10.TRA`; 48 near-zero-diff segments on `ac1.TRA`; up to `~0.01` snap on other clips). Implementing `BakeStatic` identically ensures exact match against the Frida pose oracle.

### 2.4 Empirical Verification on Real `.TRA` Files
Read-only Python parse of `assets/blue pepsi/*.TRA` using the exact `0040e2e0` byte layout:

| File | Size (B) | Frames (`lastFrame`) | Bones | Leftover (B) | 0-key ch | 1-key ch | >1-key ch | Max keys/ch | Non-zero base angles | Non-unit scale keys |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| `ac1.TRA` | 21,642 | 148 (`147`) | 47 | **0** | 0 | 399 | 71 | 58 | 0 | 12 (hidden props `0.01`) |
| `ac10.TRA` | 7,248 | 22 (`21`) | 47 | **0** | 0 | 412 | 58 | 9 | 0 | 12 (hidden props `0.01`) |
| **All 30 `.TRA` files** | 4,902–21,642 | 18–149 | 47 (all 30) | **0 (all 30)** | **0 (all 30)** | 322–469 | 1–148 | 2–58 | **0 (all 30)** | 9–30 (prop hide/show) |

Additional invariants verified across all 30 `.TRA` files:
- Every channel has `nKeys >= 1`, `keys[0].frame == 0`, and strictly increasing frame numbers.
- Minimum interpolated direction vector norm across all frames of all 30 clips is `0.019027` (never zero).
- Exact `x == 0 && z == 0` singularity in `00402710` is hit **27,524 times** with `u = (0, +1, 0)` and **9 times** with `u = (0, -1, 0)`!

---

## 3. Rotation Parameterization, Order & Sign (`004020f0`, `004025d0`, `00402710`, `0040f350`, `0040f670`)

All matrices below are **row-major 3×3** (`m[0..8]`, row `r` col `c` at `m[r*3 + c]`) acting on **column vectors** (`v' = M * v`), right-handed (`det(M) = +1`).

### 3.1 Per-Bone Animated Rotation: `SwingTwistY(u, a)` (`00402710`)
**WARNING:** `MAP.md` labels `00402710` `FromAxisAngleYUp`, which is misleading — it is **NOT Rodrigues axis-angle**!
Given unit vector `u = (x, y, z)` and angle `a` (radians), let `s = sin(a)`, `c = cos(a)`:

- **Geometric identity (verified to `0.0` error):**
  $$M_{\text{00402710}}(u, a) = \operatorname{Swing}(\hat{y} \to u) \cdot R_y(a)$$
  Column 1 of $M$ is literally $u = (x, y, z)^T$ (it maps local $+Y$ to $u$), with local twist $R_y(a)$ applied first around $+Y$.

- **Special case (`x*x == 0 && z*z == 0`, verified from x86 `cmp dword [x*x], 0; jg` at `0040274c`):**
  $$M = \begin{bmatrix} c & 0 & s \\ 0 & y & 0 \\ -y\,s & 0 & y\,c \end{bmatrix}$$
  - For $u = (0, +1, 0)$: equals $R_y(a)$ ($\det = +1$).
  - For $u = (0, -1, 0)$: equals $R_x(\pi) \cdot R_y(a) = \operatorname{diag}(1, -1, -1) \cdot R_y(a)$ ($\det = +1$). Hit 9× in shipped `.TRA`s.

- **General case (`x*x > 0 || z*z > 0`):**
  Let:
  $$k = \frac{1 - y}{x^2 + z^2}, \qquad p = x z k, \qquad q_z = z^2 k + y, \qquad q_x = x^2 k + y$$
  Then:
  $$M = \begin{bmatrix} q_z c + s p & x & s q_z - p c \\ s z - x c & y & -(z c + s x) \\ -(s q_x + p c) & z & q_x c - s p \end{bmatrix}$$

  *(Note: when `‖u‖ = 1`, `k = 1 / (1 + y)`, `Swing(ŷ → u)` is the symmetric-ish shortest-arc matrix with `(0,0)=q_z, (0,1)=x, (0,2)=-p, (1,0)=-x, (1,1)=y, (1,2)=-z, (2,0)=-p, (2,1)=z, (2,2)=q_x`, and post-multiplying by `Ry(a)` gives the exact 9 entries above.)*

### 3.2 Base-Angle Rotation: `FromAngles(p2, p3, p4)` (`004025d0`)
Called twice per bone in `BuildTracks` (`0040e680`) for `R0 = FromAngles(base[0..2])` and `R1 = FromAngles(base[3..5])`.
Let `s2 = sin(p2), c2 = cos(p2)`, `s3 = sin(p3), c3 = cos(p3)`, `s4 = sin(p4), c4 = cos(p4)`:

- **Exact Euler decomposition (verified to `1.11e-16`):**
  $$M_{\text{004025d0}}(p_2, p_3, p_4) = R_y(-p_4) \cdot R_x(-p_2) \cdot R_y(p_4 - p_3) = M_{\text{00402710}}\!\big((\sin p_4 \sin p_2,\; \cos p_2,\; -\cos p_4 \sin p_2),\; -p_3\big)$$
  where standard right-handed elementary rotations are:
  $$R_x(\theta) = \begin{bmatrix} 1 & 0 & 0 \\ 0 & \cos\theta & -\sin\theta \\ 0 & \sin\theta & \cos\theta \end{bmatrix}, \qquad R_y(\theta) = \begin{bmatrix} \cos\theta & 0 & \sin\theta \\ 0 & 1 & 0 \\ -\sin\theta & 0 & \cos\theta \end{bmatrix}$$

- **Direct entries from `004025d0`:**
  ```swift
  let s2 = sin(p2), c2 = cos(p2)
  let s3 = sin(p3), c3 = cos(p3)
  let s4 = sin(p4), c4 = cos(p4)
  let f2  = c4 * c4 + s4 * s4 * c2
  let f3  = (1.0 - c2) * s4 * c4
  let m01 = s4 * s2
  let m00 = f3 * s3 + f2 * c3
  let m02 = f3 * c3 - f2 * s3
  let m10 = s2 * c4 * s3 - m01 * c3
  let m11 = c2
  let m12 = s2 * c4 * c3 + m01 * s3
  // Row 2 = Row 0 × Row 1 (right-handed cross product)
  let m20 = m12 * m01 - m11 * m02
  let m21 = m02 * m10 - m12 * m00
  let m22 = m11 * m00 - m01 * m10
  ```
  *(In all 30 shipped `.TRA` files, `base[0..5] == 0`, so `R0 = R1 = I`.)*

### 3.3 Root Heading Rotation (`004020f0`) & Camera Roll Rodrigues (`00402160`)
- **`Mat33::RotY(a)` (`004020f0`)**, used by `CMotionCtl::ApplyPose` (`00409e30`) to set `CModel`'s root local transform `(RotY(heading), (0, 0, 0))` (where `DAT_00458618..20` is constant `(0, 0, 0)` initialized by `00401f70`):
  $$R_y(a) = \begin{bmatrix} \cos a & 0 & \sin a \\ 0 & 1 & 0 \\ -\sin a & 0 & \cos a \end{bmatrix}$$
- **`Mat33::AxisAngle(axis, a)` (`00402160`)**, used only for camera roll in `Mat34::LookAt` (`00402270`), NOT for bone animation: standard right-handed Rodrigues formula $I\cos a + (1-\cos a)\,\mathbf{k}\mathbf{k}^T + [\mathbf{k}]_\times \sin a$.

### 3.4 Full Per-Bone Local Matrix Evaluation (`0040f350`) & Model Application (`0040f670`)
`CAnim::EvalBoneLocal(bone, t)` (`0040f350`):
1. Clamp `t < 0 -> 0`; `iFrame = Int(t)`.
2. If `BakeCache.valid != 0` and some cached interval `m` satisfies `start[m] <= iFrame < end[m]`, return cached `Mat34[m]`.
3. Sample all 10 channels `v[0..9]` via `evalCurve` (where `v[6..9]` already hold negated values from `0040e680`).
4. Normalize direction vector AFTER interpolation:
   `u = (v[6], v[7], v[8]) / sqrt(v[6]^2 + v[7]^2 + v[8]^2)`.
5. Compute `R_sw = SwingTwistY(u, v[9])` (`00402710`).
6. Branch on `isSimple` (`BoneTrack+0x00`, true iff `R0 == I && R1 == I && all scale keys == 1.0`):
   - **Fast path (`isSimple == true`):**
     - `R_local = R_sw`
     - `t_local = (v[0], v[1], v[2])`
   - **General path (`isSimple == false`, triggered by hidden/scaled props with `scale = 0.01` or non-zero base angles):**
     - `R_tmp = (R1 * R0) * R_sw * R0^T` (using precomputed `R1*R0` at `+0x60` and `R0^T` at `+0x84`)
     - `R_local = ScaleCols(R_tmp, (v[3], v[4], v[5])) = R_tmp * diag(sx, sy, sz)` (`00402000`: scales **columns** `c = 0, 1, 2` by `sx, sy, sz`, i.e., local scale applied before rotation)
     - `t_local = R1 * (v[0], v[1], v[2])^T` (`Dot(R1.row[r], (tx, ty, tz))` for `r = 0, 1, 2`)
7. `CAnim::ApplyToModel(model, t)` (`0040f670`) loops `i = 0..<boneCount` and calls `model.parts[i].node.SetLocal(EvalBoneLocal(i, t))` (`00401af0`).

---

## 4. Parent × Local Matrix Composition (`00401bd0`, `00401e10`, `00403980`, `00404aa0`)

### 4.1 Storage & Vector Convention (Proven Across 4 Independent Call Sites)
- **`Mat33` (36 B):** 3 rows × 3 floats in **row-major** memory order: `row r, col c` is at `m[r*3 + c]`.
- **`Mat34` (48 B):** `Mat33 R` (`+0x00..+0x23`) followed by `Vec3 t` (`+0x24..+0x2f`). Maps directly to `Contracts.PartTransform`: `m_rc = R[r*3 + c]`, `m_r3 = t[r]`.
- **Vector convention: COLUMN VECTORS (`v' = R * v + t`).**
  1. `Mat33::MulVec` (`00404aa0`): `out[r] = dot(R.row[r], v)` → `out = R * v`.
  2. `Mat33::Mul(A, B)` (`00403980`): `out[r][c] = sum_k A[r][k] * B[k][c]` → standard `A * B`.
  3. `ProjectVerts` (`004073f0`): `z = R[2][0]*vx + R[2][1]*vy + R[2][2]*vz + tz` → `dot(row2, v) + tz`.
  4. `CNode::ComputeWorld` (`00401bd0`): see below.

### 4.2 Exact Composition Formula (`00401bd0` & `00401e10`)
In `CNode::ComputeWorld` (`00401bd0`):
- Base case (`node.parent == nil`, i.e. `CModel` root): returns `node.local`.
- Recursive case (`P = ComputeWorld(node.parent)`, `L = node.local`):
  ```text
  R_world = R_parent * R_local                 // Mat33::Mul(P.R, L.R) at 00403980
  t_world = R_parent * t_local + t_parent      // row dots via Vec3::Dot (00401d30) + P.t
  ```
  In 4×4 homogeneous column-vector notation:
  $$\begin{bmatrix} R_{\text{world}} & t_{\text{world}} \\ 0 & 1 \end{bmatrix} = \begin{bmatrix} R_{\text{parent}} & t_{\text{parent}} \\ 0 & 1 \end{bmatrix} \begin{bmatrix} R_{\text{local}} & t_{\text{local}} \\ 0 & 1 \end{bmatrix}, \qquad v_{\text{world}} = M_{\text{world}} \, v_{\text{local}} = M_{\text{parent}}(M_{\text{local}}\,v_{\text{local}})$$

**`ComputeWorld` (`00401bd0`) vs `ComputeModel` (`00401e10`) — critical for renderer handoff:**
- `ComputeWorld` (`00401bd0`): stops when `node.parent == nil` (`CModel`), so `part[i].world` **includes** `CModel.local = (RotY(heading), 0)`.
- `ComputeModel` (`00401e10`): stops when `node.parent.parent == nil` (`part[0]`), so `part[i].model` **excludes** `CModel.local`.
- In `CPolyBuffer::TransformModel` (`00404870`) + `AddPart` (`00404b70`):
  - `invCam = (R_cam^T, -R_cam^T * t_cam)`
  - `modelView = invCam * CModel.GetWorld()`
  - `partView[i] = modelView * part[i].GetModel()` (`== invCam * part[i].GetWorld()`).

### 4.3 Swift Implementation & `simd` Pitfall
Because `PartTransform` is row-major and `simd_float4x4` is column-major (both use **column-vector** multiplication):
- **Multiplication order is identical (`parent * local`)** — do NOT reverse operands!
- If converting a row-major `PartTransform` into `simd_float4x4`, construct **by columns** (not rows):
  ```swift
  // Compose two row-major PartTransforms: out = parent * local (exact 00401bd0)
  func compose(_ p: PartTransform, _ l: PartTransform) -> PartTransform {
      PartTransform(
          m00: p.m00*l.m00 + p.m01*l.m10 + p.m02*l.m20,
          m01: p.m00*l.m01 + p.m01*l.m11 + p.m02*l.m21,
          m02: p.m00*l.m02 + p.m01*l.m12 + p.m02*l.m22,
          m03: p.m00*l.m03 + p.m01*l.m13 + p.m02*l.m23 + p.m03,

          m10: p.m10*l.m00 + p.m11*l.m10 + p.m12*l.m20,
          m11: p.m10*l.m01 + p.m11*l.m11 + p.m12*l.m21,
          m12: p.m10*l.m02 + p.m11*l.m12 + p.m12*l.m22,
          m13: p.m10*l.m03 + p.m11*l.m13 + p.m12*l.m23 + p.m13,

          m20: p.m20*l.m00 + p.m21*l.m10 + p.m22*l.m20,
          m21: p.m20*l.m01 + p.m21*l.m11 + p.m22*l.m21,
          m22: p.m20*l.m02 + p.m21*l.m12 + p.m22*l.m22,
          m23: p.m20*l.m03 + p.m21*l.m13 + p.m22*l.m23 + p.m23
      )
  }
  ```

---

## 5. End-to-End Numerical Reference Checkpoints (Identity Root, `t = 0.0`)

Computed from `pepsiman.bac` + `.TRA` using the exact formulas above (model space, i.e. `CModel = Identity` / `ComputeModel` output). Useful as a sanity test for Wave 3 Swift unit tests:

| Part | `ac16.TRA` (Stand, `t=0`) `(tx, ty, tz)` | `ac10.TRA` (Run, `t=0`) `(tx, ty, tz)` | `ac1.TRA` (Pushup, `t=0`) `(tx, ty, tz)` |
|---|---|---|---|
| `[0] not` | `(0.00, 331.00, 0.00)` | `(0.00, 331.00, 0.00)` | `(0.00, 147.00, 0.00)` |
| `[1] hara` | `(0.00, 325.67, 0.00)` | `(0.00, 326.90, -159.00)` | `(0.00, 147.00, 0.00)` |
| `[2] mune` | `(0.00, 377.86, 11.58)` | `(-0.61, 379.90, -152.04)` | `(0.00, 163.10, -50.98)` |
| `[4] atama` | `(0.00, 470.39, 16.94)` | `(-3.54, 466.93, -120.00)` | `(0.00, 171.35, -143.39)` |
| `[5] l-ude1` | `(45.00, 421.04, 22.88)` | `(37.90, 414.80, -115.75)` | `(45.00, 174.40, -94.16)` |
| `[7] l-ude3` | `(49.31, 326.18, 36.71)` | `(37.71, 270.75, -107.08)` | `(60.39, 9.53, -79.73)` |
| `[19] r-ude1` | `(-45.00, 421.04, 22.88)` | `(-46.80, 422.76, -145.13)` | `(-45.00, 174.40, -94.16)` |
| `[21] r-ude3` | `(-49.31, 326.18, 36.71)` | `(-25.13, 449.67, -247.42)` | `(-60.39, 9.53, -79.73)` |
| `[35] l-asi3` | `(61.65, 37.93, 29.79)` | `(12.40, 166.32, -188.32)` | `(22.70, 44.50, 274.50)` |
| `[41] r-asi3` | `(-61.65, 37.93, 29.79)` | `(-14.62, 57.11, -48.58)` | `(-22.70, 44.50, 274.50)` |

All three poses are anatomically consistent (`+Y` up, symmetric left/right X, feet near ground `y ≈ 38` in standing, hands near ground `y ≈ 9.5` and body horizontal along `-Z` in pushups, mid-stride arm/leg opposition in running).

---

## 6. Open `VERIFY` Items

None for the 4 targeted mathematical mechanisms — all 4 are **100% RESOLVED** directly from the disassembly and verified against all real `.bac`/`.TRA` assets with 0 leftover bytes and exact anatomical poses.
