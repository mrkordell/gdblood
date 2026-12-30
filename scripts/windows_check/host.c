// Loads a library of Blood without Godot, on Windows or Linux, to see where a failure starts.
//
//   host trap.dll [deep]     the package beside this file: a call, an error in Blood, calls after it, errors on 8 threads.
//                            `deep` then fills the stack, which ends the process on Linux too
//   host game.dll extension  a game: starts it with a Godot that has none of the functions it needs, which it has to
//                            refuse, and closes it, which must leave it in memory
#define _GNU_SOURCE  // For dladdr.
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#ifdef _WIN32
#include <windows.h>
#define OPEN(path) ((void *)LoadLibraryA(path))
#define FIND(lib, name) ((void *)GetProcAddress((HMODULE)(lib), name))
#define CLOSE(lib) FreeLibrary((HMODULE)(lib))
#else
#include <dlfcn.h>
#include <pthread.h>
#define OPEN(path) dlopen(path, RTLD_NOW)
#define FIND(lib, name) dlsym(lib, name)
#define CLOSE(lib) dlclose(lib)
#endif
static int32_t (*add)(int32_t, int32_t);
static int64_t (*item)(uint64_t);
static int32_t (*last_trap)(void);
static const char *(*trap_text)(void);
static int failed;
#define CHECK(what, ok) do { int good = (ok); printf("%s: %s\n", good ? "ok" : "FAILED", what); fflush(stdout); failed |= !good; } while (0)

// Errors and good calls take turns. The record of an error belongs to its thread.
static int rounds(int count) {
    for (int i = 0; i < count; ++i) {
        if (item(1) != 1 || last_trap() != 0) return 0;
        if (item(7) != 0 || last_trap() == 0 || !strstr(trap_text(), "out of bounds")) return 0;
        if (add(i, 1) != i + 1 || last_trap() != 0) return 0;
    }
    return 1;
}
#ifdef _WIN32
static DWORD WINAPI body(void *ok) { *(int *)ok = rounds(2000); return 0; }
#else
static void *body(void *ok) { *(int *)ok = rounds(2000); return NULL; }
#endif
static int threads(void) {
    int ok[8] = {0}, all = 1;
#ifdef _WIN32
    HANDLE t[8];
    for (int i = 0; i < 8; ++i) t[i] = CreateThread(NULL, 0, body, &ok[i], 0, NULL);
    for (int i = 0; i < 8; ++i) { WaitForSingleObject(t[i], INFINITE); CloseHandle(t[i]); all &= ok[i]; }
#else
    pthread_t t[8];
    for (int i = 0; i < 8; ++i) pthread_create(&t[i], NULL, body, &ok[i]);
    for (int i = 0; i < 8; ++i) { pthread_join(t[i], NULL); all &= ok[i]; }
#endif
    return all;
}

static void *no_function(const char *name) { (void)name; return NULL; }

static void check_extension(void *lib) {
    uint8_t (*start)(void *, void *, void *) = NULL;
    *(void **)&start = FIND(lib, "gdblood_library_init");
    CHECK("it has the entry symbol", start != NULL);
    if (!start) return;
    uint64_t initialization[8] = {0};  // Larger than GDExtensionInitialization.
    void *find = NULL;
    *(void *(**)(const char *))&find = no_function;
    CHECK("it refuses a Godot without functions", start(find, &start, initialization) == 0);
    *(void **)&last_trap = FIND(lib, "blood_cdylib_last_trap");
    CHECK("and not by an error", last_trap && last_trap() == 0);
    CLOSE(lib);
#ifdef _WIN32
    HMODULE still = NULL;
    CHECK("it stays in memory", GetModuleHandleExA(GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS, (LPCSTR)(void *)start, &still));
#else
    Dl_info still;
    CHECK("it stays in memory", dladdr((void *)start, &still) != 0);
#endif
}

int main(int argc, char **argv) {
    void *lib = argc > 1 ? OPEN(argv[1]) : NULL;
#ifdef _WIN32
    if (!lib) printf("LoadLibrary: error %lu (126: a DLL it needs is missing, 127: a function is)\n", GetLastError());
#else
    if (!lib) printf("%s\n", dlerror());
#endif
    CHECK("the library loads", lib != NULL);
    if (!lib) return 1;
    if (argc > 2 && strcmp(argv[2], "extension") == 0) {
        check_extension(lib);
        puts(failed ? "HOST FAILED" : "HOST OK");
        return failed;
    }
    *(void **)&add = FIND(lib, "trap_add");
    *(void **)&item = FIND(lib, "trap_item");
    *(void **)&last_trap = FIND(lib, "blood_cdylib_last_trap");
    *(void **)&trap_text = FIND(lib, "blood_last_trap_msg");
    CHECK("it has the functions", add && item && last_trap && trap_text);
    if (failed) return 1;
    CHECK("2 + 3", add(2, 3) == 5);
    CHECK("an overflow returns 0", add(INT32_MAX, 1) == 0);
    CHECK("and is on record", last_trap() != 0);
    printf("   it says: %s\n", trap_text());
    CHECK("an error one function deeper returns 0", item(7) == 0 && last_trap() != 0);
    printf("   it says: %s\n", trap_text());
    CHECK("the next call works", item(0) == 60 && last_trap() == 0);
    CHECK("10000 errors in a row", rounds(10000));
    CHECK("errors on 8 threads at once", threads());
    if (argc > 2 && strcmp(argv[2], "deep") == 0) {
        uint64_t (*deep)(uint64_t) = NULL;
        *(void **)&deep = FIND(lib, "trap_deep");
        printf("now a recursion without an end, which may end the process\n"); fflush(stdout);
        deep(UINT64_MAX);
        CHECK("a full stack ends only the call", last_trap() != 0);
        printf("   it says: %s\n", trap_text());
    }
    puts(failed ? "HOST FAILED" : "HOST OK");
    return failed;
}
