# sc2st

Status bar replacement in the left slot: clock and system stuff, then every workspace and its
windows and tabs in `@` order. Reads the WM over kipp.

    mkdir -p sc2st/build && odin build sc2st -out:sc2st/build/sc2st -vet -strict-style
    vendor/sc2/build/sc2host sc2st/build/sc2st

`buttons.conf` (in `$XDG_CONFIG_HOME/sc2st/`, else `$XDG_DATA_DIRS/sc2st/`), one form per button,
shown in file order. `:state` makes a toggle, lit while that command exits 0:

    (button :icon "󰔎" :run "bar-actions nightlight" :state "bar-actions nightlight --on")
    (button :icon "" :run "figer --calendar")
