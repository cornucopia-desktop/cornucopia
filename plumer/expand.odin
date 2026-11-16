package main

import "core:strings"

// (hole plumer-expand :tags (plumer fields) :sev gap) $pl_ fields wait for libsc2fields (U).
expand :: proc(text: string) -> (out: string, message: string) {
    if strings.contains(text, "$pl_") {
        return text, "fields unbuilt"
    }
    return text, ""
}
