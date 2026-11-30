// helper LINE: exec_line.words of LINE, each word between < and >, one a line; "refused" when
// it is not ok.
package helper

import "core:fmt"
import "core:os"
import exec_line "../../../figer/src/exec_line"

main :: proc() {
    if len(os.args) != 2 {
        os.exit(2)
    }
    words, ok := exec_line.words(os.args[1])
    if !ok {
        fmt.println("refused")
        return
    }
    for word in words {
        fmt.printfln("<%s>", word)
    }
}
