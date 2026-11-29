//! A served document's text is its server's (ws.md Workstream H): through edits made before the
//! server is initialized, typing not yet committed, undo, a whole replacement, and characters past
//! UTF-16's first plane. A server that is not installed says so, once. One test in its own binary: helix-loader reads the config folder once.

use std::ffi::CString;
use std::os::unix::ffi::OsStrExt;
use std::path::Path;
use std::time::{Duration, Instant};

use pearuser_rust_util_deps::helix_document::*;
use pearuser_rust_util_deps::helix_language::helix_string_free;
use pearuser_rust_util_deps::helix_lsp::*;

const SERVER_WAIT: Duration = Duration::from_secs(10);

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
         [language-server.pearuser-missing]\ncommand = \"pearuser-no-such-server\"\n\n\
         [[language]]\nname = \"pearuser-missing\"\nscope = \"source.pearuser-missing\"\nfile-types = [\"pearuser-missing\"]\nlanguage-servers = [\"pearuser-missing\"]\n",
        env!("CARGO_BIN_EXE_fake-language-server"),
        written.display().to_string(),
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

    let missing: Vec<_> = ["first", "second"].iter().map(|name| unsafe { helix_document_open(name.as_ptr(), name.len()) }).collect();
    for (index, each) in missing.iter().enumerate() {
        unsafe { helix_language_servers_open(servers, *each, c_path(&folder.join(format!("{index}.pearuser-missing"))).as_ptr()) };
    }
    let said = messages(servers, Duration::from_secs(1));
    assert_eq!(said.len(), 1, "{said:?}");
    assert!(said[0].starts_with("pearuser-missing did not start"), "{said:?}");

    unsafe {
        for each in missing {
            helix_language_servers_close(servers, each);
            helix_document_close(each);
        }
        helix_language_servers_close(servers, document);
        helix_document_close(document);
        helix_language_servers_stop(servers);
    }
    std::fs::remove_dir_all(&folder).unwrap();
}
