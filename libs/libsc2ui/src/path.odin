package ui

PATH_CAPACITY :: 4096  // Linux's PATH_MAX

// A path held by value, so it is copied, never freed. A longer one is cut. A NUL follows it.
Path :: struct {
    bytes:  [PATH_CAPACITY + 1]u8,
    length: int,
}

path_set :: proc(path: ^Path, text: string) {
    path.length = copy(path.bytes[:PATH_CAPACITY], text)
    path.bytes[path.length] = 0
}

// Points into path, so it holds only while path is not set or moved.
path_string :: proc(path: ^Path) -> string {
    return string(path.bytes[:path.length])
}

// The same rule as path_string.
path_cstring :: proc(path: ^Path) -> cstring {
    return cstring(&path.bytes[0])
}

path_of :: proc(text: string) -> (path: Path) {
    path_set(&path, text)
    return
}
