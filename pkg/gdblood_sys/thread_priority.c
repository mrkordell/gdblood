// Lowers the threads that Blood starts, on Linux. See thread_priority.h.
//
// With as many busy threads as the computer has cores, the system makes the threads of the game wait their turn, and frames
// come late. Blood has no option for this, and starts the threads of `par_map` itself, whenever it needs them. So this file
// stands in front of the `pthread_create` that Blood's code calls, which is in its own library. Godot and other libraries
// keep theirs.

#ifdef __linux__
#define _GNU_SOURCE
#endif
#include "thread_priority.h"

#include <stdatomic.h>

static atomic_int g_lowers_threads;
static _Thread_local int g_next_is_urgent;

void gdblood_lower_new_threads(void) {
    atomic_store(&g_lowers_threads, 1);
}

void gdblood_sys_next_thread_is_urgent(void) {
    g_next_is_urgent = 1;
}

void gdblood_sys_all_threads_are_urgent(void) {
    atomic_store(&g_lowers_threads, 0);
}

#if defined(__linux__) && defined(__GLIBC__)

#include <dlfcn.h>
#include <errno.h>
#include <pthread.h>
#include <stdlib.h>
#include <sys/resource.h>
#include <sys/syscall.h>
#include <unistd.h>

// 19 would be lower, but then `par_map` in a method, which a frame waits for, takes half as long again.
#define GDBLOOD_NICE_OF_THREADS 10

typedef int (*gdblood_create_t)(pthread_t *, const pthread_attr_t *, void *(*)(void *), void *);

typedef struct {
    void *(*body)(void *);
    void *argument;
} gdblood_new_thread_t;

static void *gdblood_begin_thread(void *given) {
    const gdblood_new_thread_t own = *(gdblood_new_thread_t *)given;
    free(given);
    // Linux takes the number of a thread here. A game that runs lower already stays there. If this fails, the thread is
    // like any other, and nobody needs to hear of it.
    const id_t self = (id_t)syscall(SYS_gettid);
    errno = 0;
    const int now = getpriority(PRIO_PROCESS, self);
    if (errno == 0 && now < GDBLOOD_NICE_OF_THREADS) {
        (void)setpriority(PRIO_PROCESS, self, GDBLOOD_NICE_OF_THREADS);
    }
    errno = 0;
    return own.body(own.argument);
}

__attribute__((visibility("hidden"))) int gdblood_create_thread(
    pthread_t *thread, const pthread_attr_t *options, void *(*body)(void *), void *argument) __asm__("pthread_create");
int gdblood_create_thread(pthread_t *thread, const pthread_attr_t *options, void *(*body)(void *), void *argument) {
    // The one that this library would call without this file. It does not find the one here, which is hidden.
    gdblood_create_t create;
    *(void **)&create = dlsym(RTLD_DEFAULT, "pthread_create");
    if (!create) {
        return EAGAIN;
    }
    const int is_urgent = g_next_is_urgent;
    g_next_is_urgent = 0;
    if (is_urgent || !atomic_load(&g_lowers_threads)) {
        return create(thread, options, body, argument);
    }
    gdblood_new_thread_t *given = malloc(sizeof *given);
    if (!given) {
        return EAGAIN;
    }
    *given = (gdblood_new_thread_t){body, argument};
    const int error = create(thread, options, gdblood_begin_thread, given);
    if (error != 0) {
        free(given);
    }
    return error;
}

#endif
