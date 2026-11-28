//! neo_frizbee's fuzzy match, the matcher fff ranks with, over any list of strings.

use std::ffi::{CStr, c_char};

use neo_frizbee::{Config, Matcher};

/// Writes the indices of `haystacks` that match `query`, best first, into `out`, at most
/// `capacity` of them; returns how many. The query takes fzf's atoms: 'foo ^foo foo$ !foo.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn fuzzy_match(query: *const c_char, haystacks: *const *const c_char, count: usize, out: *mut u32, capacity: usize) -> usize {
    let query = unsafe { CStr::from_ptr(query) }.to_string_lossy();
    let haystacks: Vec<_> = (0..count)
        .map(|index| unsafe { CStr::from_ptr(*haystacks.add(index)) }.to_string_lossy())
        .collect();
    let mut matches = Matcher::from_query(&query, &Config::default()).match_list(&haystacks);
    matches.sort();
    let written = matches.len().min(capacity);
    for (index, found) in matches.iter().take(written).enumerate() {
        unsafe { *out.add(index) = found.index };
    }
    written
}
