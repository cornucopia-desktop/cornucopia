# liblock

A lock screen without its drawing, in C. It holds what is typed, checks the password, and lays the
screen out. oranger's lock screen and `console/`'s ttylock are built on it, so they look the same.

A program that uses it does five things:

1. It calls `lock_check_ran` first in `main`. The password check is the same binary, started again in
   its own process, so a PAM module that crashes cannot end the program.
2. It calls `lock_begin` with a caption, for example the user's name. Without a caption, the screen asks
   for a user first.
3. It gives each typed character to `lock_type`.
4. It watches `answer` while the stage is `LOCK_CHECKING`, and calls `lock_answered` when it is readable.
5. It paints the lines that `lock_look` returns. Each line has its text, its base16 color, and whether it
   is the field.

The check uses the PAM service `login`, which each distribution has. A program can give `lock_begin` a check
of its own, as ttylock does for the disk's password. If that check fails, the screen shows its reason. liblock allocates nothing; only the check's process
uses the heap, because libpam frees the answers it gets.
