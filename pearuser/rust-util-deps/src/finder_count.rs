//! A folder counted as fff's walker sees it, for pearuser's guess of the memory fff's index of it
//! takes. The walk stops once the guess passes the limit.

use std::ffi::{CStr, OsStr, c_char};
use std::os::unix::ffi::OsStrExt;
use std::path::Path;
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};

use ignore::{WalkBuilder, WalkState};

use crate::ffi::require;

#[repr(C)]
pub struct FinderCount {
    pub files: u64,
    pub folders: u64,
    pub path_bytes: u64,
}

/// bytes = base + per_file * files + per_folder * folders + per_path_byte * path_bytes
#[repr(C)]
pub struct FinderWeights {
    pub base: f64,
    pub per_file: f64,
    pub per_folder: f64,
    pub per_path_byte: f64,
}

/// Counts `folder` into `out`; false when the guess passed `limit` bytes and the walk stopped,
/// `out` then holding what was counted so far.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn finder_count(folder: *const c_char, weights: *const FinderWeights, limit: f64, out: *mut FinderCount) -> bool {
    require(!folder.is_null() && !weights.is_null() && !out.is_null(), "a null folder, weights or out");
    let folder = Path::new(OsStr::from_bytes(unsafe { CStr::from_ptr(folder) }.to_bytes()));
    let weights = unsafe { &*weights };
    let (files, folders, path_bytes) = (AtomicU64::new(0), AtomicU64::new(0), AtomicU64::new(0));
    let over = AtomicBool::new(false);
    let in_git = folder.ancestors().any(|above| above.join(".git").exists());
    let mut builder = WalkBuilder::new(folder);
    builder.hidden(!in_git).git_ignore(true).git_exclude(true).git_global(true).ignore(true);
    if !in_git && let Some(overrides) = fff::ignore::non_git_repo_overrides(folder) {
        builder.overrides(overrides);
    }
    builder.build_parallel().run(|| {
        Box::new(|entry| {
            let Ok(entry) = entry else { return WalkState::Continue };
            let path = entry.path();
            if path.components().any(|part| part.as_os_str() == ".git") {
                return WalkState::Continue;
            }
            match entry.file_type() {
                Some(kind) if kind.is_file() => {
                    files.fetch_add(1, Ordering::Relaxed);
                    let relative = path.strip_prefix(folder).map_or(0, |rest| rest.as_os_str().len());
                    path_bytes.fetch_add(relative as u64, Ordering::Relaxed);
                }
                Some(kind) if kind.is_dir() && entry.depth() > 0 => {
                    folders.fetch_add(1, Ordering::Relaxed);
                }
                _ => return WalkState::Continue,
            }
            let guess = weights.base
                + weights.per_file * files.load(Ordering::Relaxed) as f64
                + weights.per_folder * folders.load(Ordering::Relaxed) as f64
                + weights.per_path_byte * path_bytes.load(Ordering::Relaxed) as f64;
            if guess > limit {
                over.store(true, Ordering::Relaxed);
                return WalkState::Quit;
            }
            WalkState::Continue
        })
    });
    unsafe {
        *out = FinderCount {
            files: files.into_inner(),
            folders: folders.into_inner(),
            path_bytes: path_bytes.into_inner(),
        };
    }
    !over.into_inner()
}
