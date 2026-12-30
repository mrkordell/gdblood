// Copyright 2026 gdblood authors.
// Opens each new build of an extension beside the ones before it, so that the Godot editor can
// reload it.
//
// Godot reloads a library by closing it and opening the same path again. Unmapping a Blood library
// is not safe: a thread that ran its code still has a destructor in it, Blood's thread pool still
// waits in it, and another thread of the engine may be calling into it. So no build is ever
// unmapped. The first one holds itself open, and as `dlopen` answers a path it already has with the
// library it already loaded, every later call of the entry symbol comes back to that first build.
// It opens the file that is at the path now, under another spelling of the path, and passes the
// call on.
//
// What stays behind until the editor closes is memory: the old image, and what its threads hold.

#ifdef __linux__
#define _GNU_SOURCE
#elif defined(_WIN32)
#include <windows.h>
#elif defined(__APPLE__)
#include <dlfcn.h>
#endif

#include "gdextension_dispatch.h"
#include "gdextension_interface.h"

#ifdef __linux__

#include <dlfcn.h>
#include <pthread.h>
#include <stdio.h>
#include <string.h>
#include <sys/stat.h>

#define GDBLOOD_ENTRY_SYMBOL "gdblood_library_init"
#define GDBLOOD_MAX_PATH_BYTES 4096
// Blood keeps one of the 1,024 thread-local keys of a process for each build, for good. Godot may load several
// extensions, and Godot and the graphics driver need keys of their own, so some have to be left.
#define GDBLOOD_MAX_BUILDS 200
#define GDBLOOD_SPARE_THREAD_KEYS 32

typedef uint8_t (*gdblood_entry_fn)(void *get_proc_address, void *library, void *r_initialization);

typedef struct {
    dev_t device;
    ino_t inode;
    struct timespec modified;
    off_t size;
} gdblood_file_id_t;

// Only Godot's main thread loads extensions.
static struct {
    char path[GDBLOOD_MAX_PATH_BYTES];  // Empty in every build but the first.
    gdblood_file_id_t file;             // The build that is running.
    gdblood_entry_fn entry;             // Its entry symbol, or NULL while it is the first.
    uint32_t count;
    uint8_t reloadable;
} g_builds;

// How the first build tells the entry symbol of another that the call comes from it and not from
// Godot. Godot fills these fields only after the call.
#define GDBLOOD_PASSED_ON_LEVEL 0x67646276
#define GDBLOOD_PASSED_ON_USERDATA ((void *)(uintptr_t)0x67646c6f6f647631ULL)

// What Linux writes behind the path of a mapped file that is gone or replaced.
static const char gdblood_deleted[] = " (deleted)\n";

static uint8_t gdblood_file_id(const char *path, gdblood_file_id_t *out) {
    struct stat info;
    if (stat(path, &info) != 0) {
        return 0;
    }
    *out = (gdblood_file_id_t){info.st_dev, info.st_ino, info.st_mtim, info.st_size};
    return 1;
}

static uint8_t gdblood_same_inode(const gdblood_file_id_t *a, const gdblood_file_id_t *b) {
    return a->device == b->device && a->inode == b->inode;
}

static uint8_t gdblood_same_file(const gdblood_file_id_t *a, const gdblood_file_id_t *b) {
    return gdblood_same_inode(a, b) && a->size == b->size && a->modified.tv_sec == b->modified.tv_sec &&
        a->modified.tv_nsec == b->modified.tv_nsec;
}

// A spelling of the path that no earlier build has: `number` in binary, as `./` and `/`.
static uint8_t gdblood_spell_path(char *out, size_t cap, uint32_t number) {
    const char *file = strrchr(g_builds.path, '/') + 1;
    size_t len = (size_t)(file - g_builds.path);
    if (len + 2 * 32 + strlen(file) >= cap) {
        return 0;
    }
    memcpy(out, g_builds.path, len);
    for (; number; number >>= 1) {
        if (number & 1) {
            out[len++] = '.';
        }
        out[len++] = '/';
    }
    strcpy(out + len, file);
    return 1;
}

// Whether the file that this build is mapped from is still the one at its path. Another command can replace it at
// any moment, also between Godot's call of `dlopen` and the first look at the path here.
static uint8_t gdblood_is_file_in_place(void) {
    FILE *maps = fopen("/proc/self/maps", "r");
    char line[GDBLOOD_MAX_PATH_BYTES + 256];
    uint8_t is_in_place = 0;
    while (maps && fgets(line, sizeof(line), maps)) {
        unsigned long first = 0;
        unsigned long end = 0;
        // A constant of this file, since the memory of variables can be mapped apart from any file.
        if (sscanf(line, "%lx-%lx", &first, &end) == 2 && first <= (unsigned long)gdblood_deleted &&
            (unsigned long)gdblood_deleted < end) {
            is_in_place = strstr(line, gdblood_deleted) == NULL;
            break;
        }
    }
    if (maps) {
        fclose(maps);
    }
    return is_in_place;
}

static void gdblood_hold_first_build(void) {
    Dl_info self;
    if (!dladdr((void *)&g_builds, &self) || !self.dli_fname || !strchr(self.dli_fname, '/') ||
        strlen(self.dli_fname) >= sizeof(g_builds.path) || !gdblood_file_id(self.dli_fname, &g_builds.file)) {
        return;
    }
    // Never closed. That also spares a running game a crash when Godot closes the library at exit
    // before the last thread that used it is gone, such as one with a background job that does not stop.
    if (!dlopen(self.dli_fname, RTLD_NOW | RTLD_NOLOAD)) {
        return;
    }
    if (!gdblood_is_file_in_place()) {
        // Then nobody can say which file runs, and the one at the path is another.
        memset(&g_builds.file, 0, sizeof(g_builds.file));
    }
    strcpy(g_builds.path, self.dli_fname);
    g_builds.count = 1;
    g_builds.reloadable = 1;
}

static uint8_t gdblood_thread_keys_are_left(void) {
    pthread_key_t keys[GDBLOOD_SPARE_THREAD_KEYS];
    int count = 0;
    while (count < GDBLOOD_SPARE_THREAD_KEYS && pthread_key_create(&keys[count], NULL) == 0) {
        count++;
    }
    for (int i = 0; i < count; ++i) {
        pthread_key_delete(keys[i]);
    }
    return count == GDBLOOD_SPARE_THREAD_KEYS;
}

static void *gdblood_open_library(const gdblood_file_id_t *file, gdblood_report_fn report) {
    char path[GDBLOOD_MAX_PATH_BYTES + 128];
    char text[2 * GDBLOOD_MAX_PATH_BYTES];
    if (gdblood_same_inode(file, &g_builds.file)) {
        report(
            "The library was overwritten while it was loaded, which can crash the editor. Save your "
            "work and restart it. `gdblood build` replaces the file safely; so does `mv`.");
        return NULL;
    }
    if (g_builds.count >= GDBLOOD_MAX_BUILDS || !gdblood_thread_keys_are_left()) {
        report("Too many reloads in one session: restart the editor to run the new build.");
        return NULL;
    }
    if (!gdblood_spell_path(path, sizeof(path), g_builds.count)) {
        report("The path of the library is too long to reload it: restart the editor to run the new build.");
        return NULL;
    }
    // Counted even if it fails, so that no spelling is used twice.
    g_builds.count++;
    void *opened = dlopen(path, RTLD_NOW | RTLD_LOCAL | RTLD_DEEPBIND);
    if (!opened) {
        const char *why = dlerror();
        snprintf(text, sizeof(text), "The new build does not load, so the old one keeps running: %s",
            why ? why : "unknown error");
        report(text);
    }
    return opened;
}

static uint8_t gdblood_pass_on(gdblood_entry_fn entry, void *get_proc_address, void *library, void *r_initialization) {
    GDExtensionInitialization *init = (GDExtensionInitialization *)r_initialization;
    init->minimum_initialization_level = (GDExtensionInitializationLevel)GDBLOOD_PASSED_ON_LEVEL;
    init->userdata = GDBLOOD_PASSED_ON_USERDATA;
    return entry(get_proc_address, library, r_initialization);
}

const char *gdblood_first_build_path(void) { return g_builds.path; }

uint64_t gdblood_running_file(void) { return (uint64_t)g_builds.file.inode; }

int32_t gdblood_open_build(
    void *get_proc_address, void *library, void *r_initialization, gdblood_report_fn report) {
    const GDExtensionInitialization *init = (const GDExtensionInitialization *)r_initialization;
    if (init && (int)init->minimum_initialization_level == GDBLOOD_PASSED_ON_LEVEL &&
        init->userdata == GDBLOOD_PASSED_ON_USERDATA) {
        g_builds.reloadable = 1;
        return GDBLOOD_BUILD_IS_THIS;
    }
    if (!g_builds.path[0]) {
        gdblood_hold_first_build();
        return GDBLOOD_BUILD_IS_THIS;
    }
    gdblood_file_id_t file;
    if (gdblood_file_id(g_builds.path, &file) && !gdblood_same_file(&file, &g_builds.file)) {
        void *opened = gdblood_open_library(&file, report);
        gdblood_entry_fn entry = NULL;
        if (opened) {
            *(void **)&entry = dlsym(opened, GDBLOOD_ENTRY_SYMBOL);
            if (!entry) {
                report("The new build has no `" GDBLOOD_ENTRY_SYMBOL "`, so the old one keeps running.");
            }
        }
        if (entry) {
            if (gdblood_pass_on(entry, get_proc_address, library, r_initialization)) {
                g_builds.file = file;
                g_builds.entry = entry;
                return GDBLOOD_BUILD_IS_OPEN;
            }
            report("The new build does not start, so the old one keeps running.");
        }
    }
    if (!g_builds.entry) {
        return GDBLOOD_BUILD_IS_THIS;
    }
    return gdblood_pass_on(g_builds.entry, get_proc_address, library, r_initialization)
        ? GDBLOOD_BUILD_IS_OPEN : GDBLOOD_BUILD_FAILED;
}

uint8_t gdblood_can_reload(void) { return g_builds.reloadable; }

#else

// Reloading was tried on Linux only.

// What gdblood_hold_first_build does on Linux: this library stays in memory after Godot has closed it. Blood's threads need it,
// and so does a background job that did not stop in time (gdblood_stop_jobs).
static void gdblood_hold_library(void) {
#if defined(_WIN32)
    HMODULE self = NULL;
    GetModuleHandleExW(
        GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS | GET_MODULE_HANDLE_EX_FLAG_PIN, (LPCWSTR)(void *)&gdblood_hold_library, &self);
#elif defined(__APPLE__)
    // Never closed. The macOS of today unloads no library that has thread-local variables, but nothing promises that.
    static uint8_t is_held;
    Dl_info self;
    if (!is_held && dladdr((void *)&is_held, &self) && self.dli_fname) {
        is_held = dlopen(self.dli_fname, RTLD_NOW | RTLD_NOLOAD) != NULL;
    }
#endif
}

int32_t gdblood_open_build(
    void *get_proc_address, void *library, void *r_initialization, gdblood_report_fn report) {
    (void)get_proc_address;
    (void)library;
    (void)r_initialization;
    (void)report;
    gdblood_hold_library();
    return GDBLOOD_BUILD_IS_THIS;
}

uint8_t gdblood_can_reload(void) { return 0; }

#endif
