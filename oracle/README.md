# Oracle harness

`./run.sh` captures 300 ticks twice on `rit10-desktop`, checks that both runs are identical,
and replaces `goldens/`, `poses/` and `logs/` with the first run. It takes a few minutes
because the link is slow. Game lifetime is about 15 s (hard limit 29 s), on a private hidden
desktop with registry, INI, tray, shell and sound calls blocked.

| file | content |
|---|---|
| `harness.js` | guards, virtual clock, fixed RNG, capture |
| `capture.py` | runs on the desktop and writes one run directory |
| `verify.py` | `python3 verify.py <run> [<other run>]` |

## Data
Files are named by global tick (1-based) inside a folder named after the current motion.
All `Interpolation` blends share one folder; the `RequestMotion` events say what was requested.

- `goldens/<motion>/<tick>.png`: RGBA, cropped to the sprite's projected bounds, alpha 0 or 255.
- `poses/<motion>/<tick>.bin`: **world** matrices (`00401b50`), 47 x row-major 3x4 Float32 LE.
  - `.model.bin`: without the root node (`00401d90`), `world = root * model`.
  - `.local.bin`: the part's own matrix (`part+0x08`).
- `logs/frames.jsonl`: per frame: motion, motionFrame, stateTick, heading, x, y, bounds,
  screen origin, follow flag, chase target, texture index, root matrix.
- `logs/info.json`: part names and parents, camera matrix, scale, sub-steps, desktop size.
- `logs/palette.bgrx`: the DIB colour table (BMP colour `i` sits at index `i+1`; index 0 is the key).
- `logs/events.jsonl`: ticks (virtual and real dt, sleep), rand, sounds, motion requests,
  texture changes, hook setup, blocked calls. Real dt includes harness overhead.

## Fixed inputs (they shape the data)
| input | value |
|---|---|
| clock | exe import of `timeGetTime`; starts at 100000, +40 ms per tick |
| RNG | MSVC LCG, seed 1 |
| cursor | (0,0). Follow mode is on by default, so the mascot runs to the top left and idles |
| desktop | 1024x768 |
| ScreenScale | 2.5 (no `dc_pepsi(blue).ini` on the machine) |
