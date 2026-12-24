#include "lock.h"

#include <errno.h>
#include <fcntl.h>
#include <pwd.h>
#include <security/pam_appl.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#define CHECK_ARGUMENT "--check-password"
#define SERVICE "login"  // every distro has it; a file of our own would lock a standalone out for good

enum { ANSWER_RIGHT = 'y', ANSWER_WRONG = 'n', ANSWER_FAILED = 'e' };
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

static char password_check(char *password) {
    const struct passwd *user = getpwuid(getuid());
    struct pam_conv conversation = {converse, password};
    pam_handle_t *handle = nullptr;
    if (!user || pam_start(SERVICE, user->pw_name, &conversation, &handle) != PAM_SUCCESS)
        return ANSWER_FAILED;
    int result = pam_authenticate(handle, 0);
    if (result == PAM_SUCCESS)
        pam_setcred(handle, PAM_REFRESH_CRED);
    pam_end(handle, result);
    switch (result) {
    case PAM_SUCCESS:
        return ANSWER_RIGHT;
    case PAM_AUTH_ERR:
    case PAM_MAXTRIES:
    case PAM_PERM_DENIED:
        return ANSWER_WRONG;
    default:
        return ANSWER_FAILED;
    }
}

bool lock_check_ran(int count, char *const arguments[], int *status) {
    if (count != 2 || strcmp(arguments[1], CHECK_ARGUMENT) != 0)
        return false;
    *status = EXIT_FAILURE;
    // What a PAM module prints must not read as an answer.
    int answers = fcntl(STDOUT_FILENO, F_DUPFD_CLOEXEC, STDERR_FILENO + 1);
    if (answers < 0 || dup2(STDERR_FILENO, STDOUT_FILENO) < 0)
        return true;
    char password[LOCK_PASSWORD_CAPACITY + 1] = {0};
    char answer = ANSWER_FAILED;
    if (read_all(STDIN_FILENO, password, LOCK_PASSWORD_CAPACITY) >= 0)
        answer = password_check(password);
    explicit_bzero(password, sizeof password);
    if (write(answers, &answer, 1) == 1 && answer == ANSWER_RIGHT)
        *status = EXIT_SUCCESS;
    return true;
}

// ---- the lock ----

static void password_forget(lock_state *lock) {
    explicit_bzero(lock->password, sizeof lock->password);
    lock->length = 0;
}

static void answer_close(lock_state *lock) {
    if (lock->answer >= 0)
        close(lock->answer);
    lock->answer = -1;
}

// Starts the check and returns where its answer comes, or -1. Whoever links this reaps the process.
static int check_start(const lock_state *lock) {
    char *arguments[] = {"lock", CHECK_ARGUMENT, nullptr};
    int input[2], output[2];
    if (pipe2(input, O_CLOEXEC) < 0)
        return -1;
    if (pipe2(output, O_CLOEXEC) < 0) {
        close(input[0]);
        close(input[1]);
        return -1;
    }
    // Before the fork: it fits a pipe, and no reader can be gone yet.
    bool started = write(input[1], lock->password, lock->length) == (ssize_t)lock->length;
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

void lock_begin(lock_state *lock) {
    password_forget(lock);
    lock->stage = LOCK_TYPING;
    lock->answer = -1;
}

void lock_end(lock_state *lock) {
    password_forget(lock);
    answer_close(lock);
    lock->stage = LOCK_TYPING;
}

static bool continues_character(char byte) {
    return ((unsigned char)byte & 0xC0) == 0x80;
}

static void character_erase(lock_state *lock) {
    while (lock->length > 0 && continues_character(lock->password[lock->length - 1]))
        lock->password[--lock->length] = 0;
    if (lock->length > 0)
        lock->password[--lock->length] = 0;
}

static void character_add(lock_state *lock, uint32_t character) {
    char bytes[4];
    size_t count = character < 0x80 ? 1 : character < 0x800 ? 2 : character < 0x10000 ? 3 : 4;
    static const uint8_t leads[] = {0, 0x00, 0xC0, 0xE0, 0xF0};
    for (size_t index = count - 1; index > 0; index--, character >>= 6)
        bytes[index] = (char)(0x80 | (character & 0x3F));
    bytes[0] = (char)(leads[count] | character);
    if (lock->length + count > sizeof lock->password)
        return;
    memcpy(lock->password + lock->length, bytes, count);
    lock->length += count;
}

void lock_type(lock_state *lock, uint32_t character) {
    if (!character || lock->stage == LOCK_CHECKING)
        return;
    lock->stage = LOCK_TYPING;
    switch (character) {
    case KEY_ENTER:
        lock->answer = check_start(lock);
        lock->stage = lock->answer >= 0 ? LOCK_CHECKING : LOCK_FAILED;
        password_forget(lock);
        break;
    case KEY_BACKSPACE:
        character_erase(lock);
        break;
    case KEY_ESCAPE:
    case KEY_CTRL_U:
        password_forget(lock);
        break;
    default:
        if (character >= ' ' && character != KEY_DELETE)
            character_add(lock, character);
    }
}

bool lock_answered(lock_state *lock) {
    char answer = ANSWER_FAILED;  // kept when the check died before it answered
    read_all(lock->answer, &answer, 1);
    answer_close(lock);
    lock->stage = answer == ANSWER_RIGHT ? LOCK_TYPING : answer == ANSWER_WRONG ? LOCK_WRONG : LOCK_FAILED;
    return answer == ANSWER_RIGHT;
}

lock_view lock_look(const lock_state *lock, time_t now) {
    static const char *const messages[] = {
        [LOCK_TYPING] = "",
        [LOCK_CHECKING] = "checking",
        [LOCK_WRONG] = "wrong password",
        [LOCK_FAILED] = "the password check failed",
    };
    static const char dot[] = "\u2022";
    lock_view view = {0};
    struct tm local;
    if (localtime_r(&now, &local)) {
        strftime(view.clock, sizeof view.clock, "%H:%M", &local);
        strftime(view.date, sizeof view.date, "%A %-d %B", &local);
    }
    strcpy(view.message, messages[lock->stage]);
    size_t at = 0;
    for (size_t index = 0; index < lock->length; index++) {
        if (continues_character(lock->password[index]) || at + sizeof dot > sizeof view.typed)
            continue;
        memcpy(view.typed + at, dot, sizeof dot - 1);
        at += sizeof dot - 1;
    }
    return view;
}
