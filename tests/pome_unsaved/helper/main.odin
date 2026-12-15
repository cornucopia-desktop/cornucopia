// Steps on pome's documents with no window, as one run of pome: "start PATH" (pome PATH),
// "type TEXT" (typed into the shown document), "keep" (the rings written, as a second after an
// edit), "save". Prints, after each, the documents open and the shown one's path, whether it is
// modified, and its text with each line break as |.
// Usage: helper <step>...
package main

import "core:fmt"
import "core:os"
import "core:strings"
import ui "libs:libsc2ui/src"
import pome "../../../pome/src"
import pearhost "../../../pearuser/src/host"
import "../../../pearuser/src/text"

host: pome.Pome

main :: proc() {
    pearhost.language_servers_start(&host)
    pome.lua_start(&host)
    for step in os.args[1:] {
        kind, _, argument := strings.partition(step, " ")
        switch kind {
        case "start":
            pome.document_open(&host, argument)
            pome.unsaved_reopen(&host, argument)
        case "type":
            text.type_in(pome.document_shown(&host), argument)
        case "keep":
            pome.unsaved_write(&host)
        case "save":
            pearhost.text_save(&host, pome.document_shown(&host))
        }
        shown := pome.document_shown(&host)
        contents, _ := strings.replace_all(text.contents(shown), "\n", "|")
        fmt.printf("%d\t%s\t%v\t%s\n", host.document_count, ui.path_string(&shown.path), text.modified(shown), contents)
    }
}
