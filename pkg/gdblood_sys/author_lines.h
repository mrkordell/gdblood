// Which lines of the author's the program is in, for messages about errors.
//
// Blood has no way to ask for the line of a caller, and Godot's own errors name only Godot's source.
// The stack knows both. author_lines_linux.c reads it; elsewhere these functions find nothing, and a message says what it
// can without them.
#ifndef GDBLOOD_AUTHOR_LINES_H
#define GDBLOOD_AUTHOR_LINES_H

#include <stddef.h>
#include <stdint.h>

#ifdef __linux__
#include <features.h>
#ifdef __GLIBC__
#define GDBLOOD_HAS_AUTHOR_LINES 1
#endif
#endif

#if defined(GDBLOOD_HAS_AUTHOR_LINES) || defined(_WIN32) || defined(__APPLE__)
#define GDBLOOD_KEEPS_TRAPS 1
#endif

#ifdef GDBLOOD_HAS_AUTHOR_LINES
#define GDBLOOD_MAX_STACK 128
#else
#define GDBLOOD_MAX_STACK 1
#endif

typedef struct {
    void *addresses[GDBLOOD_MAX_STACK];
    int count;
} gdblood_stack_t;

// `file` is relative to the workspace. The texts are never freed.
typedef struct {
    const char *file;
    const char *function;
    int line;
    uint8_t is_unknown;     // Only the class is known. `function` says so, and `line` is where it starts.
} gdblood_author_line_t;

#ifdef GDBLOOD_HAS_AUTHOR_LINES

// Looks at the file of this library. Call it while the library loads.
void gdblood_author_lines_open(void);
// Whether this build can name lines at all.
int gdblood_has_author_lines(void);
// The hash of the source that this build was made from and the name of the game, or NULL if it has no note of them.
const char *gdblood_author_build(void);
void gdblood_stack_take(gdblood_stack_t *stack);
// The stack of the trap that just ended on this thread, or an empty one. `caller` is a variable of the function that
// called the one which caught the trap.
void gdblood_stack_take_trap(gdblood_stack_t *stack, const void *caller);
// Forgets a trap that ended earlier and was not asked for.
extern _Thread_local gdblood_stack_t gdblood_trap_stack __attribute__((visibility("hidden")));
static inline void gdblood_stack_forget_trap(void) { gdblood_trap_stack.count = 0; }
// Fills `out` with the author's lines on the stack, innermost first, and returns how many there are.
int gdblood_author_lines(const gdblood_stack_t *stack, gdblood_author_line_t *out, int max);
// Adds the author's lines of the call that returns to `address` to the `found` lines in `out`, and returns how many there are
// then. Only in release builds, and the only function here that a signal handler may call.
int gdblood_add_author_call(const void *address, gdblood_author_line_t *out, int found, int max);
// Where `Class.member` starts, or the class if that is all there is. Returns 0 if `name` is neither, or two classes have it.
int gdblood_author_declaration(const char *name, gdblood_author_line_t *out);

#else

static inline void gdblood_author_lines_open(void) {}
static inline int gdblood_has_author_lines(void) { return 0; }
static inline const char *gdblood_author_build(void) { return NULL; }
static inline void gdblood_stack_take(gdblood_stack_t *stack) { stack->count = 0; }
static inline void gdblood_stack_take_trap(gdblood_stack_t *stack, const void *caller) {
    (void)caller;
    stack->count = 0;
}
static inline void gdblood_stack_forget_trap(void) {}
static inline int gdblood_author_lines(const gdblood_stack_t *stack, gdblood_author_line_t *out, int max) {
    (void)stack, (void)out, (void)max;
    return 0;
}
static inline int gdblood_author_declaration(const char *name, gdblood_author_line_t *out) {
    (void)name, (void)out;
    return 0;
}

#endif

// thread_traps.c.
#ifdef GDBLOOD_KEEPS_TRAPS

// Keeps the message of the trap that is about to end on this thread, and `stack`, where it was.
void gdblood_remember_trap(const gdblood_stack_t *stack);
// How many traps there were on all threads together.
uint64_t gdblood_trap_count(void);
// For a trap that `message` places in Blood's own code: an error in a `par_map` closure ends the thread that waits for it with
// such a message. Returns a better one, to be freed by the caller, from the traps after the first `since`, and adds that
// trap's stack in front of `stack`. If it can be one of several, the text names each and `stack` stays. NULL if there is none.
// For any other message, forgets the traps of this thread since then.
char *gdblood_trap_elsewhere(const char *message, uint64_t since, gdblood_stack_t *stack);

#else

static inline uint64_t gdblood_trap_count(void) { return 0; }
static inline char *gdblood_trap_elsewhere(const char *message, uint64_t since, gdblood_stack_t *stack) {
    (void)message, (void)since, (void)stack;
    return NULL;
}

#endif
#endif
