//! helix's Syntax behind the document's C ABI, and the carried queries it reads.

use std::ffi::{CStr, CString, c_char};

use pearuser_rust_util_deps::helix_document::*;
use pearuser_rust_util_deps::helix_language::{helix_string_free, loader};

#[test]
fn an_inheriting_query_takes_the_carried_ones_it_names() {
    loader();
    let typescript = helix_core::syntax::read_query("typescript", "highlights.scm");
    let ecma = include_str!("../../vendor/helix/runtime/queries/ecma/highlights.scm");
    assert!(typescript.contains(ecma), "typescript inherits ecma");
}

#[test]
fn a_language_helix_does_not_name_starts_no_syntax() {
    let text = "fn main() {}";
    let document = unsafe { helix_document_open(text.as_ptr(), text.len()) };
    let language = CString::new("pearuser-no-such-language").unwrap();
    let mut problem: *mut c_char = std::ptr::null_mut();
    assert!(!unsafe { helix_document_syntax_start(document, language.as_ptr(), &mut problem) });
    let said = unsafe { CStr::from_ptr(problem) }.to_str().unwrap().to_string();
    unsafe { helix_string_free(problem) };
    assert!(said.contains("pearuser-no-such-language"), "{said}");

    let mut name = HelixText { pointer: std::ptr::null(), length: 0 };
    assert!(!unsafe { helix_document_syntax_language(document, &mut name) });
    assert_eq!(unsafe { helix_document_spans(document, 0, usize::MAX) }.length, 0);
    unsafe { helix_document_close(document) };
}
