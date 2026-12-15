# pome

One text at a time, with no chrome: the text, and a strip under it. A second window is a second
pome, opened by the WM. pome is built on pearuser's packages (`text`, `helix`, `grammar`), through
the `pear` collection, on libsc2ui.

    ../build.sh pome    # sc2, the libs, pearuser for its rust-util-deps, then pome
    ../vendor/sc2/build/sc2 build/pome FILE

alt+c opens the command line in the strip: a pearline line, as in pearuser. `open PATH` shows a
file; PATH:LINE:COL puts the caret there. alt+shift+left and right go back and forward.
ctrl+alt+arrows light the nearest link (a path, path:line:col or URL) while alt is held;
alt+enter follows it, enter the one under the caret, shift+enter is always a new line. ctrl+s
saves, ctrl+f finds, alt+k lists the binds. They are in ~/.config/pome/pome.conf; your ops go in
~/.config/pome/pearline.lua.
