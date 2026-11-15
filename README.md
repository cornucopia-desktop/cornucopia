# fig

The fig desktop environment. fig system (the Void overlay and ISO) stays in the old fig repo
(github.com/ItsNotPaths/fig) until it gets its own.

    ./download-deps.sh

| Folder | What |
|---|---|
| `oranger/` | the WM; starts as a copy of hedl |
| `plumer/` | runs command lines, in the drawer |
| `figer/` | launcher and configurer; joins when its rewrite is done |
| `sc2st/` | status, workspaces and windows; left slot |
| `sc2fm/` | file manager; `--side` for the right slot |
| `sc2ed/` | editor |
| `libsc2ui/` | shared UI library and theme reader |
| `libsc2fields/` | the fields memfd, both sides |
| `vendor/` | sc2, kippsrv, oket's `cl` and kipp, filled by `./download-deps.sh` at pinned commits |
