# <img src="../assets/pear-logo.svg" width="64" align="center" alt="the pearuser logo"> pearuser

Files, text and images in tabs: a file manager's chrome around whatever the file is. One sc2
program on libsc2ui.

    ../build.sh                       # once, for sc2 and the libs
    ./download-deps.sh                # once, for hatchzip, fff and helix
    ./build.sh
    ../vendor/sc2/build/sc2 build/pearuser

A folder opens as a listing, an image in the image view, an archive as a listing, read by
hatchzip, and any other file as text, on helix's core with its language servers. A terminal tab
is a shell on a pty; terminal 1's sets the workspace. The tab row groups tabs by kind: files,
editor, terminal. alt+f, alt+e and alt+t show a kind, alt+1 to 9 a tab of the shown kind. The
preview panel (alt+v) shows the entry under the listing's cursor, alt+p finds a file with fff,
and ctrl+f finds in the shown text or listing. ctrl+c, ctrl+x and ctrl+v copy, cut and paste: text
in a text tab, files in a listing. The button row has the same three. Files go through the desktop's
clipboard, so other file managers can take them. A paste overwrites nothing.

The command line and every bind and button run pearline: bash, plus Lua ops into pearuser's
state, as in `../libs/libpearline/README.md`. `open_tab %w`, `pick | open_tab`.

`~/.config/pearuser/pearuser.conf` holds the views, the binds, the buttons and the text
settings, each explained in the file. pearuser writes it when none is there, and reads it again
when it changes. `pearuser --install` puts the binary in `~/.local/bin`, a desktop entry and that
config in place; `--uninstall` takes them out.
