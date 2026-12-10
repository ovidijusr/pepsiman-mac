# W0b oracle feasibility probe: PASS

Date: 2026-12-10, rit10-desktop, Python 3.13.14, frida 17.19.0.

## Findings (final run)
| item | result |
|---|---|
| PID | 89524 |
| Alive for full 15 s | yes, no crash, no message box, no CD check |
| Exit code | 0, from our own TerminateProcess at the deadline (not a self-exit) |
| Session / desktop | session 0, service window station, private desktop `pepsiprobe-*` |
| Frida | attached cleanly to the suspended 32-bit process; hooks live before the first game instruction |
| Cleanup | 0 `blue pepsi.exe` left; desktop confirmed gone; no file in `run\` changed |

## What the program is
An MFC desktop mascot drawn with GDI, not a DirectDraw game.

Windows (all report `visible=0`):
- `Afx:400000:0:10003:0:0`, 44x132 at (83,-117): the mascot-sized window
- `Afx:400000:b:...` "Untitled - Pepsiman", 256x256 at (8192,8192): off-screen main frame
- `#32770` "Pepsiman New Blue Model", 198x98, buttons T1..T12 (purpose not tested)
- `HIScreenSaverNotify`, plus two toolbar/tray helper windows

## Blit path
Per tick, through an 800x500 back buffer at origin (0,0):
SRCCOPY (restore) -> SRCAND (8bpp mask) -> SRCPAINT (8bpp sprite) -> SRCCOPY to the window DC.
- 318 window presents in about 15 s, so roughly 21 fps
- About 1060 `timeGetTime` calls
- `StretchDIBits`: icon-sized calls only. `SetDIBitsToDevice`: not observed
- Frame size varies with pose (38x133, 44x132, 55x132, ...)

## Capture
- Use the **SRCPAINT source** (sprite on black) plus the **SRCAND source** (mask). Both are clean.
- Do **not** use the presented frame or the whole back buffer: they show smeared trails.
  Likely cause (inferred, not proven): no background repaint on the hidden desktop.
- `PrintWindow` produced nothing: no window is visible, so there was nothing to capture.
- `probe_frame.png`: clean 38x133 sprite. All layers are in `probe_frames/`.

## Safety guards (keep these)
`hooks.js` denies registry writes/creates/deletes, `ChangeDisplaySettings*`, setting
`SystemParametersInfo*` calls, `Shell_NotifyIcon*` and `ShellExecute*`.
Only `Shell_NotifyIconA` was actually attempted. The exe does import registry-write APIs,
so other code paths may use them.

## Open limits (not blockers)
- No input was sent; T1..T12, the menus and other animations are untested.
- `timeGetTime` was only counted. A deterministic oracle would need to replace it.
- Sampling was one set of layers per 1.5 s; per-tick capture needs the throttle removed.
- Session 0 has no real desktop, so window-position behaviour may differ from an interactive session.

## Rerun
`probe.py` + `hooks.js` (copied to `C:\Users\ovis1\pepsi\probe\`):
`ssh -o BatchMode=yes rit10-desktop "python C:\Users\ovis1\pepsi\probe\probe.py"`
Hard 15 s lifetime, kill-on-close job object, 20 s watchdog. Last log: `probe.log`.
