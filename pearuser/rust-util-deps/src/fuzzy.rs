//! neo_frizbee's fuzzy match, the matcher fff ranks with, over any list of strings.

use std::ffi::{CStr, c_char};

use neo_frizbee::{Config, Matcher};

use crate::ffi::require;

/// Writes the indices of `haystacks` that match `query`, best first, into `out`, at most
/// `capacity` of them; returns how many. The query takes fzf's atoms: 'foo ^foo foo$ !foo.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn fuzzy_match(query: *const c_char, haystacks: *const *const c_char, count: usize, out: *mut u32, capacity: usize) -> usize {
    require(!query.is_null(), "a null query");
    require(count == 0 || !haystacks.is_null(), "null haystacks");
    require(capacity == 0 || !out.is_null(), "a null out");
    let haystacks: Vec<_> = (0..count)
        .map(|index| {
            let haystack = unsafe { *haystacks.add(index) };
            require(!haystack.is_null(), "a null haystack");
            unsafe { CStr::from_ptr(haystack) }.to_string_lossy()
        })
        .collect();
    let haystacks: Vec<&str> = haystacks.iter().map(|haystack| haystack.as_ref()).collect();  // the &str matcher fff links already
    let query = unsafe { CStr::from_ptr(query) }.to_string_lossy();
    let mut matches = Matcher::from_query(&query, &Config::default()).match_list(&haystacks);
    matches.sort();
    let written = matches.len().min(capacity);
    for (index, found) in matches.iter().take(written).enumerate() {
        unsafe { *out.add(index) = found.index };
    }
    written
}
