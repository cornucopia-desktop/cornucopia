# plumer

Runs command lines with `cl` (`../vendor/cl`), in `foot --app-id=plumer plumer`. Odin.
See "The session and plumer" in `../docs/hedl2.md`.

    mkdir -p plumer/build && odin build plumer -out:plumer/build/plumer -vet -strict-style

Test: `tests/plumer/test.py oranger/build/oranger plumer/build/plumer`.
