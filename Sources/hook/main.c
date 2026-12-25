// overnight-hook: what Claude Code, Codex and Grok Build run on each lifecycle
// event. They wait for it, so it does one pass over stdin, writes one small
// file and leaves. It always exits 0 and never writes to stderr: exit 2 would
// block the agent.
//
//   overnight-hook <claude|codex|grok|window> [state-dir]
//
// It keeps the few fields listed in KEYS and nothing else. Prompts, messages
// and tool input are skipped as they stream past.

#include <errno.h>
#include <fcntl.h>
#include <libproc.h>
#include <pwd.h>
#include <signal.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h> // renameat
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

enum { VALUE_MAX = 1023, SESSION_NAME_MAX = 128, TIME_LIMIT_S = 2 };

// Text fields first, in the order they're written, then the special ones.
enum {
    SESSION, EVENT, CWD, TRANSCRIPT, TURN, SUB, TOOL, NOTE, ERROR, REASON, SOURCE, STATUS,
    FIELDS,
    ROOTS = FIELDS, TASKS, CURSOR, INPUT, NONE
};

static const char LABEL[FIELDS][11] = {
    "session", "event", "cwd", "transcript", "turn", "sub",
    "tool", "note", "error", "reason", "source", "status",
};

// Of several keys for one field, the lowest rank wins.
static const struct { char name[18]; uint8_t field, rank; } KEYS[] = {
    {"session_id", SESSION, 1},       {"sessionId", SESSION, 2},     {"conversation_id", SESSION, 3},
    {"hook_event_name", EVENT, 1},    {"hookEventName", EVENT, 2},
    {"cwd", CWD, 1},                  {"workspaceRoot", CWD, 2},     {"workspace_roots", ROOTS, 3},
    {"transcript_path", TRANSCRIPT, 1}, {"transcriptPath", TRANSCRIPT, 2},
    {"turn_id", TURN, 1},             {"prompt_id", TURN, 2},        {"promptId", TURN, 3},
    {"generation_id", TURN, 4},
    {"agent_id", SUB, 1},             {"agentId", SUB, 2},           {"subagentType", SUB, 3},
    {"tool_name", TOOL, 1},           {"toolName", TOOL, 2},
    {"notification_type", NOTE, 1},   {"notificationType", NOTE, 2},
    {"error", ERROR, 1},              {"reason", REASON, 1},
    {"source", SOURCE, 1},            {"status", STATUS, 1},
    {"background_tasks", TASKS, 1},   {"backgroundTasks", TASKS, 1},
    {"session_crons", TASKS, 1},      {"sessionCrons", TASKS, 1},
    {"cursor_version", CURSOR, 1},
    {"tool_input", INPUT, 1},         {"toolInput", INPUT, 1},
};

static char value[FIELDS][VALUE_MAX + 1]; // "" = absent
static uint8_t have[FIELDS];              // rank of the key it came from
static bool background, cursor, ask;

// Holds stdin while reading, then the file being written.
static char io[65536];
_Static_assert(sizeof io > sizeof value + 1024, "the output has to fit");

// MARK: - JSON scanner

static enum { BETWEEN, STRING, ESCAPE, HEX, LITERAL } mode;
static enum { SKIP, KEY, TEXT, ASK } sink; // what the current string is for
static uint64_t depth;
static bool object[3];  // whether the container at depth 1 and 2 is an object
static bool want_key;   // the next string at depth 1 or 2 is a key
static bool first;      // no element yet in the array at depth 2
static bool done;       // the top-level value is complete
static uint8_t field = NONE, rank; // for the value of the last depth 1 key
static bool ask_key;    // the last key at depth 2 was "ask"

static char text[VALUE_MAX]; // the string or literal being read
static size_t length;
static bool overflow;
static uint32_t code, high; // \uXXXX so far, and a high surrogate waiting for its pair
static int digits;

static void put(char c) {
    if (length < sizeof text) text[length++] = c;
    else overflow = true;
}

static void put_scalar(uint32_t u) {
    if (u < 0x80) {
        put((char)u);
    } else if (u < 0x800) {
        put((char)(0xC0 | u >> 6));
        put((char)(0x80 | (u & 0x3F)));
    } else if (u < 0x10000) {
        put((char)(0xE0 | u >> 12));
        put((char)(0x80 | (u >> 6 & 0x3F)));
        put((char)(0x80 | (u & 0x3F)));
    } else {
        put((char)(0xF0 | u >> 18));
        put((char)(0x80 | (u >> 12 & 0x3F)));
        put((char)(0x80 | (u >> 6 & 0x3F)));
        put((char)(0x80 | (u & 0x3F)));
    }
}

/// A high surrogate that turned out to have no pair.
static void flush_high(void) {
    if (high) put_scalar(0xFFFD);
    high = 0;
}

static void put_utf16(uint32_t u) {
    if (high && u >= 0xDC00 && u < 0xE000) {
        put_scalar(0x10000 + ((high - 0xD800) << 10) + (u - 0xDC00));
        high = 0;
        return;
    }
    flush_high();
    if (u >= 0xD800 && u < 0xDC00) high = u;
    else put_scalar(u >= 0xDC00 && u < 0xE000 ? 0xFFFD : u);
}

/// Length of the valid UTF-8 sequence at p, 0 if it isn't one, -1 if it's cut off.
static int sequence(const unsigned char *p, size_t left) {
    int n = p[0] < 0x80 ? 1 : p[0] < 0xC2 ? 0 : p[0] < 0xE0 ? 2 : p[0] < 0xF0 ? 3 : p[0] < 0xF5 ? 4 : 0;
    for (int i = 1; i < n; i++) {
        if ((size_t)i == left) return -1;
        unsigned char low = 0x80, top = 0xBF;
        if (i == 1) { // overlong forms, surrogates, past U+10FFFF
            if (p[0] == 0xE0) low = 0xA0;
            if (p[0] == 0xED) top = 0x9F;
            if (p[0] == 0xF0) low = 0x90;
            if (p[0] == 0xF4) top = 0x8F;
        }
        if (p[i] < low || p[i] > top) return 0;
    }
    return n;
}

/// Keeps `text` as the field's value: valid UTF-8, on one line, cut between characters.
static void keep(int f) {
    if (length == 0 || (overflow && (f == SESSION || f == CWD || f == TRANSCRIPT))) return;
    char *out = value[f];
    for (size_t i = 0; i < length;) {
        const unsigned char *p = (const unsigned char *)text + i;
        int n = sequence(p, length - i);
        if (n < 0 && overflow) break;
        if (n <= 0) {
            *out++ = '?';
            i++;
        } else if (n == 1) {
            *out++ = *p < 0x20 || *p == 0x7F ? ' ' : (char)*p;
            i++;
        } else {
            memcpy(out, p, (size_t)n);
            out += n;
            i += (size_t)n;
        }
    }
    *out = 0;
    have[f] = rank;
}

static bool text_is(const char *s) {
    return !overflow && length == strlen(s) && memcmp(text, s, length) == 0;
}

static bool wanted(int f) { return !have[f] || rank <= have[f]; }

static void key_done(void) {
    if (depth == 2) {
        ask_key = text_is("ask");
        return;
    }
    field = NONE;
    for (size_t i = 0; i < sizeof KEYS / sizeof *KEYS; i++) {
        if (text_is(KEYS[i].name)) {
            field = KEYS[i].field;
            rank = KEYS[i].rank;
            return;
        }
    }
}

static void begin(void) {
    length = 0;
    overflow = false;
    high = 0;
}

/// Something other than a key starts here: a string, a literal or a container.
static void value_starts(void) {
    if (depth == 2 && !object[2]) {
        if (field == TASKS) background = true;
        if (field == ROOTS && !first) field = NONE;
        first = false;
    }
}

static void string_starts(void) {
    begin();
    mode = STRING;
    sink = SKIP;
    if (depth == 0 || depth > 2) return;
    if (object[depth] && want_key) {
        if (depth == 1 || field == INPUT) sink = KEY;
        return;
    }
    value_starts();
    if (depth == 1 && object[1]) {
        if (field < FIELDS && wanted(field)) sink = TEXT;
        if (field == CURSOR) cursor = true;
    } else if (depth == 2 && object[1]) {
        if (field == ROOTS && !object[2] && wanted(CWD)) sink = TEXT;
        if (field == INPUT && object[2] && ask_key) sink = ASK;
    }
}

static void string_ends(void) {
    mode = BETWEEN;
    if (sink == SKIP) return;
    flush_high();
    if (sink == KEY) {
        key_done();
    } else if (sink == TEXT) {
        keep(field == ROOTS ? CWD : field);
        field = NONE;
    } else {
        for (size_t i = 0; i < length; i++) ask |= (unsigned char)text[i] > ' ';
    }
}

/// true, false and numbers are kept as written; null is the same as absent.
static void literal_ends(void) {
    mode = BETWEEN;
    if (depth != 1 || !object[1]) return;
    bool number = length > 0 && !overflow;
    for (size_t i = 0; i < length; i++) number &= text[i] && strchr("0123456789+-.eE", text[i]) != NULL;
    if (number || text_is("true") || text_is("false")) {
        if (field == CURSOR) cursor = true;
        if (field < FIELDS && field != ERROR && wanted(field)) keep(field);
    }
    field = NONE;
}

static void opens(bool is_object) {
    value_starts();
    if (depth == 1 && field == CURSOR) cursor = true;
    if (++depth > 2) return;
    object[depth] = want_key = is_object;
    first = true;
    ask_key = false;
}

static void scan(const char *p, const char *end) {
    while (p < end && !done) {
        char c = *p++;
        switch (mode) {
        case STRING:
            if (sink == SKIP) { // most of the input: prompts, tool input, replies
                while (c != '"' && c != '\\' && p < end) c = *p++;
            }
            if (c == '"') string_ends();
            else if (c == '\\') mode = ESCAPE;
            else if (sink != SKIP) flush_high(), put(c);
            break;
        case ESCAPE:
            mode = STRING;
            if (c == 'u') {
                mode = HEX;
                code = 0;
                digits = 0;
            } else if (sink != SKIP) {
                flush_high();
                put(c == 'n' ? '\n' : c == 't' ? '\t' : c == 'r' ? '\r' : c == 'b' ? '\b' : c == 'f' ? '\f' : c);
            }
            break;
        case HEX: {
            int d = c >= '0' && c <= '9' ? c - '0' : (c | 32) >= 'a' && (c | 32) <= 'f' ? (c | 32) - 'a' + 10 : -1;
            if (d < 0) { // not an escape after all, and c could be the closing quote
                if (sink != SKIP) put_utf16(0xFFFD);
                mode = STRING;
                p--;
            } else {
                code = code << 4 | (uint32_t)d;
                if (++digits == 4) {
                    if (sink != SKIP) put_utf16(code);
                    mode = STRING;
                }
            }
            break;
        }
        case LITERAL:
            if (c > ' ' && !strchr(",:]}[{\"", c)) {
                put(c);
                break;
            }
            literal_ends();
            // fall through: c belongs to what comes next
        case BETWEEN:
            switch (c) {
            case ' ': case '\t': case '\n': case '\r': break;
            case '"': string_starts(); break;
            case '{': opens(true); break;
            case '[': opens(false); break;
            case '}': case ']':
                want_key = false;
                if (depth && --depth == 0) done = true;
                break;
            case ':': want_key = false; break;
            case ',': want_key = depth && depth <= 2 && object[depth]; break;
            default:
                if (depth == 0) break; // junk before the object
                value_starts();
                begin();
                put(c);
                mode = LITERAL;
            }
        }
    }
}

// MARK: - The rest

static void timed_out(int sig) {
    (void)sig;
    _exit(0);
}

/// Reads stdin to the end even when it isn't needed, so the agent never gets EPIPE.
static void read_input(bool parse) {
    for (;;) {
        ssize_t n = read(STDIN_FILENO, io, sizeof io);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) return;
        if (parse) scan(io, io + n);
    }
}

static bool is_shell(pid_t pid) {
    char path[PROC_PIDPATHINFO_MAXSIZE];
    if (proc_pidpath(pid, path, sizeof path) <= 0) return false;
    const char *slash = strrchr(path, '/');
    const char *name = slash ? slash + 1 : path;
    return !strcmp(name, "sh") || !strcmp(name, "bash") || !strcmp(name, "zsh") || !strcmp(name, "dash") ||
           !strcmp(name, "fish");
}

/// The agent itself: the nearest ancestor that isn't a shell wrapped around this hook.
static pid_t agent_process(uint64_t *start) {
    struct proc_bsdinfo info;
    pid_t pid = getppid();
    for (int step = 0;; step++) {
        bool known = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, sizeof info) == sizeof info;
        *start = known ? info.pbi_start_tvsec : 0;
        if (!known || step == 6 || info.pbi_ppid <= 1 || !is_shell(pid)) return pid;
        pid = (pid_t)info.pbi_ppid;
    }
}

static char *add(char *p, const char *s) {
    size_t n = strlen(s);
    memcpy(p, s, n);
    return p + n;
}

static char *add_number(char *p, uint64_t v) {
    char reversed[20];
    int n = 0;
    do reversed[n++] = (char)('0' + v % 10);
    while (v /= 10);
    while (n) *p++ = reversed[--n];
    return p;
}

static bool is_code(const char *s) {
    size_t n = strspn(s, "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-");
    return n <= 48 && !s[n];
}

static void save(const char *agent, const char *root, uint64_t at) {
    int dir = open(root, O_RDONLY | O_DIRECTORY | O_CLOEXEC);
    // No s/ means Overnight is disconnected: leave no trace.
    if (dir < 0 || faccessat(dir, "s", F_OK, 0) != 0) return;

    uint64_t start;
    pid_t pid = agent_process(&start);
    char *p = add(add(io, "v=1\nagent="), agent);
    p = add_number(add(p, "\npid="), (uint64_t)pid);
    if (start) p = add_number(add(p, "\nstart="), start);
    p = add_number(add(p, "\nat="), at);
    p = add(p, "\n");
    for (int f = 0; f < FIELDS; f++) {
        if (!have[f]) continue;
        // Meant for codes like "rate_limit". Text there could hold anything.
        if ((f == ERROR || f == REASON) && !is_code(value[f])) continue;
        p = add(add(add(add(p, LABEL[f]), "="), value[f]), "\n");
    }
    if (background) p = add(p, "background=1\n");
    if (cursor) p = add(p, "cursor=1\n");
    if (ask) p = add(p, "ask=1\n");

    // Written next door and renamed in, so s/ changes exactly once per event.
    char temp[24] = "t/", name[2 + 8 + SESSION_NAME_MAX] = "s/";
    *add_number(temp + 2, (uint64_t)getpid()) = 0;
    char *q = add(add(name + 2, agent), "-");
    for (const char *s = value[SESSION]; *s && s < value[SESSION] + SESSION_NAME_MAX; s++) {
        bool plain = (*s >= 'a' && *s <= 'z') || (*s >= 'A' && *s <= 'Z') || (*s >= '0' && *s <= '9') || *s == '.' ||
                     *s == '_' || *s == '-';
        *q++ = plain ? *s : '_';
    }
    *q = 0;

    const int flags = O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC;
    int fd = openat(dir, temp, flags, 0600);
    if (fd < 0) {
        if (errno == ENOENT) mkdirat(dir, "t", 0700);
        else if (errno == EEXIST) unlinkat(dir, temp, 0);
        fd = openat(dir, temp, flags, 0600);
        if (fd < 0) return;
    }
    size_t size = (size_t)(p - io);
    if (write(fd, io, size) != (ssize_t)size || renameat(dir, temp, dir, name) != 0) unlinkat(dir, temp, 0);
}

int main(int argc, char **argv) {
    struct timespec now;
    clock_gettime(CLOCK_REALTIME, &now);
    uint64_t at = (uint64_t)now.tv_sec * 1000 + (uint64_t)now.tv_nsec / 1000000;

    // A stuck stdin can't hold the agent up.
    sigset_t none;
    sigemptyset(&none);
    sigprocmask(SIG_SETMASK, &none, NULL);
    signal(SIGALRM, timed_out);
    signal(SIGPIPE, SIG_IGN);
    alarm(TIME_LIMIT_S);

    const char *agent = argc > 1 ? argv[1] : "";
    bool grok = !strcmp(agent, "grok"), claude = !strcmp(agent, "claude"), window = !strcmp(agent, "window");
    // Grok's terminal UI also runs the hooks it finds in Claude's and Cursor's
    // config files. Its own hook reports the event; the others would repeat it.
    // The Agents Window's own events say which app version they come from.
    bool terminal = !grok && getenv("GROK_HOOK_EVENT");
    bool known = grok || claude || window || !strcmp(agent, "codex");
    read_input(known && (!terminal || window));
    bool repeated = terminal && !(window && cursor);
    if (!known || repeated) return 0;

    if (window) {
        const char *reply = !strcmp(value[EVENT], "beforeSubmitPrompt") ? "{\"continue\":true}\n" : "{}\n";
        (void)!write(STDOUT_FILENO, reply, strlen(reply));
    }
    // Cursor loads Claude's hooks too, and has its own.
    if (!have[SESSION] || (claude && cursor)) return 0;

    const char *root = getenv("OVERNIGHT_STATE");
    if ((!root || !*root) && argc > 2) root = argv[2];
    char path[1024];
    if (!root || !*root) {
        const char *home = getenv("HOME");
        if (!home || !*home) {
            struct passwd *user = getpwuid(getuid());
            home = user ? user->pw_dir : NULL;
        }
        static const char leaf[] = "/.overnight";
        if (!home || strlen(home) + sizeof leaf > sizeof path) return 0;
        memcpy(add(path, home), leaf, sizeof leaf);
        root = path;
    }
    save(agent, root, at);
    return 0;
}
