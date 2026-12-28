// Loads a game's library in this program and has it play a tape. The library ends the program with the
// status of the replay, which docs/REPLAY.md lists.

#define _GNU_SOURCE
#include <dlfcn.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

typedef uint8_t (*entry_t)(void *, void *, void *);

static char *text_of(const uint8_t *utf8, size_t len) {
    char *text = (char *)malloc(len + 1);
    if (!text) {
        abort();
    }
    memcpy(text, utf8, len);
    text[len] = 0;
    return text;
}

void gdblood_cli_set_variable(const uint8_t *name, size_t name_len, const uint8_t *value, size_t len) {
    setenv(text_of(name, name_len), text_of(value, len), 1);
}

void gdblood_cli_play_tape(const uint8_t *library, size_t len) {
    // The player says in which event a crash was. It leaves signals alone that someone handles.
    const int signals[] = {SIGSEGV, SIGBUS, SIGFPE, SIGILL, SIGABRT};
    for (size_t i = 0; i < sizeof(signals) / sizeof(signals[0]); ++i) {
        signal(signals[i], SIG_DFL);
    }
    // This program is written in Blood too. The library has to find its own copy of Blood's functions.
    int flags = RTLD_NOW | RTLD_LOCAL;
#ifdef RTLD_DEEPBIND
    flags |= RTLD_DEEPBIND;
#endif
    void *loaded = dlopen(text_of(library, len), flags);
    entry_t entry = loaded ? (entry_t)dlsym(loaded, "gdblood_library_init") : NULL;
    if (!entry) {
        fprintf(stderr, "gdblood: %s\n", dlerror());
        exit(1);
    }
    static char nothing[64];
    entry(nothing, nothing, nothing);
    fprintf(stderr, "gdblood: the library was built without the parts that play a tape\n");
    exit(1);
}
