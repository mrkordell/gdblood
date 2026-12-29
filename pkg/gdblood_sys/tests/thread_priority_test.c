// Which threads thread_priority.c lowers. Linux only.
#define _GNU_SOURCE
#include "../thread_priority.h"

#include <assert.h>
#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <sys/resource.h>
#include <sys/syscall.h>
#include <unistd.h>

static int nice_now(void) {
    return getpriority(PRIO_PROCESS, (id_t)syscall(SYS_gettid));
}

static void *tell_nice(void *argument) {
    *(int *)argument = nice_now();
    return argument;
}

static int nice_of_new_thread(void) {
    pthread_t thread;
    int nice = -100;
    void *result = NULL;
    assert(pthread_create(&thread, NULL, tell_nice, &nice) == 0 && pthread_join(thread, &result) == 0);
    assert(result == &nice);
    return nice;
}

static void *start_from_urgent(void *argument) {
    *(int *)argument = nice_of_new_thread();
    return NULL;
}

int main(void) {
    const int own = nice_now();
    const int lowered = own < 10 ? 10 : own;
    if (own >= 10) {
        puts("this runs at nice 10 or lower itself, so a thread that is not lowered goes unseen");
    }
    assert(nice_of_new_thread() == own);
    gdblood_lower_new_threads();
    assert(nice_of_new_thread() == lowered);
    assert(nice_now() == own);

    gdblood_sys_next_thread_is_urgent();
    assert(nice_of_new_thread() == own);
    assert(nice_of_new_thread() == lowered);

    // Only the thread itself is urgent, not what it starts.
    pthread_t thread;
    int nice = -100;
    gdblood_sys_next_thread_is_urgent();
    assert(pthread_create(&thread, NULL, start_from_urgent, &nice) == 0 && pthread_join(thread, NULL) == 0);
    assert(nice == lowered);

    gdblood_sys_all_threads_are_urgent();
    assert(nice_of_new_thread() == own);
    gdblood_lower_new_threads();

    // A game that somebody started lower than that is not raised.
    assert(setpriority(PRIO_PROCESS, (id_t)syscall(SYS_gettid), 15 > own ? 15 : own) == 0);
    assert(nice_of_new_thread() == nice_now());
    puts("ok: thread priority tests passed");
}
