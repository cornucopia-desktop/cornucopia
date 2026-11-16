package main

// (hole plumer-send :tags (plumer fields) :sev gap :needs (plumer-manager)) :send waits for libsc2fields (U).
builtin_send :: proc(line: string) -> (ok: bool, message: string) {
    return false, "fields unbuilt"
}
