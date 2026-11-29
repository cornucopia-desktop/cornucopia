//! A served document's text is its server's (ws.md Workstream H): through edits made before the
//! server is initialized, typing not yet committed, undo, a whole replacement, and characters past
//! UTF-16's first plane. Its diagnostics are placed in chars and go when the server clears them. A
//! trigger character and a pause in a word bring a completion list, a space none; an accepted item
//! lands where it was offered though typing went on, its import edit with it. A definition in a
//! file not open is placed in chars; a hover's text comes without its code fences. A server that
//! replaces the whole text to format it leaves the caret in place; a format that comes back after
//! the text changed is not applied. languages.toml's formatter, when given, formats in the
//! server's place, and one that fails says why and leaves the text. A server that is not
//! installed says so, once. One test in its own binary: helix-loader reads the config folder once.

use std::ffi::CString;
use std::os::unix::ffi::OsStrExt;
use std::path::Path;
use std::time::{Duration, Instant};

use pearuser_rust_util_deps::helix_document::*;
use pearuser_rust_util_deps::helix_language::helix_string_free;
use pearuser_rust_util_deps::helix_lsp::*;

const SERVER_WAIT: Duration = Duration::from_secs(10);
const INDENT: HelixIndent = HelixIndent { kind: HelixIndentKind::Tabs, width: 4 };

extern "C" fn wake() {}

fn c_path(path: &Path) -> CString {
    CString::new(path.as_os_str().as_bytes()).unwrap()
}

fn text(document: *mut HelixDocument) -> String {
    let text = unsafe { helix_document_text(document) };
    String::from_utf8(unsafe { std::slice::from_raw_parts(text.pointer, text.length) }.to_vec()).unwrap()
}

fn insert(document: *mut HelixDocument, text: &str) {
    unsafe { helix_document_insert(document, text.as_ptr(), text.len()) }
}

fn caret(document: *mut HelixDocument, position: usize) {
    unsafe { helix_document_select(document, position, position) }
}

/// Until the document's diagnostics are as expected, by line, column and message, or the wait runs out.
fn diagnostics_are(servers: *mut HelixLanguageServers, document: *mut HelixDocument, expected: &[(usize, usize, &str)]) {
    let started = Instant::now();
    loop {
        let given = unsafe { helix_language_servers_diagnostics(servers, document) };
        let found: Vec<(usize, usize, String)> = unsafe { std::slice::from_raw_parts(given.pointer, given.length) }
            .iter()
            .map(|each| (each.line, each.column, String::from_utf8(unsafe { std::slice::from_raw_parts(each.message.pointer, each.message.length) }.to_vec()).unwrap()))
            .collect();
        let found: Vec<(usize, usize, &str)> = found.iter().map(|(line, column, message)| (*line, *column, message.as_str())).collect();
        if found == expected || started.elapsed() > SERVER_WAIT {
            assert_eq!(found, expected);
            return;
        }
        std::thread::sleep(Duration::from_millis(20));
    }
}

/// The labels of the completion list asked for last, once it comes back; None when the wait runs out.
fn completion_arrives(servers: *mut HelixLanguageServers, document: *mut HelixDocument, wait: Duration) -> Option<Vec<String>> {
    let started = Instant::now();
    while started.elapsed() < wait {
        let mut completion = HelixCompletion { start: 0, pointer: std::ptr::null(), length: 0 };
        if unsafe { helix_language_servers_completion_take(servers, document, &mut completion) } {
            let offers = unsafe { std::slice::from_raw_parts(completion.pointer, completion.length) };
            return Some(offers.iter().map(|offer| String::from_utf8(unsafe { std::slice::from_raw_parts(offer.label.pointer, offer.label.length) }.to_vec()).unwrap()).collect());
        }
        std::thread::sleep(Duration::from_millis(20));
    }
    None
}

/// The places asked for last, as path, line and column, once they come.
fn places_arrive(servers: *mut HelixLanguageServers) -> Vec<(String, usize, usize)> {
    let started = Instant::now();
    while started.elapsed() < SERVER_WAIT {
        let mut places = HelixPlaces { pointer: std::ptr::null(), length: 0 };
        if unsafe { helix_language_servers_places_take(servers, &mut places) } {
            let found = unsafe { std::slice::from_raw_parts(places.pointer, places.length) };
            return found.iter().map(|place| (String::from_utf8(unsafe { std::slice::from_raw_parts(place.path.pointer, place.path.length) }.to_vec()).unwrap(), place.line, place.column)).collect();
        }
        std::thread::sleep(Duration::from_millis(20));
    }
    panic!("no places came");
}

/// The hover asked for last, once it comes.
fn hover_arrives(servers: *mut HelixLanguageServers) -> String {
    let started = Instant::now();
    while started.elapsed() < SERVER_WAIT {
        let mut said = HelixText { pointer: std::ptr::null(), length: 0 };
        if unsafe { helix_language_servers_hover_take(servers, &mut said) } {
            return String::from_utf8(unsafe { std::slice::from_raw_parts(said.pointer, said.length) }.to_vec()).unwrap();
        }
        std::thread::sleep(Duration::from_millis(20));
    }
    panic!("no hover came");
}

/// The format asked for last, once it comes: its kind, and its problem when it failed.
fn format_arrives(servers: *mut HelixLanguageServers, document: *mut HelixDocument) -> (HelixFormatting, String) {
    let started = Instant::now();
    while started.elapsed() < SERVER_WAIT {
        let mut formatting = HelixFormatting::Unformatted;
        let mut problem = HelixText { pointer: std::ptr::null(), length: 0 };
        if unsafe { helix_language_servers_format_take(servers, document, &mut formatting, &mut problem) } {
            let problem = if formatting == HelixFormatting::Failed { String::from_utf8(unsafe { std::slice::from_raw_parts(problem.pointer, problem.length) }.to_vec()).unwrap() } else { String::new() };
            return (formatting, problem);
        }
        std::thread::sleep(Duration::from_millis(20));
    }
    panic!("no format came");
}

fn typed(servers: *mut HelixLanguageServers, document: *mut HelixDocument, typed: &str) {
    insert(document, typed);
    unsafe { helix_language_servers_typed(servers, document, typed.chars().last().unwrap() as u32) };
}

/// Every message taken until the wait runs out.
fn messages(servers: *mut HelixLanguageServers, wait: Duration) -> Vec<String> {
    let mut taken = Vec::new();
    let started = Instant::now();
    while started.elapsed() < wait {
        let mut message = std::ptr::null_mut();
        if unsafe { helix_language_servers_message_take(servers, &mut message) } {
            taken.push(unsafe { std::ffi::CStr::from_ptr(message) }.to_string_lossy().into_owned());
            unsafe { helix_string_free(message) };
        } else {
            std::thread::sleep(Duration::from_millis(20));
        }
    }
    taken
}

/// Until the server's text is the document's, or the wait runs out.
fn server_follows(written: &Path, document: *mut HelixDocument) {
    let expected = text(document);
    let started = Instant::now();
    loop {
        let server = std::fs::read_to_string(written).unwrap_or_default();
        if server == expected || started.elapsed() > SERVER_WAIT {
            assert_eq!(server, expected);
            return;
        }
        std::thread::sleep(Duration::from_millis(20));
    }
}

#[test]
fn the_server_has_the_document_text() {
    let folder = std::env::temp_dir().join(format!("pearuser-helix-lsp-{}", std::process::id()));
    let config = folder.join("config").join("helix");
    std::fs::create_dir_all(&config).unwrap();
    let written = folder.join("server-text");
    let languages = format!(
        "[language-server.pearuser-fake]\ncommand = {:?}\nenvironment = {{ PEARUSER_FAKE_SERVER_TEXT = {:?} }}\n\n\
         [[language]]\nname = \"pearuser-fake\"\nscope = \"source.pearuser-fake\"\nfile-types = [\"pearuser-fake\"]\nlanguage-servers = [\"pearuser-fake\"]\n\n\
         [[language]]\nname = \"pearuser-formatted\"\nscope = \"source.pearuser-formatted\"\nfile-types = [\"pearuser-formatted\"]\nlanguage-servers = [\"pearuser-fake\"]\nformatter = {{ command = {:?}, args = [\"--format\"] }}\n\n\
         [[language]]\nname = \"pearuser-unformattable\"\nscope = \"source.pearuser-unformattable\"\nfile-types = [\"pearuser-unformattable\"]\nlanguage-servers = [\"pearuser-fake\"]\nformatter = {{ command = {:?}, args = [\"--fail\"] }}\n\n\
         [language-server.pearuser-missing]\ncommand = \"pearuser-no-such-server\"\n\n\
         [[language]]\nname = \"pearuser-missing\"\nscope = \"source.pearuser-missing\"\nfile-types = [\"pearuser-missing\"]\nlanguage-servers = [\"pearuser-missing\"]\n",
        env!("CARGO_BIN_EXE_fake-language-server"),
        written.display().to_string(),
        env!("CARGO_BIN_EXE_fake-language-server"),
        env!("CARGO_BIN_EXE_fake-language-server"),
    );
    std::fs::write(config.join("languages.toml"), languages).unwrap();
    unsafe { std::env::set_var("XDG_CONFIG_HOME", folder.join("config")) };

    let servers = helix_language_servers_start(Some(wake));
    let opened = "héllo\nwörld\n";
    let document = unsafe { helix_document_open(opened.as_ptr(), opened.len()) };
    unsafe {
        helix_language_servers_workspace(servers, c_path(&folder).as_ptr());
        helix_language_servers_open(servers, document, c_path(&folder.join("text.pearuser-fake")).as_ptr());
    }

    caret(document, 5);
    insert(document, " there");
    unsafe { helix_language_servers_sync(servers, document) };
    server_follows(&written, document);

    caret(document, 0);
    insert(document, "😀 ");
    unsafe { helix_language_servers_sync(servers, document) };
    caret(document, 14);
    insert(document, "𝄞");
    unsafe { helix_document_undo(document) };
    unsafe { helix_language_servers_sync(servers, document) };
    caret(document, 3);
    insert(document, "ü");
    unsafe { helix_language_servers_sync(servers, document) };
    server_follows(&written, document);

    let replaced = "all\nnew 😀\n";
    unsafe { helix_document_replace_whole(document, replaced.as_ptr(), replaced.len()) };
    caret(document, 9);
    insert(document, "!");
    unsafe { helix_language_servers_saved(servers, document) };
    server_follows(&written, document);
    diagnostics_are(servers, document, &[(1, 5, "bang\nmore")]);

    caret(document, 10);
    unsafe { helix_document_delete(document, HelixMotion::CharacterLeft, 1) };
    unsafe { helix_language_servers_sync(servers, document) };
    server_follows(&written, document);
    diagnostics_are(servers, document, &[]);

    caret(document, 9);
    typed(servers, document, ".");
    assert_eq!(completion_arrives(servers, document, SERVER_WAIT), Some(vec!["lemon".to_string()]));
    insert(document, "le");
    assert!(unsafe { helix_language_servers_completion_accept(servers, document, 0) });
    assert_eq!(text(document), "use fruit;\nall\nnew 😀.lemon\n");
    assert_eq!(unsafe { helix_document_range(document, 0) }.head, 26);
    assert!(!unsafe { helix_language_servers_completion_accept(servers, document, 0) }, "the list closed");

    typed(servers, document, " ");
    assert_eq!(completion_arrives(servers, document, Duration::from_secs(1)), None);
    typed(servers, document, "ab");
    assert_eq!(completion_arrives(servers, document, SERVER_WAIT), Some(vec!["lemon".to_string()]));
    unsafe { helix_language_servers_completion_close(servers, document) };

    let other = folder.join("other.pearuser-fake");
    std::fs::write(&other, "x\n😀b target\n").unwrap();
    assert!(unsafe { helix_language_servers_definition(servers, document) });
    assert_eq!(places_arrive(servers), vec![(other.display().to_string(), 1, 2)]);
    unsafe { helix_language_servers_hover(servers, document, 0) };
    assert_eq!(hover_arrives(servers), "foo :: proc()\nmakes a foo");

    caret(document, 21);
    assert!(unsafe { helix_language_servers_format(servers, document, INDENT) });
    insert(document, "x");
    assert_eq!(format_arrives(servers, document), (HelixFormatting::Failed, "not formatted: the text changed while it was formatted".to_string()));
    unsafe { helix_document_delete(document, HelixMotion::CharacterLeft, 1) };
    assert!(unsafe { helix_language_servers_format(servers, document, INDENT) });
    assert_eq!(format_arrives(servers, document), (HelixFormatting::Formatted, String::new()));
    assert_eq!(text(document), "use fruit;\nall\n\tnew 😀.lemon ab\n");
    assert_eq!(unsafe { helix_document_range(document, 0) }.head, 22);

    let formatted: Vec<_> = [("new one\n", "pearuser-formatted"), ("keep\n", "pearuser-unformattable")]
        .iter()
        .map(|(opened, extension)| {
            let each = unsafe { helix_document_open(opened.as_ptr(), opened.len()) };
            unsafe { helix_language_servers_open(servers, each, c_path(&folder.join(format!("text.{extension}"))).as_ptr()) };
            each
        })
        .collect();
    assert!(unsafe { helix_language_servers_format(servers, formatted[0], INDENT) });
    assert_eq!(format_arrives(servers, formatted[0]), (HelixFormatting::Formatted, String::new()));
    assert_eq!(text(formatted[0]), "NEW ONE\n");
    assert!(unsafe { helix_language_servers_format(servers, formatted[1], INDENT) });
    assert_eq!(format_arrives(servers, formatted[1]), (HelixFormatting::Failed, "fake-language-server failed: broken input".to_string()));
    assert_eq!(text(formatted[1]), "keep\n");

    let missing: Vec<_> = ["first", "second"].iter().map(|name| unsafe { helix_document_open(name.as_ptr(), name.len()) }).collect();
    for (index, each) in missing.iter().enumerate() {
        unsafe { helix_language_servers_open(servers, *each, c_path(&folder.join(format!("{index}.pearuser-missing"))).as_ptr()) };
    }
    let said = messages(servers, Duration::from_secs(1));
    assert_eq!(said.len(), 1, "{said:?}");
    assert!(said[0].starts_with("pearuser-missing did not start"), "{said:?}");

    unsafe {
        for each in missing.into_iter().chain(formatted) {
            helix_language_servers_close(servers, each);
            helix_document_close(each);
        }
        helix_language_servers_close(servers, document);
        helix_document_close(document);
        helix_language_servers_stop(servers);
    }
    std::fs::remove_dir_all(&folder).unwrap();
}
