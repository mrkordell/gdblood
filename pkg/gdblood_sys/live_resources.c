// Copyright 2026 gdblood authors.
// Puts what changed in a resource file into the resource that a running game has loaded from it, so that
// everything that holds the resource sees it. This happens between two frames.
//
// Godot can load a file into the resource it made from it before, but that also puts back what the game has
// changed itself, and leaves a value whose line was deleted. So the file is compared with what it said when the
// game loaded it, each read into a resource of its own, and the game's resource gets the differences. Where one
// cannot be given to a resource that the game already holds, such as another class, the game has to start again.
//
// Two things make that unsafe, and then the game starts again as well:
//
// - Godot reads a file that somebody is still writing without a word: `size = 25` cut after the 2 is a 2, and stays
//   one when the file is whole. So the text of a file is kept from when it was loaded.
// - The game can have copies: a scene makes one of a resource that is local to it, and code can duplicate one. So a
//   file only counts as unused if Godot never loaded it.
//
// Both need every load, also one whose resource is gone before the next frame. Godot has its loaders
// try a file in turn, on whatever thread it loads. The one here comes first, notes the file, and returns nothing.

#ifdef __linux__
#define _GNU_SOURCE
#endif

#include "gdextension_dispatch.h"
#include "gdextension_interface.h"

#ifdef __linux__

#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

#define GDBLOOD_LOAD_APART 0  // ResourceLoader.CACHE_MODE_IGNORE
#define GDBLOOD_LOAD_SHARED 1 // ResourceLoader.CACHE_MODE_REUSE
#define GDBLOOD_IS_STORED 2   // PROPERTY_USAGE_STORAGE
#define GDBLOOD_MAX_DEPTH 32
#define GDBLOOD_LOOKS_PER_FRAME 32
#define GDBLOOD_FILE_BUCKETS 4096
#define GDBLOOD_LOADER_CLASS "GdbloodLoads"

typedef struct {
    const char *path;
    char *problem;  // Why the game has to start again; empty if it need not.
    size_t capacity;
} update_t;

typedef enum {
    VALUE_IS_SAME = 0,
    VALUE_IS_NEW,       // The game's has to become the one from the file.
    VALUE_WAS_CHANGED,  // The game's own was changed in place.
} change_t;

static change_t merge_value(update_t *update, const char *name, void *before, void *after, void *live, int depth);

static void push_text(const char *text) {
    gdblood_sys_value_push_text(GDEXTENSION_VARIANT_TYPE_STRING, (const uint8_t *)text, strlen(text));
}

static void copy_text(void *box, char *out, size_t capacity) {
    const int64_t len = gdblood_sys_variant_to_utf8_copy(box, (uint8_t *)out, capacity - 1);
    out[len < 0 ? 0 : (size_t)len < capacity ? (size_t)len : capacity - 1] = 0;
}

static void call_for_text(void *box, const char *method, char *out, size_t capacity) {
    void *text = gdblood_call_box(box, method, 0);
    copy_text(text, out, capacity);
    gdblood_sys_variant_box_free(text);
}

static void *entry_of(void *dictionary, const char *name) {
    push_text(name);
    void *key = gdblood_value_take_box();
    void *entry = gdblood_sys_variant_key_box(dictionary, key);
    gdblood_sys_variant_box_free(key);
    return entry;
}

static void *property_of(void *object, const char *name) {
    push_text(name);
    return gdblood_call_box(object, "get", 1);
}

static void *load(void *loader, const char *path, int64_t mode) {
    push_text(path);
    push_text("");
    gdblood_sys_value_push_i64(mode);
    return gdblood_call_box(loader, "load", 3);
}

static uint8_t is_object(void *box) {
    if (!box || gdblood_sys_variant_get_type(box) != GDEXTENSION_VARIANT_TYPE_OBJECT) {
        return 0;
    }
    void *id = gdblood_call_box(box, "get_instance_id", 0);
    const uint8_t found = gdblood_sys_variant_get_type(id) == GDEXTENSION_VARIANT_TYPE_INT && gdblood_sys_variant_to_i64(id) != 0;
    gdblood_sys_variant_box_free(id);
    return found;
}

// Whether a resource is written inside the file that holds it. One from a file of its own is the same object
// wherever it is loaded.
static uint8_t is_inside(void *object) {
    char path[4096];
    call_for_text(object, "get_path", path, sizeof(path));
    return !path[0] || strstr(path, "::") != NULL;
}

static uint8_t is_list(void *box) { return box && gdblood_sys_variant_get_type(box) == GDEXTENSION_VARIANT_TYPE_ARRAY; }

static uint8_t is_dictionary(void *box) {
    return box && gdblood_sys_variant_get_type(box) == GDEXTENSION_VARIANT_TYPE_DICTIONARY;
}

static int64_t size_of(void *box) {
    void *size = gdblood_call_box(box, "size", 0);
    const int64_t count = gdblood_sys_variant_to_i64(size);
    gdblood_sys_variant_box_free(size);
    return count;
}

// Whether there is a resource in the value that is written inside the file.
static uint8_t holds_inside(void *box, int depth) {
    if (is_object(box)) {
        return is_inside(box);
    }
    if (depth > GDBLOOD_MAX_DEPTH || (!is_list(box) && !is_dictionary(box))) {
        return 0;
    }
    void *items = is_dictionary(box) ? gdblood_call_box(box, "values", 0) : NULL;
    void *list = items ? items : box;
    const int64_t count = size_of(list);
    uint8_t found = 0;
    for (int64_t i = 0; i < count && !found; ++i) {
        void *item = gdblood_sys_variant_index_box(list, i);
        found = holds_inside(item, depth + 1);
        gdblood_sys_variant_box_free(item);
    }
    if (items) {
        gdblood_sys_variant_box_free(items);
    }
    return found;
}

static void refuse(update_t *update, const char *name, const char *what) {
    if (!update->problem[0]) {
        snprintf(update->problem, update->capacity, "%s%s%s in %s %s", name ? "`" : "", name ? name : "the resource",
            name ? "`" : "", update->path, what);
    }
}

// The class and the script, which an object keeps for good.
static uint8_t is_same_kind(update_t *update, const char *name, void *before, void *after) {
    char old_class[256], new_class[256];
    call_for_text(before, "get_class", old_class, sizeof(old_class));
    call_for_text(after, "get_class", new_class, sizeof(new_class));
    if (strcmp(old_class, new_class) != 0) {
        char what[600];
        snprintf(what, sizeof(what), "was a %s and is a %s now", old_class, new_class);
        refuse(update, name, what);
        return 0;
    }
    void *old_script = gdblood_call_box(before, "get_script", 0);
    void *new_script = gdblood_call_box(after, "get_script", 0);
    uint8_t same = is_object(old_script) == is_object(new_script);
    if (same && is_object(old_script)) {
        same = gdblood_boxes_equal(old_script, new_script);
        if (!same && is_inside(old_script) && is_inside(new_script)) {
            void *old_code = gdblood_call_box(old_script, "get_source_code", 0);
            void *new_code = gdblood_call_box(new_script, "get_source_code", 0);
            same = gdblood_boxes_equal(old_code, new_code);
            gdblood_sys_variant_box_free(new_code);
            gdblood_sys_variant_box_free(old_code);
        }
    }
    gdblood_sys_variant_box_free(new_script);
    gdblood_sys_variant_box_free(old_script);
    if (!same) {
        refuse(update, name, "has another script now");
    }
    return same;
}

static uint8_t is_kept_out(const char *name) {
    return !name[0] || strcmp(name, "script") == 0 || strcmp(name, "resource_path") == 0 ||
        strcmp(name, "resource_scene_unique_id") == 0;
}

// Goes through what `listed` stores, which is `before` or `after`. Returns whether `live` was changed.
static uint8_t merge_properties(update_t *update, void *listed, void *before, void *after, void *live, int depth) {
    uint8_t changed = 0;
    void *properties = gdblood_call_box(listed, "get_property_list", 0);
    const int64_t count = size_of(properties);
    for (int64_t i = 0; i < count && !update->problem[0]; ++i) {
        void *property = gdblood_sys_variant_index_box(properties, i);
        void *usage = entry_of(property, "usage");
        void *name_box = entry_of(property, "name");
        char name[512];
        copy_text(name_box, name, sizeof(name));
        const uint8_t is_stored = (gdblood_sys_variant_to_i64(usage) & GDBLOOD_IS_STORED) != 0;
        gdblood_sys_variant_box_free(name_box);
        gdblood_sys_variant_box_free(usage);
        gdblood_sys_variant_box_free(property);
        if (!is_stored || is_kept_out(name)) {
            continue;
        }
        void *old_value = property_of(before, name);
        void *new_value = property_of(after, name);
        void *live_value = live ? property_of(live, name) : NULL;
        // The second time only what is gone from the file is left to do.
        const uint8_t is_done = listed == before && gdblood_sys_variant_get_type(new_value) != GDEXTENSION_VARIANT_TYPE_NIL;
        const change_t change = is_done ? VALUE_IS_SAME : merge_value(update, name, old_value, new_value, live_value, depth);
        if (change != VALUE_IS_SAME && !update->problem[0]) {
            if (live) {
                push_text(name);
                gdblood_value_push_copy(change == VALUE_IS_NEW ? new_value : live_value);
                gdblood_sys_variant_box_free(gdblood_call_box(live, "set", 2));
                changed = 1;
            } else {
                refuse(update, name, "changed inside something that the game has replaced");
            }
        }
        if (live_value) {
            gdblood_sys_variant_box_free(live_value);
        }
        gdblood_sys_variant_box_free(new_value);
        gdblood_sys_variant_box_free(old_value);
    }
    gdblood_sys_variant_box_free(properties);
    return changed;
}

static uint8_t is_of_class(void *object, void *other) {
    char a[256], b[256];
    if (!is_object(object)) {
        return 0;
    }
    call_for_text(object, "get_class", a, sizeof(a));
    call_for_text(other, "get_class", b, sizeof(b));
    return strcmp(a, b) == 0;
}

static uint8_t merge_object(update_t *update, const char *name, void *before, void *after, void *live, int depth) {
    if (depth > GDBLOOD_MAX_DEPTH) {
        refuse(update, name, "is nested too deep");
        return 0;
    }
    if (!is_same_kind(update, name, before, after)) {
        return 0;
    }
    if (!is_of_class(live, before)) {
        live = NULL;
    }
    void *is_local = property_of(after, "resource_local_to_scene");
    if (gdblood_sys_variant_to_bool(is_local)) {
        refuse(update, name, "is local to its scene, and each scene has a copy");
    }
    gdblood_sys_variant_box_free(is_local);
    uint8_t changed = merge_properties(update, after, before, after, live, depth + 1);
    // What only the old file has, such as metadata.
    changed |= merge_properties(update, before, before, after, live, depth + 1);
    if (changed && !update->problem[0]) {
        gdblood_sys_variant_box_free(gdblood_call_box(live, "emit_changed", 0));
    }
    return changed;
}

// Lists and dictionaries with resources that are written inside the file, item by item.
static change_t merge_items(update_t *update, const char *name, void *before, void *after, void *live, int depth) {
    void *old_keys = is_dictionary(before) ? gdblood_call_box(before, "keys", 0) : NULL;
    void *new_keys = is_dictionary(after) ? gdblood_call_box(after, "keys", 0) : NULL;
    const int64_t count = size_of(before);
    const uint8_t fits = gdblood_sys_variant_get_type(before) == gdblood_sys_variant_get_type(after) && size_of(after) == count &&
        (!old_keys || gdblood_boxes_equal(old_keys, new_keys));
    const uint8_t live_fits = live && gdblood_sys_variant_get_type(live) == gdblood_sys_variant_get_type(before) && size_of(live) == count;
    change_t result = VALUE_IS_SAME;
    if (!fits) {
        refuse(update, name, "holds other resources now");
    }
    for (int64_t i = 0; fits && i < count && !update->problem[0]; ++i) {
        void *key = NULL;
        if (old_keys) {
            key = gdblood_sys_variant_index_box(old_keys, i);
        } else {
            gdblood_sys_value_push_i64(i);
            key = gdblood_value_take_box();
        }
        void *old_item = gdblood_sys_variant_key_box(before, key);
        void *new_item = gdblood_sys_variant_key_box(after, key);
        void *live_item = live_fits ? gdblood_sys_variant_key_box(live, key) : NULL;
        const change_t change = merge_value(update, name, old_item, new_item, live_item, depth + 1);
        if (change != VALUE_IS_SAME && !update->problem[0]) {
            if (live_fits) {
                gdblood_value_push_copy(key);
                gdblood_value_push_copy(change == VALUE_IS_NEW ? new_item : live_item);
                gdblood_sys_variant_box_free(gdblood_call_box(live, "set", 2));
                result = VALUE_WAS_CHANGED;
            } else {
                refuse(update, name, "changed inside something that the game has replaced");
            }
        }
        if (live_item) {
            gdblood_sys_variant_box_free(live_item);
        }
        gdblood_sys_variant_box_free(new_item);
        gdblood_sys_variant_box_free(old_item);
        gdblood_sys_variant_box_free(key);
    }
    if (new_keys) {
        gdblood_sys_variant_box_free(new_keys);
    }
    if (old_keys) {
        gdblood_sys_variant_box_free(old_keys);
    }
    return result;
}

static change_t merge_value(update_t *update, const char *name, void *before, void *after, void *live, int depth) {
    if (depth > GDBLOOD_MAX_DEPTH) {
        refuse(update, name, "is nested too deep");
        return VALUE_IS_SAME;
    }
    if (gdblood_boxes_equal(before, after)) {
        return VALUE_IS_SAME;
    }
    // Others may hold a resource that the old file made, so it has to be that one which changes.
    if (!holds_inside(before, depth)) {
        return VALUE_IS_NEW;
    }
    if (is_object(before)) {
        if (!is_object(after) || !is_inside(after)) {
            refuse(update, name, "is no longer the resource inside the file");
            return VALUE_IS_SAME;
        }
        return merge_object(update, name, before, after, live, depth) ? VALUE_WAS_CHANGED : VALUE_IS_SAME;
    }
    if (!is_list(after) && !is_dictionary(after)) {
        refuse(update, name, "holds other resources now");
        return VALUE_IS_SAME;
    }
    return merge_items(update, name, before, after, live, depth);
}

// One time that Godot loaded a file, or was about to.
typedef struct load {
    struct load *next;
    struct stat state;
    char *text;  // The file just before; NULL if it changed at that moment.
    size_t len;
    char path[];
} load_t;

// A file that the game has loaded at least once. Only the main thread has these.
typedef struct used {
    struct used *next;            // In its bucket,
    struct used *next_unsettled;  // and among those that may have a `last`.
    uint64_t id;       // The resource that `text` is about,
    char *text;        // and what the file said when Godot loaded that. NULL if nobody can tell.
    size_t len;
    load_t *last;      // A load whose resource has not been seen yet.
    uint8_t is_queued;  // Whether it is among the unsettled.
    uint8_t is_mixed;  // There were several of those, and the file changed between them.
    uint8_t is_local;  // Some version was local to its scene, so scenes have copies.
    char path[];
} used_t;

static struct {
    void *loader;   // ResourceLoader.
    void *hook;     // The loader that returns nothing. ResourceLoader keeps it alive.
    char root[4096];  // The folder that is `res://`.
    used_t *files[GDBLOOD_FILE_BUCKETS];
    used_t *unsettled;
    used_t **unsettled_end;
    struct stat changes;  // The files that changed last.
    uint8_t is_on;
} g_resources;

// Loads that the main thread has not dealt with. Godot loads on any thread.
static pthread_mutex_t g_loads_lock = PTHREAD_MUTEX_INITIALIZER;
static load_t *g_loads;
static load_t **g_loads_end = &g_loads;
static _Thread_local const char *g_own_path;  // Loaded by this file, for itself.

// The clock that files are stamped with. It moves on with the kernel's tick.
static uint64_t file_clock_ns(void) {
    struct timespec now;
    clock_gettime(CLOCK_REALTIME_COARSE, &now);
    return (uint64_t)now.tv_sec * 1000000000u + (uint64_t)now.tv_nsec;
}

static uint64_t change_ns(const struct stat *file) {
    return (uint64_t)file->st_ctim.tv_sec * 1000000000u + (uint64_t)file->st_ctim.tv_nsec;
}

// Fails if the file is not there or changes meanwhile.
static char *read_text(const char *path, struct stat *state, size_t *len) {
    struct stat after;
    FILE *in = fopen(path, "r");
    char *text = NULL;
    if (in && fstat(fileno(in), state) == 0 && (text = malloc((size_t)state->st_size + 1))) {
        *len = fread(text, 1, (size_t)state->st_size, in);
        if (*len != (size_t)state->st_size || stat(path, &after) != 0 || !gdblood_is_same_state(state, &after)) {
            free(text);
            text = NULL;
        }
    }
    if (in) {
        fclose(in);
    }
    return text;
}

static uint8_t write_text(const char *path, const char *text, size_t len) {
    FILE *out = fopen(path, "w");
    if (!out) {
        return 0;
    }
    const uint8_t is_whole = fwrite(text, 1, len, out) == len;
    return fclose(out) == 0 && is_whole;
}

static uint8_t file_path(const char *path, char *out, size_t capacity) {
    return (size_t)snprintf(out, capacity, "%s%s", g_resources.root, path + strlen("res://")) < capacity;
}

static uint64_t loaded_id(const char *path) {
    push_text(path);
    void *held = gdblood_call_box(g_resources.loader, "get_cached_ref", 1);
    uint64_t id = 0;
    if (gdblood_sys_variant_get_type(held) == GDEXTENSION_VARIANT_TYPE_OBJECT && is_object(held)) {
        void *box = gdblood_call_box(held, "get_instance_id", 0);
        id = (uint64_t)gdblood_sys_variant_to_i64(box);
        gdblood_sys_variant_box_free(box);
    }
    gdblood_sys_variant_box_free(held);
    return id;
}

static uint8_t is_local_to_scene(const char *text) { return text && strstr(text, "resource_local_to_scene = true"); }

static used_t *find_file(const char *path, uint8_t adds) {
    uint32_t hash = 2166136261u;
    for (const char *c = path; *c; ++c) {
        hash = (hash ^ (uint8_t)*c) * 16777619u;
    }
    used_t **bucket = &g_resources.files[hash % GDBLOOD_FILE_BUCKETS];
    used_t *file = *bucket;
    while (file && strcmp(file->path, path) != 0) {
        file = file->next;
    }
    if (!file && adds) {
        file = calloc(1, sizeof(*file) + strlen(path) + 1);
        if (!file) {
            abort();
        }
        strcpy(file->path, path);
        file->next = *bucket;
        *bucket = file;
    }
    return file;
}

static void free_load(load_t *load) {
    free(load->text);
    free(load);
}

static uint8_t is_same_text(const char *a, size_t a_len, const char *b, size_t b_len) {
    return a && b && a_len == b_len && memcmp(a, b, a_len) == 0;
}

// Comes before Godot opens the file.
static void note_load(const char *path) {
    const size_t len = strlen(path);
    load_t *load = calloc(1, sizeof(*load) + len + 1);
    char file[4096];
    if (!load) {
        abort();
    }
    strcpy(load->path, path);
    const uint64_t now = file_clock_ns();
    if (file_path(path, file, sizeof(file))) {
        load->text = read_text(file, &load->state, &load->len);
    }
    if (load->text && change_ns(&load->state) >= now) {
        // Another change in the same tick would leave the same stamp.
        free(load->text);
        load->text = NULL;
    }
    pthread_mutex_lock(&g_loads_lock);
    *g_loads_end = load;
    g_loads_end = &load->next;
    pthread_mutex_unlock(&g_loads_lock);
}

static void queue_unsettled(used_t *file) {
    file->next_unsettled = NULL;
    *g_resources.unsettled_end = file;
    g_resources.unsettled_end = &file->next_unsettled;
}

static void take_loads(void) {
    pthread_mutex_lock(&g_loads_lock);
    load_t *load = g_loads;
    g_loads = NULL;
    g_loads_end = &g_loads;
    pthread_mutex_unlock(&g_loads_lock);
    while (load) {
        load_t *next = load->next;
        used_t *file = find_file(load->path, 1);
        file->is_local |= is_local_to_scene(load->text);
        if (file->last) {
            file->is_mixed |= !is_same_text(file->last->text, file->last->len, load->text, load->len);
            free_load(file->last);
        }
        file->last = load;
        if (!file->is_queued) {
            file->is_queued = 1;
            queue_unsettled(file);
        }
        load = next;
    }
}

// Finds out which resource the last load made. Returns 0 while there is none: it may still be loading, or gone.
static uint8_t settle(used_t *file) {
    const uint64_t id = loaded_id(file->path);
    load_t *load = file->last;
    if (!load || !id) {
        return !load;
    }
    char path[4096];
    struct stat now;
    const uint8_t is_known = load->text && !file->is_mixed && file_path(file->path, path, sizeof(path)) &&
        stat(path, &now) == 0 && gdblood_is_same_state(&load->state, &now) &&
        // A second load beside a resource that is there can have gone into that one or into another.
        (id != file->id || is_same_text(file->text, file->len, load->text, load->len));
    free(file->text);
    file->text = is_known ? load->text : NULL;
    file->len = load->len;
    file->id = id;
    if (is_known) {
        load->text = NULL;
    }
    free_load(load);
    file->last = NULL;
    file->is_mixed = 0;
    return 1;
}

// The next few in a round, since a game can drop thousands of resources that it has loaded.
static void settle_some(void) {
    const used_t *first_again = NULL;
    for (int i = 0; i < GDBLOOD_LOOKS_PER_FRAME; ++i) {
        used_t *file = g_resources.unsettled;
        if (!file || file == first_again) {
            return;
        }
        g_resources.unsettled = file->next_unsettled;
        if (!g_resources.unsettled) {
            g_resources.unsettled_end = &g_resources.unsettled;
        }
        file->is_queued = 0;
        if (!settle(file)) {
            file->is_queued = 1;
            queue_unsettled(file);
            first_again = first_again ? first_again : file;
        }
    }
}

// Godot reads this one before there is a loader to ask.
static uint8_t is_bus_layout(const char *path) {
    char named[4200];
    push_text("audio/buses/default_bus_layout");
    push_text("");
    gdblood_sys_value_push_object(gdblood_sys_get_singleton((const uint8_t *)"ProjectSettings", 15));
    void *settings = gdblood_value_take_box();
    void *found = gdblood_call_box(settings, "get_setting", 2);
    copy_text(found, named, sizeof(named));
    gdblood_sys_variant_box_free(found);
    gdblood_sys_variant_box_free(settings);
    return strcmp(named, path) == 0;
}

// 1 if the resource has its new values or cannot get them, 0 if the game never loaded it, -1 if Godot cannot read the
// file.
static int update_resource(update_t *update) {
    used_t *file = find_file(update->path, 0);
    const uint64_t id = loaded_id(update->path);
    if (!file) {
        if (id || is_bus_layout(update->path)) {
            refuse(update, NULL, "was loaded before the game could note what it said");
        }
        return update->problem[0] ? 1 : 0;
    }
    settle(file);
    char path[4096];
    char old_path[4200];
    struct stat state;
    struct stat after_load;
    size_t len = 0;
    char *text = file_path(update->path, path, sizeof(path)) ? read_text(path, &state, &len) : NULL;
    if (!text) {
        return -1;
    }
    file->is_local |= is_local_to_scene(text);
    if (file->is_local) {
        refuse(update, NULL, "is local to its scene, and each scene has a copy");
    } else if (!id) {
        refuse(update, NULL, "is one that the game has let go of, and there can be copies");
    } else if (!file->text || id != file->id) {
        refuse(update, NULL, "changed while the game loaded it");
    }
    if (update->problem[0]) {
        free(text);
        return 1;
    }
    g_own_path = update->path;
    void *after = load(g_resources.loader, update->path, GDBLOOD_LOAD_APART);
    const uint8_t is_read = is_object(after) && stat(path, &after_load) == 0 && gdblood_is_same_state(&state, &after_load);
    if (is_read) {
        gdblood_live_file("-old.tres", old_path, sizeof(old_path), &after_load);
        void *before = write_text(old_path, file->text, file->len) ? load(g_resources.loader, old_path, GDBLOOD_LOAD_APART) : NULL;
        void *live = load(g_resources.loader, update->path, GDBLOOD_LOAD_SHARED);
        if (before && is_object(before) && is_object(live)) {
            merge_object(update, NULL, before, after, live, 0);
        } else {
            refuse(update, NULL, "cannot be compared with what the game loaded");
        }
        gdblood_sys_variant_box_free(live);
        if (before) {
            gdblood_sys_variant_box_free(before);
        }
    }
    if (is_read && !update->problem[0]) {
        free(file->text);
        file->text = text;
        file->len = len;
    } else {
        free(text);
    }
    gdblood_sys_variant_box_free(after);
    g_own_path = NULL;
    return is_read ? 1 : -1;
}

static void update_resources(const char *list_path, const struct stat *changes) {
    FILE *list = fopen(list_path, "r");
    if (!list) {
        return;
    }
    char unread[4200] = {0};
    char problem[1024] = {0};
    char line[4200];
    int count = 0;
    while (!problem[0] && fgets(line, sizeof(line), list)) {
        line[strcspn(line, "\n")] = 0;
        update_t update = {line, problem, sizeof(problem)};
        const int result = line[0] ? update_resource(&update) : 0;
        if (result > 0) {
            count++;
        } else if (result < 0) {
            const size_t used = strlen(unread);
            snprintf(unread + used, sizeof(unread) - used, "%s%s", used ? ", " : "", line);
        }
    }
    fclose(list);
    char detail[32];
    snprintf(detail, sizeof(detail), "%d", count);
    if (problem[0]) {
        gdblood_answer(changes, "restart", problem);
    } else {
        gdblood_answer(changes, unread[0] ? "unread" : "live", unread[0] ? unread : detail);
    }
}

static uint8_t is_resource_file(const char *path) {
    const size_t len = strlen(path);
    return len > 11 && strncmp(path, "res://", 6) == 0 && strcmp(path + len - 5, ".tres") == 0;
}

static uint8_t read_path(const void *string_ptr, char *out, size_t capacity) {
    return gdblood_read_string(string_ptr, out, capacity) < (int64_t)capacity && is_resource_file(out);
}

// Godot asks this for `exists()` too.
static void recognize_path(GDExtensionClassInstancePtr instance, const GDExtensionConstTypePtr *args, GDExtensionTypePtr ret) {
    (void)instance;
    char path[4096];
    *(GDExtensionBool *)ret = read_path(args[0], path, sizeof(path));
}

// Leaves the answer empty, and then Godot asks the next loader, which reads the file.
static void load_nothing(GDExtensionClassInstancePtr instance, const GDExtensionConstTypePtr *args, GDExtensionTypePtr ret) {
    (void)instance;
    (void)ret;
    char path[4096];
    if (read_path(args[0], path, sizeof(path)) && !(g_own_path && strcmp(g_own_path, path) == 0)) {
        note_load(path);
    }
}

static const gdblood_own_method_t g_loader_methods[] = {
    {"_recognize_path", recognize_path},
    {"_load", load_nothing},
    {NULL, NULL},
};

void gdblood_resources_begin(void) {
    char path[4200];
    if (!gdblood_live_file("-resources", path, sizeof(path), &g_resources.changes)) {
        memset(&g_resources.changes, 0, sizeof(g_resources.changes));
    }
    g_resources.unsettled_end = &g_resources.unsettled;
    g_resources.is_on = 1;
}

void gdblood_resources_add_loader(void) {
    if (!g_resources.is_on || g_resources.hook) {
        return;
    }
    push_text("res://");
    gdblood_sys_value_push_object(gdblood_sys_get_singleton((const uint8_t *)"ProjectSettings", 15));
    void *settings = gdblood_value_take_box();
    void *root = gdblood_call_box(settings, "globalize_path", 1);
    copy_text(root, g_resources.root, sizeof(g_resources.root));
    gdblood_sys_variant_box_free(root);
    gdblood_sys_variant_box_free(settings);
    gdblood_sys_value_push_object(gdblood_sys_get_singleton((const uint8_t *)"ResourceLoader", 14));
    g_resources.loader = gdblood_value_take_box();
    g_resources.hook = gdblood_make_own_object(GDBLOOD_LOADER_CLASS, "ResourceFormatLoader", g_loader_methods);
    gdblood_value_push_copy(g_resources.hook);
    gdblood_sys_value_push_bool(1);
    gdblood_sys_variant_box_free(gdblood_call_box(g_resources.loader, "add_resource_format_loader", 2));
}

void gdblood_resources_remove_loader(void) {
    if (!g_resources.hook) {
        return;
    }
    gdblood_value_push_copy(g_resources.hook);
    gdblood_sys_variant_box_free(gdblood_call_box(g_resources.loader, "remove_resource_format_loader", 1));
    gdblood_sys_variant_box_free(g_resources.hook);
    gdblood_sys_variant_box_free(g_resources.loader);
    g_resources.hook = NULL;
    g_resources.is_on = 0;
    gdblood_sys_unregister_class((const uint8_t *)GDBLOOD_LOADER_CLASS, strlen(GDBLOOD_LOADER_CLASS));
}

void gdblood_look_at_resources(void) {
    // A method that runs frames of its own may be in the middle of using them.
    if (!g_resources.hook || gdblood_is_in_callback()) {
        return;
    }
    take_loads();
    settle_some();
    char path[4200];
    struct stat changes;
    if (gdblood_live_file("-resources", path, sizeof(path), &changes) && !gdblood_is_same_state(&changes, &g_resources.changes)) {
        g_resources.changes = changes;
        update_resources(path, &changes);
    }
}

#else

void gdblood_resources_add_loader(void) {}
void gdblood_resources_remove_loader(void) {}
void gdblood_look_at_resources(void) {}

#endif
