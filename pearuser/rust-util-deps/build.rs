//! The helix pin's queries, carried in the binary (ws.md Workstream H): only the kinds the editor
//! reads, as a table for helix_loader::grammar::initialize_carried_queries.

use std::fmt::Write;
use std::path::Path;

const KINDS: [&str; 5] = ["highlights.scm", "injections.scm", "locals.scm", "indents.scm", "textobjects.scm"];

fn main() {
    let queries = Path::new(env!("CARGO_MANIFEST_DIR")).join("../vendor/helix/runtime/queries").canonicalize().expect("vendor/helix is fetched by download-deps.sh");
    println!("cargo:rerun-if-changed={}", queries.display());
    let mut languages: Vec<_> = std::fs::read_dir(&queries).expect("helix's queries").map(|entry| entry.expect("a queries entry").path()).collect();
    languages.sort();
    let mut table = String::from("pub static CARRIED_QUERIES: helix_loader::grammar::CarriedQueries = &[\n");
    for folder in languages {
        let language = folder.file_name().unwrap().to_str().expect("a language name in UTF-8");
        write!(table, "    ({language:?}, &[").unwrap();
        for kind in KINDS {
            let file = folder.join(kind);
            if file.exists() {
                write!(table, "({kind:?}, include_str!({:?})), ", file.to_str().expect("a query path in UTF-8")).unwrap();
            }
        }
        table.push_str("]),\n");
    }
    table.push_str("];\n");
    std::fs::write(Path::new(&std::env::var("OUT_DIR").unwrap()).join("carried_queries.rs"), table).unwrap();
}
