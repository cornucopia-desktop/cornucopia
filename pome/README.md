# pome

One text at a time, with no chrome: the text, and a strip under it. A second window is a second
pome, opened by the WM. pome is built on pearuser's packages (`text`, `helix`, `grammar`), through
the `pear` collection, on libsc2ui.

    ../build.sh pome    # sc2, the libs, pearuser for its rust-util-deps, then pome
    ../vendor/sc2/build/sc2 build/pome FILE

alt+c opens the command line in the strip: a pearline line, as in pearuser. ctrl+s saves, ctrl+f
finds, and alt+k lists the binds. They are in ~/.config/pome/pome.conf; your ops go in
~/.config/pome/pearline.lua.
