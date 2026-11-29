//! helix's Syntax over a document's text: its tree, injections, and highlights as base16 slots
//! (helix_language's SCOPES).

use helix_core::RopeSlice;
use helix_core::syntax::{Highlight, HighlightEvent, LanguageData, LanguageLoader, Syntax};
use helix_stdx::rope::RopeSliceExt;

use crate::helix_language::{SCOPES, loader};

/// Chars from up to to, in a slot.
#[repr(C)]
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct HelixSpan {
    pub from: usize,
    pub to: usize,
    pub slot: u8,
}

/// The text parsed as the language named; what went wrong when it cannot be.
pub fn start(text: RopeSlice, name: &str) -> Result<Syntax, String> {
    let loader = loader();
    let language = loader.language_for_name(name.to_string()).ok_or_else(|| format!("helix has no language {name}"))?;
    if loader.get_config(language).is_none() {
        return Err(match LanguageData::compile_syntax_config(loader.language(language).config(), &loader) {
            Err(error) => format!("{name} gives no colors: {error:#}"),
            Ok(_) => format!("{name}'s grammar is not built"),
        });
    }
    Syntax::new(text, language, &loader).map_err(|error| format!("{name} gives no colors: {error}"))
}

/// The colored spans over lines [first, last), in order and apart. Only the innermost highlight
/// counts, as a later one patches over an earlier one in helix's themes.
pub fn spans(syntax: &Syntax, text: RopeSlice, first: usize, last: usize) -> Vec<HelixSpan> {
    let lines = text.len_lines();
    let start = text.line_to_byte(first.min(lines)) as u32;
    let end = text.line_to_byte(last.min(lines)) as u32;
    let loader = loader();
    let mut highlighter = syntax.highlighter(text, &loader, start..end);
    let mut active: Vec<Highlight> = Vec::new();
    let mut spans = Vec::new();
    let mut at = start;
    loop {
        let next = highlighter.next_event_offset().min(end);
        // an injection's events can go back before at: at never does
        if next > at {
            span_push(&mut spans, text, at, next, active.last());
            at = next;
        }
        if next == end {
            return spans;
        }
        let (event, highlights) = highlighter.advance();
        if event == HighlightEvent::Refresh {
            active.clear();
        }
        active.extend(highlights);
    }
}

fn span_push(spans: &mut Vec<HelixSpan>, text: RopeSlice, from: u32, to: u32, highlight: Option<&Highlight>) {
    let Some(highlight) = highlight else {
        return;
    };
    let char_at = |byte: u32| text.byte_to_char(text.ceil_char_boundary(byte as usize));
    let span = HelixSpan { from: char_at(from), to: char_at(to), slot: SCOPES[highlight.idx()].1 };
    if span.from == span.to {
        return;
    }
    match spans.last_mut() {
        Some(last) if last.to == span.from && last.slot == span.slot => last.to = span.to,
        _ => spans.push(span),
    }
}
