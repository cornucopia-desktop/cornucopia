//! helix-core's rope, selection, motions, transactions, history and syntax behind a C ABI, for the
//! text view. Positions are chars. The caret sits between characters, as helix's point range; helix's
//! motions assume its block cursor, so each runs on the point at the head and only the new head
//! is kept.

use std::ffi::{CStr, c_char};

use crate::ffi::require;
use crate::helix_language::handed_out;
use crate::helix_syntax::{self, HelixSpan};
use helix_stdx::rope::{self, RopeSliceExt};
use helix_core::syntax::{Loader, Syntax, config::LanguageConfiguration};
use helix_core::{
    Change, ChangeSet, Range, Rope, RopeSlice, Selection, Tendril, Transaction,
    chars::char_is_whitespace,
    comment,
    doc_formatter::TextFormat,
    history::{History, State},
    indent::{self, IndentStyle, auto_detect_indent_style},
    line_ending::{NATIVE_LINE_ENDING, auto_detect_line_ending, line_end_char_index},
    movement::{self, Direction, Movement},
    text_annotations::TextAnnotations,
    object,
    textobject::{self, TextObject},
};

pub struct HelixDocument {
    text: Rope,
    selection: Selection,
    history: History,
    saved_revision: usize, // the history's revision as last opened or saved
    pending: Option<Pending>,
    syntax: Option<DocumentSyntax>,
    expansions: Vec<Selection>, // the selection before each expand, for shrink to go back to
    handed_out: String, // the last text handed out, valid until the next call that hands out text
    handed_out_spans: Vec<HelixSpan>, // likewise for spans
    handed_out_ranges: Vec<HelixRange>, // likewise for found ranges
    served: Option<Served>,
    fields: Option<Vec<HelixField>>, // while set, edits stay in them and the caret on them
}

/// A span a document's edits stay in, while it has fields; chars, end past the last. The caret may
/// rest on one that takes no edits. A one-line field takes no line break.
#[repr(C)]
#[derive(Clone, Copy)]
pub struct HelixField {
    pub start: usize,
    pub end: usize,
    pub takes_edits: bool,
    pub one_line: bool,
}

#[repr(C)]
pub struct HelixFields {
    pub pointer: *const HelixField,
    pub length: usize,
}

/// A language server follows the document: its changes are kept until they are sent.
pub(crate) struct Served {
    pub identifier: u64,
    pub path: std::path::PathBuf,
    unsent: Option<Unsent>,
}

/// The changes since they were last sent, and the text before them.
pub(crate) struct Unsent {
    pub before: Rope,
    pub changes: ChangeSet,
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
pub struct HelixRanges {
    pub pointer: *const HelixRange,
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

#[repr(i32)]
#[derive(Clone, Copy)]
pub enum HelixLineDirection {
    Up,
    Down,
}

/// The indent unit for a text that has no indent of its own yet.
#[repr(i32)]
#[derive(Clone, Copy)]
pub enum HelixIndent {
    Language, // its language's, else a tab: helix's
    Tabs,
    Spaces, // TAB_WIDTH of them
}

/// A step through the syntax tree from each range.
#[repr(i32)]
#[derive(Clone, Copy)]
pub enum HelixSyntaxStep {
    Expand,
    Shrink,
    NextSibling,
    PreviousSibling,
}

/// helix's textobjects, by their query capture names; Pair is the closest brackets or quotes.
#[repr(i32)]
#[derive(Clone, Copy)]
pub enum HelixObject {
    Function,
    Class,
    Parameter,
    Comment,
    Test,
    Entry,
    XmlElement,
    Pair,
}

#[repr(i32)]
#[derive(Clone, Copy)]
pub enum HelixObjectPart {
    Inside,
    Around,
}

#[repr(i32)]
#[derive(Clone, Copy, Debug, PartialEq)]
pub enum HelixSelecting {
    Changed,
    Unchanged,
    NoSyntax,
}

pub(crate) const TAB_WIDTH: usize = 4; // the columns a tab takes, whatever the language

impl HelixDocument {
    /// The range a caret at range's head reaches: its head is the new caret, its
    /// old_visual_position the column kept through line moves.
    fn reached(&self, range: Range, motion: HelixMotion, count: usize) -> Range {
        let slice = self.text.slice(..);
        let point = Range { anchor: range.head, ..range };
        let format = TextFormat { tab_width: TAB_WIDTH as u16, ..TextFormat::default() };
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
        self.record(transaction);
    }

    /// Applies transaction as part of the edits since the last commit. One that changes nothing is
    /// not recorded.
    fn record(&mut self, transaction: Transaction) {
        let transaction = match &self.fields {
            Some(fields) => clamped(&self.text, fields, transaction),
            None => transaction,
        };
        if transaction.changes().is_empty() {
            return;
        }
        let pending = self.pending.get_or_insert_with(|| Pending {
            changes: ChangeSet::new(self.text.slice(..)),
            before: State { doc: self.text.clone(), selection: self.selection.clone() },
        });
        pending.changes = pending.changes.clone().compose(transaction.changes().clone());
        self.step(&transaction);
    }

    /// Each block of lines the ranges are on, adjacent blocks joined, becomes the change edit gives
    /// for its first and last line. A range moves by its block's shift, after the changes before it.
    /// false, and nothing changes, when edit gives no change for a block.
    fn line_blocks_edit(&mut self, edit: impl Fn(RopeSlice, usize, usize) -> Option<(Change, isize)>) -> bool {
        let slice = self.text.slice(..);
        let mut changes: Vec<Change> = Vec::new();
        let mut shifts: Vec<(usize, usize, isize)> = Vec::new();
        let mut shift_before = 0isize;
        for (first, last) in self.selection.line_ranges(slice) {
            let Some((change, shift)) = edit(slice, first, last) else {
                return false;
            };
            shifts.push((first, last, shift_before + shift));
            shift_before += change.2.as_ref().map_or(0, |text| text.chars().count()) as isize - (change.1 - change.0) as isize;
            changes.push(change);
        }
        let ranges = self
            .selection
            .ranges()
            .iter()
            .map(|range| {
                let line = range.line_range(slice).0;
                let shift = shifts.iter().find(|(first, last, _)| (*first..=*last).contains(&line)).map_or(0, |entry| entry.2);
                Range::new((range.anchor as isize + shift) as usize, (range.head as isize + shift) as usize)
            })
            .collect();
        let transaction = Transaction::change(&self.text, changes.into_iter()).with_selection(Selection::new(ranges, self.selection.primary_index()));
        self.record(transaction);
        true
    }

    /// Its syntax's language's; none with no syntax.
    fn language_configuration<'a>(&self, loader: &'a Loader) -> Option<&'a LanguageConfiguration> {
        let language = loader.language_for_name(self.syntax.as_ref()?.language.as_str())?;
        Some(loader.language(language).config())
    }

    /// The indent unit: the one the text already uses, else the one indent asks for.
    pub(crate) fn indent_style(&self, loader: &Loader, indent: HelixIndent) -> IndentStyle {
        let asked = match indent {
            HelixIndent::Language => {
                let indentation = self.language_configuration(loader).and_then(|configuration| configuration.indent.as_ref());
                indentation.map_or(IndentStyle::Tabs, |indentation| IndentStyle::from_str(&indentation.unit))
            }
            HelixIndent::Tabs => IndentStyle::Tabs,
            HelixIndent::Spaces => IndentStyle::Spaces(TAB_WIDTH as u8),
        };
        auto_detect_indent_style(&self.text).unwrap_or(asked)
    }

    /// Applies transaction outside the history. A syntax that cannot follow it is dropped, as
    /// helix's own documents do.
    fn step(&mut self, transaction: &Transaction) {
        let before = self.text.clone();
        self.unsent_add(&before, transaction.changes());
        transaction.apply(&mut self.text);
        if let Some(fields) = &mut self.fields {
            for field in fields.iter_mut() {
                field.start = transaction.changes().map_pos(field.start, helix_core::Assoc::Before);
                field.end = transaction.changes().map_pos(field.end, helix_core::Assoc::After);
            }
        }
        let selection = transaction.selection().cloned().unwrap_or_else(|| self.selection.clone().map(transaction.changes()));
        self.set_selection(selection);
        self.expansions.clear();
        if let Some(syntax) = &mut self.syntax {
            if syntax.syntax.update(before.slice(..), self.text.slice(..), transaction.changes(), &crate::helix_language::loader()).is_err() {
                self.syntax = None;
            }
        }
    }

    fn unsent_add(&mut self, before: &Rope, changes: &ChangeSet) {
        let Some(served) = &mut self.served else {
            return;
        };
        let unsent = served.unsent.get_or_insert_with(|| Unsent { before: before.clone(), changes: ChangeSet::new(before.slice(..)) });
        unsent.changes = unsent.changes.clone().compose(changes.clone());
    }

    /// From now on its changes are kept for the servers of path, under identifier.
    pub(crate) fn serve(&mut self, identifier: u64, path: std::path::PathBuf) {
        self.served = Some(Served { identifier, path, unsent: None });
    }

    pub(crate) fn unserve(&mut self) -> Option<Served> {
        self.served.take()
    }

    pub(crate) fn served(&self) -> Option<&Served> {
        self.served.as_ref()
    }

    /// The changes kept since the last take, and the text after them.
    pub(crate) fn unsent_take(&mut self) -> Option<(Unsent, Rope)> {
        let unsent = self.served.as_mut()?.unsent.take()?;
        Some((unsent, self.text.clone()))
    }

    pub(crate) fn rope(&self) -> Rope {
        self.text.clone()
    }

    /// The primary range's head.
    pub(crate) fn caret(&self) -> usize {
        self.selection.primary().head
    }

    /// edits, sorted and apart, as one undo step; one caret where main's text ends.
    pub(crate) fn edits_apply(&mut self, edits: Vec<(usize, usize, Tendril)>, main_end: usize) {
        self.commit();
        let transaction = Transaction::change(&self.text, edits.into_iter().map(|(from, to, text)| (from, to, Some(text))));
        let caret = transaction.changes().map_pos(main_end, helix_core::Assoc::After);
        self.record(transaction.with_selection(Selection::point(caret)));
        self.commit();
    }

    /// changes, made against the text now, as one undo step; the selection follows them.
    pub(crate) fn changes_apply(&mut self, changes: ChangeSet) {
        self.commit();
        self.record(Transaction::from(changes));
        self.commit();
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

    fn reselect(&mut self, selection: Selection) -> HelixSelecting {
        let before = self.selection.clone();
        self.set_selection(selection);
        if self.selection == before {
            return HelixSelecting::Unchanged;
        }
        HelixSelecting::Changed
    }

    /// The one way the selection changes: while there are fields, each head is held on one.
    fn set_selection(&mut self, selection: Selection) {
        self.selection = match &self.fields {
            Some(fields) => locked(&self.text, fields, &self.selection, selection),
            None => selection,
        };
    }

    fn hand_out(&mut self, text: String) -> HelixText {
        self.handed_out = text;
        HelixText { pointer: self.handed_out.as_ptr(), length: self.handed_out.len() }
    }
}

/// Each change cut to the edit-taking field it touches, a line break dropped from a one-line
/// field's; a change touching none is dropped. The selection then follows what is left.
fn clamped(text: &Rope, fields: &[HelixField], transaction: Transaction) -> Transaction {
    let mut kept: Vec<Change> = Vec::new();
    let mut cut = false;
    for (from, to, insert) in transaction.changes_iter() {
        let Some(field) = fields.iter().find(|field| field.takes_edits && field.start <= to && from <= field.end) else {
            cut = true;
            continue;
        };
        let (start, end) = (from.max(field.start), to.min(field.end));
        let breaks = field.one_line && insert.as_ref().is_some_and(|inserted| inserted.contains(['\n', '\r']));
        let insert = match breaks {
            true => insert.map(|inserted| Tendril::from(inserted.replace(['\n', '\r'], ""))),
            false => insert,
        };
        cut |= breaks || (start, end) != (from, to);
        if start < end || insert.as_ref().is_some_and(|inserted| !inserted.is_empty()) {
            kept.push((start, end, insert));
        }
    }
    if !cut {
        return transaction;
    }
    Transaction::change(text, kept.into_iter())
}

/// Each range's head on a field: one off them goes to the end of a field on its line, else of the
/// nearest field the way the primary moved; its anchor stays in the head's field.
fn locked(text: &Rope, fields: &[HelixField], before: &Selection, selection: Selection) -> Selection {
    if fields.is_empty() {
        return selection;
    }
    let backward = selection.primary().head < before.primary().head;
    selection.transform(|range| {
        if let Some(field) = fields.iter().find(|field| field.start <= range.head && range.head <= field.end) {
            return Range::new(range.anchor.clamp(field.start, field.end), range.head);
        }
        let line = text.char_to_line(range.head.min(text.len_chars()));
        let on_line = |field: &&HelixField| text.char_to_line(field.end) == line;
        let that_way = |field: &&HelixField| if backward { field.end <= range.head } else { field.start >= range.head };
        let distance = |field: &&HelixField| (text.char_to_line(field.end).abs_diff(line), field.end.abs_diff(range.head));
        let nearest = (fields.iter().filter(on_line).min_by_key(distance))
            .or_else(|| fields.iter().filter(that_way).min_by_key(distance))
            .or_else(|| fields.iter().min_by_key(distance));
        Range::point(nearest.map_or(range.head, |field| field.end))
    })
}

pub(crate) unsafe fn document<'a>(document: *mut HelixDocument) -> &'a mut HelixDocument {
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
        saved_revision: 0,
        pending: None,
        syntax: None,
        expansions: Vec::new(),
        handed_out: String::new(),
        handed_out_spans: Vec::new(),
        handed_out_ranges: Vec::new(),
        served: None,
        fields: None,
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
    document.set_selection(Selection::single(anchor.min(end), head.min(end)));
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn helix_document_select_all(document: *mut HelixDocument) {
    let document = unsafe { self::document(document) };
    document.set_selection(Selection::single(0, document.text.len_chars()));
}

/// The word the char at position is in; a caret there past the end.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn helix_document_select_word(document: *mut HelixDocument, position: usize) {
    let document = unsafe { self::document(document) };
    let slice = document.text.slice(..);
    if position >= slice.len_chars() {
        document.set_selection(Selection::point(slice.len_chars()));
        return;
    }
    let word = textobject::textobject_word(slice, Range::point(position), TextObject::Inside, 1, false);
    document.set_selection(Selection::single(word.anchor, word.head));
}

/// Ranges in place of the selection, primary the one the view follows; ends held inside the text.
/// Ranges that touch merge, as helix's do.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn helix_document_select_ranges(document: *mut HelixDocument, ranges: *const HelixRange, count: usize, primary: usize) {
    let document = unsafe { self::document(document) };
    require(!ranges.is_null() && count > 0, "no ranges to select");
    require(primary < count, "a primary past the last range");
    let end = document.text.len_chars();
    let given = unsafe { std::slice::from_raw_parts(ranges, count) };
    let ranges = given.iter().map(|range| Range::new(range.anchor.min(end), range.head.min(end))).collect();
    document.set_selection(Selection::new(ranges, primary));
}

/// Where query (UTF-8) is in the text, in order, as its exact characters; case is ignored when
/// query has no capital, as helix's smart case. None for an empty query.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn helix_document_find(document: *mut HelixDocument, query: *const u8, length: usize) -> HelixRanges {
    let document = unsafe { self::document(document) };
    let query = unsafe { self::text(query, length) };
    document.handed_out_ranges.clear();
    if !query.is_empty() {
        let syntax = rope::Config::new().case_insensitive(!query.chars().any(char::is_uppercase));
        let built = rope::RegexBuilder::new().syntax(syntax).build(&regex_syntax::escape(query));
        require(built.is_ok(), "an escaped query that does not build");
        let text = document.text.slice(..);
        for found in built.unwrap().find_iter(text.regex_input()) {
            let (from, to) = (text.byte_to_char(found.start()), text.byte_to_char(found.end()));
            document.handed_out_ranges.push(HelixRange { anchor: from, head: to });
        }
    }
    HelixRanges { pointer: document.handed_out_ranges.as_ptr(), length: document.handed_out_ranges.len() }
}

/// Each range takes a step through the syntax tree, as helix's expand, shrink and sibling
/// selections. A shrink goes back to the selection before the last expand while it still holds it.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn helix_document_syntax_step(document: *mut HelixDocument, step: HelixSyntaxStep) -> HelixSelecting {
    let document = unsafe { self::document(document) };
    let Some(syntax) = document.syntax.as_ref().map(|syntax| &syntax.syntax) else {
        return HelixSelecting::NoSyntax;
    };
    let text = document.text.slice(..);
    let before = document.selection.clone();
    let selection = match step {
        HelixSyntaxStep::Expand => object::expand_selection(syntax, text, before.clone()),
        HelixSyntaxStep::Shrink => match document.expansions.pop() {
            Some(expanded) if before.contains(&expanded) => expanded,
            _ => {
                document.expansions.clear();
                object::shrink_selection(syntax, text, before.clone())
            }
        },
        HelixSyntaxStep::NextSibling => object::select_next_sibling(syntax, text, before.clone()),
        HelixSyntaxStep::PreviousSibling => object::select_prev_sibling(syntax, text, before.clone()),
    };
    let selecting = document.reselect(selection);
    if matches!(step, HelixSyntaxStep::Expand) && selecting == HelixSelecting::Changed {
        document.expansions.push(before);
    }
    selecting
}

/// Each range becomes the part of the object at its head, the smallest that holds it. Only Pair
/// needs no syntax.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn helix_document_select_object(document: *mut HelixDocument, object: HelixObject, part: HelixObjectPart) -> HelixSelecting {
    let document = unsafe { self::document(document) };
    let syntax = document.syntax.as_ref().map(|syntax| &syntax.syntax);
    let text = document.text.slice(..);
    let part = match part {
        HelixObjectPart::Inside => TextObject::Inside,
        HelixObjectPart::Around => TextObject::Around,
    };
    let capture = match object {
        HelixObject::Function => "function",
        HelixObject::Class => "class",
        HelixObject::Parameter => "parameter",
        HelixObject::Comment => "comment",
        HelixObject::Test => "test",
        HelixObject::Entry => "entry",
        HelixObject::XmlElement => "xml-element",
        HelixObject::Pair => {
            let selection = document.selection.clone().transform(|range| textobject::textobject_pair_surround_closest(syntax, text, range, part, 1));
            return document.reselect(selection);
        }
    };
    let Some(syntax) = syntax else {
        return HelixSelecting::NoSyntax;
    };
    let loader = crate::helix_language::loader();
    let selection = document.selection.clone().transform(|range| textobject::textobject_treesitter(text, range, part, capture, syntax, &loader, 1));
    document.reselect(selection)
}

/// Each range becomes a caret where motion takes its head.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn helix_document_move(document: *mut HelixDocument, motion: HelixMotion, count: usize) {
    let document = unsafe { self::document(document) };
    let moved = document.selection.clone().transform(|range| {
        let reached = document.reached(range, motion, count);
        Range { anchor: reached.head, ..reached }
    });
    document.set_selection(moved);
}

/// Each range's head goes where motion takes it; its anchor stays.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn helix_document_extend(document: *mut HelixDocument, motion: HelixMotion, count: usize) {
    let document = unsafe { self::document(document) };
    let extended = document.selection.clone().transform(|range| Range { anchor: range.anchor, ..document.reached(range, motion, count) });
    document.set_selection(extended);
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

/// The lines the ranges are on are commented, or uncommented when they all are, by the tokens of
/// the language at the primary caret, as helix's comment toggle.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn helix_document_comment_toggle(document: *mut HelixDocument) {
    let document = unsafe { self::document(document) };
    let loader = crate::helix_language::loader();
    let slice = document.text.slice(..);
    let caret = document.selection.primary().cursor(slice);
    let (line_token, block_tokens) = comment::comment_tokens_at(document.syntax.as_ref().map(|syntax| &syntax.syntax), &loader, document.language_configuration(&loader), slice, caret);
    let transaction = comment::toggle_comments(line_token, block_tokens, &document.text, &document.selection);
    document.record(transaction);
}

/// An indent unit in place of each range; spaces fill only to the next stop.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn helix_document_insert_indent(document: *mut HelixDocument, indent: HelixIndent) {
    let document = unsafe { self::document(document) };
    let style = document.indent_style(&crate::helix_language::loader(), indent);
    let slice = document.text.slice(..);
    let spans = document.selection.ranges().iter().map(|range| (range.from(), range.to(), Some(indent::indent_at(slice, range.from(), style, 1)))).collect();
    document.replace(spans);
}

/// Each non-blank line the ranges are on gets one more indent unit.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn helix_document_indent(document: *mut HelixDocument, indent: HelixIndent) {
    let document = unsafe { self::document(document) };
    let style = document.indent_style(&crate::helix_language::loader(), indent);
    let transaction = indent::indent_lines(&document.text, &document.selection, style, 1);
    document.record(transaction);
}

/// Each line the ranges are on loses up to one indent unit.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn helix_document_dedent(document: *mut HelixDocument, indent: HelixIndent) {
    let document = unsafe { self::document(document) };
    let style = document.indent_style(&crate::helix_language::loader(), indent);
    let transaction = indent::unindent_lines(&document.text, &document.selection, style, TAB_WIDTH, 1);
    document.record(transaction);
}

/// Each block of lines the ranges are on swaps with the line beyond it, the ranges going along.
/// false, and nothing moves, when a block is at the text's end.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn helix_document_lines_move(document: *mut HelixDocument, direction: HelixLineDirection) -> bool {
    let document = unsafe { self::document(document) };
    document.line_blocks_edit(|slice, first, last| {
        let (block_start, block_end) = (slice.line_to_char(first), line_end_char_index(&slice, last));
        match direction {
            HelixLineDirection::Up => {
                let above = first.checked_sub(1)?;
                let (start, above_end) = (slice.line_to_char(above), line_end_char_index(&slice, above));
                let moved = format!("{}{}{}", slice.slice(block_start..block_end), slice.slice(above_end..block_start), slice.slice(start..above_end));
                Some(((start, block_end, Some(moved.into())), start as isize - block_start as isize))
            }
            HelixLineDirection::Down => {
                let below = last + 1;
                if below >= slice.len_lines() {
                    return None;
                }
                let (below_start, end) = (slice.line_to_char(below), line_end_char_index(&slice, below));
                let moved = format!("{}{}{}", slice.slice(below_start..end), slice.slice(block_end..below_start), slice.slice(block_start..block_end));
                Some(((block_start, end, Some(moved.into())), (end - block_end) as isize))
            }
        }
    })
}

/// Each block of lines the ranges are on is copied beside itself. The ranges go onto the copy
/// below; up, they stay on the copy above.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn helix_document_lines_duplicate(document: *mut HelixDocument, direction: HelixLineDirection) {
    let document = unsafe { self::document(document) };
    let text_ending = auto_detect_line_ending(&document.text).unwrap_or(NATIVE_LINE_ENDING).as_str();
    document.line_blocks_edit(|slice, first, last| {
        let (block_start, block_end) = (slice.line_to_char(first), line_end_char_index(&slice, last));
        let block = slice.slice(block_start..block_end);
        let ending = match last + 1 < slice.len_lines() {
            true => slice.slice(block_end..slice.line_to_char(last + 1)).to_string(),
            false => text_ending.to_string(),
        };
        Some(match direction {
            HelixLineDirection::Up => ((block_start, block_start, Some(format!("{block}{ending}").into())), 0),
            HelixLineDirection::Down => ((block_end, block_end, Some(format!("{ending}{block}").into())), (block.len_chars() + ending.chars().count()) as isize),
        })
    });
}

/// The edits since the last commit become one undo step. false when there were none.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn helix_document_commit(document: *mut HelixDocument) -> bool {
    unsafe { self::document(document) }.commit()
}

/// Commits; the text as it is now counts as saved.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn helix_document_saved(document: *mut HelixDocument) {
    let document = unsafe { self::document(document) };
    document.commit();
    document.saved_revision = document.history.current_revision();
}

/// Whether it changed since it was opened or saved; an undo back to that is unchanged.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn helix_document_modified(document: *mut HelixDocument) -> bool {
    let document = unsafe { self::document(document) };
    document.pending.is_some() || document.history.current_revision() != document.saved_revision
}

/// Edits stay in fields from now on, the caret on them; none, the whole text takes edits again.
/// The text's replacing whole drops them.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn helix_document_fields_set(document: *mut HelixDocument, fields: *const HelixField, count: usize) {
    let document = unsafe { self::document(document) };
    let end = document.text.len_chars();
    document.fields = (count > 0).then(|| {
        require(!fields.is_null(), "null fields");
        let given = unsafe { std::slice::from_raw_parts(fields, count) };
        given.iter().map(|field| HelixField { start: field.start.min(end), end: field.end.min(end), ..*field }).collect()
    });
    let selection = document.selection.clone();
    document.set_selection(selection);
}

/// The fields where they are now, after the edits since they were set; none without fields.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn helix_document_fields(document: *mut HelixDocument) -> HelixFields {
    let document = unsafe { self::document(document) };
    let fields = document.fields.as_deref().unwrap_or(&[]);
    HelixFields { pointer: fields.as_ptr(), length: fields.len() }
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

/// The text becomes text (UTF-8) as one undo step, changed only where a diff finds it differs, so
/// the selection keeps its place.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn helix_document_replace_diffed(document: *mut HelixDocument, text: *const u8, length: usize) {
    let document = unsafe { self::document(document) };
    let after = Rope::from_str(unsafe { self::text(text, length) });
    let changes = helix_core::diff::compare_ropes(&document.text, &after).changes().clone();
    document.changes_apply(changes);
}

/// The text becomes text (UTF-8), the caret at the start, counted as saved; undo starts over. A
/// syntax starts again over it, and goes when it cannot.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn helix_document_replace_whole(document: *mut HelixDocument, text: *const u8, length: usize) {
    let document = unsafe { self::document(document) };
    let text = unsafe { self::text(text, length) };
    let before = document.text.clone();
    let whole = Transaction::change(&before, std::iter::once((0, before.len_chars(), Some(Tendril::from(text)))));
    document.unsent_add(&before, whole.changes());
    document.text = Rope::from_str(text);
    document.selection = Selection::point(0);
    document.fields = None;
    document.history = History::default();
    document.saved_revision = 0;
    document.pending = None;
    document.expansions.clear();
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
