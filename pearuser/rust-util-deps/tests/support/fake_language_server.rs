//! A language server for tests/helix_lsp.rs. It keeps the opened text through incremental changes,
//! in UTF-16 positions (the protocol's default), and writes it to $PEARUSER_FAKE_SERVER_TEXT after
//! each. Its initialize reply waits, so a client's first edits land before it is initialized. It
//! publishes one error, "bang", at the text's first `!`, and none when it has none. A period (.)
//! triggers completion; it offers "lemon" at the position asked, with an import at the top. A
//! definition is always at line 1, UTF-16 column 3, of other.pearuser-fake beside the text; a
//! hover is markdown with a code fence. Formatting puts a tab before each line that starts with
//! "new", as one edit over the whole text. A rename puts the new name in place of each "lemon"
//! of the text and of "target" in other.pearuser-fake; renamed to "file", it creates a file
//! instead. Asked of other.pearuser-fake, it renames only its "target", at UTF-16 line 1 column
//! 4. Its workspace symbols are "lemon" and "lemonade", each over the whole line of the text's
//! first "lemon". Run with --format it is a formatter instead, printing
//! its stdin in capitals; with --fail, one that fails.

use std::io::{BufRead, BufReader, Read, Write};
use std::time::Duration;

use serde_json::{Value, json};

const INITIALIZE_WAIT: Duration = Duration::from_millis(300);

fn main() {
    match std::env::args().nth(1).as_deref() {
        Some("--format") => {
            let mut text = String::new();
            std::io::stdin().read_to_string(&mut text).unwrap();
            print!("{}", text.to_uppercase());
            return;
        }
        Some("--fail") => {
            eprintln!("\nbroken input");
            std::process::exit(1);
        }
        _ => {}
    }
    let written = std::env::var_os("PEARUSER_FAKE_SERVER_TEXT").expect("PEARUSER_FAKE_SERVER_TEXT is set");
    let mut input = BufReader::new(std::io::stdin().lock());
    let mut output = std::io::stdout().lock();
    let mut text = String::new();
    let mut uri = Value::Null;
    while let Some(message) = read(&mut input) {
        let params = &message["params"];
        match message["method"].as_str().unwrap_or_default() {
            "initialize" => {
                std::thread::sleep(INITIALIZE_WAIT);
                let capabilities = json!({"textDocumentSync": {"openClose": true, "change": 2, "save": true}, "completionProvider": {"triggerCharacters": ["."]}, "definitionProvider": true, "hoverProvider": true, "documentFormattingProvider": true, "renameProvider": true, "workspaceSymbolProvider": true});
                write(&mut output, json!({"jsonrpc": "2.0", "id": message["id"], "result": {"capabilities": capabilities}}));
            }
            "shutdown" => write(&mut output, json!({"jsonrpc": "2.0", "id": message["id"], "result": null})),
            "textDocument/definition" => {
                let other = params["textDocument"]["uri"].as_str().unwrap_or_default().replace("text.pearuser-fake", "other.pearuser-fake");
                let position = json!({"line": 1, "character": 3});
                write(&mut output, json!({"jsonrpc": "2.0", "id": message["id"], "result": {"uri": other, "range": {"start": position, "end": position}}}));
            }
            "textDocument/hover" => {
                let contents = json!({"kind": "markdown", "value": "```odin\nfoo :: proc()\n```\nmakes a foo"});
                write(&mut output, json!({"jsonrpc": "2.0", "id": message["id"], "result": {"contents": contents}}));
            }
            "textDocument/formatting" => {
                let formatted: String = text.split_inclusive('\n').map(|line| if line.starts_with("new") { format!("\t{line}") } else { line.to_string() }).collect();
                let last_line = text.rsplit('\n').next().unwrap_or_default();
                let end = json!({"line": text.matches('\n').count(), "character": last_line.chars().map(char::len_utf16).sum::<usize>()});
                let whole = json!({"range": {"start": {"line": 0, "character": 0}, "end": end}, "newText": formatted});
                write(&mut output, json!({"jsonrpc": "2.0", "id": message["id"], "result": [whole]}));
            }
            "textDocument/rename" => {
                let name = params["newName"].as_str().unwrap_or_default();
                let this = params["textDocument"]["uri"].as_str().unwrap_or_default().to_string();
                let other = this.replace("text.pearuser-fake", "other.pearuser-fake");
                let target = json!({"range": {"start": {"line": 1, "character": 4}, "end": {"line": 1, "character": 10}}, "newText": name});
                let result = if this.ends_with("other.pearuser-fake") {
                    let asked = &params["position"];
                    if asked["line"] == 1 && asked["character"] == 4 { json!({"changes": {this: [target]}}) } else { Value::Null }
                } else if name == "file" {
                    json!({"documentChanges": [{"kind": "create", "uri": other.replace("other", "new")}]})
                } else {
                    let lemons: Vec<Value> = text.match_indices("lemon").map(|(at, found)| json!({"range": {"start": position_of(&text, at), "end": position_of(&text, at + found.len())}, "newText": name})).collect();
                    json!({"changes": {this: lemons, other: [target]}})
                };
                write(&mut output, json!({"jsonrpc": "2.0", "id": message["id"], "result": result}));
            }
            "workspace/symbol" => {
                let at = text.find("lemon").unwrap_or_default();
                let line_start = text[..at].rfind('\n').map_or(0, |newline| newline + 1);
                let line_end = text[at..].find('\n').map_or(text.len(), |newline| at + newline);
                let range = json!({"start": position_of(&text, line_start), "end": position_of(&text, line_end)});
                let symbols: Vec<Value> = ["lemon", "lemonade"].iter().map(|name| json!({"name": name, "kind": 12, "location": {"uri": uri, "range": range}})).collect();
                write(&mut output, json!({"jsonrpc": "2.0", "id": message["id"], "result": symbols}));
            }
            "textDocument/completion" => {
                let position = &params["position"];
                let top = json!({"line": 0, "character": 0});
                let lemon = json!({
                    "label": "lemon",
                    "detail": "a fruit",
                    "textEdit": {"range": {"start": position, "end": position}, "newText": "lemon"},
                    "additionalTextEdits": [{"range": {"start": top, "end": top}, "newText": "use fruit;\n"}],
                });
                write(&mut output, json!({"jsonrpc": "2.0", "id": message["id"], "result": [lemon]}));
            }
            "exit" => return,
            "textDocument/didOpen" => {
                uri = params["textDocument"]["uri"].clone();
                text = params["textDocument"]["text"].as_str().unwrap_or_default().to_string();
                std::fs::write(&written, &text).unwrap();
                write(&mut output, bang_published(&uri, &text));
            }
            "textDocument/didChange" => {
                for change in params["contentChanges"].as_array().into_iter().flatten() {
                    change_apply(&mut text, change);
                }
                std::fs::write(&written, &text).unwrap();
                write(&mut output, bang_published(&uri, &text));
            }
            _ => {}
        }
    }
}

/// The line and UTF-16 column of byte at.
fn position_of(text: &str, at: usize) -> Value {
    let line = text[..at].matches('\n').count();
    let line_start = text[..at].rfind('\n').map_or(0, |newline| newline + 1);
    let column: usize = text[line_start..at].chars().map(char::len_utf16).sum();
    json!({"line": line, "character": column})
}

fn bang_published(uri: &Value, text: &str) -> Value {
    let diagnostics: Vec<Value> = text
        .find('!')
        .map(|at| {
            let position = position_of(text, at);
            json!({"range": {"start": position, "end": position}, "severity": 1, "message": "bang\nmore"})
        })
        .into_iter()
        .collect();
    json!({"jsonrpc": "2.0", "method": "textDocument/publishDiagnostics", "params": {"uri": uri, "diagnostics": diagnostics}})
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
