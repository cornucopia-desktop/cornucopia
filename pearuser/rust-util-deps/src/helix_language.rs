//! helix's languages (its languages.toml, merged with the user's) and its grammar fetch and build
//! (helix-loader, patches/helix/one-grammar-pub.patch), behind a C ABI. Grammars are built into
//! helix's first runtime folder, ~/.config/helix/runtime, shared with an installed helix.

use std::ffi::{CStr, CString, OsStr, c_char};
use std::os::unix::ffi::OsStrExt;
use std::path::{Path, PathBuf};
use std::sync::LazyLock;

use anyhow::{Context, Result};
use helix_core::syntax::{Loader, config::FileType};
use helix_loader::grammar::{self, GrammarConfiguration, GrammarSource};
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

static LOADER: LazyLock<Loader> = LazyLock::new(|| {
    helix_core::config::user_lang_loader(&WorkspaceTrust::new(Default::default())).unwrap_or_else(|_| helix_core::config::default_lang_loader())
});

static LANGUAGES: LazyLock<Vec<Language>> = LazyLock::new(|| {
    LOADER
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

unsafe fn path<'a>(path: *const c_char) -> &'a Path {
    Path::new(OsStr::from_bytes(unsafe { CStr::from_ptr(path) }.to_bytes()))
}

unsafe fn name<'a>(name: *const c_char) -> &'a str {
    require(!name.is_null(), "a null grammar name");
    unsafe { CStr::from_ptr(name) }.to_str().unwrap_or_default()
}

fn handed_out(text: impl AsRef<[u8]>) -> *mut c_char {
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
    let Some(language) = LOADER.language_for_filename(unsafe { self::path(path) }) else {
        return false;
    };
    unsafe { *index = language.idx() };
    true
}

/// Where the grammar's library is, or is built to. helix_string_free frees it.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn helix_grammar_library(grammar: *const c_char) -> *mut c_char {
    let library = helix_loader::runtime_file(PathBuf::from("grammars").join(format!("{}.so", unsafe { name(grammar) })));
    handed_out(library.as_os_str().as_bytes())
}

/// The folder its src/ and queries/ are in, once fetched; false for a grammar languages.toml
/// does not name. helix_string_free frees it.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn helix_grammar_source(grammar: *const c_char, folder: *mut *mut c_char) -> bool {
    require(!folder.is_null(), "a null folder");
    let Ok(configuration) = configuration(unsafe { name(grammar) }) else {
        return false;
    };
    let found = match configuration.source {
        GrammarSource::Local { path } => PathBuf::from(path),
        GrammarSource::Git { subpath, .. } => {
            let fetched = helix_loader::runtime_dirs()[0].join("grammars").join("sources").join(&configuration.grammar_id);
            subpath.map_or(fetched.clone(), |subpath| fetched.join(subpath))
        }
    };
    unsafe { *folder = handed_out(found.as_os_str().as_bytes()) };
    true
}

/// Fetches the grammar at languages.toml's revision and builds it, each only when out of date.
/// false with what went wrong in problem, which helix_string_free frees.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn helix_grammar_build(grammar: *const c_char, problem: *mut *mut c_char) -> bool {
    require(!problem.is_null(), "a null problem");
    let grammar = unsafe { name(grammar) };
    let built = configuration(grammar)
        .and_then(grammar::fetch_grammar)
        .and_then(|_| configuration(grammar))
        .and_then(|configuration| grammar::build_grammar(configuration, None));
    match built {
        Ok(_) => true,
        Err(error) => {
            unsafe { *problem = handed_out(format!("{error:#}")) };
            false
        }
    }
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
