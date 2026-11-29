//! A language server for tests/helix_lsp.rs. It keeps the opened text through incremental changes,
//! in UTF-16 positions (the protocol's default), and writes it to $PEARUSER_FAKE_SERVER_TEXT after
//! each. Its initialize reply waits, so a client's first edits land before it is initialized.

use std::io::{BufRead, BufReader, Write};
use std::time::Duration;

use serde_json::{Value, json};

const INITIALIZE_WAIT: Duration = Duration::from_millis(300);

fn main() {
    let written = std::env::var_os("PEARUSER_FAKE_SERVER_TEXT").expect("PEARUSER_FAKE_SERVER_TEXT is set");
    let mut input = BufReader::new(std::io::stdin().lock());
    let mut output = std::io::stdout().lock();
    let mut text = String::new();
    while let Some(message) = read(&mut input) {
        let params = &message["params"];
        match message["method"].as_str().unwrap_or_default() {
            "initialize" => {
                std::thread::sleep(INITIALIZE_WAIT);
                let capabilities = json!({"textDocumentSync": {"openClose": true, "change": 2, "save": true}});
                write(&mut output, json!({"jsonrpc": "2.0", "id": message["id"], "result": {"capabilities": capabilities}}));
            }
            "shutdown" => write(&mut output, json!({"jsonrpc": "2.0", "id": message["id"], "result": null})),
            "exit" => return,
            "textDocument/didOpen" => {
                text = params["textDocument"]["text"].as_str().unwrap_or_default().to_string();
                std::fs::write(&written, &text).unwrap();
            }
            "textDocument/didChange" => {
                for change in params["contentChanges"].as_array().into_iter().flatten() {
                    change_apply(&mut text, change);
                }
                std::fs::write(&written, &text).unwrap();
            }
            _ => {}
        }
    }
}

fn read(input: &mut impl BufRead) -> Option<Value> {
    let mut length = None;
    loop {
        let mut header = String::new();
        if input.read_line(&mut header).ok()? == 0 {
            return None;
        }
        let header = header.trim_end();
        if header.is_empty() {
            break;
        }
        if let Some(value) = header.strip_prefix("Content-Length: ") {
            length = value.parse().ok();
        }
    }
    let mut body = vec![0; length?];
    input.read_exact(&mut body).ok()?;
    serde_json::from_slice(&body).ok()
}

fn write(output: &mut impl Write, message: Value) {
    let body = message.to_string();
    write!(output, "Content-Length: {}\r\n\r\n{body}", body.len()).unwrap();
    output.flush().unwrap();
}

fn change_apply(text: &mut String, change: &Value) {
    let replacement = change["text"].as_str().unwrap_or_default();
    let Some(range) = change.get("range") else {
        *text = replacement.to_string();
        return;
    };
    let (start, end) = (offset(text, &range["start"]), offset(text, &range["end"]));
    text.replace_range(start..end, replacement);
}

/// The byte offset of a line and a UTF-16 column, held to the line.
fn offset(text: &str, position: &Value) -> usize {
    let line = position["line"].as_u64().unwrap_or_default() as usize;
    let column = position["character"].as_u64().unwrap_or_default() as usize;
    let line_start: usize = text.split_inclusive('\n').take(line).map(str::len).sum();
    let mut units = 0;
    for (index, character) in text[line_start..].char_indices() {
        if units >= column || character == '\n' {
            return line_start + index;
        }
        units += character.len_utf16();
    }
    text.len()
}
