// ttylock: liblock's screen on a text console.
//     ttylock login                          asks for a user and a password, then runs login -f
//     ttylock disk DEVICE NAME [OPTION...]   asks for the password and opens DEVICE with cryptsetup
#include <errno.h>
#include <fcntl.h>
#include <linux/kd.h>
#include <poll.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/wait.h>
#include <termios.h>
#include <unistd.h>

#include "lock.h"
#include "palette.h"  // build.sh's: static const char *const palette[16]

#define OPEN_ARGUMENT "--open-disk"
#define DISK_LOG "/run/ttylock.log"

enum { CLOCK_TICK = 1000 };  // milliseconds
enum { CRYPTSETUP_WRONG_PASSWORD = 2 };  // its exit status

static struct termios saved_terminal;
static bool           is_console;  // a text console, not a pty or a serial line

// ---- the disk check's own process ----

// Reads what a program says to its end: all of it goes to stderr, the log, and what fits to text.
static size_t output_take(int file, char *text, size_t capacity) {
    char    bytes[256];
    size_t  length = 0;
    ssize_t count;
    while ((count = read(file, bytes, sizeof bytes)) > 0) {
        if (write(STDERR_FILENO, bytes, count) < 0) {}  // the screen still shows it
        size_t taken = (size_t)count < capacity - length ? (size_t)count : capacity - length;
        memcpy(text + length, bytes, taken);
        length += taken;
    }
    return length;
}

// arguments: DEVICE NAME [OPTION...]. cryptsetup reads the password from this process's stdin.
static int disk_open(int count, char **arguments) {
    char *command[count + 8];
    int   length = 0;
    command[length++] = "cryptsetup";
    for (int index = 2; index < count; index++)
        command[length++] = arguments[index];
    char *rest[] = {"open", "--type", "luks", "--key-file", "-", arguments[0], arguments[1], nullptr};
    memcpy(command + length, rest, sizeof rest);

    char  answer[LOCK_REASON_CAPACITY] = {LOCK_ANSWER_FAILED};
    int   status = 0, output[2];
    if (pipe2(output, O_CLOEXEC) < 0)
        return EXIT_FAILURE;
    pid_t process = fork();
    if (process == 0) {
        dup2(output[1], STDOUT_FILENO);
        dup2(output[1], STDERR_FILENO);
        execvp(command[0], command);
        perror(command[0]);
        _exit(127);
    }
    close(output[1]);
    size_t length_said = output_take(output[0], answer + 1, sizeof answer - 1);
    if (process > 0 && waitpid(process, &status, 0) == process && WIFEXITED(status)) {
        if (WEXITSTATUS(status) == 0)
            answer[0] = LOCK_ANSWER_RIGHT;
        else if (WEXITSTATUS(status) == CRYPTSETUP_WRONG_PASSWORD)
            answer[0] = LOCK_ANSWER_WRONG;
    }
    ssize_t size = 1 + (ssize_t)length_said;
    return write(STDOUT_FILENO, answer, size) == size ? EXIT_SUCCESS : EXIT_FAILURE;
}

// ---- the terminal ----

static bool terminal_begin(void) {
    if (tcgetattr(STDIN_FILENO, &saved_terminal) < 0)
        return false;
    struct termios raw = saved_terminal;
    cfmakeraw(&raw);
    tcsetattr(STDIN_FILENO, TCSAFLUSH, &raw);
    char type;
    is_console = ioctl(STDIN_FILENO, KDGKBTYPE, &type) == 0;
    if (is_console)
        for (int slot = 0; slot < 16; slot++)
            printf("\033]P%x%s", slot, palette[slot]);
    printf("\033[?25l");
    return true;
}

static void terminal_end(void) {
    printf("%s\033[0m\033[2J\033[H\033[?25h", is_console ? "\033]R" : "");
    fflush(stdout);
    tcsetattr(STDIN_FILENO, TCSAFLUSH, &saved_terminal);
}

static int characters(const char *text) {
    int count = 0;
    for (; *text; text++)
        count += ((unsigned char)*text & 0xC0) != 0x80;
    return count;
}

static void line_paint(const lock_line *line, int row, int column) {
    int background = line->field ? LOCK_FIELD : LOCK_BACKGROUND;
    int width = characters(line->text), left = (LOCK_COLUMNS - width) / 2;
    printf("\033[%d;%dH\033[%d;%dm%*s%s%*s", row, column, 40 + background,
           line->ink < 8 ? 30 + line->ink : 90 + line->ink - 8, left, "", line->text, LOCK_COLUMNS - width - left, "");
}

// Paints when the view or the console's size changed: the size does when the GPU's driver starts.
static void paint(const lock_state *lock) {
    static lock_view      shown;
    static struct winsize shown_size;
    lock_view             view = lock_look(lock, time(nullptr));
    struct winsize        size = {0};
    ioctl(STDIN_FILENO, TIOCGWINSZ, &size);
    if (!size.ws_row || !size.ws_col)
        size = (struct winsize){.ws_row = 24, .ws_col = 80};
    bool resized = memcmp(&size, &shown_size, sizeof size) != 0;
    if (!resized && memcmp(&view, &shown, sizeof view) == 0)
        return;
    if (resized)
        printf("\033[%dm\033[2J", 40 + LOCK_BACKGROUND);
    int top = (size.ws_row - LOCK_ROWS) / 2 + 1, column = (size.ws_col - LOCK_COLUMNS) / 2 + 1;
    for (int row = 0; row < LOCK_ROWS; row++)
        line_paint(&view.lines[row], top + row, column);
    fflush(stdout);
    shown = view;
    shown_size = size;
}

// ---- the keys ----

// Gives the lock each character of the bytes read. A longer read that starts with Escape is an arrow or
// function key, which types nothing.
static void keys_type(lock_state *lock, const unsigned char *bytes, ssize_t count) {
    static uint32_t character;
    static int      missing;  // bytes the character still needs, across reads
    if (count > 1 && bytes[0] == 0x1B)
        return;
    for (ssize_t index = 0; index < count; index++) {
        unsigned char byte = bytes[index];
        if ((byte & 0xC0) == 0x80) {
            if (!missing)
                continue;
            character = character << 6 | (byte & 0x3F);
            missing--;
        } else {
            missing = byte >= 0xF0 ? 3 : byte >= 0xE0 ? 2 : byte >= 0xC0 ? 1 : 0;
            character = missing ? byte & (0x3F >> missing) : byte;
        }
        if (!missing)
            lock_type(lock, character == 0x7F ? '\b' : character);
    }
}

// Returns true once a password was right, false when the terminal is gone.
static bool ask(lock_state *lock) {
    for (;;) {
        paint(lock);
        struct pollfd files[] = {{STDIN_FILENO, POLLIN, 0}, {lock->answer, POLLIN, 0}};
        if (poll(files, 2, CLOCK_TICK) < 0 && errno != EINTR)
            return false;
        if (files[1].revents) {
            bool right = lock_answered(lock);
            wait(nullptr);
            if (right)
                return true;
        }
        if (files[0].revents) {
            unsigned char bytes[64];
            ssize_t       count = read(STDIN_FILENO, bytes, sizeof bytes);
            if (count <= 0)
                return false;
            keys_type(lock, bytes, count);
            explicit_bzero(bytes, sizeof bytes);
        }
    }
}

int main(int count, char **arguments) {
    int status;
    if (lock_check_ran(count, arguments, &status))
        return status;
    if (count >= 4 && strcmp(arguments[1], OPEN_ARGUMENT) == 0)
        return disk_open(count - 2, arguments + 2);

    bool login = count == 2 && strcmp(arguments[1], "login") == 0;
    bool disk = count >= 4 && strcmp(arguments[1], "disk") == 0;
    if (!login && !disk) {
        fprintf(stderr, "usage: ttylock login | ttylock disk DEVICE NAME [OPTION...]\n");
        return EXIT_FAILURE;
    }
    lock_state lock;
    if (disk) {
        int log = open(DISK_LOG, O_WRONLY | O_CREAT | O_APPEND | O_CLOEXEC, 0600);
        if (log >= 0)
            dup2(log, STDERR_FILENO);
        arguments[1] = OPEN_ARGUMENT;
        lock_begin(&lock, "disk", arguments);
    } else {
        lock_begin(&lock, nullptr, nullptr);
    }
    if (!terminal_begin())
        return EXIT_FAILURE;
    bool right = ask(&lock);
    terminal_end();
    lock_end(&lock);
    if (!right)
        return EXIT_FAILURE;
    if (login) {
        execlp("login", "login", "-f", lock.user, nullptr);
        perror("ttylock: login");
        return EXIT_FAILURE;
    }
    return EXIT_SUCCESS;
}
