//! helix's languages (its languages.toml, merged with the user's) and its grammar fetch and build
//! (helix-loader, patches/helix/one-grammar-pub.patch), behind a C ABI. Grammars are built into
//! helix's first runtime folder, ~/.config/helix/runtime, shared with an installed helix. Queries
//! come from the binary (patches/helix/carried-queries.patch).

use std::ffi::{CStr, CString, OsStr, c_char};
use std::os::unix::ffi::OsStrExt;
use std::path::{Path, PathBuf};
use std::sync::{Arc, LazyLock};

use anyhow::{Context, Result};
use arc_swap::ArcSwap;
use helix_core::syntax::{Loader, config::FileType};
use helix_loader::grammar::{self, BuildStatus, GrammarConfiguration};
use helix_loader::workspace_trust::WorkspaceTrust;

use crate::ffi::require;
use crate::helix_document::HelixText;

struct Language {
    name: String,
    grammar: String,
    extensions: String, // comma-separated, no leading period
}

#[repr(C)]
pub struct HelixLanguage {
    pub name: HelixText,
    pub grammar: HelixText,
    pub extensions: HelixText,
}

#[repr(i32)]
pub enum HelixGrammarBuild {
    Failed,
    Built,
    BuiltOldStillLoaded, // a library once loaded is never unloaded: the new build loads at the next start
}

include!(concat!(env!("OUT_DIR"), "/carried_queries.rs"));

/// The base16 styling guide's slot for each helix scope; a capture takes its longest match. A
/// capture with none draws as text.
pub const SCOPES: [(&str, u8); 15] = [
    ("comment", 0x3),
    ("keyword", 0xE),
    ("string", 0xB),
    ("string.regexp", 0xC),
    ("string.special", 0xC),
    ("constant", 0x9),
    ("constant.character", 0xB),
    ("constant.character.escape", 0xC),
    ("type", 0xA),
    ("constructor", 0xA),
    ("namespace", 0xA),
    ("attribute", 0xA),
    ("function", 0xD),
    ("tag", 0x8),
    ("label", 0x8),
];

/// A grammar's syntax config is read once per loader, a grammar not built as none: after a build,
/// a new loader, as helix does on a config reload.
static LOADER: LazyLock<Arc<ArcSwap<Loader>>> = LazyLock::new(|| Arc::new(ArcSwap::from_pointee(loader_new())));

fn loader_new() -> Loader {
    grammar::initialize_carried_queries(CARRIED_QUERIES);
    let loader = helix_core::config::user_lang_loader(&WorkspaceTrust::new(Default::default())).unwrap_or_else(|_| helix_core::config::default_lang_loader());
    loader.set_scopes(SCOPES.iter().map(|(scope, _)| scope.to_string()).collect());
    loader
}

pub fn loader() -> Arc<Loader> {
    LOADER.load_full()
}

/// The swap itself, which a reload stores into: for a holder that must see each new loader.
pub fn loader_swap() -> Arc<ArcSwap<Loader>> {
    LOADER.clone()
}

/// The languages as the first loader read them: indexes handed out stay valid.
static LANGUAGES: LazyLock<Vec<Language>> = LazyLock::new(|| {
    loader()
        .language_configs()
        .map(|config| Language {
            name: config.language_id.clone(),
            grammar: config.grammar.clone().unwrap_or_else(|| config.language_id.clone()),
            extensions: config
                .file_types
                .iter()
                .filter_map(|file_type| match file_type {
                    FileType::Extension(extension) => Some(extension.as_str()),
                    FileType::Glob(_) => None,
                })
                .collect::<Vec<_>>()
                .join(","),
        })
        .collect()
});

fn text(text: &'static str) -> HelixText {
    HelixText { pointer: text.as_ptr(), length: text.len() }
}

pub(crate) unsafe fn path<'a>(path: *const c_char) -> &'a Path {
    Path::new(OsStr::from_bytes(unsafe { CStr::from_ptr(path) }.to_bytes()))
}

unsafe fn name<'a>(name: *const c_char) -> &'a str {
    require(!name.is_null(), "a null grammar name");
    unsafe { CStr::from_ptr(name) }.to_str().unwrap_or_default()
}

pub fn handed_out(text: impl AsRef<[u8]>) -> *mut c_char {
    CString::new(text.as_ref().to_vec()).unwrap_or_default().into_raw()
}

fn configuration(grammar: &str) -> Result<GrammarConfiguration> {
    grammar::get_grammar_configs()?
        .into_iter()
        .find(|configuration| configuration.grammar_id == grammar)
        .with_context(|| format!("languages.toml has no grammar {grammar}"))
}

#[unsafe(no_mangle)]
pub extern "C" fn helix_language_count() -> usize {
    LANGUAGES.len()
}

#[unsafe(no_mangle)]
pub extern "C" fn helix_language(index: usize) -> HelixLanguage {
    require(index < LANGUAGES.len(), "a language past the last");
    let language = &LANGUAGES[index];
    HelixLanguage { name: text(&language.name), grammar: text(&language.grammar), extensions: text(&language.extensions) }
}

/// The language of the file at path, by helix's file-types; false for none.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn helix_language_for_path(path: *const c_char, index: *mut usize) -> bool {
    require(!path.is_null() && !index.is_null(), "a null path or index");
    let loader = loader();
    let Some(language) = loader.language_for_filename(unsafe { self::path(path) }) else {
        return false;
    };
    let name = &loader.language(language).config().language_id;
    let Some(found) = LANGUAGES.iter().position(|each| &each.name == name) else {
        return false;
    };
    unsafe { *index = found };
    true
}

/// Where the grammar's library is, or is built to. helix_string_free frees it.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn helix_grammar_library(grammar: *const c_char) -> *mut c_char {
    handed_out(library_path(unsafe { name(grammar) }).as_os_str().as_bytes())
}

/// Fetches the grammar at languages.toml's revision and builds it, each only when out of date.
/// Failed sets problem to what went wrong, which helix_string_free frees.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn helix_grammar_build(grammar: *const c_char, problem: *mut *mut c_char) -> HelixGrammarBuild {
    require(!problem.is_null(), "a null problem");
    let grammar = unsafe { name(grammar) };
    let library = library_path(grammar);
    let built = configuration(grammar)
        .and_then(grammar::fetch_grammar)
        .and_then(|_| configuration(grammar))
        .and_then(|configuration| grammar::build_grammar(configuration, None));
    match built {
        Ok(BuildStatus::Built) if loaded(&library) => HelixGrammarBuild::BuiltOldStillLoaded,
        Ok(_) => HelixGrammarBuild::Built,
        Err(error) => {
            unsafe { *problem = handed_out(format!("{error:#}")) };
            HelixGrammarBuild::Failed
        }
    }
}

/// A new loader, which reads each grammar again: one built since the last now colors, injected
/// ones too. Documents start their syntax again after.
#[unsafe(no_mangle)]
pub extern "C" fn helix_languages_reload() {
    LOADER.store(Arc::new(loader_new()));
}

fn library_path(grammar: &str) -> PathBuf {
    helix_loader::runtime_file(PathBuf::from("grammars").join(format!("{grammar}.so")))
}

/// Whether this process has the library open.
fn loaded(library: &Path) -> bool {
    let Ok(path) = CString::new(library.as_os_str().as_bytes()) else {
        return false;
    };
    let handle = unsafe { libc::dlopen(path.as_ptr(), libc::RTLD_LAZY | libc::RTLD_NOLOAD) };
    if handle.is_null() {
        return false;
    }
    unsafe { libc::dlclose(handle) };
    true
}

/// The folder grammars are built into. helix_string_free frees it.
#[unsafe(no_mangle)]
pub extern "C" fn helix_grammars_folder() -> *mut c_char {
    handed_out(helix_loader::runtime_dirs()[0].join("grammars").as_os_str().as_bytes())
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn helix_string_free(text: *mut c_char) {
    require(!text.is_null(), "a null string to free");
    drop(unsafe { CString::from_raw(text) });
}
