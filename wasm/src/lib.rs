//! 1:1 port of the Swift core (`Sources/{Assets,Anim,Render,Behavior,Pipeline}`).
//!
//! The Swift code already matches the original Windows binary, so every float width,
//! summation order and rounding point here is deliberate. Do not "simplify" arithmetic
//! without re-running `tests/oracle_parity.rs` and `tests/wasm_parity.ts`.

pub mod anim;
pub mod assets;
pub mod behavior;
pub mod host;
pub mod motion;
pub mod pipeline;
pub mod render;

#[cfg(target_arch = "wasm32")]
mod ffi;

/// Parsers and constructors report a short static reason; the ABI only needs non-zero.
pub type Result<T> = core::result::Result<T, &'static str>;

/// Looks up a value by name. The tables hold a few dozen entries, so a linear scan is
/// cheaper in code size than a map.
pub(crate) fn find<'a, V>(table: &'a [(String, V)], name: &str) -> Option<&'a V> {
    table.iter().find(|(n, _)| n == name).map(|(_, v)| v)
}

/// Dictionary-style insert: the last write for a name wins.
pub(crate) fn insert<V>(table: &mut Vec<(String, V)>, name: &str, value: V) {
    match table.iter_mut().find(|(n, _)| n == name) {
        Some(entry) => entry.1 = value,
        None => table.push((name.to_owned(), value)),
    }
}
