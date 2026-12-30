// Remembers the traps of all threads, for the one that has to report another thread's.
//
// A trap in a closure of `par_map` ends on the thread that ran the closure. The thread that waits then traps as well, and
// Blood 0.0.27 gives that one no place (its issue 9630). But every trap leaves Blood's code by a jump that gdblood
// stands in front of, on its own thread and with its own message. So the last ones are kept here, for whoever reports the second trap.

#ifdef __linux__
#define _GNU_SOURCE
#endif
#include "author_lines.h"

// Keeps the object file from being empty on another system, which C does not allow.
typedef int gdblood_thread_traps_unused_t;

#ifdef GDBLOOD_KEEPS_TRAPS

#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#ifdef _WIN32
#include <windows.h>

typedef DWORD gdblood_thread_t;
static SRWLOCK g_traps_lock = SRWLOCK_INIT;
static gdblood_thread_t gdblood_this_thread(void) { return GetCurrentThreadId(); }
static int gdblood_is_this_thread(gdblood_thread_t thread) { return thread == GetCurrentThreadId(); }
static void gdblood_lock_traps(void) { AcquireSRWLockExclusive(&g_traps_lock); }
static void gdblood_unlock_traps(void) { ReleaseSRWLockExclusive(&g_traps_lock); }
#else
#include <pthread.h>

typedef pthread_t gdblood_thread_t;
static pthread_mutex_t g_traps_lock = PTHREAD_MUTEX_INITIALIZER;
static gdblood_thread_t gdblood_this_thread(void) { return pthread_self(); }
static int gdblood_is_this_thread(gdblood_thread_t thread) { return pthread_equal(thread, pthread_self()); }
static void gdblood_lock_traps(void) { pthread_mutex_lock(&g_traps_lock); }
static void gdblood_unlock_traps(void) { pthread_mutex_unlock(&g_traps_lock); }
#endif

extern const char *blood_last_trap_msg(void) __attribute__((weak));

// More than the threads of most computers, as a closure can go wrong on each.
#define GDBLOOD_KEPT_TRAPS 64
#define GDBLOOD_NAMED_TRAPS 8
#define GDBLOOD_NO_PLACE " in <std.rt> "

typedef struct {
    uint64_t number;  // 0 if there is none here.
    gdblood_thread_t thread;
    char message[512];
    gdblood_stack_t stack;
} gdblood_kept_trap_t;

static gdblood_kept_trap_t g_traps[GDBLOOD_KEPT_TRAPS];
static uint64_t g_last_lost_trap;  // The newest that had to make room for another.
static _Atomic uint64_t g_trap_count;

uint64_t gdblood_trap_count(void) {
    return atomic_load(&g_trap_count);
}

// How much of a message says what went wrong and where. The rest are the numbers.
static size_t gdblood_place_length(const char *message) {
    const char *line = strstr(message, ".blood:");
    const char *end = line ? strchr(line + 7, ':') : NULL;
    return end ? (size_t)(end - message) : strlen(message);
}

static int gdblood_is_same_place(const char *a, const char *b) {
    const size_t length = gdblood_place_length(a);
    return length == gdblood_place_length(b) && strncmp(a, b, length) == 0;
}

void gdblood_remember_trap(const gdblood_stack_t *stack) {
    const char *message = blood_last_trap_msg ? blood_last_trap_msg() : NULL;
    if (!message || strstr(message, GDBLOOD_NO_PLACE)) {
        return;
    }
    gdblood_lock_traps();
    gdblood_kept_trap_t *kept = &g_traps[0];
    for (int i = 0; i < GDBLOOD_KEPT_TRAPS; ++i) {
        gdblood_kept_trap_t *trap = &g_traps[i];
        // A closure often goes wrong for every item, and once is enough.
        if (trap->number != 0 && gdblood_is_this_thread(trap->thread) && gdblood_is_same_place(trap->message, message)) {
            kept = trap;
            kept->number = 0;
            break;
        }
        kept = trap->number < kept->number ? trap : kept;
    }
    g_last_lost_trap = kept->number > g_last_lost_trap ? kept->number : g_last_lost_trap;
    kept->number = atomic_fetch_add(&g_trap_count, 1) + 1;
    kept->thread = gdblood_this_thread();
    snprintf(kept->message, sizeof(kept->message), "%s", message);
    kept->stack = *stack;
    gdblood_unlock_traps();
}

// Two threads that ran the same closure differ only further out, in what Blood did to get there.
static void gdblood_keep_common(gdblood_stack_t *stack, const gdblood_stack_t *other) {
    int same = 0;
    while (same < stack->count && same < other->count && stack->addresses[same] == other->addresses[same]) {
        ++same;
    }
    stack->count = same;
}

char *gdblood_trap_elsewhere(const char *message, uint64_t since, gdblood_stack_t *stack) {
    const char *place = strstr(message, GDBLOOD_NO_PLACE);
    const gdblood_kept_trap_t *found[GDBLOOD_NAMED_TRAPS];
    int count = 0;
    int is_complete = 1;
    char *better = NULL;
    gdblood_stack_t inner = {.count = 0};
    int has_inner = 0;
    gdblood_lock_traps();
    for (int i = 0; i < GDBLOOD_KEPT_TRAPS; ++i) {
        gdblood_kept_trap_t *trap = &g_traps[i];
        if (trap->number <= since) {
            continue;
        }
        if (!place) {
            trap->number = gdblood_is_this_thread(trap->thread) ? 0 : trap->number;
            continue;
        }
        // The second trap is of the same kind as the first.
        if (strncmp(trap->message, message, (size_t)(place - message)) != 0) {
            continue;
        }
        int same = 0;
        while (same < count && !gdblood_is_same_place(found[same]->message, trap->message)) {
            ++same;
        }
        if (same == GDBLOOD_NAMED_TRAPS) {
            is_complete = 0;
            continue;
        }
        if (same == count) {
            found[count++] = trap;
        }
        if (count == 1 && !has_inner) {
            inner = trap->stack;
            has_inner = 1;
        } else if (count == 1) {
            gdblood_keep_common(&inner, &trap->stack);
        }
    }
    // If one is lost, it may have been the one.
    is_complete = is_complete && g_last_lost_trap <= since;
    const int is_sure = count == 1 && is_complete;
    if (is_sure) {
        better = strdup(found[0]->message);
    } else if (count > 0) {
        const size_t size = strlen(message) + 256 + (size_t)count * (sizeof(found[0]->message) + 8);
        better = (char *)malloc(size);
        size_t used = better ? (size_t)snprintf(better, size, "%s\nErrors on several threads came together. This is one of them%s:",
            message, is_complete ? "" : ", or one that is not here") : 0;
        for (int i = 0; better && i < count; ++i) {
            used += (size_t)snprintf(better + used, size - used, "\n    %s", found[i]->message);
        }
    }
    gdblood_unlock_traps();
    if (better && is_sure) {
        for (int i = 0; i < stack->count && inner.count < GDBLOOD_MAX_STACK; ++i) {
            inner.addresses[inner.count++] = stack->addresses[i];
        }
        *stack = inner;
    }
    return better;
}

// Elsewhere author_lines_linux.c does this, because it also takes the stack.
#if defined(_WIN32) || defined(__APPLE__)
#ifdef _WIN32
#define GDBLOOD_JUMP "longjmp"
#define GDBLOOD_JUMP_SYMBOL "longjmp"
#else
#include <dlfcn.h>
#define GDBLOOD_JUMP "_longjmp"
#define GDBLOOD_JUMP_SYMBOL "__longjmp"
#endif

// Blood's code calls the jump that is in its own library, which is this one. The system's does it. It is asked for by name,
// because a library that has one of its own cannot link to another.
typedef void (*gdblood_jump_t)(void *env, int value);

static gdblood_jump_t gdblood_find_jump(void) {
    gdblood_jump_t jump = NULL;
#ifdef _WIN32
    HMODULE system = GetModuleHandleW(L"ucrtbase.dll");
    if (system) {
        *(FARPROC *)&jump = GetProcAddress(system, GDBLOOD_JUMP);
    }
#else
    void *system = dlopen("/usr/lib/libSystem.B.dylib", RTLD_LAZY | RTLD_NOLOAD);
    if (system) {
        *(void **)&jump = dlsym(system, GDBLOOD_JUMP);
    }
#endif
    return jump;
}

__attribute__((visibility("hidden"), noreturn)) void gdblood_leave_trap(void *env, int value) __asm__(GDBLOOD_JUMP_SYMBOL);
void gdblood_leave_trap(void *env, int value) {
    static _Atomic(gdblood_jump_t) known;
    const gdblood_stack_t no_stack = {.count = 0};
    gdblood_remember_trap(&no_stack);
    gdblood_jump_t jump = atomic_load(&known);
    if (!jump) {
        jump = gdblood_find_jump();
        atomic_store(&known, jump);
    }
    if (jump) {
        jump(env, value);
    }
    abort();
}
#endif

#endif
