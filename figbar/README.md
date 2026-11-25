# figbar

fig's status bar: one sc2 panel on the top edge with the tags, the date, the tray and the
notification mark, all read from kippsrv. Its config is `figbar.conf`, the look only.

    ../vendor/sc2/build.sh && ../libsc2ui/build.sh
    ../libforms/build.sh && ../libbase16/build.sh && ../libicons/build.sh && ../libshapes/build.sh
    odin build . -out:build/figbar -vet -strict-style
    ../vendor/sc2/build/sc2host build/figbar [SOCKET]

The plan is Workstream S in `../ws.md`.
