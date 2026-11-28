# libforms

The reader for fig's `.conf` files, in C with an Odin binding (`src/forms.odin`): s-expression forms, a
kind then `:key value` pairs, with `;` comments. Nothing is evaluated. A value may be
`(from "PATH" :key)`, read from another file, and a form `(from "PATH" :kind)` takes in every form
of that kind from another file. Decisions 11 and 12 in `../../ws.md`.

    figlibs/libforms/build.sh
