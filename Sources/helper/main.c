// overnight-helper: the only part of Overnight that runs as root. Started once
// per night through the macOS admin prompt, then driven by files in a control
// directory so the app never needs the password again. What runs is a copy in a
// folder only root can write to, checked by the command that started it, and
// removed again right here:
//
//   overnight-helper <control-dir> <app-pid>
//
//   hold       present -> keep the Mac awake with the lid closed
//   release    present -> turn normal sleep back on and exit
//   sleep      present -> removed, then the Mac is put to sleep once
//   desk       present -> the Mac is in use with its lid closed, on a display of
//              its own: letting go of a hold doesn't put it to sleep
//   reapplied  made here when something else turned sleep on during a hold
//              and it had to be put back
//   failsafe   made here when a low battery drops the hold, removed when the
//              hold resumes
//
// However it stops, it turns normal sleep back on (disablesleep 0) rather than
// restoring what it found: that could be a hold some earlier helper never
// undid. It stops when told to, when the app is gone, when the directory is
// gone, and on TERM, INT and HUP.
//
// The directory belongs to the user, so nothing in it is trusted: it's opened
// once and only names inside it are looked at, created empty or removed. No
// symlink is followed and nothing is read or written.

#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/IOKitLib.h>
#include <IOKit/ps/IOPSKeys.h>
#include <IOKit/ps/IOPowerSources.h>
#include <errno.h>
#include <fcntl.h>
#include <libproc.h>
#include <limits.h>
#include <signal.h>
#include <spawn.h>
#include <stdbool.h>
#include <stdlib.h>
#include <string.h>
#include <sys/event.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

#ifndef TICK_MS // the tests set all four
#define TICK_MS 30000  // while holding: how often the battery and the setting are checked
#define SETTLE_MS 5000 // after "sleep now": time awake before anything else happens
#define AGREE_MS 1000  // how long the registry may take to show a change
#define RETRY_MS 100   // first pause after a failed pmset; tripled each time
#endif
#ifndef COPIES
#define COPIES "/var/run/overnight." // where the app's command puts the copy
#endif
enum { FAILSAFE_PERCENT = 8, PMSET_TRIES = 4, PMSET_LIMIT_S = 15 };
enum { BAD_USAGE = 64, REFUSED = 77 };

static void pause_ms(long ms) {
    struct timespec t = {ms / 1000, ms % 1000 * 1000000};
    while (nanosleep(&t, &t) != 0 && errno == EINTR) {}
}

// MARK: - The Mac

#ifdef HELPER_TEST
static const char *pmset_path(void) {
    static char path[PATH_MAX];
    strlcpy(path, getenv("HELPER_TEST_DIR"), sizeof path);
    strlcat(path, "/pmset", sizeof path);
    return path;
}
#else
static const char *pmset_path(void) { return "/usr/bin/pmset"; }
#endif

#if defined(HELPER_TEST) && !defined(REAL_READINGS)
/// First bytes of a file in the test directory, "" if there's none.
static const char *reading(const char *name) {
    static char text[32], path[PATH_MAX];
    strlcpy(path, getenv("HELPER_TEST_DIR"), sizeof path);
    strlcat(path, "/", sizeof path);
    strlcat(path, name, sizeof path);
    int fd = open(path, O_RDONLY | O_CLOEXEC);
    ssize_t n = fd < 0 ? 0 : read(fd, text, sizeof text - 1);
    if (fd >= 0) close(fd);
    text[n > 0 ? n : 0] = 0;
    return text;
}
static bool battery_low(void) { // "battery 7" or "ac 7"
    const char *s = reading("batt");
    return !strncmp(s, "battery ", 8) && atoi(s + 8) <= FAILSAFE_PERCENT;
}
static bool lid_closed(void) { return reading("lid")[0] == '1'; }
static int sleep_disabled(void) {
    char c = reading("state")[0];
    return c == '1' ? 1 : c == '0' ? 0 : -1;
}
#else
/// A flag of the power management root domain: 1, 0, or -1 when there's none.
static int root_domain_flag(CFStringRef key) {
    static io_service_t root;
    if (!root) root = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"));
    if (!root) return -1;
    CFTypeRef v = IORegistryEntryCreateCFProperty(root, key, kCFAllocatorDefault, 0);
    if (!v) return -1;
    int flag = CFGetTypeID(v) == CFBooleanGetTypeID() ? CFBooleanGetValue(v) : -1;
    CFRelease(v);
    return flag;
}
static bool lid_closed(void) { return root_domain_flag(CFSTR("AppleClamshellState")) == 1; }
static int sleep_disabled(void) { return root_domain_flag(CFSTR("SleepDisabled")); }

static int number(CFDictionaryRef d, CFStringRef key) {
    int n = -1;
    CFTypeRef v = CFDictionaryGetValue(d, key);
    if (v && CFGetTypeID(v) == CFNumberGetTypeID()) CFNumberGetValue(v, kCFNumberIntType, &n);
    return n;
}

/// Running on the internal battery with 8% or less. False when it can't be told.
static bool battery_low(void) {
    CFTypeRef info = IOPSCopyPowerSourcesInfo();
    if (!info) return false;
    bool low = false;
    CFStringRef from = IOPSGetProvidingPowerSourceType(info);
    CFArrayRef list = from && CFEqual(from, CFSTR(kIOPMBatteryPowerKey)) ? IOPSCopyPowerSourcesList(info) : NULL;
    for (CFIndex i = 0; list && i < CFArrayGetCount(list); i++) {
        CFDictionaryRef d = IOPSGetPowerSourceDescription(info, CFArrayGetValueAtIndex(list, i));
        CFTypeRef type = d ? CFDictionaryGetValue(d, CFSTR(kIOPSTypeKey)) : NULL;
        if (!type || !CFEqual(type, CFSTR(kIOPSInternalBatteryType))) continue;
        int now = number(d, CFSTR(kIOPSCurrentCapacityKey)), max = number(d, CFSTR(kIOPSMaxCapacityKey));
        low = now >= 0 && max > 0 && now * 100 <= FAILSAFE_PERCENT * max;
    }
    if (list) CFRelease(list);
    CFRelease(info);
    return low;
}
#endif

/// Whether macOS reports the setting we want, allowing it a moment to catch
/// up. An unreadable setting counts as agreement: it's no reason to act.
static bool agrees(int disabled) {
    for (int waited = 0;; waited += 50) {
        int now = sleep_disabled();
        if (now < 0 || now == disabled) return true;
        if (waited >= AGREE_MS) return false;
        pause_ms(50);
    }
}

static void interrupted(int sig) { (void)sig; } // only there to end waitpid

/// Runs pmset and waits for it. No shell, no inherited environment or signals.
static bool pmset(char *const argv[]) {
    static posix_spawnattr_t attr;
    static bool ready;
    if (!ready) {
        sigset_t defaults;
        sigemptyset(&defaults);
        sigaddset(&defaults, SIGTERM);
        sigaddset(&defaults, SIGINT);
        sigaddset(&defaults, SIGHUP);
        if (posix_spawnattr_init(&attr) != 0) return false;
        posix_spawnattr_setsigdefault(&attr, &defaults);
        posix_spawnattr_setflags(&attr, POSIX_SPAWN_SETSIGDEF);
        ready = true;
    }
    char *const env[] = {NULL};
    pid_t pid;
    int status = 0;
    if (posix_spawn(&pid, pmset_path(), NULL, &attr, argv, env) != 0) return false;
    // A pmset that hangs must not keep this process from ever restoring sleep.
    alarm(PMSET_LIMIT_S);
    pid_t done = waitpid(pid, &status, 0);
    if (done < 0 && errno == EINTR) {
        kill(pid, SIGKILL);
        while ((done = waitpid(pid, &status, 0)) < 0 && errno == EINTR) {}
    }
    alarm(0);
    return done == pid && WIFEXITED(status) && WEXITSTATUS(status) == 0;
}

static int current = -1; // what pmset was last told: 1, 0, or -1 when that's not known

static bool set_disabled(bool on) {
    char *const argv[] = {"pmset", "-a", "disablesleep", on ? "1" : "0", NULL};
    long wait = RETRY_MS;
    for (int i = 1; !pmset(argv); i++, wait *= 3) {
        if (i == PMSET_TRIES) {
            current = -1; // it may have worked all the same: try again later
            return false;
        }
        pause_ms(wait);
    }
    return true;
}

// MARK: - Events

static int queue, dir;
static bool app_gone, stopped; // stopped: by a signal

enum { TICK = 1, SETTLED = 2 }; // timers

static bool watch(uint64_t ident, int16_t filter, uint16_t flags, uint32_t notes, int64_t data, uint64_t leeway) {
    struct kevent64_s e = {.ident = ident, .filter = filter, .flags = flags, .fflags = notes, .data = data,
                           .ext = {0, leeway}};
    return kevent64(queue, &e, 1, NULL, 0, 0, NULL) == 0;
}

/// Type bits of a name in the control directory, 0 if it isn't there.
static mode_t kind(const char *name) {
    struct stat st;
    return fstatat(dir, name, &st, AT_SYMLINK_NOFOLLOW) == 0 ? st.st_mode & S_IFMT : 0;
}

static void mark(const char *name) {
    int fd = openat(dir, name, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0644);
    if (fd >= 0) close(fd);
}

// MARK: - Decisions

static bool held;        // holding, or trying to stop
static bool low;         // the battery failsafe is in charge
static bool settling;    // the Mac was just told to sleep

static void sleep_now(void) {
    char *const argv[] = {"pmset", "sleepnow", NULL};
    pmset(argv);
    // A hold put back right away would undo this, and the app dropping a hold
    // and asking for sleep would otherwise count twice. This timer stands
    // still while the Mac sleeps.
    settling = watch(SETTLED, EVFILT_TIMER, EV_ADD | EV_ONESHOT, 0, SETTLE_MS, 0);
}

/// Whether the Mac would be asleep by now, had there been no hold.
static bool shut(void) { return lid_closed() && kind("desk") != S_IFREG; }

/// Brings the Mac in line with the control files. Everything is read again
/// each time, so it doesn't matter which event led here or how many merged.
static void update(bool tick) {
    // unlinkat takes the request and answers whether there was one.
    if (unlinkat(dir, "sleep", 0) == 0) {
        if (current != 0 && set_disabled(false)) {
            current = 0;
            held = false;
        }
        if (current == 0 && !settling) sleep_now();
    }

    bool hold = kind("hold") == S_IFREG;
    if (!hold) {
        low = false;
    } else if (tick || current != 1) {
        bool was = low;
        low = battery_low();
        if (low && !was) mark("failsafe");
    }

    bool want = hold && !low && !settling;
    if (want != current) {
        if (set_disabled(want)) {
            current = want;
            if (want) unlinkat(dir, "failsafe", 0);
            // Dropping the hold with the lid already shut: sleep now rather than wait.
            else if (held && shut()) sleep_now();
            held = want;
        }
    } else if (want && tick && !agrees(1)) {
        // Something outside Overnight turned sleep back on. Only worth telling
        // the app if the registry shows that this made the difference.
        if (set_disabled(true) && agrees(1)) mark("reapplied");
    }

    // Nothing to check while there's no hold, unless pmset has to be tried again.
    static bool ticking;
    bool needed = hold || current != 0;
    if (needed != ticking) {
        // The period and its leeway are both in ms.
        bool set = watch(TICK, EVFILT_TIMER, needed ? EV_ADD : EV_DELETE, NOTE_LEEWAY, TICK_MS, TICK_MS / 3);
        if (set) ticking = needed;
    }
}

/// Never returns while sleep is known to be disabled.
static void restore(void) {
    bool again = true;
    for (unsigned wait = 1;; wait = wait < 16 ? wait * 2 : 30) {
        if (set_disabled(false)) {
            if (agrees(0) || !again) return;
            again = false;
        } else if (sleep_disabled() == 0) {
            return;
        }
        pause_ms(wait * 10l * RETRY_MS);
    }
}

// MARK: - Start

/// Lets go of everything inherited from the shell that started this.
static void detach(void) {
    int null = open("/dev/null", O_RDWR);
    for (int fd = 0; null >= 0 && fd <= 2; fd++) dup2(null, fd);
    // The kernel lists open files, a buffer's worth at a time.
    struct proc_fdinfo open_files[64];
    for (int closed = 1; closed;) {
        closed = 0;
        int n = proc_pidinfo(getpid(), PROC_PIDLISTFDS, 0, open_files, sizeof open_files) / (int)sizeof *open_files;
        for (int i = 0; i < n; i++) closed += open_files[i].proc_fd > 2 && close(open_files[i].proc_fd) == 0;
    }
    setsid();
    (void)!chdir("/");
    umask(077);
}

int main(int argc, char **argv) {
    if (argc != 3 || argv[1][0] != '/') return BAD_USAGE;
    char *end;
    errno = 0;
    long app = strtol(argv[2], &end, 10);
    if (errno || *end || app <= 1 || app > INT_MAX) return BAD_USAGE;
#ifndef HELPER_TEST
    if (geteuid() != 0) return REFUSED;
#endif
    detach();
    if (!strncmp(argv[0], COPIES, sizeof COPIES - 1)) {
        unlink(argv[0]);
        *strrchr(argv[0], '/') = 0;
        rmdir(argv[0]);
    }

    struct stat st, now;
    dir = open(argv[1], O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
    if (dir < 0 || fstat(dir, &st) != 0 || !S_ISDIR(st.st_mode) || (st.st_mode & (S_IWGRP | S_IWOTH))) return REFUSED;

    queue = kqueue();
    if (queue < 0) return REFUSED;
    sigset_t none;
    sigemptyset(&none);
    sigprocmask(SIG_SETMASK, &none, NULL);
    signal(SIGCHLD, SIG_DFL);
    sigaction(SIGALRM, &(struct sigaction){.sa_handler = interrupted}, NULL); // no SA_RESTART
    static const int STOP[] = {SIGTERM, SIGINT, SIGHUP};
    for (int i = 0; i < 3; i++) {
        // Watched first, ignored second, so none is lost in between.
        if (!watch((uint64_t)STOP[i], EVFILT_SIGNAL, EV_ADD | EV_CLEAR, 0, 0, 0)) return REFUSED;
        signal(STOP[i], SIG_IGN);
    }
    if (!watch((uint64_t)dir, EVFILT_VNODE, EV_ADD | EV_CLEAR, NOTE_WRITE | NOTE_DELETE | NOTE_RENAME | NOTE_REVOKE,
               0, 0))
        return REFUSED;
    app_gone = !watch((uint64_t)app, EVFILT_PROC, EV_ADD | EV_ONESHOT, NOTE_EXIT, 0, 0);

    // Whatever changed before the events above were in place shows up here.
    // The password prompt can stay up for a long time, so the app's pid may
    // be someone else's by now: it has to belong to the directory's owner.
    // That also keeps this away from directories the user doesn't own.
    struct proc_bsdshortinfo info;
    if (!app_gone) {
        if (proc_pidinfo((int)app, PROC_PIDT_SHORTBSDINFO, 0, &info, sizeof info) != sizeof info) app_gone = true;
        else if (info.pbsi_uid != st.st_uid) return REFUSED;
    }
    if (lstat(argv[1], &now) != 0 || now.st_ino != st.st_ino || now.st_dev != st.st_dev) app_gone = true;

    bool tick = true;
    while (!app_gone && !stopped && !kind("release")) {
        update(tick);
        tick = false;
        struct kevent64_s events[8];
        int n = kevent64(queue, NULL, 0, events, 8, 0, NULL);
        if (n < 0 && errno != EINTR) break;
        for (int i = 0; i < n; i++) {
            switch (events[i].filter) {
            case EVFILT_SIGNAL: stopped = true; break;
            case EVFILT_PROC: app_gone = true; break;
            case EVFILT_VNODE: app_gone |= (events[i].fflags & (NOTE_DELETE | NOTE_RENAME | NOTE_REVOKE)) != 0; break;
            case EVFILT_TIMER:
                if (events[i].ident == TICK) tick = true;
                else settling = false;
            }
        }
    }

    restore();
    if (held && !stopped && shut()) sleep_now();
    return 0;
}
