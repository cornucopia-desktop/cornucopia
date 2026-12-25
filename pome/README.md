# <img src="../assets/apple-logo.svg" width="64" align="center" alt="the pome logo"> pome

One view at a time, with no chrome, and a strip under it: the editor (alt+e), files (alt+f) or
the terminal (alt+t). Each keeps its state while another shows: the listing stays in its folder,
the shell runs on. A second window is a second pome, opened by the WM. pome is built on pearuser's packages (`text`, `helix`, `grammar`), through
the `pear` collection, on libsc2ui.

    ../build.sh pome    # sc2, the libs, pearuser for its rust-util-deps, then pome
    ../vendor/sc2/build/sc2 build/pome [FILE or FOLDER]

A folder, or no path for the one pome starts in, opens in files, listed as oket lists it: a `..`
row, then mode, size (as `ls -h`), date and name for each entry, folders first. Up and down put the
caret at the end of a name. A mode's rwx flags can be edited in place; other edits to a row's
columns are ignored. ctrl+s applies the rows: a name changed renames, a row marked with ctrl+Delete
goes to the trash, a new row from shift+enter (at the end of a name) is made with a new file's mode,
a folder when its name ends in /. enter goes into a folder (or up, on `..`) or opens a file in the
editor; alt+enter cds the terminal to the row's folder; alt+backspace goes up, ctrl+f finds as in a
text, what git ignores is left out and ctrl+b shows it, f5 drops the edits. Each folder keeps its caret; alt+shift+left
and right go between the folders it was in. Move entries with mv; a listing follows its folder.

alt+c opens the command line, a pearline line as in pearuser, with the pane above it: the lines
entered there, one run at a time, with what each gave and said, stderr included. From the
editor a line runs in the document's workspace, and %w is it; from files, in the listing's folder.
The line is one row with no
list: the best candidate that starts with the last word shows ghosted after the caret, then the ops
that match it any other way (`fmt → format`), up and down cycle it, tab puts it in; on an empty line, up and down step through the history. alt+shift+left and right step
the runs while it is open; esc closes both. `open PATH` shows a file; PATH:LINE:COL puts the
caret there. Otherwise alt+shift+left and right go back and forward between places. Ops that
list places into the pane, each row a link: `grep PATTERN [FOLDER]` (rg), `files [PATTERN]
[FOLDER]` (fd), `references_at_caret`, `symbols NAME` and `diagnostics` (the language servers').
Edits are lines too: `find TEXT` and `match REGEX` select every match, `put TEXT` (or its input,
a line for each selection) goes in place of them, so `find foo && put bar` and `selection | sort |
put`. `%s` is the selection (in files, the selected entries' paths), `%f` the shown file, `%l` the
caret's line, `%d` the shown folder, `%w` the workspace.
Holding alt, the arrows light the nearest link (a path, path:line:col or URL) that way, in the
pane while the command line is open, else in the shown view; enter follows it and closes the
command line, and lifting alt drops it. With nothing lit, alt+enter and enter follow the link
under the caret; shift+enter is always a new line. alt+n and alt+p follow the shown run's next
and previous result, the leftmost link on a row, with no pane open. F12 goes to the definition.
A file changed on disk is read again, or asked about when it has edits. ctrl+s saves, ctrl+f finds, alt+k lists the binds.
Text is colored once its language's grammar is built: alt+g lists the languages, enter builds one.
Grammars are shared with pearuser and helix. They are in ~/.config/pome/pome.conf; your ops go in
~/.config/pome/pearline.lua. Unsaved edits are kept per workspace and come back when pome next
opens a file there.
