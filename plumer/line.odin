package main

// (hole plumer-line :tags plumer :sev blocker) no line editor; nothing can be typed.
line_key :: proc(key: byte) -> (line: string, entered: bool) {
    return "", false
}
