// Finds the author's lines on the stack, on Linux. See author_lines.h.
//
// A debug build asks its own symbols, a release build the table that `gdblood build` made from them.
//
// Two things here depend on how Blood and its compiler work, and may stop working with another Blood:
//   - a trap leaves Blood's code through `_longjmp`, which this file stands in front of;
//   - its code keeps frame pointers and has line tables.
// If one does, no lines are found and messages say what they can without. `author_lines_test.gd` in
// examples/callback_checks fails then.

#ifdef __linux__
#define _GNU_SOURCE
#endif
#include "author_lines.h"

// Keeps the object file from being empty on another system, which C does not allow.
typedef int gdblood_author_lines_unused_t;

#ifdef GDBLOOD_HAS_AUTHOR_LINES

#include <dlfcn.h>
#include <errno.h>
#include <execinfo.h>
#include <fcntl.h>
#include <link.h>
#include <poll.h>
#include <pthread.h>
#include <setjmp.h>
#include <signal.h>
#include <spawn.h>
#include <stdatomic.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>
#include <unwind.h>

// ---------------------------------------------------------------------------
// Stacks
// ---------------------------------------------------------------------------

static _Thread_local gdblood_stack_t g_trap_stack;
// Where on the stack each of its steps was.
static _Thread_local uintptr_t g_trap_frames[GDBLOOD_MAX_STACK];

// Following frame pointers ended at Godot's code, which has none. What called the callback is still running, and
// `backtrace` sees all of it, back to Blood code further out. So this joins the two.
void gdblood_stack_take_trap(gdblood_stack_t *stack, const void *caller) {
    *stack = g_trap_stack;
    g_trap_stack.count = 0;
    int kept = 0;
    while (kept < stack->count && g_trap_frames[kept] < (uintptr_t)caller) {
        ++kept;
    }
    if (kept == 0) {
        return;
    }
    // The last of these steps returns to the caller, which is on both stacks.
    gdblood_stack_t outside;
    gdblood_stack_take(&outside);
    int i = 0;
    while (i < outside.count && outside.addresses[i] != stack->addresses[kept - 1]) {
        ++i;
    }
    if (i == outside.count) {
        return;
    }
    stack->count = kept;
    for (++i; i < outside.count && stack->count < GDBLOOD_MAX_STACK; ++i) {
        stack->addresses[stack->count++] = outside.addresses[i];
    }
}

void gdblood_stack_forget_trap(void) {
    g_trap_stack.count = 0;
}

// `backtrace` stops at the functions that raise a trap, which have no unwind tables, so this follows
// the frame pointers. Code of others may use that register for anything: a value that points
// outside this thread's stack, or backwards, ends the walk.
static void gdblood_follow_frames(gdblood_stack_t *stack, uintptr_t *frames, const void *frame) {
    pthread_attr_t attributes;
    void *lowest = NULL;
    size_t size = 0;
    stack->count = 0;
    if (pthread_getattr_np(pthread_self(), &attributes) != 0) {
        return;
    }
    pthread_attr_getstack(&attributes, &lowest, &size);
    pthread_attr_destroy(&attributes);
    uintptr_t from = (uintptr_t)frame;
    const uintptr_t end = (uintptr_t)lowest + size - 2 * sizeof(void *);
    while (stack->count < GDBLOOD_MAX_STACK && from >= (uintptr_t)lowest && from <= end && from % sizeof(void *) == 0) {
        void *const *words = (void *const *)from;
        frames[stack->count] = from;
        stack->addresses[stack->count++] = words[1];
        if ((uintptr_t)words[0] <= from) {
            return;
        }
        from = (uintptr_t)words[0];
    }
}

static char *g_library_start;    // Where the library is in memory.

static int gdblood_is_in_library(const void *address) {
    Dl_info at;
    return dladdr(address, &at) && (char *)at.dli_fbase == g_library_start;
}

typedef struct {
    uintptr_t code;
    uintptr_t top;      // Its end of the stack.
    uintptr_t frame;    // Its frame pointer.
} gdblood_step_t;

#ifdef __x86_64__
typedef struct {
    gdblood_step_t last;
    // Of the unwinder. Threads look at once, so nothing of this is shared.
    _Unwind_Ptr (*get_ip)(struct _Unwind_Context *);
    _Unwind_Word (*get_register)(struct _Unwind_Context *, int);
    _Unwind_Word (*get_top)(struct _Unwind_Context *);
} gdblood_walk_t;

static _Unwind_Reason_Code gdblood_keep_step(struct _Unwind_Context *context, void *data) {
    gdblood_walk_t *walk = data;
    // The numbers of registers in unwind tables: 6 is rbp.
    const gdblood_step_t step = {walk->get_ip(context), walk->get_top(context), walk->get_register(context, 6)};
    if (step.code != 0) {
        walk->last = step;
    }
    return _URC_NO_REASON;
}

// The last step that unwind tables lead to. `backtrace` has loaded the library that does it, and does not tell more than
// the address.
static int gdblood_last_step(gdblood_step_t *last) {
    void *unwinder = dlopen("libgcc_s.so.1", RTLD_LAZY | RTLD_NOLOAD);
    if (!unwinder) {
        return 0;
    }
    gdblood_walk_t walk = {.last = {0, 0, 0}};
    _Unwind_Reason_Code (*take_steps)(_Unwind_Trace_Fn, void *);
    *(void **)&take_steps = dlsym(unwinder, "_Unwind_Backtrace");
    *(void **)&walk.get_ip = dlsym(unwinder, "_Unwind_GetIP");
    *(void **)&walk.get_register = dlsym(unwinder, "_Unwind_GetGR");
    *(void **)&walk.get_top = dlsym(unwinder, "_Unwind_GetCFA");
    const int is_there = take_steps && walk.get_ip && walk.get_register && walk.get_top;
    if (is_there) {
        take_steps(gdblood_keep_step, &walk);
        *last = walk.last;
    }
    dlclose(unwinder);
    return is_there;
}

// Whether this is one of the linker's jumps to a function of another library. Its first instruction is the jump, so the
// address to return to is still on top of the stack.
static int gdblood_is_jump(const uint8_t *code) {
    static const uint8_t landing[] = {0xf3, 0x0f, 0x1e, 0xfa};     // `endbr64`, which some linkers put first.
    if (memcmp(code, landing, sizeof(landing)) == 0) {
        code += sizeof(landing);
    }
    return code[0] == 0xff && code[1] == 0x25;
}
#else
static int gdblood_last_step(gdblood_step_t *last) {
    (void)last;
    return 0;
}

static int gdblood_is_jump(const uint8_t *code) {
    (void)code;
    return 0;
}
#endif

// `backtrace` ends at code without unwind tables. Blood has some, and `lld` writes none for its jumps to other libraries.
// A signal can arrive in one, as when a game that hangs is asked where it is. From there on frame pointers lead up.
void gdblood_stack_take(gdblood_stack_t *stack) {
    stack->count = backtrace(stack->addresses, GDBLOOD_MAX_STACK);
    gdblood_step_t last = {0, 0, 0};
    // No thread begins in the library, so there is more to find.
    if (stack->count == 0 || stack->count == GDBLOOD_MAX_STACK || !gdblood_is_in_library(stack->addresses[stack->count - 1]) ||
        !gdblood_last_step(&last) || last.code != (uintptr_t)stack->addresses[stack->count - 1]) {
        return;
    }
    if (gdblood_is_jump((const uint8_t *)last.code)) {
        stack->addresses[stack->count++] = *(void **)last.top;
    }
    gdblood_stack_t outside;
    uintptr_t frames[GDBLOOD_MAX_STACK];
    gdblood_follow_frames(&outside, frames, (const void *)last.frame);
    for (int i = 0; i < outside.count && stack->count < GDBLOOD_MAX_STACK; ++i) {
        stack->addresses[stack->count++] = outside.addresses[i];
    }
}

// ---------------------------------------------------------------------------
// Traps on Blood's own threads
// ---------------------------------------------------------------------------

// A trap in a closure of `par_map` ends on the thread that ran the closure. The thread that waits then traps as well, and
// Blood 0.0.26 gives that one no place (its issue 9630). But every trap passes `gdblood_leave_trap`, on its own thread and with
// its own message. So the last ones are kept here, for whoever reports the second trap.
extern const char *blood_last_trap_msg(void) __attribute__((weak));

// More than the threads of most computers, as a closure can go wrong on each.
#define GDBLOOD_KEPT_TRAPS 64
#define GDBLOOD_NAMED_TRAPS 8
#define GDBLOOD_NO_PLACE " in <std.rt> "

typedef struct {
    uint64_t number;  // 0 if there is none here.
    pthread_t thread;
    char message[512];
    gdblood_stack_t stack;
} gdblood_kept_trap_t;

static pthread_mutex_t g_traps_lock = PTHREAD_MUTEX_INITIALIZER;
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

static void gdblood_remember_trap(void) {
    const char *message = blood_last_trap_msg ? blood_last_trap_msg() : NULL;
    if (!message || strstr(message, GDBLOOD_NO_PLACE)) {
        return;
    }
    pthread_mutex_lock(&g_traps_lock);
    gdblood_kept_trap_t *kept = &g_traps[0];
    for (int i = 0; i < GDBLOOD_KEPT_TRAPS; ++i) {
        gdblood_kept_trap_t *trap = &g_traps[i];
        // A closure often goes wrong for every item, and once is enough.
        if (trap->number != 0 && pthread_equal(trap->thread, pthread_self()) && gdblood_is_same_place(trap->message, message)) {
            kept = trap;
            kept->number = 0;
            break;
        }
        kept = trap->number < kept->number ? trap : kept;
    }
    g_last_lost_trap = kept->number > g_last_lost_trap ? kept->number : g_last_lost_trap;
    kept->number = atomic_fetch_add(&g_trap_count, 1) + 1;
    kept->thread = pthread_self();
    snprintf(kept->message, sizeof(kept->message), "%s", message);
    kept->stack = g_trap_stack;
    pthread_mutex_unlock(&g_traps_lock);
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
    pthread_mutex_lock(&g_traps_lock);
    for (int i = 0; i < GDBLOOD_KEPT_TRAPS; ++i) {
        gdblood_kept_trap_t *trap = &g_traps[i];
        if (trap->number <= since) {
            continue;
        }
        if (!place) {
            trap->number = pthread_equal(trap->thread, pthread_self()) ? 0 : trap->number;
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
    pthread_mutex_unlock(&g_traps_lock);
    if (better && is_sure) {
        for (int i = 0; i < stack->count && inner.count < GDBLOOD_MAX_STACK; ++i) {
            inner.addresses[inner.count++] = stack->addresses[i];
        }
        *stack = inner;
    }
    return better;
}

// The stack is gone once a trap has arrived at Blood's `setjmp`. Blood's code calls the `_longjmp` that is in its
// own library, which is this one. `longjmp` is the same function in glibc.
__attribute__((visibility("hidden"), noreturn)) void gdblood_leave_trap(
    struct __jmp_buf_tag *env, int value) __asm__("_longjmp");
void gdblood_leave_trap(struct __jmp_buf_tag *env, int value) {
    gdblood_follow_frames(&g_trap_stack, g_trap_frames, __builtin_frame_address(0));
    gdblood_remember_trap();
    longjmp(env, value);
}

// ---------------------------------------------------------------------------
// Lines
// ---------------------------------------------------------------------------

// Opens the file that this library was loaded from. Returns -1 if it cannot tell which that is.
static int gdblood_open_library(void) {
    Dl_info self;
    if (!dladdr((void *)&gdblood_author_lines_open, &self) || !self.dli_fname) {
        return -1;
    }
    int file = open(self.dli_fname, O_RDONLY | O_CLOEXEC);
    struct stat opened;
    if (file < 0) {
        return -1;
    }
    if (fstat(file, &opened) != 0) {
        close(file);
        return -1;
    }
    // Is it the file that was loaded, and not one that replaced it since?
    int is_loaded = 0;
    FILE *maps = fopen("/proc/self/maps", "r");
    char entry[4352];
    while (maps && !is_loaded && fgets(entry, sizeof(entry), maps)) {
        unsigned long from = 0;
        unsigned long inode = 0;
        is_loaded = sscanf(entry, "%lx-%*x %*s %*s %*s %lu", &from, &inode) == 2 &&
            (char *)from == (char *)self.dli_fbase && inode == (unsigned long)opened.st_ino;
    }
    if (maps) {
        fclose(maps);
    }
    if (!is_loaded) {
        close(file);
        return -1;
    }
    g_library_start = (char *)self.dli_fbase;
    return file;
}

// Finds which steps of the stack are in this library, as places in its file. Each is where a call returns to.
static int gdblood_offsets_in_library(const gdblood_stack_t *stack, uintptr_t *offsets) {
    int count = 0;
    for (int i = 0; i < stack->count; ++i) {
        if (gdblood_is_in_library(stack->addresses[i])) {
            offsets[count++] = (uintptr_t)((char *)stack->addresses[i] - g_library_start);
        }
    }
    return count;
}

// Adds a line unless it is the one before: a closure and the function around it can be two steps at one place.
static int gdblood_add_line(gdblood_author_line_t *out, int found, const gdblood_author_line_t *at) {
    if (found > 0 && at->line == out[found - 1].line && strcmp(at->file, out[found - 1].file) == 0) {
        return found;
    }
    out[found] = *at;
    return found + 1;
}

#ifdef __OPTIMIZE__

// ---------------------------------------------------------------------------
// Lines in a release build, from the table that scripts/author_lines_table.sh put behind the library. That file says
// what is in it.
// ---------------------------------------------------------------------------

typedef struct {
    uintptr_t offset;
    const char *places;     // Numbers in `g_table.places`, as text.
} gdblood_call_line_t;

typedef struct {
    const char *name;
    gdblood_author_line_t at;
} gdblood_declared_line_t;

// Filled once, while the library loads.
static struct {
    const char *build;
    const char **files;
    size_t file_count;
    gdblood_author_line_t *places;
    size_t place_count;
    gdblood_declared_line_t *declared;
    size_t declared_count;
    gdblood_call_line_t *calls;     // In the order of their offsets.
    size_t call_count;
} g_table;

#define GDBLOOD_TABLE_END "gdblood-table "
#define GDBLOOD_TABLE_END_LENGTH 25     // With ten digits and a line break.

static uint8_t gdblood_read_at(int file, char *into, size_t size, off_t from) {
    size_t done = 0;
    while (done < size) {
        const ssize_t more = pread(file, into + done, size - done, from + (off_t)done);
        if (more == 0 || (more < 0 && errno != EINTR)) {
            return 0;
        }
        done += more > 0 ? (size_t)more : 0;
    }
    return 1;
}

// The text of the table, or NULL if the library has none.
static char *gdblood_read_table(int file) {
    struct stat info;
    char end[GDBLOOD_TABLE_END_LENGTH + 1] = {0};
    if (fstat(file, &info) != 0 || info.st_size < GDBLOOD_TABLE_END_LENGTH ||
        !gdblood_read_at(file, end, GDBLOOD_TABLE_END_LENGTH, info.st_size - GDBLOOD_TABLE_END_LENGTH) ||
        strncmp(end, GDBLOOD_TABLE_END, sizeof(GDBLOOD_TABLE_END) - 1) != 0) {
        return NULL;
    }
    const off_t size = (off_t)strtoll(end + sizeof(GDBLOOD_TABLE_END) - 1, NULL, 10);
    char *text = size >= GDBLOOD_TABLE_END_LENGTH && size <= info.st_size ? (char *)calloc(1, (size_t)size + 1) : NULL;
    if (text && !gdblood_read_at(file, text, (size_t)size, info.st_size - size)) {
        free(text);
        return NULL;
    }
    return text;
}

// Reads `FILE LINE`, the number of a file and a line in it.
static uint8_t gdblood_read_place(const char *text, gdblood_author_line_t *out) {
    char *end = NULL;
    const size_t file = (size_t)strtoul(text, &end, 10);
    if (end == text || file >= g_table.file_count) {
        return 0;
    }
    out->file = g_table.files[file];
    out->line = atoi(end);
    return 1;
}

static void gdblood_read_table_line(char *line) {
    char *word = strchr(line, ' ');
    if (!word) {
        return;
    }
    *word++ = '\0';
    char *rest = strchr(word, ' ');
    if (strcmp(line, "build") == 0) {
        g_table.build = word;
        return;
    }
    if (strcmp(line, "file") == 0) {
        g_table.files[g_table.file_count++] = word;
        return;
    }
    if (!rest) {
        return;
    }
    *rest++ = '\0';
    if (strcmp(line, "call") == 0) {
        g_table.calls[g_table.call_count++] = (gdblood_call_line_t){(uintptr_t)strtoull(word, NULL, 16), rest};
    } else if (strcmp(line, "declared") == 0) {
        gdblood_declared_line_t *declared = &g_table.declared[g_table.declared_count];
        declared->name = declared->at.function = word;
        g_table.declared_count += gdblood_read_place(rest, &declared->at);
    } else if (strcmp(line, "place") == 0 || strcmp(line, "near") == 0) {
        gdblood_author_line_t *place = &g_table.places[g_table.place_count];
        place->function = word;
        if (line[0] == 'n') {
            place->is_unknown = 1;
            static const char near[] = ", line unknown";
            const size_t size = strlen(word) + sizeof(near);
            char *function = (char *)malloc(size);
            if (function) {
                snprintf(function, size, "%s%s", word, near);
                place->function = function;
            }
        }
        g_table.place_count += gdblood_read_place(rest, place);
    }
}

void gdblood_author_lines_open(void) {
    if (g_library_start) {
        return;
    }
    const int file = gdblood_open_library();
    // Never freed, since the lines point into it.
    char *text = file >= 0 ? gdblood_read_table(file) : NULL;
    if (file >= 0) {
        close(file);
    }
    if (!text) {
        return;
    }
    size_t lines = 0;
    for (const char *at = text; (at = strchr(at, '\n')); ++at) {
        ++lines;
    }
    g_table.files = (const char **)calloc(lines, sizeof(*g_table.files));
    g_table.places = (gdblood_author_line_t *)calloc(lines, sizeof(*g_table.places));
    g_table.declared = (gdblood_declared_line_t *)calloc(lines, sizeof(*g_table.declared));
    g_table.calls = (gdblood_call_line_t *)calloc(lines, sizeof(*g_table.calls));
    if (!g_table.files || !g_table.places || !g_table.declared || !g_table.calls) {
        return;
    }
    char *rest = text;
    for (char *line = strsep(&rest, "\n"); line && rest; line = strsep(&rest, "\n")) {
        gdblood_read_table_line(line);
    }
}

const char *gdblood_author_build(void) {
    return g_table.build;
}

int gdblood_has_author_lines(void) {
    return g_table.call_count > 0;
}

// Adds the lines of the call that returns to `offset`. A signal handler uses this too, so it only reads memory.
static int gdblood_add_call(uintptr_t offset, gdblood_author_line_t *out, int found, int max) {
    size_t first = 0;
    size_t end = g_table.call_count;
    while (first < end) {
        const size_t middle = first + (end - first) / 2;
        if (g_table.calls[middle].offset < offset) {
            first = middle + 1;
        } else {
            end = middle;
        }
    }
    if (first == g_table.call_count || g_table.calls[first].offset != offset) {
        return found;
    }
    for (const char *next = g_table.calls[first].places; *next && found < max; next += *next == ' ') {
        size_t number = 0;
        for (; *next >= '0' && *next <= '9'; ++next) {
            number = number * 10 + (size_t)(*next - '0');
        }
        if (number >= g_table.place_count || (*next && *next != ' ')) {
            break;
        }
        found = gdblood_add_line(out, found, &g_table.places[number]);
    }
    return found;
}

int gdblood_add_author_call(const void *address, gdblood_author_line_t *out, int found, int max) {
    return gdblood_add_call((uintptr_t)address - (uintptr_t)g_library_start, out, found, max);
}

int gdblood_author_lines(const gdblood_stack_t *stack, gdblood_author_line_t *out, int max) {
    uintptr_t offsets[GDBLOOD_MAX_STACK];
    const int count = g_table.call_count > 0 ? gdblood_offsets_in_library(stack, offsets) : 0;
    int found = 0;
    for (int i = 0; i < count && found < max; ++i) {
        found = gdblood_add_call(offsets[i], out, found, max);
    }
    return found;
}

// The method, or else its class.
int gdblood_author_declaration(const char *name, gdblood_author_line_t *out) {
    const char *member = strrchr(name, '.');
    const size_t class_length = member ? (size_t)(member - name) : strlen(name);
    int found = 0;
    for (size_t i = 0; i < g_table.declared_count; ++i) {
        const gdblood_declared_line_t *declared = &g_table.declared[i];
        if (strcmp(declared->name, name) == 0) {
            *out = declared->at;
            return 1;
        }
        if (strlen(declared->name) == class_length && strncmp(declared->name, name, class_length) == 0) {
            *out = declared->at;
            found = 1;
        }
    }
    return found;
}

#else

// ---------------------------------------------------------------------------
// Lines in a debug build, from its symbols
// ---------------------------------------------------------------------------

static int g_library_file = -1;     // Open for as long as the game runs: a build may put another library at the path.

void gdblood_author_lines_open(void) {
    if (g_library_file < 0) {
        g_library_file = gdblood_open_library();
    }
}

const char *gdblood_author_build(void) {
    return NULL;
}

int gdblood_has_author_lines(void) {
    return 1;
}

// Cuts `path` down to what follows the workspace's folder, or returns NULL for a file the author did not write.
static const char *gdblood_author_path(char *path) {
    char folder[4096];
    if (!strstr(path, ".blood") || path[0] != '/' || strlen(path) >= sizeof(folder)) {
        return NULL;
    }
    strcpy(folder, path);
    for (char *slash = strrchr(folder, '/'); slash && slash != folder; slash = strrchr(folder, '/')) {
        const size_t length = (size_t)(slash - folder);
        if (length + sizeof("/workspace.blood") <= sizeof(folder)) {
            strcpy(slash, "/workspace.blood");
            if (access(folder, F_OK) == 0) {
                const char *inside = path + length + 1;
                return strstr(inside, "gdblood_generated/") || strncmp(inside, ".gdblood/", 9) == 0 ? NULL : inside;
            }
        }
        *slash = '\0';
    }
    return NULL;
}

// A symbol is `blood$game_game.Player.hurt$` and 32 digits: the package, the namespace and the name. No other package can
// have the name of one of gdblood's.
static int gdblood_is_own_function(const char *symbol) {
    return strncmp(symbol, "blood$gdblood_gdblood.", 22) == 0 || strncmp(symbol, "blood$gdblood_sys_gdblood_sys.", 30) == 0 ||
        strncmp(symbol, "blood$gdblood_state_gdblood_state.", 34) == 0;
}

// The length of the `_` and digits that Blood adds to the name of a closure, of a generic function for one type, and of
// what a derive wrote.
static size_t gdblood_added_length(const char *name, size_t length) {
    size_t digits = 0;
    while (digits < length && strchr("0123456789abcdef", name[length - digits - 1])) {
        ++digits;
    }
    return digits >= 12 && digits < length && name[length - digits - 1] == '_' ? digits + 1 : 0;
}

// `Player.hurt`, for that function and for a closure in it. NULL for one that a derive wrote, such as `Player.Class_for_State_`
// and digits, and for gdblood's own. Blood cuts these names off, so all that is left of one may be `Player.Cla`, but a
// function that somebody wrote does not start with a capital.
static char *gdblood_author_function(const char *symbol) {
    const char *from = strchr(symbol, '$');
    const char *name = from ? strchr(from, '.') : NULL;
    if (!name || gdblood_is_own_function(symbol)) {
        return NULL;
    }
    name += 1;
    const size_t length = strcspn(name, "$\n");
    const size_t added = gdblood_added_length(name, length);
    const char *derived = added ? strstr(name, "_for_") : NULL;
    size_t last = length;
    while (last > 0 && name[last - 1] != '.') {
        --last;
    }
    const int has_capital = last < length && name[last] >= 'A' && name[last] <= 'Z';
    return has_capital || (derived && derived < name + length) ? NULL : strndup(name, length - added);
}

// What is known about each address in this library. Starting a program for every error would stop a game that has
// one in `_process`.
typedef struct {
    uintptr_t offset;   // From the start of the library; 0 while unused.
    gdblood_author_line_t at;   // `file` is NULL if no line of the author's is there, `function` if a derive wrote it.
} gdblood_known_line_t;
#define GDBLOOD_KNOWN_LINES 4096    // A power of two.
static gdblood_known_line_t g_known[GDBLOOD_KNOWN_LINES];
static size_t g_known_count;
static pthread_mutex_t g_known_lock = PTHREAD_MUTEX_INITIALIZER;

static gdblood_known_line_t *gdblood_known_line(uintptr_t offset) {
    size_t i = (size_t)(offset * 0x9E3779B97F4A7C15u >> 32) & (GDBLOOD_KNOWN_LINES - 1);
    while (g_known[i].offset != 0 && g_known[i].offset != offset) {
        i = (i + 1) & (GDBLOOD_KNOWN_LINES - 1);
    }
    return &g_known[i];
}

// How long an error may hold up the game to find its line.
#define GDBLOOD_LONGEST_READ_MS 3000
#define GDBLOOD_MAX_READER_WORDS 8

static int64_t gdblood_now_ms(void) {
    struct timespec now;
    clock_gettime(CLOCK_MONOTONIC, &now);
    return (int64_t)now.tv_sec * 1000 + now.tv_nsec / 1000000;
}

// Starts `words` with `offsets` behind them. Returns where its answers arrive, or -1 if it cannot be run.
static int gdblood_start_reader(const char *const *words, const uintptr_t *offsets, int count, pid_t *process) {
    char library[64];
    char numbers[GDBLOOD_MAX_STACK][20];
    char *arguments[GDBLOOD_MAX_READER_WORDS + 2 + GDBLOOD_MAX_STACK + 1];
    int used = 0;
    while (words[used]) {
        arguments[used] = (char *)(uintptr_t)words[used];
        ++used;
    }
    // This process's name for the file, which holds after another build took its path.
    snprintf(library, sizeof(library), "/proc/%ld/fd/%d", (long)getpid(), g_library_file);
    arguments[used++] = (char *)(uintptr_t)"-e";
    arguments[used++] = library;
    for (int i = 0; i < count; ++i) {
        snprintf(numbers[i], sizeof(numbers[i]), "0x%lx", (unsigned long)offsets[i]);
        arguments[used++] = numbers[i];
    }
    arguments[used] = NULL;
    int ends[2];
    if (pipe2(ends, O_CLOEXEC) != 0) {
        return -1;
    }
    posix_spawn_file_actions_t files;
    posix_spawnattr_t attributes;
    posix_spawn_file_actions_init(&files);
    posix_spawn_file_actions_addopen(&files, STDIN_FILENO, "/dev/null", O_RDONLY, 0);
    posix_spawn_file_actions_adddup2(&files, ends[1], STDOUT_FILENO);
    posix_spawn_file_actions_addopen(&files, STDERR_FILENO, "/dev/null", O_WRONLY, 0);
    // A group of its own, so that what it starts can be stopped with it.
    posix_spawnattr_init(&attributes);
    posix_spawnattr_setflags(&attributes, POSIX_SPAWN_SETPGROUP);
    const int failure = posix_spawnp(process, arguments[0], &files, &attributes, arguments, environ);
    posix_spawnattr_destroy(&attributes);
    posix_spawn_file_actions_destroy(&files);
    close(ends[1]);
    if (failure) {
        close(ends[0]);
        return -1;
    }
    return ends[0];
}

// All that the reader says until it ends, or NULL if that takes too long.
static char *gdblood_read_answers(int from) {
    const int64_t deadline = gdblood_now_ms() + GDBLOOD_LONGEST_READ_MS;
    size_t length = 0;
    size_t room = 65536;
    char *text = (char *)malloc(room);
    while (text) {
        const int64_t left = deadline - gdblood_now_ms();
        struct pollfd waiting = {.fd = from, .events = POLLIN};
        const int ready = left > 0 ? poll(&waiting, 1, (int)left) : 0;
        if (ready < 0 && errno == EINTR) {
            continue;
        }
        const ssize_t more = ready > 0 ? read(from, text + length, room - length - 1) : -1;
        if (more == 0) {
            text[length] = '\0';
            return text;
        }
        if (more < 0) {
            break;
        }
        length += (size_t)more;
        if (length + 1 == room) {
            char *larger = (char *)realloc(text, room *= 2);
            if (!larger) {
                break;
            }
            text = larger;
        }
    }
    free(text);
    return NULL;
}

// Cuts the next line off `rest`, or returns NULL.
static char *gdblood_next_line(char **rest) {
    char *line = *rest;
    char *end = strchr(line, '\n');
    if (!end) {
        return NULL;
    }
    *end = '\0';
    *rest = end + 1;
    return line;
}

typedef enum { GDBLOOD_READ_ALL, GDBLOOD_CANNOT_READ, GDBLOOD_READ_TOO_SLOW } gdblood_read_result_t;

// Asks a program about all `offsets`.
static gdblood_read_result_t gdblood_read_lines(const char *const *words, const uintptr_t *offsets, int count) {
    pid_t process = 0;
    const int from = gdblood_start_reader(words, offsets, count, &process);
    if (from < 0) {
        return GDBLOOD_CANNOT_READ;
    }
    char *answers = gdblood_read_answers(from);
    close(from);
    if (!answers) {
        kill(-process, SIGKILL);
    }
    while (waitpid(process, NULL, 0) < 0 && errno == EINTR) {
    }
    // Two lines for each address: the function, and `path:line`.
    int read = 0;
    char *rest = answers;
    while (answers && read < count) {
        const char *symbol = gdblood_next_line(&rest);
        char *place = symbol ? gdblood_next_line(&rest) : NULL;
        if (!place) {
            break;
        }
        gdblood_known_line_t *known = gdblood_known_line(offsets[read++]);
        char *colon = strrchr(place, ':');
        const int line = colon ? atoi(colon + 1) : 0;
        if (line > 0) {
            *colon = '\0';
            const char *path = gdblood_is_own_function(symbol) ? NULL : gdblood_author_path(place);
            if (path) {
                known->at = (gdblood_author_line_t){strdup(path), gdblood_author_function(symbol), line, 0};
            }
        }
    }
    if (!answers) {
        return GDBLOOD_READ_TOO_SLOW;
    }
    free(answers);
    return read == count ? GDBLOOD_READ_ALL : GDBLOOD_CANNOT_READ;
}

// Finds out about every offset that is not known yet. The caller has the lock.
static void gdblood_learn_lines(const uintptr_t *offsets, int count) {
    uintptr_t unknown[GDBLOOD_MAX_STACK];
    int unknown_count = 0;
    if (g_known_count + GDBLOOD_MAX_STACK > GDBLOOD_KNOWN_LINES / 2) {
        // The texts stay, because a caller may still use them.
        memset(g_known, 0, sizeof(g_known));
        g_known_count = 0;
    }
    for (int i = 0; i < count; ++i) {
        gdblood_known_line_t *known = gdblood_known_line(offsets[i]);
        if (known->offset == 0) {
            known->offset = offsets[i];
            g_known_count += 1;
            unknown[unknown_count++] = offsets[i];
        }
    }
    // Whichever failed is not asked again, and after one that was too slow, none is: each error would stop the game.
    static const char *const readers[][GDBLOOD_MAX_READER_WORDS] = {
        {"addr2line", "-f", NULL},
        {"llvm-symbolizer", "--output-style=GNU", "--no-inlines", "--functions=linkage", NULL},
    };
    static size_t reader = 0;
    const size_t reader_count = sizeof(readers) / sizeof(readers[0]);
    while (unknown_count > 0 && reader < reader_count) {
        const gdblood_read_result_t result = gdblood_read_lines(readers[reader], unknown, unknown_count);
        if (result == GDBLOOD_READ_ALL) {
            break;
        }
        reader = result == GDBLOOD_READ_TOO_SLOW ? reader_count : reader + 1;
    }
}

int gdblood_author_lines(const gdblood_stack_t *stack, gdblood_author_line_t *out, int max) {
    uintptr_t offsets[GDBLOOD_MAX_STACK];
    if (g_library_file < 0) {
        return 0;
    }
    const int count = gdblood_offsets_in_library(stack, offsets);
    for (int i = 0; i < count; ++i) {
        // The address after a call may belong to the next line.
        offsets[i] -= 1;
    }
    pthread_mutex_lock(&g_known_lock);
    gdblood_learn_lines(offsets, count);
    int found = 0;
    for (int i = 0; i < count && found < max; ++i) {
        const gdblood_author_line_t at = gdblood_known_line(offsets[i])->at;
        if (at.file && at.function) {
            found = gdblood_add_line(out, found, &at);
        }
    }
    pthread_mutex_unlock(&g_known_lock);
    return found;
}

typedef struct {
    const char *image;  // The library's file, or NULL.
    size_t size;
    const ElfW(Sym) *symbols;
    size_t count;
    const char *names;
} gdblood_symbols_t;

static gdblood_symbols_t gdblood_open_symbols(void) {
    gdblood_symbols_t table = {NULL, 0, NULL, 0, NULL};
    struct stat info;
    if (g_library_file < 0 || fstat(g_library_file, &info) != 0) {
        return table;
    }
    void *image = mmap(NULL, (size_t)info.st_size, PROT_READ, MAP_PRIVATE, g_library_file, 0);
    if (image == MAP_FAILED) {
        return table;
    }
    table.image = (const char *)image;
    table.size = (size_t)info.st_size;
    const ElfW(Ehdr) *header = (const ElfW(Ehdr) *)image;
    const ElfW(Shdr) *sections = (const ElfW(Shdr) *)(table.image + header->e_shoff);
    for (int i = 0; i < header->e_shnum; ++i) {
        if (sections[i].sh_type == SHT_SYMTAB) {
            table.symbols = (const ElfW(Sym) *)(table.image + sections[i].sh_offset);
            table.count = sections[i].sh_size / sizeof(*table.symbols);
            table.names = table.image + sections[sections[i].sh_link].sh_offset;
        }
    }
    return table;
}

// Whether `rest` is the end of a symbol such as `blood$game_game.Player.Class_for_State_29699435$`, after the class. Blood
// fills the name up to this length with digits, and cuts off a longer one.
#define GDBLOOD_SYMBOL_NAME_LENGTH 64
static int gdblood_is_derived(const char *symbol, const char *rest) {
    static const char derived[] = "Class_for_State_";
    const size_t length = strcspn(rest, "$");
    if (length >= sizeof(derived) - 1) {
        return strncmp(rest, derived, sizeof(derived) - 1) == 0;
    }
    const int is_cut_off = (size_t)(rest + length - symbol) == strlen("blood$") + GDBLOOD_SYMBOL_NAME_LENGTH;
    return is_cut_off && length > 0 && strncmp(rest, derived, length) == 0;
}

// Finds a function that the derive of gdblood.Class wrote for the class. Its symbol starts with the package and the
// namespace of the class, and `scope_length` becomes their length. NULL if there is none, or if two classes have the name.
static const ElfW(Sym) *gdblood_find_class(
    const gdblood_symbols_t *table, const char *name, size_t length, size_t *scope_length) {
    const ElfW(Sym) *found = NULL;
    for (size_t i = 0; i < table->count; ++i) {
        const char *symbol = table->names + table->symbols[i].st_name;
        if (table->symbols[i].st_value == 0 || strncmp(symbol, "blood$", 6) != 0) {
            continue;
        }
        const char *dot = strchr(symbol, '.');
        while (dot && !(strncmp(dot + 1, name, length) == 0 && dot[1 + length] == '.' &&
                        gdblood_is_derived(symbol, dot + length + 2))) {
            dot = strchr(dot + 1, '.');
        }
        if (!dot) {
            continue;
        }
        const size_t scope = (size_t)(dot - symbol);
        if (found && (scope != *scope_length || strncmp(symbol, table->names + found->st_name, scope) != 0)) {
            return NULL;
        }
        found = &table->symbols[i];
        *scope_length = scope;
    }
    return found;
}

// Every function of the derive starts at the line of the class, but the compiler leaves some without a line. How many are
// asked for it.
#define GDBLOOD_DERIVED_ASKED 32

int gdblood_author_declaration(const char *name, gdblood_author_line_t *out) {
    const char *member = strrchr(name, '.');
    const gdblood_symbols_t table = gdblood_open_symbols();
    size_t scope = 0;
    const size_t class_length = member ? (size_t)(member - name) : strlen(name);
    const ElfW(Sym) *of_class = gdblood_find_class(&table, name, class_length, &scope);
    uintptr_t offsets[2 + GDBLOOD_DERIVED_ASKED];
    int count = 0;
    if (of_class) {
        const char *const class_symbol = table.names + of_class->st_name;
        const size_t length = strlen(name);
        // A rule is `Class.State.member`, and gdblood has written `Class.member` around it, which is no line of the author's.
        for (size_t i = 0; member && i < table.count && count < 2; ++i) {
            const char *symbol = table.names + table.symbols[i].st_name;
            if (table.symbols[i].st_value == 0 || strncmp(symbol, class_symbol, scope + 1 + class_length + 1) != 0) {
                continue;
            }
            const char *function = symbol + scope + 1 + class_length + 1;
            function += strncmp(function, "State.", 6) == 0 ? 6 : 0;
            const size_t member_length = length - class_length - 1;
            if (strncmp(function, member + 1, member_length) == 0 && function[member_length] == '$') {
                offsets[count++] = (uintptr_t)table.symbols[i].st_value;
            }
        }
        for (size_t i = 0; i < table.count && count <= GDBLOOD_DERIVED_ASKED + 1; ++i) {
            const char *symbol = table.names + table.symbols[i].st_name;
            if (table.symbols[i].st_value != 0 && strncmp(symbol, class_symbol, scope + 1 + class_length + 1) == 0 &&
                gdblood_is_derived(symbol, symbol + scope + 1 + class_length + 1)) {
                offsets[count++] = (uintptr_t)table.symbols[i].st_value;
            }
        }
    }
    if (table.image) {
        munmap((void *)(uintptr_t)table.image, table.size);
    }
    int found = 0;
    pthread_mutex_lock(&g_known_lock);
    gdblood_learn_lines(offsets, count);
    for (int i = 0; i < count && !found; ++i) {
        *out = gdblood_known_line(offsets[i])->at;
        found = out->file != NULL;
    }
    pthread_mutex_unlock(&g_known_lock);
    return found;
}

#endif

#endif
