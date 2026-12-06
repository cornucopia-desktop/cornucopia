// Binding for piece.h, taking Odin's strings.
package piece

import "core:fmt"
import "core:os"
import "core:strings"

foreign import library {"../build/libpiece.a", "../../../vendor/forms/libforms/build/libforms.a"}

@(default_calling_convention = "c", private = "file")
foreign library {
    piece_information :: proc(name, version, notices, readme: cstring, count: i32, arguments: [^]cstring) -> bool ---
    piece_install_binary :: proc(name: cstring) -> bool ---
    piece_install_file :: proc(name, path, text: cstring) -> bool ---
    piece_uninstall :: proc(name: cstring, paths: [^]cstring, count: uint) -> bool ---
}

// `<piece> --version`, `--license` and `--readme` print and exit; any other arguments return to it.
information_flags :: proc(name: string, version: int, notices, readme: cstring) {
    arguments := temporary_cstrings(os.args)
    if piece_information(temporary_cstring(name), temporary_cstring(fmt.tprintf("%02d", version)), notices, readme, i32(len(arguments)), raw_data(arguments)) {
        os.exit(0)
    }
}

install_binary :: proc(name: string) -> bool {
    return piece_install_binary(temporary_cstring(name))
}

install_file :: proc(name, path, text: string) -> bool {
    return piece_install_file(temporary_cstring(name), temporary_cstring(path), temporary_cstring(text))
}

uninstall :: proc(name: string, paths: []string) -> bool {
    converted := temporary_cstrings(paths)
    return piece_uninstall(temporary_cstring(name), raw_data(converted), uint(len(converted)))
}

@(private = "file")
temporary_cstring :: proc(text: string) -> cstring {
    return strings.clone_to_cstring(text, context.temp_allocator)
}

@(private = "file")
temporary_cstrings :: proc(texts: []string) -> []cstring {
    converted := make([]cstring, len(texts), context.temp_allocator)
    for text, index in texts {
        converted[index] = temporary_cstring(text)
    }
    return converted
}
