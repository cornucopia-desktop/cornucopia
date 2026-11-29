//! The queries pearuser carries are the only ones read for their languages (ws.md Workstream H):
//! a helix runtime folder never shadows them. One test in its own binary: helix-loader reads
//! HELIX_RUNTIME once.

use helix_loader::grammar::load_runtime_file;
use std::io::ErrorKind;

const PINNED_RUST: &str = include_str!("../../vendor/helix/runtime/queries/rust/highlights.scm");
const FROM_A_FOLDER: &str = "; from a folder\n";

#[test]
fn a_carried_language_never_reads_a_runtime_folder() {
    let runtime = std::env::temp_dir().join(format!("pearuser-carried-queries-{}", std::process::id()));
    for language in ["rust", "pearuser-not-carried"] {
        let folder = runtime.join("queries").join(language);
        std::fs::create_dir_all(&folder).unwrap();
        for kind in ["highlights.scm", "tags.scm"] {
            std::fs::write(folder.join(kind), FROM_A_FOLDER).unwrap();
        }
    }
    unsafe { std::env::set_var("HELIX_RUNTIME", &runtime) };
    pearuser_rust_util_deps::helix_language::loader();

    let rust = load_runtime_file("rust", "highlights.scm");
    let rust_tags = load_runtime_file("rust", "tags.scm");
    let not_carried = load_runtime_file("pearuser-not-carried", "highlights.scm");
    std::fs::remove_dir_all(&runtime).unwrap();

    assert_eq!(rust.unwrap(), PINNED_RUST);
    assert_eq!(rust_tags.unwrap_err().kind(), ErrorKind::NotFound, "a kind not carried is not read from a folder either");
    assert_eq!(not_carried.unwrap(), FROM_A_FOLDER, "a language not carried, as a user's own, still is");
}
