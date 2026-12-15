# pome

One view at a time, with no chrome, and a strip under it: the editor (alt+e), files (alt+f) or
the terminal (alt+t). Each keeps its state while another shows: the listing stays in its folder,
the shell runs on. A second window is a second pome, opened by the WM. pome is built on pearuser's packages (`text`, `helix`, `grammar`), through
the `pear` collection, on libsc2ui.

    ../build.sh pome    # sc2, the libs, pearuser for its rust-util-deps, then pome
    ../vendor/sc2/build/sc2 build/pome [FILE or FOLDER]

A folder, or no path for the one pome starts in, opens in files as its listing: an entry a line, a
folder's ending in /. Edit it as text and save: a changed line renames its entry, a line gone
goes to the trash, a new line makes a file, or a folder when it ends in /. enter opens the entry
on its line: a folder in files, a file in the editor. alt+shift+left and right go between the
folders it was in. Move entries with mv; an unedited listing follows its folder.

alt+c opens the command line, a pearline line as in pearuser, with the pane above it: the lines
entered there, one run at a time, with what each gave and said. alt+shift+left and right step
the runs while it is open; esc closes both. `open PATH` shows a file; PATH:LINE:COL puts the
caret there. Otherwise alt+shift+left and right go back and forward between places.
ctrl+alt+arrows light the nearest link (a path, path:line:col or URL) while alt is held;
alt+enter follows it, enter the one under the caret, shift+enter is always a new line. ctrl+s
saves, ctrl+f finds, alt+k lists the binds. They are in ~/.config/pome/pome.conf; your ops go in
~/.config/pome/pearline.lua. Unsaved edits are kept per workspace and come back when pome next
opens a file there.
