//! The C ABI of `ABI.md`. Compiled for wasm32 only: pointers cross it as `u32`.

use std::alloc::{alloc as raw_alloc, dealloc as raw_dealloc, Layout};
use std::cell::RefCell;

use crate::host::Host;
use crate::Result;

thread_local! {
    static HOST: RefCell<Host> = RefCell::new(Host::default());
}

fn with<T>(f: impl FnOnce(&mut Host) -> T) -> T {
    HOST.with(|host| f(&mut host.borrow_mut()))
}

fn status(result: Result<()>) -> i32 {
    i32::from(result.is_err())
}

/// # Safety
/// `ptr..ptr+len` must be a buffer the caller filled, normally one from `alloc`.
unsafe fn bytes<'a>(ptr: u32, len: u32) -> &'a [u8] {
    if len == 0 {
        &[]
    } else {
        std::slice::from_raw_parts(ptr as *const u8, len as usize)
    }
}

const ALIGN: usize = 8;

#[no_mangle]
pub extern "C" fn alloc(len: u32) -> u32 {
    match Layout::from_size_align(len.max(1) as usize, ALIGN) {
        // SAFETY: the layout has a non-zero size.
        Ok(layout) => unsafe { raw_alloc(layout) as u32 },
        Err(_) => 0,
    }
}

#[no_mangle]
pub extern "C" fn dealloc(ptr: u32, len: u32) {
    if let Ok(layout) = Layout::from_size_align(len.max(1) as usize, ALIGN) {
        if ptr != 0 {
            // SAFETY: the ABI requires `ptr`/`len` to come from one `alloc` call.
            unsafe { raw_dealloc(ptr as *mut u8, layout) }
        }
    }
}

#[no_mangle]
pub extern "C" fn load_bac(ptr: u32, len: u32) -> i32 {
    status(with(|h| h.load_bac(unsafe { bytes(ptr, len) })))
}

#[no_mangle]
pub extern "C" fn load_bmp(slot: u32, ptr: u32, len: u32) -> i32 {
    status(with(|h| h.load_bmp(slot, unsafe { bytes(ptr, len) })))
}

#[no_mangle]
pub extern "C" fn load_tbd(ptr: u32, len: u32) -> i32 {
    status(with(|h| h.load_tbd(unsafe { bytes(ptr, len) })))
}

#[no_mangle]
pub extern "C" fn load_mot(ptr: u32, len: u32) -> i32 {
    status(with(|h| h.load_mot(unsafe { bytes(ptr, len) })))
}

#[no_mangle]
pub extern "C" fn load_tra(name_ptr: u32, name_len: u32, data_ptr: u32, data_len: u32) -> i32 {
    status(with(|h| {
        h.load_tra(unsafe { bytes(name_ptr, name_len) }, unsafe { bytes(data_ptr, data_len) })
    }))
}

#[no_mangle]
pub extern "C" fn init_engine(size_step: i32, seed: u32, screen_w: i32, screen_h: i32) -> i32 {
    status(with(|h| h.init_engine(size_step, seed, screen_w, screen_h)))
}

#[no_mangle]
pub extern "C" fn set_input(
    now_ms_lo: u32,
    now_ms_hi: u32,
    active: i32,
    has_cursor: i32,
    cursor_x: f64,
    cursor_y: f64,
    dragging: i32,
    drag_x: f64,
    drag_y: f64,
    screen_w: i32,
    screen_h: i32,
) {
    with(|h| {
        h.set_input(
            (now_ms_hi as u64) << 32 | now_ms_lo as u64,
            active != 0,
            (has_cursor != 0).then_some((cursor_x, cursor_y)),
            dragging != 0,
            (drag_x, drag_y),
            screen_w,
            screen_h,
        )
    })
}

#[no_mangle]
pub extern "C" fn push_trick_command(ascii: u32) {
    with(|h| h.push_trick_command(ascii))
}

#[no_mangle]
pub extern "C" fn push_char(ascii: u32) {
    with(|h| h.push_char(ascii))
}

#[no_mangle]
pub extern "C" fn request_size_step(step: i32) {
    with(|h| h.request_size_step(step))
}

#[no_mangle]
pub extern "C" fn step() -> u32 {
    with(Host::step)
}

#[no_mangle]
pub extern "C" fn sprite_rgba_ptr() -> u32 {
    with(|h| h.sprite_rgba().as_ptr() as u32)
}

#[no_mangle]
pub extern "C" fn sprite_width() -> i32 {
    with(|h| h.sprite_size().0)
}

#[no_mangle]
pub extern "C" fn sprite_height() -> i32 {
    with(|h| h.sprite_size().1)
}

#[no_mangle]
pub extern "C" fn sprite_origin_x() -> i32 {
    with(|h| h.sprite_origin().0)
}

#[no_mangle]
pub extern "C" fn sprite_origin_y() -> i32 {
    with(|h| h.sprite_origin().1)
}

#[no_mangle]
pub extern "C" fn character_x() -> f64 {
    with(|h| h.character().0)
}

#[no_mangle]
pub extern "C" fn character_y() -> f64 {
    with(|h| h.character().1)
}

#[no_mangle]
pub extern "C" fn hit_test(local_x: i32, local_y: i32) -> i32 {
    with(|h| i32::from(h.hit_test(local_x, local_y)))
}

#[no_mangle]
pub extern "C" fn size_step() -> i32 {
    with(|h| h.size_step())
}

#[no_mangle]
pub extern "C" fn take_sound_ptr() -> u32 {
    with(|h| h.sound().as_ptr() as u32)
}

#[no_mangle]
pub extern "C" fn take_sound_len() -> u32 {
    with(|h| h.sound().len() as u32)
}
