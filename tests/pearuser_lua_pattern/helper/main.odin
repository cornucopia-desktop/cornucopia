// For each stdin line "PATTERN TEXT", both hex: "refused" when the Lua pattern gets no regex,
// else whether the regex finds a match in the text. With "regex", PATTERN is a #match? one.
// Usage: helper [regex]
package main

import "core:bufio"
import "core:encoding/hex"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:text/regex"
import "../../../pearuser/src/grammar"

main :: proc() {
    scanner: bufio.Scanner
    bufio.scanner_init(&scanner, os.to_stream(os.stdin))
    for bufio.scanner_scan(&scanner) {
        defer free_all(context.temp_allocator)
        pattern_hex, _, text_hex := strings.partition(bufio.scanner_text(&scanner), " ")
        pattern, _ := hex.decode(transmute([]u8)pattern_hex, context.temp_allocator)
        text, _ := hex.decode(transmute([]u8)text_hex, context.temp_allocator)
        expression, translated := grammar.lua_pattern_regex(string(pattern), context.temp_allocator)
        if len(os.args) > 1 && os.args[1] == "regex" {
            expression, translated = grammar.query_regex(string(pattern), context.temp_allocator), true
        }
        if !translated {
            fmt.println("refused")
            continue
        }
        compiled, problem := regex.create(expression, {}, context.temp_allocator)
        if problem != nil {
            fmt.println("refused")
            continue
        }
        _, held := regex.match(compiled, string(text))
        fmt.println(held ? "true" : "false")
    }
}
