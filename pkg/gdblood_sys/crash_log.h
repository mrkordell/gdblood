// Says in the player's log what ended the game, when that is a signal: a function that calls itself without an end, or a
// crash or an `abort` in native code. Godot's release builds end without a word then.
//
// Only release builds on Linux and x86_64 do this, in crash_log_linux.c. Elsewhere these functions do nothing.
#ifndef GDBLOOD_CRASH_LOG_H
#define GDBLOOD_CRASH_LOG_H

#include "author_lines.h"

#if defined(GDBLOOD_HAS_AUTHOR_LINES) && defined(__OPTIMIZE__) && defined(__x86_64__)
#define GDBLOOD_HAS_CRASH_LOG 1
#endif

// Returns what runs on a thread: the name of a class, or NULL if no code of the author's does. Called in a signal
// handler, so it may only read memory. `running` is what gdblood_crash_log_add_thread was given.
typedef const char *(*gdblood_running_class_fn)(const void *running);

#ifdef GDBLOOD_HAS_CRASH_LOG

// Call it once. `log` is the file that Godot writes its log to, and `has_dotnet` whether this Godot can run C#.
void gdblood_crash_log_open(const char *log, gdblood_running_class_fn running_class, uint8_t has_dotnet);
// Call it on each thread before the author's code runs there. `running` has to stay valid until the thread ends.
void gdblood_crash_log_add_thread(const void *running);

#else

static inline void gdblood_crash_log_open(const char *log, gdblood_running_class_fn running_class, uint8_t has_dotnet) {
    (void)log, (void)running_class, (void)has_dotnet;
}
static inline void gdblood_crash_log_add_thread(const void *running) { (void)running; }

#endif
#endif
