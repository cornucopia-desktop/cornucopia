//! Selection by the syntax tree (ws.md Workstream H): helix's expand, shrink, siblings and
//! textobjects over a Lua text. One test in its own binary: it fetches and builds Lua's grammar
//! into a scratch helix runtime, which helix-loader picks once.

use std::ffi::{CString, c_char};

use pearuser_rust_util_deps::helix_document::*;
use pearuser_rust_util_deps::helix_language::{helix_grammar_build, helix_languages_reload, helix_string_free};

const TEXT: &str = "local function add(first, second)\n    return first + second\nend\n";

struct Document(*mut HelixDocument);

impl Document {
    fn open(text: &str) -> Self {
        Self(unsafe { helix_document_open(text.as_ptr(), text.len()) })
    }
    fn selected(&self) -> String {
        let text = unsafe { helix_document_selected_text(self.0) };
        String::from_utf8(unsafe { std::slice::from_raw_parts(text.pointer, text.length) }.to_vec()).unwrap()
    }
    fn caret_at(&self, found: &str) {
        let at = TEXT[..TEXT.find(found).unwrap()].chars().count();
        unsafe { helix_document_select(self.0, at, at) };
    }
    fn step(&self, step: HelixSyntaxStep) -> HelixSelecting {
        unsafe { helix_document_syntax_step(self.0, step) }
    }
    fn object(&self, object: HelixObject, part: HelixObjectPart) -> HelixSelecting {
        unsafe { helix_document_select_object(self.0, object, part) }
    }
}

impl Drop for Document {
    fn drop(&mut self) {
        unsafe { helix_document_close(self.0) }
    }
}

/// Built into config, a scratch XDG_CONFIG_HOME.
fn lua_built(config: &std::path::Path) {
    unsafe {
        std::env::remove_var("CARGO_MANIFEST_DIR");
        std::env::set_var("XDG_CONFIG_HOME", config);
    }
    let grammar = CString::new("lua").unwrap();
    let mut problem: *mut c_char = std::ptr::null_mut();
    let built = unsafe { helix_grammar_build(grammar.as_ptr(), &mut problem) };
    if !problem.is_null() {
        let said = unsafe { std::ffi::CStr::from_ptr(problem) }.to_string_lossy().into_owned();
        unsafe { helix_string_free(problem) };
        panic!("cannot build lua: {said}");
    }
    assert!(!matches!(built, pearuser_rust_util_deps::helix_language::HelixGrammarBuild::Failed));
    helix_languages_reload();
}

#[test]
fn the_syntax_tree_selects() {
    let plain = Document::open("f(a, (b))");
    unsafe { helix_document_select(plain.0, 6, 6) };
    assert_eq!(plain.object(HelixObject::Function, HelixObjectPart::Around), HelixSelecting::NoSyntax);
    assert_eq!(plain.step(HelixSyntaxStep::Expand), HelixSelecting::NoSyntax);
    assert_eq!(plain.object(HelixObject::Pair, HelixObjectPart::Inside), HelixSelecting::Changed, "a pair needs no syntax");
    assert_eq!(plain.selected(), "b");
    assert_eq!(plain.object(HelixObject::Pair, HelixObjectPart::Around), HelixSelecting::Changed);
    assert_eq!(plain.selected(), "(b)");

    let config = std::env::temp_dir().join(format!("pearuser-helix-objects-{}", std::process::id()));
    lua_built(&config);
    let document = Document::open(TEXT);
    let language = CString::new("lua").unwrap();
    let mut problem: *mut c_char = std::ptr::null_mut();
    assert!(unsafe { helix_document_syntax_start(document.0, language.as_ptr(), &mut problem) });

    document.caret_at("second\n");
    assert_eq!(document.object(HelixObject::Function, HelixObjectPart::Around), HelixSelecting::Changed);
    assert_eq!(document.selected(), TEXT.trim_end(), "around a function is the whole of it");
    document.caret_at("second)");
    assert_eq!(document.object(HelixObject::Parameter, HelixObjectPart::Inside), HelixSelecting::Changed);
    assert_eq!(document.selected(), "second");
    assert_eq!(document.object(HelixObject::Test, HelixObjectPart::Inside), HelixSelecting::Unchanged, "lua has no test objects");

    document.caret_at("first +");
    assert_eq!(document.step(HelixSyntaxStep::Expand), HelixSelecting::Changed);
    assert_eq!(document.selected(), "first");
    assert_eq!(document.step(HelixSyntaxStep::Expand), HelixSelecting::Changed);
    assert_eq!(document.selected(), "first + second");
    assert_eq!(document.step(HelixSyntaxStep::Shrink), HelixSelecting::Changed);
    assert_eq!(document.selected(), "first", "a shrink goes back to the selection before the expand");
    assert_eq!(document.step(HelixSyntaxStep::NextSibling), HelixSelecting::Changed);
    assert_eq!(document.selected(), "+");
    assert_eq!(document.step(HelixSyntaxStep::PreviousSibling), HelixSelecting::Changed);
    assert_eq!(document.selected(), "first");

    document.step(HelixSyntaxStep::Expand);
    document.caret_at("return");
    document.step(HelixSyntaxStep::Shrink);
    assert_ne!(document.selected(), "first", "a caret moved away is not taken back to an old expand");
    std::fs::remove_dir_all(&config).unwrap();
}
