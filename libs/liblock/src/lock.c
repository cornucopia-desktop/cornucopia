#include "lock.h"

#include <errno.h>
#include <fcntl.h>
#include <pwd.h>
#include <security/pam_appl.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

enum { ROW_CLOCK = 0, ROW_DATE = 1, ROW_CAPTION = 3, ROW_FIELD = 4, ROW_MESSAGE = 6 };  // the message takes the rest

#define CHECK_ARGUMENT "--check-password"
#define SERVICE "login"  // every distro has it; a file of our own would lock a standalone out for good

enum { KEY_BACKSPACE = 0x08, KEY_ENTER = 0x0D, KEY_CTRL_U = 0x15, KEY_ESCAPE = 0x1B, KEY_DELETE = 0x7F };

// ---- the check's own process ----

static ssize_t read_all(int file, char *bytes, size_t capacity) {
    size_t length = 0;
    while (length < capacity) {
        ssize_t count = read(file, bytes + length, capacity - length);
        if (count < 0 && errno == EINTR)
            continue;
        if (count < 0)
            return -1;
        if (count == 0)
            break;
        length += (size_t)count;
    }
    return (ssize_t)length;
}

static void answers_free(struct pam_response *answers, int count) {
    for (int index = 0; index < count; index++) {
        if (answers[index].resp)
            explicit_bzero(answers[index].resp, strlen(answers[index].resp));
        free(answers[index].resp);
    }
    free(answers);
}

// libpam frees the answers, so they come from the heap.
static int converse(int count, const struct pam_message **messages, struct pam_response **answers, void *password) {
    if (count <= 0 || count > PAM_MAX_NUM_MSG)
        return PAM_CONV_ERR;
    struct pam_response *given = calloc((size_t)count, sizeof *given);
    if (!given)
        return PAM_BUF_ERR;
    for (int index = 0; index < count; index++) {
        int style = messages[index]->msg_style;
        if (style != PAM_PROMPT_ECHO_OFF && style != PAM_PROMPT_ECHO_ON)
            continue;
        given[index].resp = strdup(password);
        if (!given[index].resp) {
            answers_free(given, count);
            return PAM_BUF_ERR;
        }
    }
    *answers = given;
    return PAM_SUCCESS;
}

static char password_check(const char *user, char *password) {
    struct pam_conv conversation = {converse, password};
    pam_handle_t *handle = nullptr;
    if (!user || pam_start(SERVICE, user, &conversation, &handle) != PAM_SUCCESS)
        return LOCK_ANSWER_FAILED;
    // pam_securetty refuses root without it.
    const char *terminal = ttyname(STDERR_FILENO);
    if (terminal)
        pam_set_item(handle, PAM_TTY, terminal);
    int result = pam_authenticate(handle, 0);
    if (result == PAM_SUCCESS)
        pam_setcred(handle, PAM_REFRESH_CRED);
    pam_end(handle, result);
    switch (result) {
    case PAM_SUCCESS:
        return LOCK_ANSWER_RIGHT;
    case PAM_USER_UNKNOWN:  // as a wrong password, so no one learns which users exist
    case PAM_AUTH_ERR:
    case PAM_MAXTRIES:
    case PAM_PERM_DENIED:
        return LOCK_ANSWER_WRONG;
    default:
        return LOCK_ANSWER_FAILED;
    }
}

bool lock_check_ran(int count, char *const arguments[], int *status) {
    if (count < 2 || count > 3 || strcmp(arguments[1], CHECK_ARGUMENT) != 0)
        return false;
    *status = EXIT_FAILURE;
    // What a PAM module prints must not read as an answer.
    int answers = fcntl(STDOUT_FILENO, F_DUPFD_CLOEXEC, STDERR_FILENO + 1);
    if (answers < 0 || dup2(STDERR_FILENO, STDOUT_FILENO) < 0)
        return true;
    char password[LOCK_PASSWORD_CAPACITY + 1] = {0};
    char answer = LOCK_ANSWER_FAILED;
    const struct passwd *runner = getpwuid(getuid());
    const char *user = count == 3 ? arguments[2] : runner ? runner->pw_name : nullptr;
    if (read_all(STDIN_FILENO, password, LOCK_PASSWORD_CAPACITY) >= 0)
        answer = password_check(user, password);
    explicit_bzero(password, sizeof password);
    if (write(answers, &answer, 1) == 1 && answer == LOCK_ANSWER_RIGHT)
        *status = EXIT_SUCCESS;
    return true;
}

// ---- the lock ----

static bool asks_user(const lock_state *lock) {
    return !lock->caption && !lock->user[0];
}

static void typed_forget(lock_state *lock) {
    explicit_bzero(lock->typed, sizeof lock->typed);
    lock->length = 0;
}

static void answer_close(lock_state *lock) {
    if (lock->answer >= 0)
        close(lock->answer);
    lock->answer = -1;
}

// Starts the check and returns where its answer comes, or -1. Whoever links this reaps the process.
static int check_start(const lock_state *lock) {
    char *pam[] = {"lock", CHECK_ARGUMENT, lock->caption ? nullptr : (char *)lock->user, nullptr};
    char *const *arguments = lock->check ? lock->check : pam;
    int input[2], output[2];
    if (pipe2(input, O_CLOEXEC) < 0)
        return -1;
    if (pipe2(output, O_CLOEXEC) < 0) {
        close(input[0]);
        close(input[1]);
        return -1;
    }
    // Before the fork: it fits a pipe, and no reader can be gone yet.
    bool started = write(input[1], lock->typed, lock->length) == (ssize_t)lock->length;
    if (started) {
        pid_t process = fork();
        if (process == 0) {
            if (dup2(input[0], STDIN_FILENO) >= 0 && dup2(output[1], STDOUT_FILENO) >= 0)
                execv("/proc/self/exe", arguments);
            _exit(127);
        }
        started = process > 0;
    }
    close(input[0]);
    close(input[1]);
    close(output[1]);
    if (started)
        return output[0];
    close(output[0]);
    return -1;
}

void lock_begin(lock_state *lock, const char *caption, char *const *check) {
    *lock = (lock_state){.caption = caption, .check = check, .answer = -1};
}

void lock_end(lock_state *lock) {
    typed_forget(lock);
    answer_close(lock);
    lock->stage = LOCK_TYPING;
}

static bool continues_character(char byte) {
    return ((unsigned char)byte & 0xC0) == 0x80;
}

static void character_erase(lock_state *lock) {
    while (lock->length > 0 && continues_character(lock->typed[lock->length - 1]))
        lock->typed[--lock->length] = 0;
    if (lock->length > 0)
        lock->typed[--lock->length] = 0;
}

static void character_add(lock_state *lock, uint32_t character) {
    char bytes[4];
    size_t count = character < 0x80 ? 1 : character < 0x800 ? 2 : character < 0x10000 ? 3 : 4;
    static const uint8_t leads[] = {0, 0x00, 0xC0, 0xE0, 0xF0};
    for (size_t index = count - 1; index > 0; index--, character >>= 6)
        bytes[index] = (char)(0x80 | (character & 0x3F));
    bytes[0] = (char)(leads[count] | character);
    size_t capacity = asks_user(lock) ? sizeof lock->user - 1 : sizeof lock->typed;
    if (lock->length + count > capacity)
        return;
    memcpy(lock->typed + lock->length, bytes, count);
    lock->length += count;
}

static void enter(lock_state *lock) {
    if (asks_user(lock)) {
        memcpy(lock->user, lock->typed, lock->length);
    } else {
        lock->answer = check_start(lock);
        lock->stage = lock->answer >= 0 ? LOCK_CHECKING : LOCK_FAILED;
        lock->reason[0] = 0;
    }
    typed_forget(lock);
}

void lock_type(lock_state *lock, uint32_t character) {
    if (!character || lock->stage == LOCK_CHECKING)
        return;
    lock->stage = LOCK_TYPING;
    if (!lock->length && (character == KEY_BACKSPACE || character == KEY_ESCAPE))
        memset(lock->user, 0, sizeof lock->user);
    switch (character) {
    case KEY_ENTER:
        enter(lock);
        break;
    case KEY_BACKSPACE:
        character_erase(lock);
        break;
    case KEY_ESCAPE:
    case KEY_CTRL_U:
        typed_forget(lock);
        break;
    default:
        if (character >= ' ' && character != KEY_DELETE)
            character_add(lock, character);
    }
}

bool lock_answered(lock_state *lock) {
    char    said[1 + sizeof lock->reason] = {LOCK_ANSWER_FAILED};  // kept when the check died before it answered
    ssize_t count;
    do
        count = read(lock->answer, said, sizeof said - 1);
    while (count < 0 && errno == EINTR);
    answer_close(lock);
    char answer = said[0];
    // Another program's text: only what each font has, and no escape sequences.
    for (size_t index = 0; index < sizeof lock->reason; index++) {
        char byte = said[index + 1];
        lock->reason[index] = !byte || (byte >= ' ' && byte < KEY_DELETE) ? byte : ' ';
    }
    lock->stage = answer == LOCK_ANSWER_RIGHT ? LOCK_TYPING : answer == LOCK_ANSWER_WRONG ? LOCK_WRONG : LOCK_FAILED;
    return answer == LOCK_ANSWER_RIGHT;
}

// The typed user as it is, a password as dots; what does not fit is left out.
static void typed_show(const lock_state *lock, char *text) {
    static const char dot[] = "\u2022";
    if (asks_user(lock)) {
        memcpy(text, lock->typed, lock->length);
        return;
    }
    int shown = 0;
    for (size_t index = 0; index < lock->length && shown < LOCK_COLUMNS - 2; index++) {
        if (continues_character(lock->typed[index]))
            continue;
        memcpy(text, dot, sizeof dot - 1);
        text += sizeof dot - 1;
        shown++;
    }
}

// Over the rows from ROW_MESSAGE, broken between words; what does not fit is left out.
static void message_show(const char *text, uint8_t ink, lock_view *view) {
    for (int row = ROW_MESSAGE; row < LOCK_ROWS; row++) {
        text += strspn(text, " ");
        size_t length = strlen(text);
        if (length > LOCK_COLUMNS) {
            length = LOCK_COLUMNS;
            while (length > 0 && text[length] != ' ')
                length--;
            if (!length)
                length = LOCK_COLUMNS;
        }
        memcpy(view->lines[row].text, text, length);
        view->lines[row].ink = ink;
        text += length;
    }
}

lock_view lock_look(const lock_state *lock, time_t now) {
    enum { DIM = 0x4, TEXT = 0x5, RED = 0x8 };
    static const char *const messages[] = {
        [LOCK_TYPING] = "",
        [LOCK_CHECKING] = "checking",
        [LOCK_WRONG] = "wrong password",
        [LOCK_FAILED] = "the password check failed",
    };
    lock_view view = {.lines = {
        [ROW_CLOCK] = {.ink = TEXT},
        [ROW_DATE] = {.ink = DIM},
        [ROW_CAPTION] = {.ink = DIM},
        [ROW_FIELD] = {.ink = TEXT, .field = true},
    }};
    char *clock = view.lines[ROW_CLOCK].text, *date = view.lines[ROW_DATE].text;
    struct tm local;
    if (localtime_r(&now, &local)) {
        strftime(clock, sizeof view.lines->text, "%H:%M", &local);
        strftime(date, sizeof view.lines->text, "%A %-d %B", &local);
    }
    const char *whose = asks_user(lock) ? "user" : lock->caption ? lock->caption : lock->user;
    strncpy(view.lines[ROW_CAPTION].text, whose, LOCK_COLUMNS);
    typed_show(lock, view.lines[ROW_FIELD].text);
    bool has_reason = lock->stage == LOCK_FAILED && lock->reason[0];
    message_show(has_reason ? lock->reason : messages[lock->stage], lock->stage == LOCK_CHECKING ? DIM : RED, &view);
    return view;
}
