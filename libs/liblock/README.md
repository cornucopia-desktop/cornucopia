# liblock

A lock screen without its drawing, in C. It holds the typed password, checks it with PAM, and gives
the lines to show. oranger's own lock screen is built on it.

A program that uses it does four things:

1. It calls `lock_check_ran` first in `main`. The password check is the same binary, started again in
   its own process, so a PAM module that crashes cannot end the program.
2. It gives each typed character to `lock_type`.
3. It watches `answer` while the stage is `LOCK_CHECKING`, and calls `lock_answered` when it is readable.
4. It draws what `lock_look` returns.

The check uses the PAM service `login`, which each distribution has. liblock allocates nothing; only the
check's process uses the heap, because libpam frees the answers it gets.
