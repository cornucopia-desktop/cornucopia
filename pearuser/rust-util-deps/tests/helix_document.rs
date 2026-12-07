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
    fn select(&self, anchor: usize, head: usize) {
        unsafe { helix_document_select(self.0, anchor, head) }
    }
    fn lines_moved(&self, direction: HelixLineDirection) -> bool {
        unsafe { helix_document_lines_move(self.0, direction) }
    }
    fn lines_duplicated(&self, direction: HelixLineDirection) {
        unsafe { helix_document_lines_duplicate(self.0, direction) }
    }
    fn committed(&self) -> bool {
        unsafe { helix_document_commit(self.0) }
    }
    fn undone(&self) -> bool {
        unsafe { helix_document_undo(self.0) }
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

#[test]
fn a_line_moves_with_its_caret_and_stops_at_the_ends() {
    let document = Document::open("a\nbb\ncc");
    document.caret(3);
    assert!(document.lines_moved(HelixLineDirection::Up));
    assert_eq!(document.text(), "bb\na\ncc");
    assert_eq!(document.range(), (1, 1), "the caret stays in bb, at its column");
    assert!(!document.lines_moved(HelixLineDirection::Up), "the first line goes no higher");
    assert_eq!(document.text(), "bb\na\ncc");
    document.caret(7);
    assert!(document.lines_moved(HelixLineDirection::Up));
    assert_eq!(document.text(), "bb\ncc\na", "the last line, which has no line ending, moves up");
    assert_eq!(document.range(), (5, 5), "the caret keeps its column 2");
    document.caret(7);
    assert!(!document.lines_moved(HelixLineDirection::Down), "the last line goes no lower");
}

#[test]
fn a_selection_over_lines_moves_as_one_block() {
    let document = Document::open("a\nb\nc\nd");
    document.select(2, 5);
    assert!(document.lines_moved(HelixLineDirection::Down));
    assert_eq!(document.text(), "a\nd\nb\nc");
    assert_eq!(document.range(), (4, 7), "the selection goes along with its lines");
}

#[test]
fn a_selected_whole_line_moves_alone() {
    let document = Document::open("a\nb\nc");
    document.select(0, 2);
    assert!(document.lines_moved(HelixLineDirection::Down), "a line selected with its line ending is one line, not two");
    assert_eq!(document.text(), "b\na\nc");
    assert_eq!(document.range(), (2, 4));
}

#[test]
fn a_line_move_keeps_crlf_line_endings() {
    let document = Document::open("a\r\nb\r\nc");
    document.caret(0);
    assert!(document.lines_moved(HelixLineDirection::Down));
    assert_eq!(document.text(), "b\r\na\r\nc");
    assert_eq!(document.range(), (3, 3));
}

#[test]
fn a_duplicate_goes_below_with_the_caret_or_above_without() {
    let document = Document::open("ab\ncd");
    document.caret(1);
    document.lines_duplicated(HelixLineDirection::Down);
    assert_eq!(document.text(), "ab\nab\ncd");
    assert_eq!(document.range(), (4, 4), "the caret goes onto the copy below");
    document.caret(7);
    document.lines_duplicated(HelixLineDirection::Up);
    assert_eq!(document.text(), "ab\nab\ncd\ncd", "the last line, which has no line ending, gets the text's");
    assert_eq!(document.range(), (7, 7), "the caret stays on the copy above");
}

#[test]
fn a_line_move_or_duplicate_is_one_undo_step() {
    let document = Document::open("a\nb");
    document.caret(0);
    document.lines_duplicated(HelixLineDirection::Down);
    document.committed();
    document.lines_moved(HelixLineDirection::Down);
    document.committed();
    assert!(document.undone());
    assert_eq!(document.text(), "a\na\nb");
    assert!(document.undone());
    assert_eq!(document.text(), "a\nb");
}

#[test]
fn indent_and_dedent_change_whole_lines_but_blank_ones() {
    let document = Document::open("a\n\nb");
    document.select(0, 4);
    unsafe { helix_document_indent(document.0, LANGUAGE) };
    assert_eq!(document.text(), "\ta\n\n\tb", "a text with no indent and no language indents by a tab");
    document.select(0, 6);
    unsafe { helix_document_dedent(document.0, LANGUAGE) };
    assert_eq!(document.text(), "a\n\nb");
}

const LANGUAGE: HelixIndent = HelixIndent { kind: HelixIndentKind::Language, width: 4 };
const FOUR_SPACES: HelixIndent = HelixIndent { kind: HelixIndentKind::Spaces, width: 4 };

#[test]
fn the_asked_indent_counts_until_the_text_has_its_own() {
    let document = Document::open("ab\ncd");
    document.caret(1);
    unsafe { helix_document_insert_indent(document.0, FOUR_SPACES) };
    assert_eq!(document.text(), "a   b\ncd", "spaces fill only to the next stop");
}

#[test]
fn a_text_indented_by_spaces_keeps_them_whatever_is_asked() {
    let document = Document::open("a {\n    b\n}\nc");
    document.caret(13);
    unsafe { helix_document_indent(document.0, HelixIndent { kind: HelixIndentKind::Tabs, width: 4 }) };
    assert_eq!(document.text(), "a {\n    b\n}\n    c");
}

#[test]
fn a_dedent_takes_one_level_of_the_asked_width() {
    let document = Document::open("\t\ta");
    document.caret(0);
    unsafe { helix_document_dedent(document.0, HelixIndent { kind: HelixIndentKind::Tabs, width: 2 }) };
    assert_eq!(document.text(), "\ta");
}

#[test]
fn a_comment_toggles_back_with_no_language() {
    let document = Document::open("a\nb");
    document.select(0, 3);
    unsafe { helix_document_comment_toggle(document.0) };
    assert_eq!(document.text(), "# a\n# b", "helix's default token for a text with no language");
    unsafe { helix_document_comment_toggle(document.0) };
    assert_eq!(document.text(), "a\nb");
}

fn found(document: &Document, query: &str) -> Vec<(usize, usize)> {
    let ranges = unsafe { helix_document_find(document.0, query.as_ptr(), query.len()) };
    if ranges.length == 0 {
        return Vec::new();
    }
    unsafe { std::slice::from_raw_parts(ranges.pointer, ranges.length) }.iter().map(|range| (range.anchor, range.head)).collect()
}

#[test]
fn find_takes_the_query_as_exact_text() {
    let document = Document::open("a.b axb (a.b)");
    assert_eq!(found(&document, "a.b"), vec![(0, 3), (9, 12)], "a period is a period, not any char");
    assert_eq!(found(&document, "(a"), vec![(8, 10)], "an open paren alone is text");
    assert_eq!(found(&document, ""), vec![]);
}

#[test]
fn find_ignores_case_until_the_query_has_a_capital() {
    let document = Document::open("Name name NAME");
    assert_eq!(found(&document, "name"), vec![(0, 4), (5, 9), (10, 14)]);
    assert_eq!(found(&document, "Name"), vec![(0, 4)]);
}

#[test]
fn find_counts_chars_not_bytes() {
    let document = Document::open("ää\nöä");
    assert_eq!(found(&document, "ä"), vec![(0, 1), (1, 2), (4, 5)]);
}

#[test]
fn find_on_a_query_not_utf8_finds_nothing() {
    let document = Document::open("abc");
    let bytes = [0xFFu8, 0xFE];
    let ranges = unsafe { helix_document_find(document.0, bytes.as_ptr(), bytes.len()) };
    assert_eq!(ranges.length, 0);
}

#[test]
fn selected_ranges_are_held_inside_the_text_and_keep_their_primary() {
    let document = Document::open("abcdef");
    let ranges = [HelixRange { anchor: 0, head: 1 }, HelixRange { anchor: 4, head: 99 }];
    unsafe { helix_document_select_ranges(document.0, ranges.as_ptr(), ranges.len(), 1) };
    assert_eq!(unsafe { helix_document_range_count(document.0) }, 2);
    assert_eq!(document.range(), (4, 6), "the primary, its head held at the end");
}
