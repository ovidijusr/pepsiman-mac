# PepsiBehavior: implementation spec (W2 RE-Behavior)

Scope: the tick driver, the `.tbd`/`.mot` grammar as Behavior consumes it, the motion state machine as Behavior drives it, the behaviour selector and its 4 behaviours, the sensors, input, sound triggers, persistence, tray and floating menu, and the screensaver hook DLL. Wave 3 Swift should be implementable from this file plus `specs/anim.md` §5–6 (motion clock and blending, owned by Anim) and `specs/render.md` (anchor and sprite).

Sources: `re/exe/funcs_00.c` (fresh export, all app functions defined), and the raw x86 of `original/blue pepsi.exe` (disassembled with `objdump`) wherever `__ftol` or x87 hid a constant. Every constant below was read from the binary.

Status tags:
- `RESOLVED (addr)`: read from the code.
- `VERIFY`: a real ambiguity, with a concrete probe.
- `ASSET-CHECKED`: confirmed against `assets/`.

> **Naming corrections vs `re/MAP.md`.** Use the names in this file.
> - The sensor named `"key"` is class `00448300` (3 ints). The sensor named `"window"` is class `00448840` (EnumWindows, 0x208 B). MAP had the two swapped.
> - `00404460` is **`CTBView::OnChar`**, the WM_CHAR handler in the view's message map at `00448578`. It is not CKeyWnd.
> - `CNamedParam` (`00404190`) is the `.mot` **TransitionEntry**.
> - `0040fef0` is **`CPepsiApp::OnIdle`**, at vtable slot `0x68` of `00449278`. This is the tick driver.

---

## 0. Conventions

- **Tick:** one call of `CCharacterWnd::Tick` (`0040c0b0`). All simulation counts in ticks or sub-steps, never in elapsed ms. The only exceptions are the Rest timer (§6.4) and the tick pacing (§1), which use wall-clock ms.
- **Sub-step:** `Step` runs 3 sub-steps per tick. `DAT_00455180 = 3`, set by `0040b8e0 → 0040c0a0 → 00403bb0`.
- **s = ScreenScale:** the global double `DAT_00455178`. It is one of {2.5, 2.2, 2.0, 1.8, 1.4}, default 2.5 (§10.1).
- **Coordinates:** desktop-client pixels, origin at the desktop top-left, y down. `ctl.x/ctl.y` are doubles. `heading` is in radians: heading = π/2 means facing/moving +x (right); heading = 0 means moving up the screen (−y); heading = π means moving down the screen.
- **`trunc`:** `__ftol` (`004126fc`) truncates toward zero.
- **RNG:** MSVC `rand` (`00412c40`): `state = state·214013 + 2531011` (u32 wrap); `return (state >> 16) & 0x7fff`. Seeded once with `srand(time(NULL))` in InitInstance (`0040f9a0`: `00413950` = `time`, `00412c30` = `srand`). RAND_MAX = 32767, and `3.051850947599719e-05` = 1/32767. **Every rand() call site is listed in §6/§7, and their order matters for a deterministic replay.** Swift: one injectable `MSVCRand` shared by all of them.
- **Clock:** `timeGetTime()` ms, u32. `ElapsedMs(since)` (`004102c0`) = `now − since`, minus 1 more if `now < since` (wrap quirk).

---

## 1. Tick driver and timing: RESOLVED (`0040fef0`, `0040c0b0`, `004102c0`, `0040f700`)

The app has no timer and no thread. MFC's `CWinThread::Run` calls `OnIdle(lCount)` repeatedly while the message queue is empty. `lCount` resets to 0 after each message.

```
CPepsiApp::OnIdle(lCount):                         // 0040fef0
    if CWinApp::OnIdle(lCount) { return TRUE }     // 0042e824: TRUE only for lCount == 0 → no tick that call
    elapsed = ElapsedMs(app.lastIdle)              // app+0xe80, initialised to timeGetTime() in the ctor 0040f700
    app.lastIdle = timeGetTime()                   // stamped BEFORE the sleep and the tick
    ms = trunc((2.0 − Double(elapsed)·0.025)·30.0) // = trunc(60 − 0.75·elapsed); consts 00449218/20/28
    if ms > 0 { Sleep(ms) }
    if character.hWnd != 0 {                       // app+0xdc = (app+0xc0)+0x1c
        UpdateTargetPoint()                        // 00410360, §7.1
        character.Tick()                           // 0040c0b0
    }
    return TRUE                                    // keeps idling → continuous loop
```

```
CCharacterWnd::Tick():                             // 0040c0b0
    guard hWnd != 0, EnsureSurfaces() != 0         // 0040c110 (Render)
    SensorMap.UpdateAll()                          // 0040b080, §5
    Selector.Select()                              // 0040b400, §6 (calls RequestMotion)
    MotionCtl.Step()                               // 00409b60, §4.3 (3 sub-steps)
    MotionCtl.ApplyPose()                          // 00409e30 (Anim)
    RenderAndBlit()                                // 0040caa0 (Render)
```

- **Fixed-step simulation.** The tick does not scale by elapsed time. Speed is "pixels per sub-step", so wall-clock speed is proportional to the tick rate.
- **Pacing.** This is a damped feedback loop. With work time W, the steady period is `(60 + W)/1.75` ms, which is 34.29 ms (29.17 Hz) at W = 0. Sleep has ~15.6 ms granularity on stock Windows, and the W0b probe measured ≈ 21 fps.
- **Swift.** Drive `tick()` from a repeating 34.2857 ms (60/1.75 ms) timer, as `specs/anim.md` §5.5 also recommends. Do **not** pass a delta-time into the simulation. If an exact emulation is wanted, keep `lastIdle` and compute the same `trunc(60 − 0.75·elapsed)` delay before each tick.
- `VERIFY` (shared with anim.md §5.5): the median tick period on an interactive desktop. Probe: Frida logs `timeGetTime()` at each `0040c0b0` entry for 30 s, then reports median and p90.

### 1.1 Screensaver idle timer (`00401980`): RESOLVED, and vestigial

`00401980` is **not** a tick timer. It is `CHookWnd::ResetIdleTimer` (§10.5): `SetTimer(id 1, SPI_GETSCREENSAVETIMEOUT·1000 ms)`. It belongs to the dead screensaver-launcher feature.

---

## 2. `.tbd` and `.mot` input formats

### 2.1 `.tbd` keys: RESOLVED (`0040b8e0`, `00408f30`, `004101f0`)

`.tbd` is an INI file read with `GetPrivateProfileStringA(section, key, default "", buf[256], tbdPath)` (`004101f0`).

| Section / key | Reader | Meaning |
|---|---|---|
| `[Settings] Texture` | `0040b8e0` | comma-separated BMP names. Texture count = commas + 1. Each loads from `Path + name` (`004070f0`). Index 0 = first entry, index 1 = `pepsi(blue)2.bmp` |
| `[Settings] Path` | `0040b8e0`, `00408f30` | prefix concatenated verbatim (`"blue pepsi\"`). All asset paths are `Path + file` |
| `[Settings] Body` | `00408f30` | `.bac` model = `Path + Body` |
| `[Settings] BaseSpeed` | `00408f30` | `sscanf("%lf")` → `ctl.baseSpeed` (ctl+0x08). A missing or bad value aborts the load |
| `[Settings] MotorFile` | `00408f30` | `.mot` = `Path + MotorFile`, opened with `fopen(...,"r")` |
| `[Settings] YOffset` | `0040b8e0` | `trunc(atof(v))` → char+0x2d4 (Render: anchor y offset·s) |

Load order (`0040b8e0`):
1. `Unload` (`0040bdb0`).
2. `SetCurrentDirectory(dir of the tbd)`.
3. Camera setup and 5000 depth buckets (Render).
4. Load the textures. Any failure → load fails.
5. `CMotionCtl::Load(tbd)`: the vtable+0x14 slot, `00408f30`.
6. `CSensorMap::Load` (`0040ae80`).
7. `CBehaviorSelector::Load` (`0040b270`).
8. `CreateWnd` (`0040bf20`).
9. Read YOffset.
10. `SetScale(atof(profile ScreenScale, default "2.5"))` (`0040bfd0`).
11. Set sub-steps to 3, and set full-redraw to 10.

Any failure → `Unload`, return 0. The caller `00410020` then shows `"sorry, some errors occured in reading\n\"" + path + "\""` with AfxMessageBox.

The `.mot` first line `# 1.00 -60` is **a comment** (the tokenizer skips `#…`). The real BaseSpeed and YOffset come only from the `.tbd`. The current `MOTLoader` reads them from that comment. That is harmless for the shipped file because the values match, but the authoritative source is the `.tbd`.

### 2.2 `.mot` grammar: RESOLVED (`00408f30` + tokenizer `0040a320/0040a370/0040a3f0/0040a480/0040a4f0`)

Tokenizer primitives (exact semantics):
- `NextToken` (`0040a4f0`): skips whitespace and `#`-to-end-of-line comments, then `fscanf("%s")`. It records `prevWS`, the last whitespace character before the token. That is `'\n'` at file start and after a comment line.
- `NextLineToken` (`0040a370`): calls NextToken until `prevWS == '\n'`. It returns the next token **at column 0**. Column-0 tokens are motion names.
- `IndentedToken` (`0040a3f0`, MAP's "SameLineToken"): NextToken. If `prevWS == '\n'` (column 0), it seeks back to the token start and returns false. Otherwise it returns the token. In practice this is "the next token of the current indented block".
- `ReadLine` (`0040a480`): `fgets` the rest of the current line (≤255 chars) and cut it at the first `#`.

Two passes:
1. Rewind. Every column-0 token creates `CMotion(name)` in `ctl.motions` (CMapStringToOb).
2. Rewind. For each column-0 name:
   1. Load `Path + name + ".tra"`.
   2. Read 6 IndentedTokens as `%lf`, in this order: `speedA` (+0x18), `speedB` (+0x20), `turnA` (+0x28), `turnB` (+0x30), `maxTurn` (+0x38), `frameStep` (+0x40). They are whitespace-separated, so **line breaks inside the header do not matter**.
   3. Read 1 IndentedToken `%s` as `sound`. `-` means no sound. Otherwise load `Path + name + ".wav"` into the motion's CSound (+0x48), and `sscanf(sound,"%lf")` gives `soundFrame` (+0x50). If the file or the number is bad, the load fails. With `-`, `soundFrame` stays **0.0** (ctor) and the CSound is empty.
   4. `ReadLine` to finish the sound token's line.
   5. Loop `fgets` + `sscanf(" %d %d", &frame, &tex) == 2` and append a **texture event** `{frame, tex}` to the motion's array (+0x84/+0x88/+0x8c).
   6. The first line that does not match is parsed with `%s` as the **next motion** name (+0x58). It must exist. A blank line here is a load error.
   7. Transitions: while IndentedToken gives `req`, ReadLine the rest and `sscanf("%s %s", modeTok, via)`:

| modeTok | `via` present | Entry `{n, target, phase}` (`00404190`: +8 n, +0xc target, +0x10 phase) |
|---|---|---|
| `N` (digits) | yes | `{atoi(N), motions[via], 0}` |
| `+N` | yes | `{atoi("+N") = N, motions[via], 1}` |
| `N` | no | `{N, motions[req], 0}` |
| `+N` | no | `{N, motions[req], 1}` |
| `-` | no | **no entry**: a request for `req` from this motion is ignored |
| `-` | yes | load error |

Any unknown `via`/`req` name, or a duplicate `req` key, is a load error.

After the file closes (`004098xx`):
- `ctl.x = ctl.y = 100·s` (s at load time).
- `heading = π/2`.
- `SetMotion(motions["ac16"], 0.0)`. A missing `ac16` is a load error.

The table is consistent with `specs/anim.md` §5.1, which is authoritative for the field offsets.

**Swift contract mapping** (`MotionTransition` in `Sources/Contracts/Motion.swift` is read-only to this lane):

| rawMode | bridgeClip | → n | target | phase |
|---|---|---|---|---|
| `"-"` | nil | no entry | – | – |
| `"N"` | nil / clip | `Int(N)` | `to` / clip | false |
| `"+N"` | nil / clip | `Int(N)` | `to` / clip | true |

So `bridgeClip` is the **blend target**. The `xac*` names are ordinary motions whose `next` continues to the motion that was actually wanted.

### 2.3 The shipped `figure.mot`: ASSET-CHECKED (parsed with the grammar above; frames from each `.TRA` header s16 @4)

`ticks/cycle = frames / frameStep / 3`. Speeds are multiplied by `baseSpeed·s` (§4.3).

| motion | meaning (menu text, §8.4) | frames | speedA→B | turnA→B | maxTurn | frameStep | ticks/cycle | sound @frame | tex events | next |
|---|---|---|---|---|---|---|---|---|---|---|
| `ac16` | stand (idle) | 20 | 0→0 | 0→0 | 0 | 0.5 | 13.3 | – | 0:0 | `ac16` |
| `ac11` | walk ("waniwalk") | 20 | 1.15→1.15 | 0→0 | 0.75 | 0.65 | 10.3 | – | 0:0 | `ac11` |
| `ac10` | run | 22 | 2→2 | 0→0 | **0** | 0.5 | 14.7 | – | 0:0 | `ac10` |
| `ac12` / `ac13` | walk-turn L / R | 20 | 1→1 | ∓0.025 | 0.75 | 0.4 | 16.7 | – | 0:0 | self |
| `ac14` / `ac15` | sharp turn L / R | 20 | 1→1 | −0.05 / +0.05 | 0.75 | 0.4 / 0.45 | 16.7 / 14.8 | – | 0:0 | self |
| `ac8` | S: "Shuwaa" pose | 60 | 0 | 0 | 0 | 0.4 | 50.0 | **25** (`ac8.wav`) | 0:0 **20:1** | `ac16` |
| `ac2` | T: backflip | 68 | −0.2→0.05 | 0 | 0 | 0.5 | 45.3 | – | 0:0 | `ac16` |
| `ac3` | B: snowboard | 110 | 0.8→1.5 | −0.01→0 | 0 | 0.6 | 61.1 | – | 0:0 | `ac3` |
| `ac5` | H: training 1 | 95 | 0 | 0 | 0 | 0.3 | 105.6 | – | 0:0 | `ac5` |
| `ac1` | K: training 2 | 148 | 0 | 0 | 0 | 0.4 | 123.3 | **67** (`ac1.WAV`) | 0:0 | `ac1` |
| `ac7` | W: aerobics | 73 | 0 | 0 | 0 | 0.25 | 97.3 | – | 0:0 | `ac17` |
| `ac4` | M: vending machine 1 (drink a Pepsi) | 72 | 0 | 0 | 0 | 0.4 | 60.0 | – | 0:0 | `ac4b` |
| `ac4b` | (M, part 2) | 149 | 0 | 0 | 0 | 0.35 | 141.9 | **100** (`ac4b.wav`) | 0:0 | `ac18` |
| `ac6` | V: vending machine "happening" | 100 | 0 | 0 | 0 | 0.6 | 55.6 | – | 0:0 | `ac6` |
| `ac9` | C: turn into a can | 20 | 0 | 0 | 0 | 0.5 | 13.3 | – | 0:0 | `ac9` |
| `ac17` / `ac18` | rest poses (Rest behaviour) | 60 / 40 | 0 | 0 | 0 | 0.35 / 0.4 | 57.1 / 33.3 | – | 0:0 | self |
| `ac19` | after the run-stop | 129 | 0 | 0 | 0 | 0.3 | 143.3 | – | 0:0 | `ac16` |
| `xac16x10` | run → stop skid | 18 | 0.6→0 | 0 | 0 | 0.4 | 15.0 | **14** (`xac16x10.WAV`) | 0:0 | `ac19` |
| `xac11x10` | walk → run | 30 | 0 | 0 | 0 | 0.5 | 20.0 | – | 0:0 | `ac10` |
| `xac17x16`, `xac16x17`, `xac17x18`, `xac18x17`, `xac16x18`, `xac18x16`, `xac16x9`, `xac9x16` | posture bridges | 48, 78, 100, 83, 25, 70, 22, 51 | 0 | 0 | 0 | 0.4 (`xac18x17` 0.45) | – | – | 0:0 | `ac17`, `ac16`, `ac18`, `ac17`, `ac18`, `ac16`, `ac9`, `ac16` |

Consequences that Behavior relies on:
- `ac10` (run) has **maxTurn 0**, so any steer is clamped to 0 (§4.3). Running is always straight.
- The motions with **no transition list** are `ac4`, `ac7`, `ac8`, all `x*` bridges except `xac17x16`/`xac16x17`, `ac19` and `ac4b`. They cannot be interrupted: every request is ignored until they end and chain to `next`. The interpolation motion is also uninterruptible.
- A trick is reached by **repeated per-tick requests** that walk the graph. For example, from `ac11`, request `ac8` → `4 ac16` blends to stand. The next tick's request `ac8` from `ac16` → `3 ac8`.

---

## 3. Simulation state (Behavior's view)

| Field | Where | Init | Written by |
|---|---|---|---|
| `x`, `y`, `heading` | ctl+0x10/0x18/0x20 (char+0x140/148/150) | 100·s, 100·s, π/2 | Step (§4.3), drag (§8.1), RelToPoint wraps heading (§5.2) |
| `baseSpeed` | ctl+0x08 | `.tbd` | load |
| `steer` | ctl+0x30 f64 | 0 | RequestMotion; zeroed at the end of Step |
| `requestedName` | ctl+0x28 CString | "" | RequestMotion (no reader found) |
| `cur` | ctl+0x54 CMotion* | ac16 | SetMotion |
| `frame` | ctl+0x60 f64 | 0 | SetMotion / Step |
| `speed`, `turn` | ctl+0x68/0x70 | from SetMotion | Step |
| `dSpeed`, `dTurn` | ctl+0x78/0x80 | | SetMotion |
| `soundCountdown` | ctl+0x88 | | SetMotion / Step |
| `texCountdown`, `pendingTex` | ctl+0x90/0x98 | −1 | SetMotion / Step |
| `interp` | ctl+0xa0 CMotion "Interpolation" | | RequestMotion |
| `followMode` | theApp+0xe70 | 0 | §7.2 |
| `lastKey` | theApp+0xe74 | 0 | §8.2 / §8.3 |
| `target` (int x,y) | theApp+0xe78/+0xe7c | 0,0 | UpdateTargetPoint §7.1 |
| `wanderCountdown` | `DAT_0045539c` (static) | **200** | §7.1 |

---

## 4. Motion state machine (as driven by Behavior)

Authoritative math: `specs/anim.md` §5.3 (SetMotion), §5.4 (Step) and §6.1 (RequestMotion). The behaviour-relevant rules are restated here.

### 4.1 SetMotion(m, start): RESOLVED (`0040a230`)

```
cur = m; frame = start
n = Double(m.frames) / m.frameStep                 // sub-steps per cycle
dSpeed = (m.speedB − m.speedA)/n;  dTurn = (m.turnB − m.turnA)/n
speed = (start/m.frameStep)·dSpeed + m.speedA;  turn = (start/m.frameStep)·dTurn + m.turnA
soundCountdown = m.soundFrame                      // NOT reduced by start; 0.0 for '-' (plays an empty CSound = no-op)
texCountdown = −1.0; last = −1
for ev in m.texEvents (file order):
    if start < Double(ev.frame) { texCountdown = Double(ev.frame) − start; pendingTex = ev.tex; break }
    last = ev.tex
if last >= 0 { SetTexture(last) }                  // 0040d3b0: ignored if idx >= textureCount
```

### 4.2 RequestMotion(name, steerArg): RESOLVED (`00409ef0`)

```
if cur != nil, let e = cur.transitions[name] {     // map lookup on cur+0x68; '-' lines have no entry
    if e.n > 0 { build an "Interpolation" blend of 3·e.n frames (frameStep 1.0 → e.n ticks), next = e.target;
                 phase==0 → target starts at frame 0; phase==1 → at fmod(frame + 3·e.n, target.frames) (_CIfmod 0041326a)
                 SetMotion(interp, 0) }            // details: anim.md §6.1
    else        { SetMotion(e.target, 0) }         // hard cut
}
requestedName = name; steer = steerArg             // ALWAYS stored, even when the request is ignored
```

`RequestMotion("")` (an unknown trick key, §6.3) only stores `steer = 0`.

### 4.3 Step (3 sub-steps): RESOLVED (`00409b60`, consts `00448c10..38`)

```
repeat 3:
    v = speed · baseSpeed · s
    x += sin(heading)·v·2.5;   y += cos(heading)·v·(−1.5)
    x = clamp(x, 10·s, deskW − 10·s);   y = clamp(y, 5·s, deskH − 5·s)       // lower bound first, then upper
    if steer == ±0.0 { dH = turn }                                            // motion's own turn is NOT clamped
    else { dH = steer + turn; if |dH| > cur.maxTurn { dH = (dH <= 0 ? −1 : +1)·cur.maxTurn } }
    heading += dH                                                             // never wrapped here
    speed += dSpeed; turn += dTurn; frame += cur.frameStep
    if soundCountdown >= 0 { soundCountdown −= cur.frameStep; if < 0 { cur.sound.play() } }     // 00410c90
    if texCountdown >= 0 { texCountdown −= cur.frameStep; if < 0 { SetTexture(pendingTex); schedule next event with frame > current frame } }
    if frame >= Double(cur.frames) {
        Selector.OnMotionEnd(cur.name)            // 0040b4b0 → Tricks.OnMotionEnd 00405340 (§6.3)
        if cur.next === cur { Selector.ResetDesire() }   // 0040b490 → Approach.ClampDesire 00402c10 (§6.2)
        SetMotion(cur.next, cur.nextStart)        // nextStart = 0.0 for parsed motions; blend target start for interp
    }
steer = 0
```

- `deskW/deskH` = `DAT_00455184/88`, the **desktop window** rect width and height. They are refreshed by `SetScreenScale` (`00403b40`) on every SetScale and on `WM_DISPLAYCHANGE` (`004040d0 → SetScale(−1.0)`). The parent pointer `theApp+0x8f8` / `DAT_00459058` is never written, so the desktop is always used.
- Countdowns use **repeated subtraction in Double**. Do not replace them with multiplication: the fire tick depends on the rounding. For example, `ac8` texture 1 fires when `20 − k·0.4 < 0`.
- A playing sound is cut by the next `PlaySound` (§9).

---

## 5. Sensors: RESOLVED (`0040ae80` Load, `0040b080` UpdateAll)

`CSensorMap` is a `CMapStringToOb`. `UpdateAll` calls each sensor's vfunc+0x14 in hash order. No sensor reads another, so order is irrelevant.

### 5.1 `"key"`: class `00448300`, `00402c50` / Update `00402d40`

```
keys[2] = keys[1]; keys[1] = keys[0]; keys[0] = theApp.PopLastKey()   // 00410280: returns lastKey and sets it to 0
Get(i) = keys[i]                                                       // 00402c40
```

### 5.2 `"mouse"`: class `00448928`, ctor `00407840` / Update `004079a0`

It tracks **the target point** (`theApp.TargetPoint()` = &theApp+0xe78). That point is the cursor in Active mode and a wander point in Inactive mode (§7.1). It is not raw mouse input.

```
// p[0..2] = last 3 target points (ints); acc = (accX, accY) ints; ctor: all p = target, acc = 0
accX −= |p1.x − p2.x|;  accY −= |p1.y − p2.y|
p2 = p1;  p1 = p0;  p0 = target
accX += |p0.x − p1.x|;  accY += |p0.y − p1.y|
movement = accX + accY          // = Manhattan movement of the target over the last 2 ticks (px)
bbox = bounding rect of p0..p2   // +0x24..0x30, no reader
RelToPoint(p0.x, p0.y) → dx (+0x38), dy (+0x40), dist (+0x48), angle (+0x50)
```

**RelToPoint(tx, ty)** (`0040a0f0`, consts `00448c48/50/58`):
```
dx = Double(tx) − x
dy = (Double(ty) − y)·1.6666666666666665          // 5/3 = 2.5/1.5 aspect compensation
if heading > 2π { heading −= 2π } else if heading < 0 { heading += 2π }   // side effect on ctl.heading, once per tick
d = sqrt(dx² + dy²)
if d <= 0 { angle = 0 }
else {
    abs = π − atan2(dx/d, dy/d)                   // fpatan(ST1 = dx/d, ST0 = dy/d)
    rel = abs − heading
    if rel > 0 { if rel >= π { rel −= 2π } }  else { if rel <= −π { rel += 2π } }
    angle = rel                                   // > 0 means the target is clockwise from heading (turn with +dH)
}
dist = d / (baseSpeed · s)                         // normalised distance used by all thresholds
```

### 5.3 `"window"`: class `00448840`, Update `00405540`. RESOLVED dead code

Every 3rd tick (static counter `DAT_00458630`), it flips a double buffer (`+0x204`) and runs `EnumWindows(00405550)`. The callback collects up to 63 **visible top-level HWNDs**, excluding the main frame, NULL-terminated. **No code ever looks up `"window"`.** The only `CSensorMap::Find` callers pass `"mouse"` (`0040299x`, `00402a68`) or `"key"` (`004051a6`). **Do not port** it, except as a no-op.

---

## 6. Behaviour selection

### 6.1 Selector: RESOLVED (`0040b270` Load, `0040b400` Select)

List order (Load `0040b270`): **Approach, Rest, Stand, Tricks**. The selector keeps `approach` at +0xc and `tricks` at +0x30.

```
Select():                                      // every tick
    best = nil; bestScore = 0.0
    for b in [approach, rest, stand, tricks] {
        v = b.Evaluate(self)                   // ALL are evaluated every tick (side effects: decay, rand, stamps)
        if v > bestScore { best = b; bestScore = v }   // strict '>': ties keep the earlier behaviour; ≤ 0 never wins
    }
    if best { best.Execute(self); prevName = best.name }   // prevName = selector+0x2c, read by Rest (§6.4)
```

Behaviour names: `"approach"` `0045512c`, `"rest"` `00455220`, `"stand"` `004550c8`, `"tricks"` `004551e0`. Initial `prevName` is `""`.

| Behaviour | Score | Action (RequestMotion) |
|---|---|---|
| Stand (`00401490`/`004014a0`) | constant **0.001** | `("ac16", 0)` |
| Rest (`004075e0`/`004076d0`) | 0 or **0.002** (§6.4) | `ac17` or `ac18` |
| Tricks (`004051a0`/`00405220`) | **0.3** on a key, then −0.0025/tick | the trick motion (§6.3) |
| Approach (`00402990`/`00402a40`) | 0, 0.9, 1.0, decaying −0.005/tick; −1 = disabled | walk, run, turn, or stop (§6.2) |

### 6.2 Approach ("approach", the cursor chase and the wander walk): RESOLVED (`00402990`, `00402a40`, `00402c10`, `00402c30`)

`desire` is a double at +8. It starts at 0.0.

```
Evaluate():                                   // consts 00448270..a0
    if desire == −1.0 { return 0.0 }          // disabled by a menu or hotkey trick (§8.3)
    m = mouse.movement
    if m == 0            { if desire > 0 { desire −= 0.005 } }
    else if m <= 90      { desire = 0.9 }
    else if mouse.dist <= 750 { desire = 0.9 }
    else                 { desire = 1.0 }     // target moved > 90 px in 2 ticks AND is far
    if mouse.dist < 50   { desire = 0.0 }     // arrived
    return desire

Execute():                                    // consts 004482a8..d8
    a = mouse.angle;  d = mouse.dist
    if |a| > π/6 (0.5235987755982988) {
        RequestMotion(a > 0 ? "ac15" : "ac14", 0)          // turn in place, sharp turn
    } else {
        st = clamp(a/60, −π/180, +π/180)                   // 0.016666…, ±0.017453292519943295
        if cur?.name == "ac10" {                           // already running
            if d > 200 { RequestMotion("ac10", 2·st) } else { RequestMotion("ac16", 0) }   // stop → xac16x10 skid
        } else if desire == 1.0 && |a| < π/9 (0.3490658503988659) {
            RequestMotion("ac10", 2·st)                    // start running
        } else {
            RequestMotion("ac11", st)                      // walk and steer
        }
    }

ClampDesire():  if desire < 0 { desire = 0 }   // 00402c10, at each completed cycle of a self-looping motion
Disable():      desire = −1.0                   // 00402c30 (via 0040b4a0), from every trick command (§8.3)
```

Notes:
- The steer while running is useless, because `ac10.maxTurn = 0` (§4.3). The steer while walking is ≤ 1° per sub-step plus the motion's own `turn`.
- After the target stops, approach stays the top behaviour for about `desire/0.005` ticks: 180 ticks from 0.9, about 6 s at 29 Hz. Stand wins only when desire < 0.001. The decay can leave a tiny negative value. Keep it in Double.
- Distances in px: dist·baseSpeed·s. At s = 2.5 the thresholds are arrive < 125 px, keep running > 500 px, and "far" > 1875 px.

### 6.3 Tricks ("tricks"): RESOLVED (`004050c0`, `004051a0`, `00405220`, `00405340`)

```
Evaluate():
    k = keySensor.Get(0)
    if k != 0 { desire = 0.3; trickKey = k; return 0.3 }   // any key, valid or not
    desire −= 0.0025; if desire < 0 { desire = 0 }; return desire
Execute():  RequestMotion(trickMotion[trickKey] ?? "", 0)
OnMotionEnd(name):  if name ∈ trickMotion.values { desire = 0 }   // every sub-step end of motion (§4.3)
```

`trickMotion` (strings `004551ec..0045520c`; lowercase ASCII only):

| key | `s` 0x73 | `t` 0x74 | `b` 0x62 | `h` 0x68 | `k` 0x6b | `w` 0x77 | `m` 0x6d | `v` 0x76 | `c` 0x63 |
|---|---|---|---|---|---|---|---|---|---|
| motion | `ac8` | `ac2` | `ac3` | `ac5` | `ac1` | `ac7` | `ac4` | `ac6` | `ac9` |

- A trick has 0.3/0.0025 = **120 ticks** to start before Tricks loses to Stand or Rest. Because of the strict `>` (§6.1), it can only win while Approach scores ≤ 0.3.
- A key without a mapping (uppercase, `j`, digits…) still selects Tricks. Execute then requests `""`, which is a no-op (§4.2), so the current motion simply continues.
- `ac4` ends → Tricks desire = 0 while `ac4b` (uninterruptible) still plays.
- For self-looping tricks (`ac3`, `ac5`, `ac1`, `ac6`, `ac9`), the end of the first cycle sets Tricks to 0 **and** runs `ClampDesire`, which re-enables Approach. The next winner then requests its own motion.

### 6.4 Rest ("rest", the timer): RESOLVED (`00407500`, `004075e0`, `004076d0`, consts `004488e0..00448918`)

`stamp` (ms) is at +8 and is set to `timeGetTime()` in the ctor. `restMotion` is the global `DAT_00458644`.

```
Evaluate():
    if prevName == "stand" || prevName == "tricks" {
        r = rand()                                                  // rand call EVERY tick in this state
        thr = (Double(r)/32767 − 0.5)·2000 + 20000                  // 19 000 … 21 000 ms
        return Double(ElapsedMs(stamp)) > thr ? 0.002 : 0.0
    }
    if prevName == "rest" { return 0.002 }
    stamp = timeGetTime(); return 0.0                               // after "approach" or "" (start)
Execute():
    if prevName == "stand" || prevName == "tricks" {                // entering rest
        r = rand(); restMotion = (Double(r)/32767 <= 0.5) ? "ac18" : "ac17"
        RequestMotion(restMotion, 0)
    } else if (cur?.name ?? "") != restMotion {                     // prev == "rest", still on the way
        RequestMotion(restMotion, 0); stamp = timeGetTime()
        _ = rand()                                                  // DAT_00458648 = trunc(rand·30/32767 + 30): written, never read
    }
```

Net behaviour: Pepsiman sits or lies down after about **20 s ± 1 s of wall time** without the Approach behaviour winning. Rest beats Stand (0.002 > 0.001). It stays until Approach (≥ 0.9 when the target moves) or Tricks (0.3) outbids it. The stamp is wall-clock, so pausing the tick loop does not pause it. Swift: inject a monotonic ms clock.

### 6.5 Behaviours that do NOT exist: RESOLVED

- **No shake detection, no "shake happening" trigger.** "Happening" is the menu name of trick `v` (`ac6`, 自動販売機のハプニング = vending-machine happening). No code measures drag velocity or window shaking.
- **No drag animation.** The only `RequestMotion` callers are `004014a0`, `00402a40`, `00405220` and `004076d0`.
- **No screen-edge turning or bouncing.** Edges are a hard positional clamp (§4.3). The wander and follow targets are clamped to the same margins (§7.1).
- **No idle-wander for the floating menu or the windows.** `"window"` is dead (§5.3).

---

## 7. Target point and Active/Inactive modes

### 7.1 UpdateTargetPoint: RESOLVED (`00410360`, consts `00449240..60`; runs every tick before Tick)

```
R = desktop window rect (GetDesktopWindow; theApp+0x8f8 is always NULL); W = R.right − R.left; H = R.bottom − R.top
if followMode {
    target = GetCursorPos() − (R.left, R.top);  wanderCountdown = 200
} else {
    old = wanderCountdown; wanderCountdown −= 1
    if old == 0 {                                           // fires when the countdown passes 0
        target.x = trunc(Double(rand())·Double(W)/32767)    // fild rand; fimul W; fmul 1/32767
        target.y = trunc(Double(rand())·Double(H)/32767)
        wanderCountdown = trunc(Double(rand())·(500/32767) + 1.0)   // 0.015259254737998596 → 1…500 ticks
    }
}
mx = s·10; my = s·5
if Double(target.x) < mx      { target.x = trunc(mx) }
if Double(target.y) < my      { target.y = trunc(my) }
if Double(target.x) > Double(W) − mx { target.x = trunc(Double(W) − mx) }
if Double(target.y) > Double(H) − my { target.y = trunc(Double(H) − my) }
```

- The static `wanderCountdown` starts at **200**. Leaving Active mode therefore gives 201 more ticks at the last cursor point before the first wander roll.
- Each roll makes the "mouse" movement non-zero for 2 ticks, which sets Approach to 0.9, or to 1.0 for a jump > 90 px to a point with dist > 750. Pepsiman then walks or runs to it.
- RNG order per roll: x, y, countdown.

### 7.2 Mode = application activation: RESOLVED (`004102e0` SetFollowMode, `00403f30`, `00408690`, `0040d750`, `0040a6b0`)

`followMode` (theApp+0xe70) **is** the Active/Inactive mode:
- `CMainFrame::OnActivate` (`00403f30`, WM_ACTIVATE in map `00448378`) and `CMenuDlg::OnActivate` (`00408690`, WM_ACTIVATE in map `00448948`) call `SetFollowMode(nState != WA_INACTIVE)`. The app is Active while its (off-screen) main frame or its menu dialog is the active window.
- `SetFollowMode(on)` (`004102e0`):
  - `followMode = on`.
  - Tray icon → resource **132 = `active.ico`** (on) or **133 = `inactive.ico`** (off). ASSET-CHECKED: icon-group bytes match `assets/active.ico` / `inactive.ico`.
  - The character window is re-raised `HWND_TOPMOST` (`SetWindowPos …, SWP_NOSIZE|SWP_NOMOVE|SWP_NOACTIVATE`).
- Ways to become Active:
  - Click Pepsiman. `CCharacterWnd::OnMouseActivate` (`0040d750`) calls `SetActiveWindow(mainFrame)` and returns `MA_NOACTIVATE`.
  - Left-click the tray icon while Inactive (`0040a6b0`: `SetForegroundWindow(mainFrame)` if `followMode == 0`).
  - Right-click the tray icon (SetForegroundWindow, then the menu).
  - Click the menu dialog.
- Become Inactive: click anywhere else.
- Active: Pepsiman chases the cursor (§7.1) and keyboard hotkeys work (§8.2). Inactive: he wanders and the keyboard is not seen at all.

---

## 8. Input

### 8.1 Mouse on the character: RESOLVED (map `00448de0`: `0040d580`, `0040d610`, `0040d6b0`, `0040d750`, `0040d6d0`)

| Message | Handler | Effect |
|---|---|---|
| WM_MOUSEACTIVATE | `0040d750` | activates the main frame → Active mode. Returns `MA_NOACTIVATE` |
| WM_LBUTTONDOWN | `0040d580` | if `char+0x84c` (draggable, always 1): `SetCapture`; `grab = cursorDesktop − (trunc(x), trunc(y))` (char+0x830/0x834) |
| WM_MOUSEMOVE | `0040d610` | while captured: `x = Double(cursorDesktop.x − grab.x)`, `y = Double(cursorDesktop.y − grab.y)`. These are direct writes: no clamping until the next Step, and no behaviour change |
| WM_LBUTTONUP | `0040d6b0` | `ReleaseCapture` |
| WM_PAINT | `0040d6d0` | full redraw (Render) |

No right-click or double-click handler exists on the character. While being dragged, the simulation keeps running: motion speed still moves x/y between mouse moves, and Approach still chases the cursor (now under him). The window class uses the arrow cursor (`0040bf20`, IDC_ARROW). The window style is `WS_POPUP|WS_VISIBLE` with `WS_EX_TOOLWINDOW` and is made topmost.

### 8.2 Keyboard: RESOLVED. **Not global**: it only works while the app is Active

`GetAsyncKeyState` is **not** polled per tick. Its only use is `CMenuDlg::PreTranslateMessage` (`004086b0`), which reads the Ctrl state while the menu dialog has focus. No keyboard hook is installed (§10.5). There are three paths:

1. **Main-frame accelerators** (RT_ACCELERATOR 128, loaded with the frame). These apply when the off-screen main frame is the active window, which is the normal case after clicking Pepsiman.

| Key | Cmd | Key | Cmd |
|---|---|---|---|
| S | 0x8008 | Ctrl+S | 0x8012 (smallest size) |
| T | 0x8009 | Ctrl+L | 0x8011 (largest size) |
| B | 0x800a | Ctrl+Q | 0xe141 (exit) |
| H | 0x800b | Ctrl+F | 0x8014 (no handler: dead) |
| K | 0x800c | Ctrl+N | 0x8016 (no handler: dead) |
| W | 0x800d | Ctrl+W | 0x8015 (no handler: dead) |
| M | 0x800e | | |
| V | 0x800f | | |
| C | 0x8010 | | |

VIRTKEY entries match only with the exact modifier state, so Shift+S does not fire.

2. **`CTBView::OnChar`** (`00404460`, WM_CHAR in the view map `00448578`). It handles keys that are not accelerators, because a translated accelerator produces no WM_CHAR.
   - `SetLastKey(ch)` (`00410340`) accepts 0x20 ≤ ch < 0x80.
   - If `ch == 'j'`, it also calls `rand()` and stores 'g'/'c'/'p' into theApp+0xdf4. That is a dead store, but **it consumes one rand()**.
   - These keys reach Tricks with no motion mapping (§6.3).

3. **Menu dialog focused** (`CMenuDlg::PreTranslateMessage` `004086b0`, WM_KEYDOWN only):

| Key | Cmd |
|---|---|
| B | 0x800a |
| C | 0x8010 |
| H | 0x800b |
| K | 0x800c |
| S | 0x8008 (Ctrl ignored) |
| T | 0x8009 |
| V | 0x800f |
| W | 0x800d |
| M | 0x800e, or 0x8012 with Ctrl |
| Ctrl+L | 0x8011 |
| Ctrl+Q | 0xe141 (the key is swallowed) |

It sends `WM_COMMAND` to the main window, then returns `CDialog::PreTranslateMessage`.

### 8.3 Commands (CPepsiApp map `00449000`): RESOLVED

| Cmd | Handler | Effect |
|---|---|---|
| 0x8008…0x8010 | `00410550 … 004106d0` | `PlaySound("blue pepsi\\pusyu.wav", SND_FILENAME\|SND_ASYNC)`; `lastKey` = s,t,b,h,k,w,m,v,c respectively; **`Approach.Disable()` (desire = −1)** (`0040b4a0` → `00402c30`) |
| 0x8011 | `0040ffa0` | profile ScreenScale = `"2.5"`; SetScale(2.5); refresh the menu-dialog size buttons (vfunc+0xe8 `00407df0`) |
| 0x801b | `00410750` | `"2.2"` / 2.2 |
| 0x801c | `00410790` | `"2.0"` / 2.0 |
| 0x801d | `004107d0` | `"1.8"` / 1.8 |
| 0x8012 | `0040ffe0` | `"1.4"` / 1.4 |
| 0x8017 | `00410710` | toggle menu-dialog visibility. Its UPDATE_COMMAND_UI `00410700` is a no-op |
| 0xe140 | `0040fe40` | About dialog (resource 100) |
| 0xe141 | MFC OnAppExit | close → `~CMainFrame` plays `end.wav` **synchronously** (`00403de0`) → ExitInstance `0040fd10` (tray delete, key window destroy) |

A trick command therefore makes the trick win right away: Approach is disabled and Tricks scores 0.3. Approach comes back at the next completed cycle of a self-looping motion (the trick's next, usually `ac16`, or the trick itself) through `ClampDesire`. Note that `pusyu.wav` plays even when the trick cannot start yet.

---

## 9. Sound: RESOLVED

`PlaySoundA` = WINMM Ordinal_2. One system channel: **any new PlaySound stops the previous one.**

| WAV | Trigger | Call |
|---|---|---|
| `start.wav` | end of InitInstance, after the character loads (`0040fc9b`) | `PlaySound("blue pepsi\\start.wav", 0, SND_FILENAME\|SND_ASYNC)`. The path is relative to the cwd, which Load set to the `.tbd` folder |
| `end.wav` | `~CMainFrame` (`00403de0`), on exit | `SND_FILENAME`, **synchronous** (blocks until done) |
| `pusyu.wav` | each trick command 0x8008–0x8010, from the menu button, tray menu or hotkey (§8.3) | `SND_FILENAME\|SND_ASYNC` |
| `ac8.wav` | motion `ac8` (trick S), frame 25 | `CSound::Play` `00410c90`: `PlaySound(mem, 0, SND_ASYNC\|SND_NODEFAULT\|SND_MEMORY)`, from Step |
| `ac1.WAV` | motion `ac1` (trick K), frame 67 | same |
| `ac4b.wav` | motion `ac4b` (second half of trick M), frame 100 | same |
| `xac16x10.WAV` | run-to-stop skid `xac16x10`, frame 14 | same |

- "Frame N" means the sub-step where `soundCountdown` (= N at motion start, minus frameStep each sub-step) first goes below 0. It is independent of a non-zero start frame.
- Motion WAVs are loaded at `.mot` load as `Path + name + ".wav"` (`00410bb0`). Unload / `CSound::Free` calls `PlaySound(NULL,0,7)` (stop).
- Swift: `SoundPlayer` must be **single-voice**: starting any sound stops the current one. `end.wav` should finish before the process exits.

---

## 10. Shell integration

### 10.1 Persistence (MFC profile INI): RESOLVED (`0040f9a0`, `0040b8e0`, `0040ff..`, `00408800/30`, `0040a6b0`)

The app never calls `SetRegistryKey`, so `CWinApp::Get/WriteProfileString` use the private INI `m_pszProfileName = <exe base name>.INI` in `%WINDIR%`. ReadMe: `c:\windows\dc_pepsi(blue).ini`.

| `[Global Settings]` key | Default | Read | Written |
|---|---|---|---|
| `ScreenScale` | `"2.5"` | InitInstance, Load, menu dialog, tray menu checkmarks | size commands (§8.3) |
| `MenuDialog` | `"TRUE"` | InitInstance: show the dialog iff the value is exactly `"TRUE"` | WM_CLOSE on the dialog → `"FALSE"` (`00408800`); WM_SHOWWINDOW(TRUE) → `"TRUE"` (`00408830`). Hiding with 0x8017 does **not** write FALSE |
| `TargetFile` | `<exeDir>\blue pepsi.tbd` if it exists (`GetFileAttributes`), else `"blue pepsi.tbd"` | InitInstance | never (manual edit only) |

`LoadStdProfileSettings(4)` also reads the MFC "Recent File List". It is unused.

Swift mapping: `UserDefaults` keys `ScreenScale` (String or Double, default 2.5), `MenuDialog` (Bool, default true), `TargetFile` (optional path).

### 10.2 Startup and shutdown: RESOLVED (`0040f9a0` InitInstance, `0040fd10`)

1. **Single instance by replacement.** `FindWindow(NULL,"TBIdentificationWindow")`. If found, post `WM_SYSCOMMAND SC_CLOSE` to it; its `CKeyWnd::OnSysCommand` (`004046a0`) forwards to its main window, so the old instance exits and plays end.wav. Then `Sleep(1000)`.
2. Create the hidden `CKeyWnd` "TBIdentificationWindow" (class `DC_ULTRA4`, `00404630`), then the tray icon (`0040aaa0`). Failure → return FALSE.
3. `LoadStdProfileSettings`, then the doc template (IDR 0x80, CTBDoc / CMainFrame / CTBView).
4. `SetScale(profile ScreenScale)`, then `srand(time)`.
5. Create the character window, then destroy it (a probe). Failure → "This program can run only with EXPLORER." and exit.
6. `ProcessShellCommand`: the main frame is created off-screen at (8192, 8192), 256×256, `WS_EX_TOOLWINDOW|WS_EX_TOPMOST`, without a system menu (`00403ef0`). The `CTBDoc` ctor (`004010c0`) installs the screensaver hook window (§10.5). A `.tbd` on the command line opens through `CTBDoc::OnOpenDocument` (`00401210`) → `LoadCharacter`.
7. Create the menu dialog (resource 262). Show it if `MenuDialog == "TRUE"`.
8. `LoadCharacter(TargetFile)` (`00410020`). On success, tray tip = "Pepsiman New Blue Model" and the icon follows the mode. On failure, a message box. The app still runs, with no character.
9. Play start.wav.

On exit: the end.wav ordering is in §8.3.

### 10.3 Tray icon: RESOLVED (`0040aaa0` add, `0040ab80` modify, `0040ab50` delete, `0040a6b0` callback)

- `NOTIFYICONDATA` lives at `DAT_004552f8`:
  - hWnd = hidden `CTrayWnd` "TBNotificationIconWindow".
  - uID 0, flags MESSAGE|ICON|TIP.
  - callback `0x8064`.
  - icon 132 (16×16).
  - initial tip `"Desktop TB"`.
- Callback `0x8064` (`0040a6b0`):
  - **WM_LBUTTONDOWN:** if Inactive, `SetForegroundWindow(mainFrame)`, which becomes Active (§7.2).
  - **WM_RBUTTONDOWN:**
    1. `SetForegroundWindow(mainFrame)`.
    2. Move the main frame to (±8192, ±8192), toward the quadrant of the cursor.
    3. Show popup menu 129. Check the current size item, and check 0x8017 if the menu dialog is visible.
    4. `TrackPopupMenu` at the cursor, with `TPM_RIGHTALIGN` iff `cursor.x > cursor.y`.

| Menu 129 item | Cmd |
|---|---|
| シュワー(S) | 0x8008 |
| バク転をする(T) | 0x8009 |
| スノーボードに乗る(B) | 0x800a |
| トレーニングその１(H) | 0x800b |
| トレーニングその２(K) | 0x800c |
| トレーニングその３(W) | 0x800d |
| 自動販売機その１(M) | 0x800e |
| 自動販売機その２(V) | 0x800f |
| 缶への変身(C) | 0x8010 |
| ― | |
| サイズ最大(Ctrl+L) | 0x8011 (2.5) |
| サイズ中（大） | 0x801b (2.2) |
| サイズ中（中） | 0x801c (2.0) |
| サイズ中（小） | 0x801d (1.8) |
| サイズ最小(Ctrl+S) | 0x8012 (1.4) |
| ― | |
| メニューボタンの表示/非表示 | 0x8017 |
| ― | |
| ﾊﾞｰｼﾞｮﾝ情報 ... | 0xe140 |
| ― | |
| アプリケーションを閉じる(Ctrl+Q) | 0xe141 |

macOS: an `NSStatusItem`.
- Image: active.ico or inactive.ico, following the mode.
- Left click: activate the app.
- Right click (or the menu): the items above, with checkmarks.
- Labels may be localised. Keep the command semantics.

### 10.4 Floating menu dialog ("MenuDialog", resource 262): RESOLVED (`00407a90`…`004086b0`)

- A modeless `WS_EX_TOOLWINDOW` dialog titled "Pepsiman　New　Blue Model", with a close box. It holds 12 owner-draw `CBitmapButton`s T1…T12. Their bitmaps are `T<n>U/D/F/X` (up/down/focus/disabled).
- OnInitDialog (`004082b0`) lays them out as **2 rows × 6** with no gaps, sizes the dialog to fit, and clamps it to the screen width. WM_DISPLAYCHANGE (`004085c0`) keeps the top-left within `screen − 32`.

| Button | T1 | T2 | T3 | T4 | T5 | T6 | T7 | T8 | T9 | T10 | T11 | T12 |
|---|---|---|---|---|---|---|---|---|---|---|---|---|
| ID | 0x8020 | 0x8021 | 0x8023 | 0x8024 | 0x8025 | 0x8026 | 0x8027 | 0x8028 | 0x8029 | 0x802a | 0x802b | 0x802c |
| → Cmd (`00407c00` table, `00408450` forwards via SendMessage WM_COMMAND to the main window) | 0x8008 s | 0x8009 t | 0x800a b | 0x800b h | 0x800c k | 0x800d w | 0x800e m | 0x800f v | 0x8010 c | 0x8011 size 2.5 | 0x8012 size 1.4 | 0xe141 exit |

- Tooltips: TTN_NEEDTEXT (`004084b0`) shows the string resource of the mapped command. Examples: 0x8008 "おなじみのシュワーのポーズ" (the familiar Shuwaa pose), 0x8010 "缶への変身" (transform into a can).
- Size-button faces (`00407df0` → `00408000(i, f)`):
  - `f ≠ 0`: faces (U, D, D, X). `f = 0`: faces (D, U, F, X).
  - ScreenScale 2.5 → T10 f=1, T11 f=0. 1.4 → T10 f=0, T11 f=1. Any other value → both 0.
- macOS: a small non-activating-but-key-capable `NSPanel` with a 6×2 grid of image buttons. Its key handling is §8.2 path 3, and its activation counts as Active (§7.2).

### 10.5 HISvHook.dll and the screensaver launcher: RESOLVED, vestigial; **do not port**

- `CTBDoc` ctor → `CHookWnd::Install("HISvHook.dll")` (`004015f0`):
  1. `LoadLibrary`.
  2. `GetProcAddress("KeyProc")` and `GetProcAddress("MouseProc")`. The shipped DLL exports **only `MsgProc`** (ordinal 3), so both return NULL.
  3. `SetWindowsHookExA(WH_KEYBOARD, NULL, …)` and `SetWindowsHookExA(WH_MOUSE, NULL, …)`. With a NULL proc, both fail and return NULL.
  4. Create the hidden window "HIScreenSaverNotify".
  5. Start timer 1 at `SPI_GETSCREENSAVETIMEOUT`·1000 ms (`00401980`).
- `HISvHook!MsgProc` (`10001010`) would `SendMessage(FindWindow(NULL,"HIScreenSaverNotify"), WM_USER, msg->hwnd, 0)`. It does this on WM_KEYDOWN, or on WM_MOUSEMOVE when **both** x and y changed since its last report. WM_USER (map `00448128`) → `00401980` restarts the idle timer. This never happens, because MsgProc is never hooked.
- WM_TIMER (`00401780`): if `SPI_GETSCREENSAVEACTIVE`:
  1. Kill the timer and disable it.
  2. Read `[boot] SCRNSAVE.EXE` from `%WINDIR%\System.ini` (`00401800`/`00401890`).
  3. `ShellExecute` it.
  
  Net effect: one screensaver launch, one screensaver-timeout after startup, whatever the user does. WM_WININICHANGE (`00401720`) re-reads the timeout and restarts the timer only while it is still enabled.
- `VERIFY` (low priority): confirm both hook handles are NULL. Probe: Frida `onLeave` of `SetWindowsHookExA` from `004015f0` (return values), or read `CTBDoc+0x50+0x40/+0x44`. The W0b guards already block `ShellExecute*`.

### 10.6 EnumWindows / GetWindowRect / WindowFromPoint: RESOLVED

| API | Site | Purpose |
|---|---|---|
| `EnumWindows` | `00405540` ("window" sensor) | dead data (§5.3) |
| `EnumWindows` | `0040d470`/`0040d530` (Render RefreshUnder) | `UpdateWindow` every window that intersects the sprite's old/new rect during a full redraw, so the desktop capture under the sprite is clean |
| `GetWindowRect` | `00410360`, `00403b40` | desktop rect: target clamp and Step clamp |
| `GetWindowRect` | `0040caa0`, `0040d470`, `004082b0` | own window / dialog geometry |
| `WindowFromPoint` | – | **not imported**. No window-aware behaviour exists: Pepsiman never stands on, avoids or reacts to other windows |

macOS: no window enumeration is needed for behaviour.

---

## 11. Swift integration rules (Wave 3)

1. **Ownership.**
   - `PepsiBehavior` owns: Selector + 4 behaviours, sensors, the target point (§7.1), and the Rest clock.
   - The motion controller (§4, Anim-authored math) is driven only through `requestMotion(name, steer)`.
   - x/y are written only by Step and by drag (§8.1). Texture swaps happen only through `SetTexture`, from SetMotion/Step.
2. **Per-tick order is fixed:** `updateTargetPoint` → `sensors.update` (key pop, mouse) → `selector.select` → `motion.step` (3 sub-steps, sounds, textures, OnMotionEnd/ClampDesire callbacks into Behavior) → pose → render.
3. **Contract gaps** in `InputSnapshot` (Contracts are read-only to this lane; flag them to the integrator):
   - It needs a **monotonic ms clock** for Rest (§6.4).
   - It needs the **raw `lastKey: UInt8?`** (0x20–0x7f), not only `pressedHotkey`, because unknown keys still drive Tricks.
   - It needs **command events** separate from chars: trick commands also disable Approach and play pusyu (§8.3).
   - `cursor` must be desktop top-left-relative, with y down.
   - It needs **absolute drag positions** (x = cursor − grab), not deltas.
   - `screenBounds` = the main display's full frame (the original uses the whole desktop rect, taskbar included).
   - `Effect.setState(name, frame)` must carry `frame: Double` (the phase start is fractional). Otherwise keep the motion controller inside Behavior and emit only `playSound`/`setTexture`/`moveAnchor`/`setYaw`.
4. **Determinism.** Inject `MSVCRand(seed)` and the clock. The rand call order per tick is:
   1. UpdateTargetPoint (0 or 3 calls).
   2. Rest.Evaluate (1 call if prev ∈ {stand, tricks}).
   3. Rest.Execute (1 call when entering rest, or when re-requesting).
   4. Any `'j'` OnChar between ticks (1 call).
5. **Mode.**
   - `AppMode.active` ⇔ `NSApp.isActive` (the panel or the menu panel is key).
   - Clicking the mascot activates the app, and so does left-clicking the status item while inactive.
   - On a mode change: swap the status icon and re-assert the panel's floating level.
6. **Keyboard.**
   - Install accelerators only on the app's own windows (local `NSEvent` monitor while active). **No global monitor**, which keeps parity and needs no Accessibility permission.
   - Plain S T B H K W M V C → trick commands. Ctrl+L / Ctrl+S → size max/min. Ctrl+Q → quit.
   - Every other printable char → `lastKey`.

---

## 12. VERIFY list

| # | Item | Probe |
|---|---|---|
| V1 | Effective tick Hz on an interactive desktop (shared with anim.md §5.5) | Frida: log `timeGetTime()` at each `0040c0b0` entry for 30 s. Report median and p90 Δ |
| V2 | INI file name/location (`<exe>.INI` in %WINDIR%, per ReadMe `dc_pepsi(blue).ini`) | Frida `GetPrivateProfileStringA` / `WritePrivateProfileStringA` args from `0044135e`/`00437689`, then send cmd 0x8011 |
| V3 | Hook handles NULL (§10.5) | Frida `SetWindowsHookExA` onLeave when the caller is `004015f0` |
| V4 | Which of `ac17`/`ac18` is "sit" vs "lie" (visual naming only) | dump `poses/ac17/0.bin` and `poses/ac18/0.bin` (anim.md §8.2) and render them |
| V5 | Rest timing end-to-end | Frida: hook `0040b400`, log `selector+0x2c` per tick with no input. Expect `stand` → `rest` after 19–21 s, and the request `ac17`/`ac18` |
| V6 | Approach path end-to-end | Frida: `PostMessage` WM_ACTIVATE to the main frame (or `SetForegroundWindow`), move the cursor ±400 px, log `RequestMotion` args (`00409ef0`: name, steer) and `ctl+0x10/0x18/0x20` per tick |

Everything else in this file is `RESOLVED` at the cited addresses.

---

## 13. Address index (Behavior lane)

`0040fef0` OnIdle · `0040c0b0` Tick · `004102c0` ElapsedMs · `00410360` UpdateTargetPoint · `004102e0` SetFollowMode · `00410280` PopLastKey · `00410340` SetLastKey · `004102a0` TargetPoint · `0040b270` Selector::Load · `0040b400` Select · `0040b490` ResetDesire · `0040b4a0` DisableApproach · `0040b4b0` OnMotionEnd · `00401490`/`004014a0` Stand · `00402990`/`00402a40`/`00402c10`/`00402c30` Approach · `004051a0`/`00405220`/`00405340` Tricks · `004075e0`/`004076d0` Rest · `0040ae80` SensorMap::Load · `00402d40` key sensor · `004079a0` mouse sensor · `0040a0f0` RelToPoint · `00405540`/`004055f0` window sensor (dead) · `00408f30` `.mot` load · `0040a320…0040a4f0` tokenizer · `0040a230` SetMotion · `00409ef0` RequestMotion · `00409b60` Step · `0041326a` `_CIfmod` · `0040b8e0` `.tbd` Load · `00410020` LoadCharacter · `0040f9a0` InitInstance · `0040fd10` ExitInstance · `0040d580`/`0040d610`/`0040d6b0`/`0040d750` mouse handlers · `00404460` CTBView::OnChar · `004086b0` MenuDlg::PreTranslateMessage · `00410550…004106d0`, `0040ffa0`, `0040ffe0`, `00410710…004107d0` commands · `0040a6b0` tray callback · `0040aaa0`/`0040ab50`/`0040ab80` tray · `004082b0`/`00407c00`/`00408450`/`00407df0`/`00408000`/`00408800`/`00408830` menu dialog · `004015f0`/`00401720`/`00401780`/`00401800`/`00401980` CHookWnd · `10001010` HISvHook!MsgProc · `00403de0` ~CMainFrame (end.wav) · `00410c90` CSound::Play.
