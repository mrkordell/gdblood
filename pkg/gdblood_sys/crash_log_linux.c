// Writes to the player's log what ended the game. See crash_log.h.
//
// A signal handler can run in the middle of anything, `malloc` and Godot's own logging included. So everything it needs is
// made beforehand, and it calls nothing but `write`, `nanosleep`, `signal` and `raise`, which POSIX allows there.
//
// It leaves the signal alone if somebody handles it already: Godot does in the editor and in debug templates, and .NET, which
// makes exceptions of faults at null. If .NET comes later, it is asked first and passes on only what it cannot use. After
// the report the signal gets back what it had, so the game ends as it would have, with the same exit code and core dump.

#ifdef __linux__
#define _GNU_SOURCE
#endif
#include "crash_log.h"

// Keeps the object file from being empty where there is nothing to do, which C does not allow.
typedef int gdblood_crash_log_unused_t;

#ifdef GDBLOOD_HAS_CRASH_LOG

#include <dlfcn.h>
#include <errno.h>
#include <fcntl.h>
#include <link.h>
#include <pthread.h>
#include <signal.h>
#include <stdatomic.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <time.h>
#include <ucontext.h>
#include <unistd.h>

// An overflow leaves no room to handle it on the same stack. This also has to be enough for a handler of somebody else's.
#define GDBLOOD_SIGNAL_STACK_BYTES (256u * 1024u)
#define GDBLOOD_MAX_SIGNAL_STACKS 1024
#define GDBLOOD_MAX_CRASH_LINES 12

// At the lowest address of each signal stack.
typedef struct {
    const void *running;
    uintptr_t low;      // Of the thread's own stack.
    uintptr_t high;
} gdblood_watched_thread_t;

static struct {
    int log;            // Godot's log, opened a second time, or -1.
    gdblood_running_class_fn running_class;
    uintptr_t code;     // This library's code.
    uintptr_t code_end;
    pthread_key_t stacks;
    uint8_t watches;
    uint8_t has_dotnet;
} g_crash = {.log = -1};

// By this the handler knows whether it runs on a stack from here, without a thread-local variable: the first use of one
// may allocate.
static _Atomic(gdblood_watched_thread_t *) g_watched[GDBLOOD_MAX_SIGNAL_STACKS];
static atomic_uchar g_is_reported;

// ---------------------------------------------------------------------------
// In the signal handler
// ---------------------------------------------------------------------------

typedef struct {
    char bytes[4096];
    size_t length;
} gdblood_report_t;

static void gdblood_add_text(gdblood_report_t *report, const char *text) {
    while (*text && report->length < sizeof(report->bytes)) {
        report->bytes[report->length++] = *text++;
    }
}

static void gdblood_add_number(gdblood_report_t *report, unsigned number) {
    char digits[12];
    size_t at = sizeof(digits) - 1;
    digits[at] = '\0';
    do {
        digits[--at] = (char)('0' + number % 10);
        number /= 10;
    } while (number > 0);
    gdblood_add_text(report, digits + at);
}

static void gdblood_add_place(gdblood_report_t *report, const gdblood_author_line_t *line) {
    gdblood_add_text(report, line->function);
    gdblood_add_text(report, " (");
    gdblood_add_text(report, line->file);
    gdblood_add_text(report, ":");
    gdblood_add_number(report, (unsigned)line->line);
    gdblood_add_text(report, ")\n");
}

static uint8_t gdblood_is_frame(const gdblood_watched_thread_t *thread, uintptr_t from, uintptr_t at) {
    return at >= from && at % sizeof(void *) == 0 && at + 2 * sizeof(void *) <= thread->high;
}

// Follows the frame pointers of Blood's code from the frame at `at`. A step leads up the stack or ends the walk.
static int gdblood_follow_crash(const gdblood_watched_thread_t *thread, uintptr_t from, uintptr_t at, gdblood_author_line_t *lines) {
    int found = 0;
    while (found < GDBLOOD_MAX_CRASH_LINES && gdblood_is_frame(thread, from, at)) {
        const uintptr_t *words = (const uintptr_t *)at;
        found = gdblood_add_author_call((const void *)words[1], lines, found, GDBLOOD_MAX_CRASH_LINES);
        from = at + 1;
        at = words[0];
    }
    return found;
}

// An overflow often ends in a function of the system's, whose frame pointer may be anything. Blood's frames are above it: this
// looks for two words that are the start of one. They can be left from a call that is over, but the frame that they lead
// to is one of those still open.
static int gdblood_search_frames(const gdblood_watched_thread_t *thread, uintptr_t from, gdblood_author_line_t *lines) {
    gdblood_author_line_t ignored[1];
    const uintptr_t first = (from + sizeof(void *) - 1) / sizeof(void *) * sizeof(void *);
    for (uintptr_t at = first; at < first + 65536 && gdblood_is_frame(thread, from, at); at += sizeof(void *)) {
        const uintptr_t *words = (const uintptr_t *)at;
        if (words[0] > at && gdblood_is_frame(thread, from, words[0]) &&
            gdblood_add_author_call((const void *)words[1], ignored, 0, 1) > 0) {
            const int found = gdblood_follow_crash(thread, at, words[0], lines);
            if (found > 0) {
                return found;
            }
        }
    }
    return 0;
}

static void gdblood_report_signal(
    const gdblood_watched_thread_t *thread, int number, const siginfo_t *info, const ucontext_t *context) {
    static const gdblood_watched_thread_t unknown;
    const uint8_t is_known = thread != NULL;
    if (!is_known) {
        thread = &unknown;      // It never ran the author's code, so there is no line to look for.
    }
    const uintptr_t address = info->si_code > 0 ? (uintptr_t)info->si_addr : 0;
    // One step may go over the page that guards the end.
    const uint8_t is_overflow = is_known && address + (1u << 20) >= thread->low && address < thread->low + 65536;
    const uintptr_t code = (uintptr_t)context->uc_mcontext.gregs[REG_RIP];
    const uintptr_t top = (uintptr_t)context->uc_mcontext.gregs[REG_RSP];
    // What is below the end of the stack cannot be read.
    const uintptr_t from = top > thread->low ? top : thread->low;
    gdblood_author_line_t lines[GDBLOOD_MAX_CRASH_LINES];
    int count = 0;
    if (code >= g_crash.code && code < g_crash.code_end) {
        count = gdblood_follow_crash(thread, from, (uintptr_t)context->uc_mcontext.gregs[REG_RBP], lines);
    } else if (is_overflow) {
        count = gdblood_search_frames(thread, from, lines);
    }

    static gdblood_report_t report;     // Only the first to come here writes it.
    const char *running = is_known ? g_crash.running_class(thread->running) : NULL;
    if (is_overflow) {
        gdblood_add_text(&report, "ERROR: Stack overflow: a function calls itself without an end");
    } else {
        gdblood_add_text(&report, "ERROR: The game crashed with signal ");
        gdblood_add_number(&report, (unsigned)number);
        // An `abort` is always in the system's library, whoever asked for it.
        gdblood_add_text(&report, number == SIGABRT ? ", which is an abort"
            : code >= g_crash.code && code < g_crash.code_end ? " in the extension" : " outside of the extension");
    }
    if (running) {
        gdblood_add_text(&report, ", while code of `");
        gdblood_add_text(&report, running);
        gdblood_add_text(&report, "` was running");
    }
    // .NET handles an overflow of the main thread itself. It aborts the game, or crashes on the way.
    if (g_crash.has_dotnet && !is_overflow && (number == SIGABRT || code < g_crash.code || code >= g_crash.code_end)) {
        gdblood_add_text(&report, ". In a C# game this is often a stack overflow");
    }
    gdblood_add_text(&report, "\n");
    if (count > 0) {
        gdblood_add_text(&report, "   at: ");
        gdblood_add_place(&report, &lines[0]);
        gdblood_add_text(&report, "   Blood backtrace (most recent call first):\n");
    }
    for (int i = 0; i < count; ++i) {
        gdblood_add_text(&report, "       [");
        gdblood_add_number(&report, (unsigned)i);
        gdblood_add_text(&report, "] ");
        gdblood_add_place(&report, &lines[i]);
    }
    const int files[] = {STDERR_FILENO, g_crash.log};
    for (int i = 0; i < 2; ++i) {
        const ssize_t ignored = files[i] >= 0 ? write(files[i], report.bytes, report.length) : 0;
        (void)ignored;
    }
}

static void gdblood_on_fault(int number, siginfo_t *info, void *context) {
    const int before = errno;
    // The handler's own variable tells which stack this is.
    const uintptr_t here = (uintptr_t)&before;
    const gdblood_watched_thread_t *thread = NULL;
    for (size_t i = 0; i < GDBLOOD_MAX_SIGNAL_STACKS && !thread; ++i) {
        const gdblood_watched_thread_t *watched = atomic_load(&g_watched[i]);
        if (watched && here - (uintptr_t)watched < GDBLOOD_SIGNAL_STACK_BYTES) {
            thread = watched;
        }
    }
    if (atomic_exchange(&g_is_reported, 1)) {
        // Another thread is writing, and ends the game when it is done.
        const struct timespec second = {.tv_sec = 1};
        nanosleep(&second, NULL);
    } else {
        gdblood_report_signal(thread, number, info, (const ucontext_t *)context);
    }
    // The fault comes again and ends the game. A signal that somebody sent does not.
    signal(number, SIG_DFL);
    if (info->si_code <= 0) {
        raise(number);
    }
    errno = before;
}

// ---------------------------------------------------------------------------
// Beforehand
// ---------------------------------------------------------------------------

// Opens Godot's log, if this process writes to that file: the path may be from settings that the command line changed.
static int gdblood_open_log(const char *path) {
    struct stat wanted;
    const int file = open(path, O_WRONLY | O_APPEND | O_CLOEXEC);
    if (file < 0 || fstat(file, &wanted) != 0) {
        return file;
    }
    for (int other = 0; other < 1024; ++other) {
        struct stat info;
        if (other != file && fstat(other, &info) == 0 && info.st_dev == wanted.st_dev && info.st_ino == wanted.st_ino) {
            return file;
        }
    }
    close(file);
    return -1;
}

static int gdblood_find_code(struct dl_phdr_info *info, size_t size, void *self) {
    (void)size;
    if ((void *)info->dlpi_addr != ((const Dl_info *)self)->dli_fbase) {
        return 0;
    }
    for (int i = 0; i < info->dlpi_phnum; ++i) {
        const ElfW(Phdr) *part = &info->dlpi_phdr[i];
        if (part->p_type == PT_LOAD && (part->p_flags & PF_X)) {
            g_crash.code = info->dlpi_addr + part->p_vaddr;
            g_crash.code_end = g_crash.code + part->p_memsz;
        }
    }
    return 1;
}

static void gdblood_free_signal_stack(void *block) {
    const stack_t none = {.ss_flags = SS_DISABLE};
    stack_t now;
    if (sigaltstack(NULL, &now) != 0 || (now.ss_sp == block && sigaltstack(&none, NULL) != 0)) {
        return;
    }
    for (size_t i = 0; i < GDBLOOD_MAX_SIGNAL_STACKS; ++i) {
        gdblood_watched_thread_t *expected = (gdblood_watched_thread_t *)block;
        atomic_compare_exchange_strong(&g_watched[i], &expected, NULL);
    }
    free(block);
}

void gdblood_crash_log_open(const char *log, gdblood_running_class_fn running_class, uint8_t has_dotnet) {
    static const int numbers[] = {SIGSEGV, SIGBUS};
    Dl_info self;
    if (g_crash.watches || !dladdr((void *)&gdblood_crash_log_open, &self)) {
        return;
    }
    for (int i = 0; i < 2; ++i) {
        struct sigaction before;
        if (sigaction(numbers[i], NULL, &before) != 0 || (before.sa_flags & SA_SIGINFO) || before.sa_handler != SIG_DFL) {
            return;
        }
    }
    dl_iterate_phdr(gdblood_find_code, &self);
    if (!g_crash.code || pthread_key_create(&g_crash.stacks, gdblood_free_signal_stack) != 0) {
        return;
    }
    g_crash.running_class = running_class;
    g_crash.has_dotnet = has_dotnet;
    g_crash.log = log ? gdblood_open_log(log) : -1;
    g_crash.watches = 1;
    struct sigaction ours;
    memset(&ours, 0, sizeof(ours));
    ours.sa_sigaction = gdblood_on_fault;
    ours.sa_flags = SA_SIGINFO | SA_ONSTACK;
    for (int i = 0; i < 2; ++i) {
        sigaction(numbers[i], &ours, NULL);
    }
    struct sigaction before;
    if (sigaction(SIGABRT, NULL, &before) == 0 && !(before.sa_flags & SA_SIGINFO) && before.sa_handler == SIG_DFL) {
        sigaction(SIGABRT, &ours, NULL);
    }
}

void gdblood_crash_log_add_thread(const void *running) {
    stack_t now;
    pthread_attr_t attributes;
    void *low = NULL;
    size_t size = 0;
    if (!g_crash.watches || sigaltstack(NULL, &now) != 0 || !(now.ss_flags & SS_DISABLE) ||
        pthread_getattr_np(pthread_self(), &attributes) != 0) {
        return;
    }
    pthread_attr_getstack(&attributes, &low, &size);
    pthread_attr_destroy(&attributes);
    gdblood_watched_thread_t *thread = (gdblood_watched_thread_t *)malloc(GDBLOOD_SIGNAL_STACK_BYTES);
    if (!thread) {
        return;
    }
    *thread = (gdblood_watched_thread_t){running, (uintptr_t)low, (uintptr_t)low + size};
    const stack_t own = {.ss_sp = thread, .ss_size = GDBLOOD_SIGNAL_STACK_BYTES};
    if (pthread_setspecific(g_crash.stacks, thread) != 0) {
        free(thread);
        return;
    }
    if (sigaltstack(&own, NULL) != 0) {
        pthread_setspecific(g_crash.stacks, NULL);
        free(thread);
        return;
    }
    for (size_t i = 0; i < GDBLOOD_MAX_SIGNAL_STACKS; ++i) {
        gdblood_watched_thread_t *expected = NULL;
        if (atomic_compare_exchange_strong(&g_watched[i], &expected, thread)) {
            return;
        }
    }
}

#endif
