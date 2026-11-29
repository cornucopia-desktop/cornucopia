//! The between-characters caret over helix's block-cursor motions (ws.md Workstream H): what a
//! helix pin bump can break.

use pearuser_rust_util_deps::helix_document::*;

struct Document(*mut HelixDocument);

impl Document {
    fn open(text: &str) -> Self {
        Self(unsafe { helix_document_open(text.as_ptr(), text.len()) })
    }
    fn text(&self) -> String {
        let text = unsafe { helix_document_text(self.0) };
        String::from_utf8(unsafe { std::slice::from_raw_parts(text.pointer, text.length) }.to_vec()).unwrap()
    }
    fn line(&self, line: usize) -> String {
        let text = unsafe { helix_document_line(self.0, line) };
        String::from_utf8(unsafe { std::slice::from_raw_parts(text.pointer, text.length) }.to_vec()).unwrap()
    }
    fn range(&self) -> (usize, usize) {
        let range = unsafe { helix_document_range(self.0, helix_document_primary(self.0)) };
        (range.anchor, range.head)
    }
    fn caret(&self, position: usize) {
        unsafe { helix_document_select(self.0, position, position) }
    }
    fn moved(&self, motion: HelixMotion) -> (usize, usize) {
        unsafe { helix_document_move(self.0, motion, 1) };
        self.range()
    }
    fn extended(&self, motion: HelixMotion) -> (usize, usize) {
        unsafe { helix_document_extend(self.0, motion, 1) };
        self.range()
    }
    fn insert(&self, text: &str) {
        unsafe { helix_document_insert(self.0, text.as_ptr(), text.len()) }
    }
}

impl Drop for Document {
    fn drop(&mut self) {
        unsafe { helix_document_close(self.0) }
    }
}

#[test]
fn word_motions_land_between_characters() {
    let document = Document::open("foo bar baz");
    assert_eq!(document.moved(HelixMotion::WordStartNext), (4, 4), "|foo to |bar");
    document.caret(0);
    assert_eq!(document.moved(HelixMotion::WordEndNext), (3, 3), "|foo to foo|");
    document.caret(3);
    assert_eq!(document.moved(HelixMotion::WordEndNext), (7, 7), "foo| to bar|, as helix's insert-mode delete_word_forward reaches");
    document.caret(6);
    assert_eq!(document.moved(HelixMotion::WordStartPrevious), (4, 4), "ba|r to |bar");
    assert_eq!(document.moved(HelixMotion::WordStartPrevious), (0, 0), "|bar to |foo");
}

#[test]
fn shift_keeps_the_anchor_and_a_plain_move_leaves_a_caret() {
    let document = Document::open("foo bar");
    assert_eq!(document.extended(HelixMotion::WordStartNext), (0, 4));
    assert_eq!(document.extended(HelixMotion::CharacterLeft), (0, 3));
    assert_eq!(document.moved(HelixMotion::CharacterRight), (4, 4));
    assert_eq!(document.extended(HelixMotion::DocumentStart), (4, 0));
}

#[test]
fn a_line_move_keeps_its_column_past_a_short_line() {
    let document = Document::open("abcdef\nx\nabcdef");
    document.caret(5);
    assert_eq!(document.moved(HelixMotion::LineDown), (8, 8), "x|");
    assert_eq!(document.moved(HelixMotion::LineDown), (14, 14), "abcde|f");
}

#[test]
fn line_end_stops_before_the_line_ending() {
    let document = Document::open("ab\r\ncd");
    assert_eq!(document.moved(HelixMotion::LineEnd), (2, 2));
    assert_eq!(document.line(0), "ab");
}

#[test]
fn delete_takes_the_selection_else_up_to_the_motion() {
    let document = Document::open("foo bar");
    document.caret(3);
    assert!(unsafe { helix_document_delete(document.0, HelixMotion::CharacterLeft, 1) });
    assert_eq!((document.text().as_str(), document.range()), ("fo bar", (2, 2)));
    unsafe { helix_document_select(document.0, 3, 6) };
    assert!(unsafe { helix_document_delete(document.0, HelixMotion::CharacterLeft, 1) });
    assert_eq!((document.text().as_str(), document.range()), ("fo ", (3, 3)));
    document.caret(0);
    assert!(!unsafe { helix_document_delete(document.0, HelixMotion::CharacterLeft, 1) });
}

#[test]
fn typing_replaces_the_selection() {
    let document = Document::open("foo bar");
    unsafe { helix_document_select(document.0, 4, 7) };
    document.insert("baz");
    assert_eq!((document.text().as_str(), document.range()), ("foo baz", (7, 7)));
}

#[test]
fn undo_steps_back_one_commit_at_a_time() {
    let document = Document::open("");
    document.insert("a");
    document.insert("b");
    assert!(unsafe { helix_document_commit(document.0) });
    document.insert("c");
    assert!(unsafe { helix_document_undo(document.0) });
    assert_eq!((document.text().as_str(), document.range()), ("ab", (2, 2)));
    assert!(unsafe { helix_document_undo(document.0) });
    assert_eq!(document.text(), "");
    assert!(!unsafe { helix_document_undo(document.0) });
    assert!(unsafe { helix_document_redo(document.0) });
    assert_eq!((document.text().as_str(), document.range()), ("ab", (2, 2)));
}
