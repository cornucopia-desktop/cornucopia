// Opens file in pome, as its window does, and prints a line each: the status line; whether the file
// is colored; the status line once the grammar of the first language that query matches is built;
// whether the file is colored then; and the names of the languages query matches.
// Usage: helper <file> <query>
package main

import "core:fmt"
import "core:time"
import "core:os"
import pome "../../../pome/src"
import "../../../pearuser/src/grammar"
import pearhost "../../../pearuser/src/host"
import "../../../pearuser/src/text"

host: pome.Pome

main :: proc() {
    pome.lua_start(&host)
    pearhost.language_servers_start(&host)
    pome.document_open(&host, os.args[1])
    fmt.println(pearhost.message_text(&host))
    fmt.println(text.colored(&host.documents[0]))
    languages := grammar.languages_read()
    matching := grammar.languages_matching(languages, os.args[2])
    pearhost.grammar_build(&host, languages[matching[0]])
    for len(pearhost.slots_used(&host.grammar_builds)) > 0 {
        time.sleep(5 * time.Millisecond)
        pearhost.grammar_builds_take(&host)
    }
    fmt.println(pearhost.message_text(&host))
    fmt.println(text.colored(&host.documents[0]))
    for index in matching {
        fmt.print(languages[index].name, "")
    }
    fmt.println()
}
