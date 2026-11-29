//! pearuser's Rust deps in one staticlib, so the Rust std is linked once (ws.md decision 11).

mod finder_count;
mod fuzzy;
mod hz;
// (hole helix-text-ffi :tags editor :sev gap) no C interface over helix-core's rope, selection, motions, transactions and history, nor the point caret over its block-cursor motions.
pub use fff_c;
