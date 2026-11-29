//! pearuser's Rust deps in one staticlib, so the Rust std is linked once (ws.md decision 11).

mod ffi;
mod finder_count;
mod fuzzy;
pub mod helix_document;
pub mod helix_language;
mod hz;
pub use fff_c;
