// Prints, for each query typed as a step's first word, a line of the names an app's command line
// offers, best first, by the app's built-in conf.
// Usage: helper pearuser|pome <query>...
package main

import "core:fmt"
import "core:os"
import "core:strings"
import forms "../../../vendor/forms/libforms/src"
import pearuser "../../../pearuser/src"
import pearhost "../../../pearuser/src/host"
import pome "../../../pome/src"

pearuser_app: pearuser.Pearuser
pome_app: pome.Pome

main :: proc() {
    no_conf := forms.read_text("an empty conf", "")
    offered: proc(query: string) -> []string
    switch os.args[1] {
    case "pearuser":
        pearuser.lua_start(&pearuser_app)
        pearuser.config_read(&pearuser_app, no_conf)
        offered = pearuser_offered
    case "pome":
        pome.lua_start(&pome_app)
        pome.config_read(&pome_app, no_conf)
        offered = pome_offered
    }
    for query in os.args[2:] {
        fmt.println(strings.join(offered(query), " "))
    }
}

pearuser_offered :: proc(query: string) -> []string {
    completion := &pearuser_app.command_line_completion
    pearhost.command_line_completion_fill(&pearuser_app, query, 0)
    pearhost.completion_match(&pearuser_app, completion, "", query)
    names := make([]string, len(completion.shown))
    for index, position in completion.shown {
        names[position] = completion.candidates[index].text
    }
    return names
}

pome_offered :: proc(query: string) -> []string {
    _, ghosts := pome.command_line_ghosts(&pome_app, query)
    names := make([]string, len(ghosts))
    for ghost, index in ghosts {
        names[index] = strings.trim_space(ghost)
    }
    return names
}
