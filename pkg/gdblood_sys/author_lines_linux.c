// Finds the author's lines on the stack, in debug builds on Linux. See author_lines.h.
//
// Two things here depend on how Blood and its compiler work, and may stop working with another Blood:
//   - a trap leaves Blood's code through `_longjmp`, which this file stands in front of;
//   - a debug build keeps frame pointers and has line tables.
// If one does, nothing is found and messages are as in a release build. `author_lines_test.gd` in
// examples/callback_checks fails then.

#ifdef __linux__
#define _GNU_SOURCE
#endif
#include "author_lines.h"

// Keeps a release build's object file from being empty, which C does not allow.
typedef int gdblood_author_lines_unused_t;

#ifdef GDBLOOD_HAS_AUTHOR_LINES

#include <dlfcn.h>
#include <execinfo.h>
#include <fcntl.h>
#include <link.h>
#include <pthread.h>
#include <setjmp.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <unistd.h>

// ---------------------------------------------------------------------------
// Stacks
// ---------------------------------------------------------------------------

static _Thread_local gdblood_stack_t g_trap_stack;

void gdblood_stack_take(gdblood_stack_t *stack) {
    stack->count = backtrace(stack->addresses, GDBLOOD_MAX_STACK);
}

void gdblood_stack_take_trap(gdblood_stack_t *stack) {
    *stack = g_trap_stack;
    g_trap_stack.count = 0;
}

void gdblood_stack_forget_trap(void) {
    g_trap_stack.count = 0;
}

// `backtrace` stops at the functions that raise a trap, which have no unwind tables, so this follows
// the frame pointers. Code of others may use that register for anything: a value that points
// outside this thread's stack, or backwards, ends the walk.
static void gdblood_follow_frames(gdblood_stack_t *stack, const void *frame) {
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
        stack->addresses[stack->count++] = words[1];
        if ((uintptr_t)words[0] <= from) {
            return;
        }
        from = (uintptr_t)words[0];
    }
}

// The stack is gone once a trap has arrived at Blood's `setjmp`. Blood's code calls the `_longjmp` that is in its
// own library, which is this one. `longjmp` is the same function in glibc.
__attribute__((visibility("hidden"), noreturn)) void gdblood_leave_trap(
    struct __jmp_buf_tag *env, int value) __asm__("_longjmp");
void gdblood_leave_trap(struct __jmp_buf_tag *env, int value) {
    gdblood_follow_frames(&g_trap_stack, __builtin_frame_address(0));
    longjmp(env, value);
}

// ---------------------------------------------------------------------------
// Lines
// ---------------------------------------------------------------------------

static struct {
    char *start;    // Where the library is in memory.
    int file;       // Open for as long as the game runs: a build may put another library at the path.
} g_library = {NULL, -1};

void gdblood_author_lines_open(void) {
    Dl_info self;
    if (g_library.file >= 0 || !dladdr((void *)&gdblood_author_lines_open, &self) || !self.dli_fname) {
        return;
    }
    int file = open(self.dli_fname, O_RDONLY | O_CLOEXEC);
    struct stat opened;
    if (file < 0 || fstat(file, &opened) != 0) {
        return;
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
        return;
    }
    g_library.start = (char *)self.dli_fbase;
    g_library.file = file;
}

// Cuts `path` down to what follows the workspace's folder, or returns NULL for a file the author did not write.
static const char *gdblood_author_path(char *path) {
    if (!strstr(path, ".blood") || strstr(path, "/gdblood_generated/") || strstr(path, "/pkg/gdblood")) {
        return NULL;
    }
    char folder[4096];
    if (path[0] != '/' || strlen(path) >= sizeof(folder)) {
        return NULL;
    }
    strcpy(folder, path);
    for (char *slash = strrchr(folder, '/'); slash && slash != folder; slash = strrchr(folder, '/')) {
        const size_t length = (size_t)(slash - folder);
        if (length + sizeof("/workspace.blood") <= sizeof(folder)) {
            strcpy(slash, "/workspace.blood");
            if (access(folder, F_OK) == 0) {
                return path + length + 1;
            }
        }
        *slash = '\0';
    }
    return NULL;
}

// `Player.hurt` from `blood$game_game.Player.hurt$` and 32 digits. A closure in it is `Player.hurt_` and digits. What a
// derive wrote, `Class_for_Player_` and digits, is no function of the author's: NULL.
static char *gdblood_author_function(const char *symbol) {
    const char *from = strchr(symbol, '$');
    const char *name = from ? strchr(from, '.') : NULL;
    if (!name) {
        return NULL;
    }
    name += 1;
    size_t length = strcspn(name, "$\n");
    size_t digits = 0;
    while (digits < length && strchr("0123456789abcdef", name[length - digits - 1])) {
        ++digits;
    }
    if (digits >= 16 && digits < length && name[length - digits - 1] == '_') {
        length -= digits + 1;
        const char *derived = strstr(name, "_for_");
        if (derived && derived < name + length) {
            return NULL;
        }
    }
    return strndup(name, length);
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

// Asks `reader` about all `offsets`. Returns 0 if it could not be run.
static int gdblood_read_lines(const char *reader, const uintptr_t *offsets, int count) {
    char command[256 + 20 * GDBLOOD_MAX_STACK];
    // This process's name for the file, which holds after another build took its path.
    int length = snprintf(command, sizeof(command), "exec %s -e /proc/%ld/fd/%d", reader, (long)getpid(), g_library.file);
    for (int i = 0; i < count; ++i) {
        length += snprintf(command + length, sizeof(command) - (size_t)length, " 0x%lx", (unsigned long)offsets[i]);
    }
    snprintf(command + length, sizeof(command) - (size_t)length, " 2>/dev/null </dev/null");
    FILE *answers = popen(command, "re");
    if (!answers) {
        return 0;
    }
    char symbol[4096];
    char place[4096];
    int read = 0;
    // Two lines for each address: the function, and `path:line`.
    while (read < count && fgets(symbol, sizeof(symbol), answers) && fgets(place, sizeof(place), answers)) {
        gdblood_known_line_t *known = gdblood_known_line(offsets[read++]);
        char *colon = strrchr(place, ':');
        const int line = colon ? atoi(colon + 1) : 0;
        if (line > 0) {
            *colon = '\0';
            const char *path = gdblood_author_path(place);
            if (path) {
                known->at = (gdblood_author_line_t){strdup(path), gdblood_author_function(symbol), line};
            }
        }
    }
    pclose(answers);
    return read == count;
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
    if (unknown_count > 0 && !gdblood_read_lines("addr2line -f", unknown, unknown_count)) {
        gdblood_read_lines("llvm-symbolizer --output-style=GNU --no-inlines --functions=linkage", unknown, unknown_count);
    }
}

int gdblood_author_lines(const gdblood_stack_t *stack, gdblood_author_line_t *out, int max) {
    uintptr_t offsets[GDBLOOD_MAX_STACK];
    int count = 0;
    if (g_library.file < 0) {
        return 0;
    }
    for (int i = 0; i < stack->count; ++i) {
        Dl_info at;
        if (dladdr(stack->addresses[i], &at) && (char *)at.dli_fbase == g_library.start) {
            // The address after a call may belong to the next line.
            offsets[count++] = (uintptr_t)((char *)stack->addresses[i] - g_library.start - 1);
        }
    }
    pthread_mutex_lock(&g_known_lock);
    gdblood_learn_lines(offsets, count);
    int found = 0;
    for (int i = 0; i < count && found < max; ++i) {
        const gdblood_author_line_t at = gdblood_known_line(offsets[i])->at;
        // A closure and the function around it can be two steps at one place.
        if (at.file && at.function && (found == 0 || at.line != out[found - 1].line || strcmp(at.file, out[found - 1].file) != 0)) {
            out[found++] = at;
        }
    }
    pthread_mutex_unlock(&g_known_lock);
    return found;
}

// Whether `symbol` is the function `name`, or what a derive wrote for a class of that name.
static int gdblood_symbol_is(const char *symbol, const char *name, size_t length, int is_class) {
    if (strncmp(symbol, "blood$", 6) != 0) {
        return 0;
    }
    for (const char *at = strstr(symbol, name); at; at = strstr(at + 1, name)) {
        if (is_class ? at - symbol >= 10 && strncmp(at - 10, ".Class_for", 10) == 0 : at[-1] == '.' && at[length] == '$') {
            return 1;
        }
    }
    return 0;
}

// The start of up to GDBLOOD_MAX_STACK functions that fit, from the library's symbol table.
static int gdblood_find_symbols(const char *name, int is_class, uintptr_t *offsets) {
    struct stat info;
    if (g_library.file < 0 || fstat(g_library.file, &info) != 0) {
        return 0;
    }
    const size_t size = (size_t)info.st_size;
    const char *image = mmap(NULL, size, PROT_READ, MAP_PRIVATE, g_library.file, 0);
    if (image == MAP_FAILED) {
        return 0;
    }
    int count = 0;
    const ElfW(Ehdr) *header = (const ElfW(Ehdr) *)image;
    const ElfW(Shdr) *sections = (const ElfW(Shdr) *)(image + header->e_shoff);
    for (int i = 0; i < header->e_shnum; ++i) {
        if (sections[i].sh_type != SHT_SYMTAB) {
            continue;
        }
        const ElfW(Sym) *symbols = (const ElfW(Sym) *)(image + sections[i].sh_offset);
        const char *names = image + sections[sections[i].sh_link].sh_offset;
        for (size_t k = 0; k < sections[i].sh_size / sizeof(*symbols) && count < GDBLOOD_MAX_STACK; ++k) {
            if (symbols[k].st_value != 0 && gdblood_symbol_is(names + symbols[k].st_name, name, strlen(name), is_class)) {
                offsets[count++] = (uintptr_t)symbols[k].st_value;
            }
        }
    }
    munmap((void *)(uintptr_t)image, size);
    return count;
}

int gdblood_author_declaration(const char *name, gdblood_author_line_t *out) {
    char class_name[512];
    const char *member = strrchr(name, '.');
    uintptr_t offsets[GDBLOOD_MAX_STACK];
    snprintf(class_name, sizeof(class_name), "_%.*s_", (int)(member ? member - name : (ptrdiff_t)strlen(name)), name);
    int found = 0;
    pthread_mutex_lock(&g_known_lock);
    for (int is_class = member ? 0 : 1; is_class < 2 && !found; ++is_class) {
        const int count = gdblood_find_symbols(is_class ? class_name : name, is_class, offsets);
        gdblood_learn_lines(offsets, count);
        for (int i = 0; i < count && !found; ++i) {
            *out = gdblood_known_line(offsets[i])->at;
            found = out->file != NULL;
        }
    }
    pthread_mutex_unlock(&g_known_lock);
    return found;
}

#endif
