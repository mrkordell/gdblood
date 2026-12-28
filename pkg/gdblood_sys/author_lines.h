// Which lines of the author's the program is in, for messages about errors.
//
// Blood has no way to ask for the line of a caller, and Godot's own errors name only Godot's source.
// The stack knows both. author_lines_linux.c reads it in debug builds, which Blood compiles without
// optimization; elsewhere these functions find nothing, and a message says what it can without them.
#ifndef GDBLOOD_AUTHOR_LINES_H
#define GDBLOOD_AUTHOR_LINES_H

#if defined(__linux__) && !defined(__OPTIMIZE__)
#include <features.h>
#ifdef __GLIBC__
#define GDBLOOD_HAS_AUTHOR_LINES 1
#endif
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
} gdblood_author_line_t;

#ifdef GDBLOOD_HAS_AUTHOR_LINES

// Remembers which file this library is. Call it while the library loads.
void gdblood_author_lines_open(void);
void gdblood_stack_take(gdblood_stack_t *stack);
// The stack of the trap that just ended on this thread, or an empty one. `caller` is a variable of the function that
// called the one which caught the trap.
void gdblood_stack_take_trap(gdblood_stack_t *stack, const void *caller);
// Forgets a trap that ended earlier and was not asked for.
void gdblood_stack_forget_trap(void);
// Fills `out` with the author's lines on the stack, innermost first, and returns how many there are.
int gdblood_author_lines(const gdblood_stack_t *stack, gdblood_author_line_t *out, int max);
// Where `Class.member` starts, or the class if that is all there is. Returns 0 if `name` is neither, or two classes have it.
int gdblood_author_declaration(const char *name, gdblood_author_line_t *out);

#else

static inline void gdblood_author_lines_open(void) {}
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
#endif
