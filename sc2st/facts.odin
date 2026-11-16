package sc2st

import "core:fmt"
import "core:slice"
import "core:strings"
import kipp "../libkipp"

// The facts sc2st draws, by "kind\tsubject", holding their attributes. A drop's subject is that
// same key.
Facts :: map[string]string

KEPT_KINDS :: [?]string{"seat", "ws", "win", "focus", "net", "sink", "power", "bt", "bt_radio", "tray"}

facts_apply :: proc(facts: ^Facts, line: string) {
    message := kipp.parse(line)
    if message.kind == "drop" {
        if message.subject in facts {
            key, attributes := delete_key(facts, message.subject)
            delete(key)
            delete(attributes)
        }
        return
    }
    kept := KEPT_KINDS
    if message.subject == "" || !slice.contains(kept[:], message.kind) {
        return
    }
    key := fmt.tprintf("%s\t%s", message.kind, message.subject)
    if attributes, found := &facts[key]; found {
        delete(attributes^)
        attributes^ = strings.clone(message.attributes)
        return
    }
    facts[strings.clone(key)] = strings.clone(message.attributes)
}

facts_clear :: proc(facts: ^Facts) {
    for key, attributes in facts {
        delete(key)
        delete(attributes)
    }
    clear(facts)
}

// One attribute of one fact; "" when either is missing.
fact_attribute :: proc(facts: ^Facts, kind, subject, key: string) -> string {
    return kipp.attribute(facts[fmt.tprintf("%s\t%s", kind, subject)], key)
}
