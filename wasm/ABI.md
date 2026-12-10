# PepsiWasm ABI Contract (`pepsi_wasm.wasm`)

Zero-bindgen `wasm32-unknown-unknown` C-ABI exported from `wasm/` and consumed by `web/`.
All coordinates are desktop top-left origin, Y-down, CSS pixels (`1:1` with original integer sprite pixels, rendered with `image-rendering: pixelated`).

## 1. Memory Allocation
- `alloc(len: u32) -> u32` (pointer in Wasm linear memory)
- `dealloc(ptr: u32, len: u32)`

## 2. One-Time Asset Loading (return `0` on success, non-zero error code on failure)
- `load_bac(ptr: u32, len: u32) -> i32`
- `load_bmp(slot: u32, ptr: u32, len: u32) -> i32` (`slot = 0` for `pepsi(blue).bmp`, `slot = 1` for `pepsi(blue)2.bmp`)
- `load_tbd(ptr: u32, len: u32) -> i32`
- `load_mot(ptr: u32, len: u32) -> i32`
- `load_tra(name_ptr: u32, name_len: u32, data_ptr: u32, data_len: u32) -> i32` (`name` is lowercased clip stem, e.g. `"ac16"`)
- `init_engine(size_step: i32, seed: u32, screen_w: i32, screen_h: i32) -> i32`

## 3. Per-Tick Input & Simulation (29.17 Hz = `60 / 1.75` ms)
- `set_input(now_ms_lo: u32, now_ms_hi: u32, active: i32, has_cursor: i32, cursor_x: f64, cursor_y: f64, dragging: i32, drag_x: f64, drag_y: f64, screen_w: i32, screen_h: i32)`
- `push_trick_command(ascii: u32)` — trick command (`s,t,b,h,k,w,m,v,c`), plays `pusyu` and disables Approach
- `push_char(ascii: u32)` — ordinary printable ASCII key (`0x20..0x7f`)
- `request_size_step(step: i32)` — clamps to `1..5` (`1.4, 1.8, 2.0, 2.2, 2.5`)
- `step() -> u32` — returns bitmask:
  - bit 0 (`1`): `rendered` — `sprite_rgba_ptr()` updated
  - bit 1 (`2`): `moved` — `sprite_origin_x/y()` updated
  - bit 2 (`4`): `sound_ready` — call `take_sound_ptr()` / `take_sound_len()`
  - bit 3 (`8`): `size_changed` — call `size_step()`

## 4. Zero-Copy Frame & State Getters
- `sprite_rgba_ptr() -> u32` — pointer to `sprite_width() * sprite_height() * 4` bytes of straight RGBA8888 (alpha `0` = transparent, `255` = opaque)
- `sprite_width() -> i32`
- `sprite_height() -> i32`
- `sprite_origin_x() -> i32` — top-left X in desktop pixels
- `sprite_origin_y() -> i32` — top-left Y in desktop pixels
- `character_x() -> f64`
- `character_y() -> f64`
- `hit_test(local_x: i32, local_y: i32) -> i32` — `1` if opaque pixel at `(local_x, local_y)`, else `0`
- `size_step() -> i32`
- `take_sound_ptr() -> u32` — UTF-8 lowercased WAV stem (e.g. `"start"`, `"pusyu"`, `"ac8"`, `"end"`)
- `take_sound_len() -> u32`
