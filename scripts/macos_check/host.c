// Loads a library as Godot does and says what works: `host LIBRARY` for the one made of check.blood, and
// `host --game LIBRARY` for a game's: starts it with a Godot that has none of the functions it needs, which it has to refuse,
// and closes it, which must leave it in memory. The system would keep it for its thread-local variables alone, so this shows
// what happens and not that our own hold does it.
#define _GNU_SOURCE  // For dladdr, where Linux builds this.
#include <assert.h>
#include <dlfcn.h>
#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

typedef int64_t (*two_numbers_fn)(int64_t, int64_t);
typedef int64_t (*one_number_fn)(int64_t);

static two_numbers_fn g_add, g_squares;
static one_number_fn g_pick;
static int32_t (*g_last_trap)(void);
static const char *(*g_trap_message)(void);
static int g_failures;

static void expect(int holds, const char *what) {
    printf("%s: %s\n", holds ? "ok" : "NOT SO", what);
    fflush(stdout);
    g_failures += !holds;
}

static void *find(void *library, const char *name) {
    void *found = dlsym(library, name);
    if (!found) {
        printf("NOT SO: %s is there: %s\n", name, dlerror());
        g_failures++;
    }
    return found;
}

// Each thread goes wrong at times, and must not see the errors of the others.
static void *use_on_thread(void *given) {
    const int64_t number = (int64_t)(intptr_t)given;
    intptr_t wrong = 0;
    for (int i = 0; i < 2000; ++i) {
        const int is_bad = (i + number) % 3 == 0;
        const int64_t got = g_pick(is_bad ? 7 : 1);
        wrong += (g_last_trap() != 0) != is_bad || got != (is_bad ? 0 : 20);
        wrong += g_add(number, i) != number + i || g_last_trap() != 0;
    }
    return (void *)wrong;
}

static void *no_function(const char *name) {
    (void)name;
    return NULL;
}

static void check_game(void *library) {
    uint8_t (*start)(void *, void *, void *) = NULL;
    *(void **)&start = find(library, "gdblood_library_init");
    *(void **)&g_last_trap = find(library, "blood_cdylib_last_trap");
    if (g_failures) {
        return;
    }
    uint64_t initialization[8] = {0};  // Larger than GDExtensionInitialization.
    void *functions = NULL;
    *(void *(**)(const char *))&functions = no_function;
    expect(!start(functions, &start, initialization) && !g_last_trap(), "it refuses a Godot without functions, and not by an error");
    dlclose(library);
    Dl_info still;
    expect(dladdr((void *)start, &still) != 0, "it stays in memory after it was closed");
}

int main(int count, char **arguments) {
    const int is_game = count == 3 && strcmp(arguments[1], "--game") == 0;
    if (count != 2 && !is_game) {
        return 2;
    }
    void *library = dlopen(arguments[count - 1], RTLD_NOW);
    if (!library) {
        printf("NOT SO: it loads: %s\n", dlerror());
        return 1;
    }
    expect(1, "it loads");
    if (is_game) {
        check_game(library);
        return g_failures != 0;
    }
    *(void **)&g_add = find(library, "check_add");
    *(void **)&g_pick = find(library, "check_pick");
    *(void **)&g_squares = find(library, "check_squares");
    *(void **)&g_last_trap = find(library, "blood_cdylib_last_trap");
    *(void **)&g_trap_message = find(library, "blood_last_trap_msg");
    if (g_failures) {
        return 1;
    }
    expect(g_add(2, 3) == 5 && !g_last_trap(), "a call");
    expect(g_pick(7) == 0 && g_last_trap(), "an error on purpose ends the call and not the program");
    printf("    %s\n", g_trap_message());
    expect(g_pick(2) == 30 && !g_last_trap(), "the call after it");
    expect(g_squares(5000, -1) == 41654167500 && !g_last_trap(), "threads of Blood's own");
    expect(g_squares(5000, 4000) == 0 && g_last_trap(), "an error on one of them");
    printf("    %s\n", g_trap_message());
    expect(g_squares(5000, -1) == 41654167500 && !g_last_trap(), "threads after that");

    int is_right = 1;
    for (int round = 0; round < 50; ++round) {
        pthread_t threads[8];
        for (intptr_t i = 0; i < 8; ++i) {
            const int error = pthread_create(&threads[i], NULL, use_on_thread, (void *)i);
            assert(error == 0), (void)error;
        }
        for (int i = 0; i < 8; ++i) {
            void *wrong = NULL;
            pthread_join(threads[i], &wrong);
            is_right = is_right && !wrong;
        }
    }
    expect(is_right, "400 threads of the program's, each with its own errors");
    dlclose(library);
    expect(1, "it closes");
    return g_failures != 0;
}
