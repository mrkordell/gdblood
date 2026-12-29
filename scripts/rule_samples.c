// Looks many times a second at where a program is, for `gdblood game profile`. It is loaded into the program with
// LD_PRELOAD, so any program with frame pointers will do, also that of an older commit.
//
// A thread of its own wakes up every GDBLOOD_SAMPLE_US microseconds and sends a signal to each thread that has run since. A thread
// that waits is left alone. The handler notes the stack, and how long its thread has run since the last note. That is
// what a stack counts, so a thread that had to wait for a core counts for nothing, however late its signal came.
//
// At the end GDBLOOD_SAMPLES.PID has, in the numbers of this computer:
//   u64 the address that the program was loaded at
//   for each note: u32 thread, u32 number of addresses, u64 nanoseconds, and the addresses, the innermost first
#define _GNU_SOURCE
#include <dirent.h>
#include <fcntl.h>
#include <link.h>
#include <pthread.h>
#include <signal.h>
#include <stdatomic.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/syscall.h>
#include <sys/uio.h>
#include <time.h>
#include <ucontext.h>
#include <unistd.h>

#define MOST_WORDS (32u << 20)   // 256 MB, of which the system only gives what is used
#define MOST_FRAMES 96
#define MOST_THREADS 256
#define SIGNAL SIGPROF

static uint64_t *g_words;
static atomic_uint_fast64_t g_used;
static atomic_int g_is_on;
static char g_path[4096];
static long g_interval_ns;
static pid_t g_process;
static pthread_t g_watcher;

typedef struct {
    pid_t id;
    uint64_t ran;
} known_thread_t;

static uint64_t thread_time(clockid_t clock) {
    struct timespec now;
    return clock_gettime(clock, &now) == 0 ? (uint64_t)now.tv_sec * 1000000000u + (uint64_t)now.tv_nsec : 0;
}

// The clock of another thread of this process, as the kernel numbers them.
static clockid_t clock_of(pid_t thread) { return (clockid_t)((~(unsigned)thread << 3) | 6); }

static _Thread_local uint64_t g_last;

// Code without frame pointers may have anything in that register, so the kernel reads what it points to: it refuses an address
// that has no memory.
static int read_frame(uintptr_t from, uintptr_t into[2]) {
    struct iovec here = {.iov_base = into, .iov_len = 16};
    struct iovec there = {.iov_base = (void *)from, .iov_len = 16};
    return syscall(SYS_process_vm_readv, g_process, &here, 1L, &there, 1L, 0L) == 16;
}

static void take_note(int number, siginfo_t *info, void *context) {
    (void)number, (void)info;
    if (!atomic_load(&g_is_on)) {
        return;
    }
    const uint64_t now = thread_time(CLOCK_THREAD_CPUTIME_ID);
    const uint64_t before = g_last;
    const ucontext_t *at = context;
#if defined(__x86_64__)
    uintptr_t code = (uintptr_t)at->uc_mcontext.gregs[REG_RIP];
    uintptr_t frame = (uintptr_t)at->uc_mcontext.gregs[REG_RBP];
    const uintptr_t stack = (uintptr_t)at->uc_mcontext.gregs[REG_RSP];
#elif defined(__aarch64__)
    uintptr_t code = (uintptr_t)at->uc_mcontext.pc;
    uintptr_t frame = (uintptr_t)at->uc_mcontext.regs[29];
    const uintptr_t stack = (uintptr_t)at->uc_mcontext.sp;
#else
#error "no frame pointers known for this processor"
#endif
    uint64_t addresses[MOST_FRAMES];
    uint32_t count = 0;
    addresses[count++] = code;
    uintptr_t words[2];
    while (count < MOST_FRAMES && frame >= stack && frame % sizeof(void *) == 0 && read_frame(frame, words)) {
        addresses[count++] = words[1];
        if (words[0] <= frame) {
            break;
        }
        frame = words[0];
    }
    const uint64_t size = 2 + count;
    const uint64_t place = atomic_fetch_add(&g_used, size);
    if (place + size > MOST_WORDS) {
        return;
    }
    // Words of a note that did not get finished are 0, and the reader stops there.
    memcpy(&g_words[place + 2], addresses, count * sizeof(uint64_t));
    // The first note of a thread that ran before knows no beginning.
    g_words[place + 1] = before == 0 ? 0 : now - before;
    g_words[place] = (uint64_t)(uint32_t)syscall(SYS_gettid) | (uint64_t)count << 32;
    // The time for this note is not the program's.
    g_last = thread_time(CLOCK_THREAD_CPUTIME_ID);
}

static void *watch(void *unused) {
    (void)unused;
    known_thread_t threads[MOST_THREADS];
    int count = 0;
    const pid_t own = (pid_t)syscall(SYS_gettid);
    struct timespec next;
    clock_gettime(CLOCK_MONOTONIC, &next);
    for (unsigned round = 0; atomic_load(&g_is_on); ++round) {
        if (round % 16 == 0) {
            DIR *folder = opendir("/proc/self/task");
            for (struct dirent *entry; folder != NULL && (entry = readdir(folder)) != NULL;) {
                const pid_t id = (pid_t)atoi(entry->d_name);
                int known = id <= 0 || id == own;
                for (int i = 0; i < count && !known; ++i) {
                    known = threads[i].id == id;
                }
                if (!known && count < MOST_THREADS) {
                    threads[count++] = (known_thread_t){.id = id};
                }
            }
            if (folder != NULL) {
                closedir(folder);
            }
        }
        for (int i = 0; i < count; ++i) {
            const uint64_t ran = thread_time(clock_of(threads[i].id));
            if (ran == 0 || (ran != threads[i].ran && syscall(SYS_tgkill, g_process, threads[i].id, SIGNAL) != 0)) {
                threads[i--] = threads[--count];
                continue;
            }
            threads[i].ran = ran;
        }
        next.tv_nsec += g_interval_ns;
        if (next.tv_nsec >= 1000000000) {
            next.tv_nsec -= 1000000000;
            ++next.tv_sec;
        }
        struct timespec now;
        clock_gettime(CLOCK_MONOTONIC, &now);
        // Late: the machine is busy. Do not make up for it with a burst.
        if (now.tv_sec > next.tv_sec || (now.tv_sec == next.tv_sec && now.tv_nsec > next.tv_nsec)) {
            next = now;
        }
        clock_nanosleep(CLOCK_MONOTONIC, TIMER_ABSTIME, &next, NULL);
    }
    return NULL;
}

static int find_start(struct dl_phdr_info *info, size_t size, void *into) {
    (void)size;
    // The program itself comes first.
    *(uint64_t *)into = (uint64_t)info->dlpi_addr;
    return 1;
}

// The programs that start this one have the same environment, and are not meant.
static int is_meant(void) {
    const char *wanted = getenv("GDBLOOD_SAMPLED");
    char own[4096];
    const ssize_t size = readlink("/proc/self/exe", own, sizeof own - 1);
    if (wanted == NULL || size <= 0) {
        return 0;
    }
    own[size] = 0;
    return strcmp(own, wanted) == 0;
}

__attribute__((constructor)) static void begin(void) {
    const char *path = getenv("GDBLOOD_SAMPLES");
    const char *interval = getenv("GDBLOOD_SAMPLE_US");
    if (path == NULL || !is_meant()) {
        return;
    }
    g_process = getpid();
    g_interval_ns = (interval == NULL ? 500 : atol(interval)) * 1000;
    if (g_interval_ns <= 0 || snprintf(g_path, sizeof g_path, "%s.%d", path, (int)g_process) >= (int)sizeof g_path) {
        return;
    }
    g_words = mmap(NULL, (size_t)MOST_WORDS * 8, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS | MAP_NORESERVE, -1, 0);
    if (g_words == MAP_FAILED) {
        return;
    }
    struct sigaction action = {.sa_sigaction = take_note, .sa_flags = SA_SIGINFO | SA_RESTART};
    sigfillset(&action.sa_mask);
    sigaction(SIGNAL, &action, NULL);
    g_last = thread_time(CLOCK_THREAD_CPUTIME_ID);
    atomic_store(&g_is_on, 1);
    sigset_t all, before;
    sigfillset(&all);
    pthread_sigmask(SIG_SETMASK, &all, &before);
    if (pthread_create(&g_watcher, NULL, watch, NULL) != 0) {
        atomic_store(&g_is_on, 0);
    }
    pthread_sigmask(SIG_SETMASK, &before, NULL);
}

__attribute__((destructor)) static void end(void) {
    if (!atomic_exchange(&g_is_on, 0)) {
        return;
    }
    pthread_join(g_watcher, NULL);
    uint64_t start = 0;
    dl_iterate_phdr(find_start, &start);
    uint64_t used = atomic_load(&g_used);
    used = used > MOST_WORDS ? MOST_WORDS : used;
    FILE *file = fopen(g_path, "wb");
    if (file != NULL) {
        fwrite(&start, 8, 1, file);
        fwrite(g_words, 8, used, file);
        fclose(file);
    }
}
