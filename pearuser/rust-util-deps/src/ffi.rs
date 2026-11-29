//! What every C entry point checks of the pointers and indexes its caller hands it.

/// A caller that breaks the contract: says what, and aborts, as nothing may unwind into C.
pub fn require(holds: bool, what: &str) {
    if !holds {
        eprintln!("pearuser-rust-util-deps: {what}");
        std::process::abort();
    }
}
