package ui

PATH_CAPACITY :: 4096  // Linux's PATH_MAX

// A path held by value, so it is copied, never freed. A longer one is cut.
Path :: struct {
    bytes:  [PATH_CAPACITY]u8,
    length: int,
}

path_set :: proc(path: ^Path, text: string) {
    path.length = copy(path.bytes[:], text)
}

// Points into path, so it holds only while path is not set or moved.
path_string :: proc(path: ^Path) -> string {
    return string(path.bytes[:path.length])
}

path_of :: proc(text: string) -> (path: Path) {
    path_set(&path, text)
    return
}
