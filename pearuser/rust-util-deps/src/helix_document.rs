//! helix-core's rope, selection, motions, transactions, history and syntax behind a C ABI, for the
//! text view. Positions are chars. The caret sits between characters, as helix's point range; helix's
//! motions assume its block cursor, so each runs on the point at the head and only the new head
//! is kept.

use std::ffi::{CStr, c_char};

use crate::ffi::require;
use crate::helix_language::handed_out;
use crate::helix_syntax::{self, HelixSpan};
use helix_core::syntax::Syntax;
use helix_core::{
    ChangeSet, Range, Rope, Selection, Tendril, Transaction,
    chars::char_is_whitespace,
    doc_formatter::TextFormat,
    history::{History, State},
    line_ending::{NATIVE_LINE_ENDING, auto_detect_line_ending, line_end_char_index},
    movement::{self, Direction, Movement},
    text_annotations::TextAnnotations,
    textobject::{self, TextObject},
};

pub struct HelixDocument {
    text: Rope,
    selection: Selection,
    history: History,
    pending: Option<Pending>,
    syntax: Option<DocumentSyntax>,
    handed_out: String, // the last text handed out, valid until the next call that hands out text
    handed_out_spans: Vec<HelixSpan>, // likewise for spans
}

struct DocumentSyntax {
    syntax: Syntax,
    language: String,
}

/// The changes since the last commit, and the state before them.
struct Pending {
    changes: ChangeSet,
    before: State,
}

#[repr(C)]
pub struct HelixRange {
    pub anchor: usize,
    pub head: usize,
}

#[repr(C)]
pub struct HelixText {
    pub pointer: *const u8,
    pub length: usize,
}

#[repr(C)]
pub struct HelixSpans {
    pub pointer: *const HelixSpan,
    pub length: usize,
}

#[repr(i32)]
#[derive(Clone, Copy)]
pub enum HelixMotion {
    CharacterLeft,
    CharacterRight,
    LineUp,
    LineDown,
    WordStartPrevious,
    WordStartNext,
    WordEndNext,
    ParagraphPrevious,
    ParagraphNext,
    LineStart,
    LineFirstNonWhitespace,
    LineEnd,
    DocumentStart,
    DocumentEnd,
}

impl HelixDocument {
    /// The range a caret at range's head reaches: its head is the new caret, its
    /// old_visual_position the column kept through line moves.
    fn reached(&self, range: Range, motion: HelixMotion, count: usize) -> Range {
        let slice = self.text.slice(..);
        let point = Range { anchor: range.head, ..range };
        let format = TextFormat::default();
        let mut annotations = TextAnnotations::default();
        let line = slice.char_to_line(range.head);
        match motion {
            HelixMotion::CharacterLeft => movement::move_horizontally(slice, point, Direction::Backward, count, Movement::Move, &format, &mut annotations),
            HelixMotion::CharacterRight => movement::move_horizontally(slice, point, Direction::Forward, count, Movement::Move, &format, &mut annotations),
            HelixMotion::LineUp => movement::move_vertically(slice, point, Direction::Backward, count, Movement::Move, &format, &mut annotations),
            HelixMotion::LineDown => movement::move_vertically(slice, point, Direction::Forward, count, Movement::Move, &format, &mut annotations),
            HelixMotion::WordStartPrevious => movement::move_prev_word_start(slice, point, count),
            HelixMotion::WordStartNext => movement::move_next_word_start(slice, point, count),
            HelixMotion::WordEndNext => movement::move_next_word_end(slice, point, count),
            HelixMotion::ParagraphPrevious => movement::move_prev_paragraph(slice, point, count, Movement::Move),
            HelixMotion::ParagraphNext => movement::move_next_paragraph(slice, point, count, Movement::Move),
            HelixMotion::LineStart => Range::point(slice.line_to_char(line)),
            HelixMotion::LineFirstNonWhitespace => {
                let (start, end) = (slice.line_to_char(line), line_end_char_index(&slice, line));
                let offset = slice.slice(start..end).chars().position(|character| !char_is_whitespace(character));
                Range::point(offset.map_or(end, |offset| start + offset))
            }
            HelixMotion::LineEnd => Range::point(line_end_char_index(&slice, line)),
            HelixMotion::DocumentStart => Range::point(0),
            HelixMotion::DocumentEnd => Range::point(slice.len_chars()),
        }
    }

    /// Each span's text replaces it, the spans sorted and apart; a caret lands at each one's end.
    fn replace(&mut self, spans: Vec<(usize, usize, Option<Tendril>)>) {
        let mut shift = 0isize;
        let carets: Vec<Range> = spans
            .iter()
            .map(|(from, to, text)| {
                let inserted = text.as_ref().map_or(0, |text| text.chars().count()) as isize;
                let end = *from as isize + shift + inserted;
                shift += inserted - (to - from) as isize;
                Range::point(end as usize)
            })
            .collect();
        let primary = self.selection.primary_index().min(carets.len() - 1);
        let transaction = Transaction::change(&self.text, spans.into_iter()).with_selection(Selection::new(carets.into_iter().collect(), primary));
        let pending = self.pending.get_or_insert_with(|| Pending {
            changes: ChangeSet::new(self.text.slice(..)),
            before: State { doc: self.text.clone(), selection: self.selection.clone() },
        });
        pending.changes = pending.changes.clone().compose(transaction.changes().clone());
        self.step(&transaction);
    }

    /// Applies transaction outside the history. A syntax that cannot follow it is dropped, as
    /// helix's own documents do.
    fn step(&mut self, transaction: &Transaction) {
        let before = self.text.clone();
        transaction.apply(&mut self.text);
        self.selection = transaction.selection().cloned().unwrap_or_else(|| self.selection.clone().map(transaction.changes()));
        if let Some(syntax) = &mut self.syntax {
            if syntax.syntax.update(before.slice(..), self.text.slice(..), transaction.changes(), &crate::helix_language::loader()).is_err() {
                self.syntax = None;
            }
        }
    }

    fn syntax_start(&mut self, language: &str) -> Result<(), String> {
        let syntax = helix_syntax::start(self.text.slice(..), language)?;
        self.syntax = Some(DocumentSyntax { syntax, language: language.to_string() });
        Ok(())
    }

    fn commit(&mut self) -> bool {
        let Some(pending) = self.pending.take() else {
            return false;
        };
        let transaction = Transaction::from(pending.changes).with_selection(self.selection.clone());
        self.history.commit_revision(&transaction, &pending.before);
        true
    }

    fn hand_out(&mut self, text: String) -> HelixText {
        self.handed_out = text;
        HelixText { pointer: self.handed_out.as_ptr(), length: self.handed_out.len() }
    }
}

unsafe fn document<'a>(document: *mut HelixDocument) -> &'a mut HelixDocument {
    require(!document.is_null(), "a null document");
    unsafe { &mut *document }
}

/// Bytes that are no UTF-8, or none at all, are no text.
unsafe fn text<'a>(pointer: *const u8, length: usize) -> &'a str {
    if length == 0 || pointer.is_null() {
        return "";
    }
    std::str::from_utf8(unsafe { std::slice::from_raw_parts(pointer, length) }).unwrap_or_default()
}

/// A document of text (UTF-8), its caret at the start. `helix_document_close` frees it.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn helix_document_open(text: *const u8, length: usize) -> *mut HelixDocument {
    Box::into_raw(Box::new(HelixDocument {
        text: Rope::from_str(unsafe { self::text(text, length) }),
        selection: Selection::point(0),
        history: History::default(),
        pending: None,
        syntax: None,
        handed_out: String::new(),
        handed_out_spans: Vec::new(),
    }))
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn helix_document_close(document: *mut HelixDocument) {
    require(!document.is_null(), "a null document");
    drop(unsafe { Box::from_raw(document) });
}

/// The whole text.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn helix_document_text(document: *mut HelixDocument) -> HelixText {
    let document = unsafe { self::document(document) };
    let text = document.text.to_string();
    document.hand_out(text)
}

/// The line ending the text uses most near its start; the system's for a text with none.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn helix_document_line_ending(document: *mut HelixDocument) -> HelixText {
    let ending = auto_detect_line_ending(&unsafe { self::document(document) }.text).unwrap_or(NATIVE_LINE_ENDING).as_str();
    HelixText { pointer: ending.as_ptr(), length: ending.len() }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn helix_document_char_count(document: *mut HelixDocument) -> usize {
    unsafe { self::document(document) }.text.len_chars()
}

/// One more than the line endings: a text ending in one has an empty last line.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn helix_document_line_count(document: *mut HelixDocument) -> usize {
    unsafe { self::document(document) }.text.len_lines()
}

/// The line without its line ending.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn helix_document_line(document: *mut HelixDocument, line: usize) -> HelixText {
    let document = unsafe { self::document(document) };
    require(line < document.text.len_lines(), "a line past the last");
    let slice = document.text.slice(..);
    let text = slice.slice(slice.line_to_char(line)..line_end_char_index(&slice, line)).to_string();
    document.hand_out(text)
}

/// The char a line starts at.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn helix_document_line_start(document: *mut HelixDocument, line: usize) -> usize {
    let text = &unsafe { self::document(document) }.text;
    require(line < text.len_lines(), "a line past the last");
    text.line_to_char(line)
}

/// The line a char is on; the last line past the end.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn helix_document_line_of(document: *mut HelixDocument, position: usize) -> usize {
    let text = &unsafe { self::document(document) }.text;
    text.char_to_line(position.min(text.len_chars()))
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn helix_document_range_count(document: *mut HelixDocument) -> usize {
    unsafe { self::document(document) }.selection.len()
}

/// Ranges are sorted and apart.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn helix_document_range(document: *mut HelixDocument, index: usize) -> HelixRange {
    let ranges = unsafe { self::document(document) }.selection.ranges();
    require(index < ranges.len(), "a range past the last");
    let range = ranges[index];
    HelixRange { anchor: range.anchor, head: range.head }
}

/// The range the view follows.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn helix_document_primary(document: *mut HelixDocument) -> usize {
    unsafe { self::document(document) }.selection.primary_index()
}

/// The ranges' text, joined by newlines.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn helix_document_selected_text(document: *mut HelixDocument) -> HelixText {
    let document = unsafe { self::document(document) };
    let slice = document.text.slice(..);
    let text = document.selection.fragments(slice).collect::<Vec<_>>().join("\n");
    document.hand_out(text)
}

/// One range, both ends held inside the text.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn helix_document_select(document: *mut HelixDocument, anchor: usize, head: usize) {
    let document = unsafe { self::document(document) };
    let end = document.text.len_chars();
    document.selection = Selection::single(anchor.min(end), head.min(end));
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn helix_document_select_all(document: *mut HelixDocument) {
    let document = unsafe { self::document(document) };
    document.selection = Selection::single(0, document.text.len_chars());
}

/// The word the char at position is in; a caret there past the end.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn helix_document_select_word(document: *mut HelixDocument, position: usize) {
    let document = unsafe { self::document(document) };
    let slice = document.text.slice(..);
    if position >= slice.len_chars() {
        document.selection = Selection::point(slice.len_chars());
        return;
    }
    let word = textobject::textobject_word(slice, Range::point(position), TextObject::Inside, 1, false);
    document.selection = Selection::single(word.anchor, word.head);
}

/// Each range becomes a caret where motion takes its head.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn helix_document_move(document: *mut HelixDocument, motion: HelixMotion, count: usize) {
    let document = unsafe { self::document(document) };
    document.selection = document.selection.clone().transform(|range| {
        let reached = document.reached(range, motion, count);
        Range { anchor: reached.head, ..reached }
    });
}

/// Each range's head goes where motion takes it; its anchor stays.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn helix_document_extend(document: *mut HelixDocument, motion: HelixMotion, count: usize) {
    let document = unsafe { self::document(document) };
    document.selection = document.selection.clone().transform(|range| Range { anchor: range.anchor, ..document.reached(range, motion, count) });
}

/// Text (UTF-8) replaces each range, a caret after it.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn helix_document_insert(document: *mut HelixDocument, text: *const u8, length: usize) {
    let document = unsafe { self::document(document) };
    let text: Tendril = unsafe { self::text(text, length) }.into();
    let spans = document.selection.ranges().iter().map(|range| (range.from(), range.to(), Some(text.clone()))).collect();
    document.replace(spans);
}

/// Each range's text goes; a caret's, the text between it and where motion takes it. false when
/// nothing went.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn helix_document_delete(document: *mut HelixDocument, motion: HelixMotion, count: usize) -> bool {
    let document = unsafe { self::document(document) };
    let mut reaches: Vec<(usize, usize)> = document
        .selection
        .ranges()
        .iter()
        .map(|range| match range.is_empty() {
            true => {
                let reached = document.reached(*range, motion, count).head;
                (range.head.min(reached), range.head.max(reached))
            }
            false => (range.from(), range.to()),
        })
        .collect();
    reaches.sort_unstable();
    let mut spans: Vec<(usize, usize)> = Vec::new();
    for (from, to) in reaches {
        match spans.last_mut() {
            Some(last) if from < last.1 => last.1 = last.1.max(to),
            _ => spans.push((from, to)),
        }
    }
    if spans.iter().all(|(from, to)| from == to) {
        return false;
    }
    document.replace(spans.into_iter().map(|(from, to)| (from, to, None)).collect());
    true
}

/// The edits since the last commit become one undo step. false when there were none.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn helix_document_commit(document: *mut HelixDocument) -> bool {
    unsafe { self::document(document) }.commit()
}

/// Commits, then steps back one. false at the oldest.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn helix_document_undo(document: *mut HelixDocument) -> bool {
    let document = unsafe { self::document(document) };
    document.commit();
    let Some(transaction) = document.history.undo().cloned() else {
        return false;
    };
    document.step(&transaction);
    true
}

/// Commits, then steps forward one. false at the newest.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn helix_document_redo(document: *mut HelixDocument) -> bool {
    let document = unsafe { self::document(document) };
    document.commit();
    let Some(transaction) = document.history.redo().cloned() else {
        return false;
    };
    document.step(&transaction);
    true
}

/// The text becomes text (UTF-8), the caret at the start; undo starts over. A syntax starts again
/// over it, and goes when it cannot.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn helix_document_replace_whole(document: *mut HelixDocument, text: *const u8, length: usize) {
    let document = unsafe { self::document(document) };
    document.text = Rope::from_str(unsafe { self::text(text, length) });
    document.selection = Selection::point(0);
    document.history = History::default();
    document.pending = None;
    if let Some(language) = document.syntax.take().map(|syntax| syntax.language) {
        document.syntax_start(&language).ok();
    }
}

/// Parsed as the language helix's languages.toml names, in place of any syntax before. false with
/// what went wrong in problem, which helix_string_free frees; the syntax before is gone.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn helix_document_syntax_start(document: *mut HelixDocument, language: *const c_char, problem: *mut *mut c_char) -> bool {
    require(!language.is_null() && !problem.is_null(), "a null language or problem");
    let document = unsafe { self::document(document) };
    document.syntax = None;
    let language = unsafe { CStr::from_ptr(language) }.to_str().unwrap_or_default();
    match document.syntax_start(language) {
        Ok(()) => true,
        Err(said) => {
            unsafe { *problem = handed_out(said) };
            false
        }
    }
}

/// The language its syntax is of; false with none, never started or dropped.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn helix_document_syntax_language(document: *mut HelixDocument, language: *mut HelixText) -> bool {
    require(!language.is_null(), "a null language");
    let document = unsafe { self::document(document) };
    let Some(name) = document.syntax.as_ref().map(|syntax| syntax.language.clone()) else {
        return false;
    };
    unsafe { *language = document.hand_out(name) };
    true
}

/// The colored spans over lines [first, last), in order and apart; none with no syntax. Valid
/// until the next call that hands out spans.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn helix_document_spans(document: *mut HelixDocument, first: usize, last: usize) -> HelixSpans {
    let document = unsafe { self::document(document) };
    document.handed_out_spans = match &document.syntax {
        Some(syntax) => helix_syntax::spans(&syntax.syntax, document.text.slice(..), first, last),
        None => Vec::new(),
    };
    HelixSpans { pointer: document.handed_out_spans.as_ptr(), length: document.handed_out_spans.len() }
}
