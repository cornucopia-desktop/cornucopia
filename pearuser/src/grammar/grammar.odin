// The grammar tab, the one tab with no path: every language, a * on the built ones.
package grammar

import ui "../../../libsc2ui/src"

Grammar :: struct {
    filter: string,
}

// (hole grammar-tab :tags pearuser :sev gap :needs (tree-sitter-runtime)) no language list; nothing is fetched or built.
draw :: proc(app: ^ui.App, grammar: ^Grammar) {
}

// Bash ships in the binary; the command line asks it first.
// (hole tree-sitter-runtime :tags pearuser :sev gap) tree-sitter is not linked; no grammar loads, so nothing parses as bash.
bash_parses :: proc(line: string) -> bool {
    return false
}
