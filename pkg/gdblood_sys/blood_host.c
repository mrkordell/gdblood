// Portable C11 GDExtension script host for `.blood` files.
// Registers Blood as a Godot ScriptLanguageExtension (`BloodLanguage`, `BloodScript`, `BloodLoader`, `BloodSaver`).
// Parses class/property/signal/method metadata directly from each `.blood` source file (no external manifest).
// Game behaviour comes from the game's Blood library via `Engine` metadata (`GDBLOOD_SCRIPT_META`).

#if !defined(_WIN32) && !defined(_POSIX_C_SOURCE)
#define _POSIX_C_SOURCE 200809L
#endif

#include <stdarg.h>
#include <stdatomic.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#ifdef _WIN32
#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#include <windows.h>
#define BLOOD_HOST_EXPORT __declspec(dllexport)
typedef CRITICAL_SECTION host_mutex_t;
static void host_mutex_init(host_mutex_t *m) { InitializeCriticalSection(m); }
static void host_mutex_destroy(host_mutex_t *m) { DeleteCriticalSection(m); }
static void host_mutex_lock(host_mutex_t *m) { EnterCriticalSection(m); }
static void host_mutex_unlock(host_mutex_t *m) { LeaveCriticalSection(m); }
#else
#include <pthread.h>
#define BLOOD_HOST_EXPORT __attribute__((visibility("default")))
typedef pthread_mutex_t host_mutex_t;
static void host_mutex_init(host_mutex_t *m) {
    pthread_mutexattr_t attr;
    pthread_mutexattr_init(&attr);
    pthread_mutexattr_settype(&attr, PTHREAD_MUTEX_RECURSIVE);
    pthread_mutex_init(m, &attr);
    pthread_mutexattr_destroy(&attr);
}
static void host_mutex_destroy(host_mutex_t *m) { pthread_mutex_destroy(m); }
static void host_mutex_lock(host_mutex_t *m) { pthread_mutex_lock(m); }
static void host_mutex_unlock(host_mutex_t *m) { pthread_mutex_unlock(m); }
#endif

#include "blood_script_parse.h"
#include "gdextension_interface.h"
#include "script_behaviour.h"

typedef struct { uint64_t w[3]; } V;   // Variant (24 bytes)
typedef struct { uint64_t w; } P;      // String, StringName, Array, Dictionary, NodePath (8 bytes)
typedef const GDExtensionConstTypePtr *Args;

static GDExtensionClassLibraryPtr library;

#define API(type, name) static type name;
API(GDExtensionInterfaceVariantCall, variant_call)
API(GDExtensionInterfaceVariantNewCopy, variant_new_copy)
API(GDExtensionInterfaceVariantNewNil, variant_new_nil)
API(GDExtensionInterfaceVariantDestroy, variant_destroy)
API(GDExtensionInterfaceVariantGetType, variant_get_type)
API(GDExtensionInterfaceVariantSetKeyed, variant_set_keyed)
API(GDExtensionInterfaceVariantGetKeyed, variant_get_keyed)
API(GDExtensionInterfaceVariantGetIndexed, variant_get_indexed)
API(GDExtensionInterfaceVariantConstruct, variant_construct)
API(GDExtensionInterfaceStringNewWithUtf8Chars, string_new_with_utf8_chars)
API(GDExtensionInterfaceStringToUtf8Chars, string_to_utf8_chars)
API(GDExtensionInterfaceStringNameNewWithUtf8Chars, string_name_new_with_utf8_chars)
API(GDExtensionInterfaceGlobalGetSingleton, global_get_singleton)
API(GDExtensionInterfaceClassdbConstructObject3, classdb_construct_object3)
API(GDExtensionInterfaceObjectSetInstance, object_set_instance)
API(GDExtensionInterfaceObjectDestroy, object_destroy)
API(GDExtensionInterfaceRefGetObject, ref_get_object)
API(GDExtensionInterfaceRefSetObject, ref_set_object)
API(GDExtensionInterfaceScriptInstanceCreate3, script_instance_create3)
API(GDExtensionInterfacePlaceHolderScriptInstanceCreate, placeholder_script_instance_create)
API(GDExtensionInterfacePlaceHolderScriptInstanceUpdate, placeholder_script_instance_update)
API(GDExtensionInterfaceClassdbRegisterExtensionClass6, classdb_register_extension_class6)
API(GDExtensionInterfaceClassdbUnregisterExtensionClass, classdb_unregister_extension_class)
API(GDExtensionInterfacePrintErrorWithMessage, print_error_with_message)

static GDExtensionVariantFromTypeConstructorFunc from_type[GDEXTENSION_VARIANT_TYPE_VARIANT_MAX];
static GDExtensionTypeFromVariantConstructorFunc to_type[GDEXTENSION_VARIANT_TYPE_VARIANT_MAX];
static GDExtensionPtrDestructor destroy_type[GDEXTENSION_VARIANT_TYPE_VARIANT_MAX];

#define T(name) GDEXTENSION_VARIANT_TYPE_##name

// ---- Portable string helpers -----------------------------------------------

static char *host_strndup(const char *s, size_t n) {
    char *r = (char *)malloc(n + 1);
    if (!r) return NULL;
    if (n) memcpy(r, s, n);
    r[n] = '\0';
    return r;
}

static char *host_strdup(const char *s) {
    return host_strndup(s ? s : "", s ? strlen(s) : 0);
}

// ---- Variant & Godot API helpers -------------------------------------------

static void drop(V *v) { variant_destroy(v); variant_new_nil(v); }
static V copy(const V *v) { V r; variant_new_copy(&r, v); return r; }
static V nil(void) { V r; variant_new_nil(&r); return r; }
static V from(int type, const void *value) { V r; from_type[type](&r, (void *)(uintptr_t)value); return r; }

static V text(const char *utf8) {
    P s = {0};
    string_new_with_utf8_chars(&s, utf8 ? utf8 : "");
    V r = from(T(STRING), &s);
    destroy_type[T(STRING)](&s);
    return r;
}

static V sname(const char *utf8) {
    P sn = {0};
    string_name_new_with_utf8_chars(&sn, utf8 ? utf8 : "");
    V r = from(T(STRING_NAME), &sn);
    destroy_type[T(STRING_NAME)](&sn);
    return r;
}

static V number(int64_t n) { return from(T(INT), &n); }
static V real(double d) { return from(T(FLOAT), &d); }
static V yes_no(int b) { GDExtensionBool g = b != 0; return from(T(BOOL), &g); }
static V object_value(void *object) { return from(T(OBJECT), &object); }

static V make(int type) {
    V r = nil();
    GDExtensionCallError e = {0};
    variant_construct((GDExtensionVariantType)type, &r, NULL, 0, &e);
    return r;
}

static V call(V *self, const char *method, int count, V *args) {  // Frees `args`.
    V r = nil();
    P name = {0};
    string_name_new_with_utf8_chars(&name, method);
    const void *pointers[8];
    for (int i = 0; i < count && i < 8; ++i) pointers[i] = &args[i];
    GDExtensionCallError error = {0};
    variant_call(self, &name, pointers, count, &r, &error);
    for (int i = 0; i < count; ++i) drop(&args[i]);
    destroy_type[T(STRING_NAME)](&name);
    return r;
}

#define CALL0(self, method) call(self, method, 0, NULL)
#define CALL(self, method, ...) call(self, method, (int)(sizeof((V[]){__VA_ARGS__}) / sizeof(V)), (V[]){__VA_ARGS__})

static void set(V *dictionary, const char *key, V value) {
    V k = text(key);
    GDExtensionBool valid = 0;
    variant_set_keyed(dictionary, &k, &value, &valid);
    drop(&k);
    drop(&value);
}

static int dict_has(const V *dictionary, const char *key) {
    if (variant_get_type(dictionary) != T(DICTIONARY)) return 0;
    V k = text(key);
    V self = copy(dictionary);
    V has = CALL(&self, "has", k);
    GDExtensionBool there = 0;
    to_type[T(BOOL)](&there, &has);
    drop(&self);
    drop(&has);
    return there != 0;
}

static V get(const V *dictionary, const char *key) {
    if (!dict_has(dictionary, key)) return nil();
    V k = text(key), r = nil();
    GDExtensionBool valid = 0;
    variant_get_keyed(dictionary, &k, &r, &valid);
    drop(&k);
    return r;
}

static void push(V *array, V value) { V r = CALL(array, "append", value); drop(&r); }

static int64_t to_int(const V *v) {
    int64_t n = 0;
    int type = (int)variant_get_type(v);
    if (type == T(INT)) to_type[T(INT)](&n, (void *)(uintptr_t)v);
    else if (type == T(BOOL)) { GDExtensionBool b = 0; to_type[T(BOOL)](&b, (void *)(uintptr_t)v); n = b; }
    return n;
}

static int64_t size(const V *array) {
    if (variant_get_type(array) != T(ARRAY)) return 0;
    V self = copy(array), n = CALL0(&self, "size");
    int64_t r = to_int(&n);
    drop(&self);
    drop(&n);
    return r;
}

static V at(const V *array, int64_t i) {
    V r = nil();
    GDExtensionBool valid = 0, outside = 0;
    variant_get_indexed(array, i, &r, &valid, &outside);
    return r;
}

static char *c_string(const void *string) {
    GDExtensionInt n = string_to_utf8_chars(string, NULL, 0);
    if (n < 0) n = 0;
    char *r = (char *)malloc((size_t)n + 1);
    if (!r) return NULL;
    if (n > 0) string_to_utf8_chars(string, r, n);
    r[n] = '\0';
    return r;
}

static char *c_text(const V *v) {  // "" for whatever is no text.
    int type = (int)variant_get_type(v);
    if (type != T(STRING) && type != T(STRING_NAME)) return host_strdup("");
    P s = {0};
    if (type == T(STRING)) {
        to_type[T(STRING)](&s, (void *)(uintptr_t)v);
    } else {
        V as = nil();
        GDExtensionCallError e = {0};
        const void *arg[1] = {v};
        variant_construct(T(STRING), &as, arg, 1, &e);
        to_type[T(STRING)](&s, &as);
        drop(&as);
    }
    char *r = c_string(&s);
    destroy_type[T(STRING)](&s);
    return r;
}

static char *c_name(const void *string_name) {
    V v = from(T(STRING_NAME), string_name);
    char *r = c_text(&v);
    drop(&v);
    return r;
}

static char *take_text(V v) { char *r = c_text(&v); drop(&v); return r; }

static void give(void *slot, int type, V value) {
    if ((int)variant_get_type(&value) != type) {
        V as = nil();
        GDExtensionCallError e = {0};
        const void *arg[1] = {&value};
        variant_construct((GDExtensionVariantType)type, &as, arg, 1, &e);
        drop(&value);
        value = as;
    }
    if (destroy_type[type]) destroy_type[type](slot);
    to_type[type](slot, &value);
    drop(&value);
}

static V singleton(const char *name) {
    P n = {0};
    string_name_new_with_utf8_chars(&n, name);
    void *obj = global_get_singleton(&n);
    destroy_type[T(STRING_NAME)](&n);
    return obj ? object_value(obj) : nil();
}

static void *construct(const char *cls) {
    P n = {0};
    string_name_new_with_utf8_chars(&n, cls);
    void *r = classdb_construct_object3(&n);
    destroy_type[T(STRING_NAME)](&n);
    return r;
}

static void complain(const char *file, int line, const char *format, ...) {
    char message[2048];
    va_list args;
    va_start(args, format);
    vsnprintf(message, sizeof(message), format, args);
    va_end(args);
    print_error_with_message(message, message, "Blood", file ? file : "", line, 0);
}

// ---- Hash-free FileAccess / DirAccess / ClassDB helpers --------------------

static int classdb_exists(const char *cls) {
    if (!cls || !*cls) return 0;
    V db = singleton("ClassDB");
    V res = CALL(&db, "class_exists", sname(cls));
    int ok = to_int(&res) != 0;
    drop(&res);
    drop(&db);
    return ok;
}

static int classdb_is_subclass(const char *cls, const char *base) {
    if (!cls || !*cls || !base || !*base) return 0;
    if (strcmp(cls, base) == 0) return 1;
    V db = singleton("ClassDB");
    V res = CALL(&db, "is_parent_class", sname(cls), sname(base));
    int ok = to_int(&res) != 0;
    drop(&res);
    drop(&db);
    return ok;
}

// Reads a `res://`, `user://`, or filesystem file via `ClassDB.class_call_static(&"FileAccess", &"get_file_as_string", path)`.
// Works across Godot 4.7/4.8/4.9+, inside exported `.pck` archives, and with non-ASCII Windows paths, with ZERO bind hashes.
static char *read_godot_file(const char *path, int *out_ok) {
    if (out_ok) *out_ok = 0;
    if (!path || !*path) return host_strdup("");
    V db = singleton("ClassDB");
    V exists = CALL(&db, "class_call_static", sname("FileAccess"), sname("file_exists"), text(path));
    int is_there = to_int(&exists) != 0;
    drop(&exists);
    if (!is_there) {
        drop(&db);
        return host_strdup("");
    }
    V content = CALL(&db, "class_call_static", sname("FileAccess"), sname("get_file_as_string"), text(path));
    drop(&db);
    if (out_ok) *out_ok = (variant_get_type(&content) == T(STRING));
    return take_text(content);
}

static _Atomic uint64_t g_save_seq = 0;

// Atomically writes UTF-8 text via Godot's `FileAccess` (temp file) + `DirAccess.rename_absolute`.
// Safe under concurrent editors and non-ASCII Windows paths. Returns 1 on success, 0 on failure.
static int write_godot_file_atomic(const char *path, const char *content) {
    if (!path || !*path) return 0;
    V settings = singleton("ProjectSettings");
    char *target = take_text(CALL(&settings, "globalize_path", text(path)));
    drop(&settings);
    if (!target || !*target) { free(target); return 0; }

    V os = singleton("OS");
    V pid_v = CALL0(&os, "get_process_id");
    int64_t pid = to_int(&pid_v);
    drop(&pid_v);
    drop(&os);

    uint64_t seq = atomic_fetch_add(&g_save_seq, 1) + 1;
    size_t tlen = strlen(target);
    char *tmp_path = (char *)malloc(tlen + 64);
    if (!tmp_path) { free(target); return 0; }
    snprintf(tmp_path, tlen + 64, "%s.gdblood_tmp.%lld.%llu", target, (long long)pid, (unsigned long long)seq);

    V db = singleton("ClassDB");
    // FileAccess.WRITE == 2.
    V file = CALL(&db, "class_call_static", sname("FileAccess"), sname("open"), text(tmp_path), number(2));
    int ok = 0;
    if (variant_get_type(&file) == T(OBJECT)) {
        V wrote = CALL(&file, "store_string", text(content ? content : ""));
        int stored = (variant_get_type(&wrote) == T(NIL)) || (to_int(&wrote) != 0);
        drop(&wrote);
        V err = CALL0(&file, "get_error");
        int err_code = (int)to_int(&err);
        drop(&err);
        V closed = CALL0(&file, "close");
        drop(&closed);
        drop(&file);
        if (stored && err_code == 0) {
            V renamed = CALL(&db, "class_call_static", sname("DirAccess"), sname("rename_absolute"), text(tmp_path), text(target));
            ok = (to_int(&renamed) == 0);
            drop(&renamed);
        }
    } else {
        drop(&file);
    }
    if (!ok) {
        V rm = CALL(&db, "class_call_static", sname("DirAccess"), sname("remove_absolute"), text(tmp_path));
        drop(&rm);
    }
    drop(&db);
    free(tmp_path);
    free(target);
    return ok;
}

// ---- Variant construction from parsed defaults -----------------------------

static V make_default_variant(const bsp_property_t *p) {
    const bsp_default_t *d = &p->def;
    switch (d->kind) {
        case BSP_DEF_NIL: return nil();
        case BSP_DEF_BOOL: return yes_no(d->i[0] != 0);
        case BSP_DEF_INT: return number(d->i[0]);
        case BSP_DEF_FLOAT: return real(d->f[0]);
        case BSP_DEF_STRING: return text(d->s ? d->s : "");
        case BSP_DEF_STRING_NAME: return sname(d->s ? d->s : "");
        case BSP_DEF_NODE_PATH: {
            V s = text(d->s ? d->s : ""), r = nil();
            GDExtensionCallError e = {0};
            const void *arg[1] = {&s};
            variant_construct(T(NODE_PATH), &r, arg, 1, &e);
            drop(&s);
            return r;
        }
        case BSP_DEF_COLOR: {
            V a[4] = { real(d->f[0]), real(d->f[1]), real(d->f[2]), real(d->f[3]) }, r = nil();
            const void *ptr[4] = { &a[0], &a[1], &a[2], &a[3] };
            GDExtensionCallError e = {0};
            variant_construct(T(COLOR), &r, ptr, 4, &e);
            for (int k = 0; k < 4; ++k) drop(&a[k]);
            return r;
        }
        case BSP_DEF_VEC2: {
            V a[2] = { real(d->f[0]), real(d->f[1]) }, r = nil();
            const void *ptr[2] = { &a[0], &a[1] };
            GDExtensionCallError e = {0};
            variant_construct(T(VECTOR2), &r, ptr, 2, &e);
            drop(&a[0]); drop(&a[1]);
            return r;
        }
        case BSP_DEF_VEC2I: {
            V a[2] = { number(d->i[0]), number(d->i[1]) }, r = nil();
            const void *ptr[2] = { &a[0], &a[1] };
            GDExtensionCallError e = {0};
            variant_construct(T(VECTOR2I), &r, ptr, 2, &e);
            drop(&a[0]); drop(&a[1]);
            return r;
        }
        case BSP_DEF_VEC3: {
            V a[3] = { real(d->f[0]), real(d->f[1]), real(d->f[2]) }, r = nil();
            const void *ptr[3] = { &a[0], &a[1], &a[2] };
            GDExtensionCallError e = {0};
            variant_construct(T(VECTOR3), &r, ptr, 3, &e);
            for (int k = 0; k < 3; ++k) drop(&a[k]);
            return r;
        }
        case BSP_DEF_VEC3I: {
            V a[3] = { number(d->i[0]), number(d->i[1]), number(d->i[2]) }, r = nil();
            const void *ptr[3] = { &a[0], &a[1], &a[2] };
            GDExtensionCallError e = {0};
            variant_construct(T(VECTOR3I), &r, ptr, 3, &e);
            for (int k = 0; k < 3; ++k) drop(&a[k]);
            return r;
        }
        case BSP_DEF_VEC4:
        case BSP_DEF_RECT2: {
            V a[4] = { real(d->f[0]), real(d->f[1]), real(d->f[2]), real(d->f[3]) }, r = nil();
            const void *ptr[4] = { &a[0], &a[1], &a[2], &a[3] };
            GDExtensionCallError e = {0};
            variant_construct(d->kind == BSP_DEF_VEC4 ? T(VECTOR4) : T(RECT2), &r, ptr, 4, &e);
            for (int k = 0; k < 4; ++k) drop(&a[k]);
            return r;
        }
        case BSP_DEF_VEC4I:
        case BSP_DEF_RECT2I: {
            V a[4] = { number(d->i[0]), number(d->i[1]), number(d->i[2]), number(d->i[3]) }, r = nil();
            const void *ptr[4] = { &a[0], &a[1], &a[2], &a[3] };
            GDExtensionCallError e = {0};
            variant_construct(d->kind == BSP_DEF_VEC4I ? T(VECTOR4I) : T(RECT2I), &r, ptr, 4, &e);
            for (int k = 0; k < 4; ++k) drop(&a[k]);
            return r;
        }
        case BSP_DEF_EMPTY_ARRAY:
            return make(p->variant_type >= 0 ? p->variant_type : T(ARRAY));
        case BSP_DEF_EMPTY_DICT:
            return make(T(DICTIONARY));
        default:
            return nil();
    }
}

// ---- Scripts ---------------------------------------------------------------

typedef struct {
    P name;
    int64_t method;
    int64_t setter;
    int64_t getter;
    int is_signal;
} member_t;

typedef struct script {
    struct script *next;
    void *object;
    char *path;          // Fallback path before Resource.set_path(); prefer script_current_path().
    char *source;
    char *class_name;
    char *base;
    int is_global;
    V properties;        // Array of property info dictionaries, with category in front.
    V defaults;          // Dictionary: property name -> default Variant (including NIL for Option/null!).
    V methods;           // Array of method info dictionaries.
    V signals;           // Array of signal info dictionaries.
    int is_known;        // At least one valid class definition was parsed from this script.
    int is_fallback;     // Never parsed a valid class: enable Godot placeholder fallback.
    void **placeholders;
    int placeholder_count;
    // Runtime binding to the game library, guarded by `members_lock`.
    host_mutex_t members_lock;
    uint64_t member_generation;
    int64_t class_id;
    char **signal_names;
    size_t signal_name_count;
    member_t *members;   // Open-addressed hash table keyed by Godot StringName pointer word.
    uint32_t member_slots;
    uint32_t member_count;
} script_t;

typedef struct {
    script_t *script;
    void *owner;
    void *behaviour;
    const gdblood_script_behaviour_t *behaviour_table;
    uint64_t generation;
    V reference;         // Strong Ref<BloodScript> reference keeping script alive while instance exists.
} instance_t;

static host_mutex_t scripts_lock;
static script_t *scripts;
static void *language;
static int is_editor;
static _Atomic(const gdblood_script_behaviour_t *) game;
static _Atomic uint64_t game_generation;

static int has_named(const V *list, const void *string_name);

// Returns the live `res://` path from Godot's `Resource.get_path()`, falling back to `s->path`.
// Ensures renaming/moving a `.blood` file in the editor never leaves a stale path.
static char *script_current_path(script_t *s) {
    if (s && s->object) {
        V obj = object_value(s->object);
        char *live = take_text(CALL0(&obj, "get_path"));
        drop(&obj);
        if (live && *live) return live;
        free(live);
    }
    return host_strdup(s && s->path ? s->path : "");
}

static void clear_script_members_locked(script_t *s) {
    for (uint32_t i = 0; i < s->member_slots; ++i) {
        if (s->members[i].name.w) destroy_type[T(STRING_NAME)](&s->members[i].name);
    }
    free(s->members);
    s->members = NULL;
    s->member_slots = 0;
    s->member_count = 0;
    s->class_id = 0;
}

// Synchronously invoked by `gdblood_withdraw_scripts()` before the game library finishes
// deinitializing, preventing any live `instance_t` from dereferencing an unloaded table.
static void on_game_unload(uint64_t departing_gen) {
    host_mutex_lock(&scripts_lock);
    if (atomic_load(&game_generation) == departing_gen || departing_gen == 0) {
        atomic_store_explicit(&game, NULL, memory_order_release);
        atomic_store_explicit(&game_generation, 0, memory_order_release);
        for (script_t *s = scripts; s; s = s->next) {
            host_mutex_lock(&s->members_lock);
            clear_script_members_locked(s);
            s->member_generation = 0;
            host_mutex_unlock(&s->members_lock);
        }
    }
    host_mutex_unlock(&scripts_lock);
}

static const gdblood_script_behaviour_t *instance_live_table(const instance_t *me) {
    if (!me || !me->behaviour_table) return NULL;
    const gdblood_script_behaviour_t *cur = atomic_load_explicit(&game, memory_order_acquire);
    if (!cur || cur != me->behaviour_table) return NULL;
    if (atomic_load_explicit(&game_generation, memory_order_acquire) != me->generation) return NULL;
    return cur;
}

static void sync_game(void) {
    V engine = singleton("Engine");
    V found = CALL(&engine, "get_meta", text(GDBLOOD_SCRIPT_META), number(0));
    const gdblood_script_behaviour_t *table = (const gdblood_script_behaviour_t *)(intptr_t)to_int(&found);
    drop(&engine);
    drop(&found);
    if (table && table->version != GDBLOOD_SCRIPT_VERSION) table = NULL;
    uint64_t gen = table ? table->generation : 0;
    if (table == atomic_load(&game) && gen == atomic_load(&game_generation)) return;
    host_mutex_lock(&scripts_lock);
    if (table != atomic_load(&game) || gen != atomic_load(&game_generation)) {
        atomic_store(&game, table);
        atomic_store(&game_generation, gen);
        for (script_t *s = scripts; s; s = s->next) {
            host_mutex_lock(&s->members_lock);
            clear_script_members_locked(s);
            s->member_generation = gen;
            host_mutex_unlock(&s->members_lock);
        }
    }
    host_mutex_unlock(&scripts_lock);
}

static int find_class(script_t *s) {
    sync_game();
    const gdblood_script_behaviour_t *table = atomic_load(&game);
    if (!table) return 0;
    host_mutex_lock(&s->members_lock);
    int64_t cid = s->class_id;
    if (!cid && s->class_name && *s->class_name) {
        cid = table->find_class(s->class_name);
        s->class_id = cid;
    }
    host_mutex_unlock(&s->members_lock);
    return cid != 0;
}

static V make_arg_dict(const bsp_arg_t *a) {
    V d = make(T(DICTIONARY));
    set(&d, "name", text(a->name ? a->name : ""));
    set(&d, "type", number(a->variant_type));
    return d;
}

// Rebuilds script metadata directly from `s->source`. Must be called with `scripts_lock` held.
static void refresh(script_t *s) {
    bsp_script_t parsed;
    bsp_parse_source(s->source, &parsed);

    if (!parsed.ok) {
        // Preserve last known good metadata if the author is mid-edit with a syntax error.
        // Only enable fallback if no valid class was ever parsed for this script.
        s->is_fallback = !s->is_known;
        bsp_script_free(&parsed);
        return;
    }

    int class_changed = !s->class_name || strcmp(s->class_name, parsed.class_name) != 0;
    s->is_known = 1;
    s->is_fallback = 0;
    s->is_global = parsed.is_global;
    free(s->class_name);
    free(s->base);
    s->class_name = host_strdup(parsed.class_name);
    s->base = host_strdup(parsed.base_type);

    drop(&s->properties);
    drop(&s->defaults);
    drop(&s->methods);
    drop(&s->signals);
    s->properties = make(T(ARRAY));
    s->defaults = make(T(DICTIONARY));
    s->methods = make(T(ARRAY));
    s->signals = make(T(ARRAY));

    char *cur_path = script_current_path(s);
    V category = make(T(DICTIONARY));
    set(&category, "name", text(s->class_name));
    set(&category, "type", number(0));
    set(&category, "usage", number(128));  // PROPERTY_USAGE_CATEGORY
    set(&category, "hint_string", text(cur_path));
    push(&s->properties, category);
    free(cur_path);

    char *last_group = NULL;
    char *last_subgroup = NULL;
    for (size_t i = 0; i < parsed.property_count; ++i) {
        const bsp_property_t *p = &parsed.properties[i];
        if (p->group && *p->group && (!last_group || strcmp(last_group, p->group) != 0)) {
            V grp = make(T(DICTIONARY));
            set(&grp, "name", text(p->group));
            set(&grp, "type", number(0));
            set(&grp, "usage", number(64));  // PROPERTY_USAGE_GROUP
            push(&s->properties, grp);
            free(last_group);
            last_group = host_strdup(p->group);
            free(last_subgroup);
            last_subgroup = NULL;
        }
        if (p->subgroup && *p->subgroup && (!last_subgroup || strcmp(last_subgroup, p->subgroup) != 0)) {
            V sub = make(T(DICTIONARY));
            set(&sub, "name", text(p->subgroup));
            set(&sub, "type", number(0));
            set(&sub, "usage", number(256));  // PROPERTY_USAGE_SUBGROUP
            push(&s->properties, sub);
            free(last_subgroup);
            last_subgroup = host_strdup(p->subgroup);
        }

        int32_t vt = p->variant_type;
        uint32_t hint = p->hint;
        char *hint_str = host_strdup(p->hint_string ? p->hint_string : "");
        char *cls_name = host_strdup(p->class_name ? p->class_name : "");

        // Resolve engine Object / Node / Resource types via ClassDB.
        if (vt < 0 && cls_name && *cls_name) {
            if (classdb_exists(cls_name)) {
                vt = T(OBJECT);
                if (hint == 0) {
                    if (classdb_is_subclass(cls_name, "Node")) {
                        hint = 34;  // PROPERTY_HINT_NODE_TYPE
                        free(hint_str);
                        hint_str = host_strdup(cls_name);
                    } else if (classdb_is_subclass(cls_name, "Resource")) {
                        hint = 17;  // PROPERTY_HINT_RESOURCE_TYPE
                        free(hint_str);
                        hint_str = host_strdup(cls_name);
                    }
                }
            } else {
                // Unknown named type (e.g. engine enum or cross-file GodotType enum): fall back to INT if options/enum, else NIL.
                vt = hint == 2 || hint == 6 ? T(INT) : T(OBJECT);
            }
        }

        V shown = make(T(DICTIONARY));
        set(&shown, "name", text(p->name));
        set(&shown, "type", number(vt >= 0 ? vt : T(NIL)));
        set(&shown, "class_name", text(vt == T(OBJECT) ? cls_name : ""));
        set(&shown, "hint", number((int64_t)hint));
        set(&shown, "hint_string", text(hint_str));
        set(&shown, "usage", number((int64_t)p->usage));
        push(&s->properties, shown);

        if (p->has_default) {
            set(&s->defaults, p->name, make_default_variant(p));
        }

        free(hint_str);
        free(cls_name);
    }
    free(last_group);
    free(last_subgroup);

    for (size_t i = 0; i < parsed.method_count; ++i) {
        const bsp_method_t *m = &parsed.methods[i];
        V md = make(T(DICTIONARY));
        set(&md, "name", text(m->name));
        set(&md, "line", number(m->line));
        V args = make(T(ARRAY));
        for (size_t j = 0; j < m->arg_count; ++j) push(&args, make_arg_dict(&m->args[j]));
        set(&md, "args", args);
        V ret = make(T(DICTIONARY));
        set(&ret, "name", text(""));
        set(&ret, "type", number(m->return_type));
        set(&md, "return", ret);
        push(&s->methods, md);
    }

    char **new_sigs = parsed.signal_count ? (char **)calloc(parsed.signal_count, sizeof(char *)) : NULL;
    size_t new_sig_count = 0;
    for (size_t i = 0; i < parsed.signal_count; ++i) {
        const bsp_signal_t *sig = &parsed.signals[i];
        V sd = make(T(DICTIONARY));
        set(&sd, "name", text(sig->name));
        set(&sd, "line", number(sig->line));
        V args = make(T(ARRAY));
        for (size_t j = 0; j < sig->arg_count; ++j) push(&args, make_arg_dict(&sig->args[j]));
        set(&sd, "args", args);
        push(&s->signals, sd);
        if (new_sigs) new_sigs[new_sig_count++] = host_strdup(sig->name);
    }

    bsp_script_free(&parsed);

    host_mutex_lock(&s->members_lock);
    for (size_t i = 0; i < s->signal_name_count; ++i) free(s->signal_names[i]);
    free(s->signal_names);
    s->signal_names = new_sigs;
    s->signal_name_count = new_sig_count;
    if (class_changed) clear_script_members_locked(s);
    host_mutex_unlock(&s->members_lock);

    if (s->placeholder_count > 0) {
        P list = {0}, values = {0};
        to_type[T(ARRAY)](&list, &s->properties);
        to_type[T(DICTIONARY)](&values, &s->defaults);
        for (int i = 0; i < s->placeholder_count; ++i) {
            placeholder_script_instance_update(s->placeholders[i], &list, &values);
        }
        destroy_type[T(ARRAY)](&list);
        destroy_type[T(DICTIONARY)](&values);
    }
}

// ---- Thread-safe member cache (no UAF, returns by value) -------------------

static member_t find_member(script_t *s, const void *name, const gdblood_script_behaviour_t *table) {
    member_t result = {0};
    const uint64_t key = ((const P *)name)->w;
    if (!key || !table) return result;

    host_mutex_lock(&s->members_lock);
    if (table->generation < s->member_generation) {
        // Departing older generation raced with live reload: answer directly without poisoning new cache.
        int64_t cid = s->class_name && *s->class_name ? table->find_class(s->class_name) : 0;
        char *c = c_name(name);
        if (cid) {
            result.method = table->find_member(cid, c, GDBLOOD_SCRIPT_METHOD);
            result.setter = table->find_member(cid, c, GDBLOOD_SCRIPT_SETTER);
            result.getter = table->find_member(cid, c, GDBLOOD_SCRIPT_GETTER);
        }
        for (size_t k = 0; k < s->signal_name_count; ++k) {
            if (strcmp(s->signal_names[k], c) == 0) { result.is_signal = 1; break; }
        }
        free(c);
        host_mutex_unlock(&s->members_lock);
        return result;
    }
    if (table->generation > s->member_generation) {
        clear_script_members_locked(s);
        s->member_generation = table->generation;
    }
    if (s->member_slots) {
        for (uint32_t i = (uint32_t)(key >> 4) & (s->member_slots - 1);; i = (i + 1) & (s->member_slots - 1)) {
            if (s->members[i].name.w == key) {
                result.method = s->members[i].method;
                result.setter = s->members[i].setter;
                result.getter = s->members[i].getter;
                result.is_signal = s->members[i].is_signal;
                host_mutex_unlock(&s->members_lock);
                return result;
            }
            if (!s->members[i].name.w) break;
        }
    }

    if ((s->member_count + 1) * 2 > s->member_slots) {
        const uint32_t slots = s->member_slots ? s->member_slots * 2 : 64;
        member_t *grown = (member_t *)calloc(slots, sizeof(*grown));
        if (!grown) {
            host_mutex_unlock(&s->members_lock);
            return result;
        }
        for (uint32_t i = 0; i < s->member_slots; ++i) {
            if (!s->members[i].name.w) continue;
            uint32_t to = (uint32_t)(s->members[i].name.w >> 4) & (slots - 1);
            while (grown[to].name.w) to = (to + 1) & (slots - 1);
            grown[to] = s->members[i];
        }
        free(s->members);
        s->members = grown;
        s->member_slots = slots;
    }

    int64_t cid = s->class_id;
    if (!cid && s->class_name && *s->class_name) {
        cid = table->find_class(s->class_name);
        s->class_id = cid;
    }

    uint32_t i = (uint32_t)(key >> 4) & (s->member_slots - 1);
    while (s->members[i].name.w) i = (i + 1) & (s->member_slots - 1);
    member_t *m = &s->members[i];
    V kept = from(T(STRING_NAME), name);  // Keep StringName alive as long as cache holds it.
    to_type[T(STRING_NAME)](&m->name, &kept);
    drop(&kept);

    char *c = c_name(name);
    if (cid) {
        m->method = table->find_member(cid, c, GDBLOOD_SCRIPT_METHOD);
        m->setter = table->find_member(cid, c, GDBLOOD_SCRIPT_SETTER);
        m->getter = table->find_member(cid, c, GDBLOOD_SCRIPT_GETTER);
    }
    int is_sig = 0;
    for (size_t k = 0; k < s->signal_name_count; ++k) {
        if (strcmp(s->signal_names[k], c) == 0) { is_sig = 1; break; }
    }
    m->is_signal = is_sig;
    free(c);
    s->member_count++;

    result.method = m->method;
    result.setter = m->setter;
    result.getter = m->getter;
    result.is_signal = m->is_signal;
    host_mutex_unlock(&s->members_lock);
    return result;
}

// ---- ScriptInstance callbacks ----------------------------------------------

static GDExtensionBool instance_set(void *data, GDExtensionConstStringNamePtr name, GDExtensionConstVariantPtr value) {
    instance_t *me = (instance_t *)data;
    const gdblood_script_behaviour_t *table = instance_live_table(me);
    if (!table) return 0;
    const member_t m = find_member(me->script, name, table);
    if (!m.setter) return 0;
    V ignored = nil();
    const void *args[1] = {value};
    int32_t argument = 0, expected = 0;
    const int32_t error = table->call(me->behaviour, m.setter, args, 1, &ignored, &argument, &expected);
    drop(&ignored);
    return error == 0;
}

static GDExtensionBool instance_get(void *data, GDExtensionConstStringNamePtr name, GDExtensionVariantPtr ret) {
    instance_t *me = (instance_t *)data;
    const gdblood_script_behaviour_t *table = instance_live_table(me);
    if (!table) return 0;
    const member_t m = find_member(me->script, name, table);
    int32_t argument = 0, expected = 0;
    if (m.getter) return table->call(me->behaviour, m.getter, NULL, 0, ret, &argument, &expected) == 0;
    if (!m.is_signal && !m.method) return 0;
    V object = object_value(me->owner), own_name = from(T(STRING_NAME), name);
    const void *args[2] = {&object, &own_name};
    GDExtensionCallError e = {0};
    variant_destroy(ret);
    variant_construct(m.is_signal ? T(SIGNAL) : T(CALLABLE), ret, args, 2, &e);
    drop(&object);
    drop(&own_name);
    return 1;
}

static void instance_call(
    void *data,
    GDExtensionConstStringNamePtr name,
    const GDExtensionConstVariantPtr *args,
    GDExtensionInt count,
    GDExtensionVariantPtr ret,
    GDExtensionCallError *error) {
    instance_t *me = (instance_t *)data;
    const gdblood_script_behaviour_t *table = instance_live_table(me);
    if (!table) {
        error->error = GDEXTENSION_CALL_ERROR_INSTANCE_IS_NULL;
        return;
    }
    const member_t m = find_member(me->script, name, table);
    if (!m.method) {
        error->error = GDEXTENSION_CALL_ERROR_INVALID_METHOD;
        return;
    }
    error->error = (GDExtensionCallErrorType)table->call(
        me->behaviour, m.method, args, count, ret, &error->argument, &error->expected);
}

static GDExtensionBool instance_has(void *data, GDExtensionConstStringNamePtr name) {
    instance_t *me = (instance_t *)data;
    const gdblood_script_behaviour_t *table = instance_live_table(me);
    if (!table) return 0;
    return find_member(me->script, name, table).method != 0;
}

static void instance_notification(void *data, int32_t what, GDExtensionBool reversed) {
    instance_t *me = (instance_t *)data;
    const gdblood_script_behaviour_t *table = instance_live_table(me);
    if (!table) return;
    table->notification(me->behaviour, what, reversed);
}

static void *instance_owner(void *data) { return ((instance_t *)data)->owner; }
static void *instance_script(void *data) { return ((instance_t *)data)->script->object; }
static void *instance_language(void *data) { (void)data; return language; }
static GDExtensionBool instance_is_placeholder(void *data) { (void)data; return 0; }

static void instance_free(void *data) {
    instance_t *me = (instance_t *)data;
    const gdblood_script_behaviour_t *table = instance_live_table(me);
    if (table) {
        table->detach(me->behaviour, me->owner);
    }
    drop(&me->reference);
    free(me);
}

typedef struct { P name, class_name, hint_string; } texts_t;

static const GDExtensionPropertyInfo *instance_properties(void *data, uint32_t *count) {
    script_t *s = ((instance_t *)data)->script;
    host_mutex_lock(&scripts_lock);
    const V *list = &s->properties;
    const int64_t n = size(list) - 1;  // Skip leading category entry.
    *count = n > 0 ? (uint32_t)n : 0;
    if (n <= 0) {
        host_mutex_unlock(&scripts_lock);
        return NULL;
    }
    GDExtensionPropertyInfo *infos = (GDExtensionPropertyInfo *)calloc((size_t)n, sizeof(*infos) + sizeof(texts_t));
    texts_t *texts = (texts_t *)(infos + n);
    for (int64_t i = 0; i < n; ++i) {
        V one = at(list, i + 1), type = get(&one, "type"), hint = get(&one, "hint"), usage = get(&one, "usage");
        char *name = take_text(get(&one, "name"));
        char *cls = take_text(get(&one, "class_name"));
        char *hint_string = take_text(get(&one, "hint_string"));
        string_name_new_with_utf8_chars(&texts[i].name, name);
        string_name_new_with_utf8_chars(&texts[i].class_name, cls);
        string_new_with_utf8_chars(&texts[i].hint_string, hint_string);
        infos[i] = (GDExtensionPropertyInfo){
            (GDExtensionVariantType)to_int(&type),
            &texts[i].name,
            &texts[i].class_name,
            (uint32_t)to_int(&hint),
            &texts[i].hint_string,
            (uint32_t)to_int(&usage),
        };
        free(name);
        free(cls);
        free(hint_string);
        drop(&type);
        drop(&hint);
        drop(&usage);
        drop(&one);
    }
    host_mutex_unlock(&scripts_lock);
    return infos;
}

static void instance_free_properties(void *data, const GDExtensionPropertyInfo *infos, uint32_t count) {
    (void)data;
    texts_t *texts = (texts_t *)(infos + count);
    for (uint32_t i = 0; infos && i < count; ++i) {
        destroy_type[T(STRING_NAME)](&texts[i].name);
        destroy_type[T(STRING_NAME)](&texts[i].class_name);
        destroy_type[T(STRING)](&texts[i].hint_string);
    }
    free((void *)(uintptr_t)infos);
}

static GDExtensionVariantType instance_property_type(void *data, GDExtensionConstStringNamePtr name, GDExtensionBool *valid) {
    V value = nil();
    *valid = instance_get(data, name, &value);
    const GDExtensionVariantType type = variant_get_type(&value);
    drop(&value);
    return type;
}

static GDExtensionBool instance_property_can_revert(void *data, GDExtensionConstStringNamePtr name) {
    script_t *s = ((instance_t *)data)->script;
    char *cname = c_name(name);
    host_mutex_lock(&scripts_lock);
    const int has = dict_has(&s->defaults, cname);
    host_mutex_unlock(&scripts_lock);
    free(cname);
    return has != 0;
}

static GDExtensionBool instance_property_get_revert(void *data, GDExtensionConstStringNamePtr name, GDExtensionVariantPtr ret) {
    script_t *s = ((instance_t *)data)->script;
    char *cname = c_name(name);
    host_mutex_lock(&scripts_lock);
    const int has = dict_has(&s->defaults, cname);
    if (has) {
        variant_destroy(ret);
        *(V *)ret = get(&s->defaults, cname);
    }
    host_mutex_unlock(&scripts_lock);
    free(cname);
    return has != 0;
}

static const GDExtensionScriptInstanceInfo3 instance_info = {
    .set_func = instance_set,
    .get_func = instance_get,
    .get_property_list_func = instance_properties,
    .free_property_list_func = instance_free_properties,
    .property_can_revert_func = instance_property_can_revert,
    .property_get_revert_func = instance_property_get_revert,
    .get_owner_func = instance_owner,
    .get_property_type_func = instance_property_type,
    .has_method_func = instance_has,
    .call_func = instance_call,
    .notification_func = instance_notification,
    .get_script_func = instance_script,
    .is_placeholder_func = instance_is_placeholder,
    .get_language_func = instance_language,
    .free_func = instance_free,
};

// ---- BloodScript -----------------------------------------------------------

#define VIRTUAL(name) static void name(void *data, Args a, void *r)
#define SCRIPT script_t *s = (script_t *)data; (void)s; (void)a; (void)r
#define NOBODY (void)data; (void)a; (void)r

VIRTUAL(v_true) { NOBODY; *(GDExtensionBool *)r = 1; }
VIRTUAL(v_false) { NOBODY; *(GDExtensionBool *)r = 0; }
VIRTUAL(v_nothing) { NOBODY; }
VIRTUAL(v_zero) { NOBODY; *(int64_t *)r = 0; }
VIRTUAL(v_null) { NOBODY; *(void **)r = NULL; }

VIRTUAL(script_can_instantiate) {
    SCRIPT;
    int can = !is_editor && find_class(s);
    if (!is_editor && !can) {
        char *cur_path = script_current_path(s);
        complain(cur_path, 1,
            atomic_load(&game) ? "the game's library has no script class `%s`. Build it again."
                               : "the game's library is missing, so `%s` does not run. Build it.",
            s->class_name && *s->class_name ? s->class_name : "?");
        free(cur_path);
    }
    *(GDExtensionBool *)r = can != 0;
}

VIRTUAL(script_base_type) {
    SCRIPT;
    host_mutex_lock(&scripts_lock);
    give(r, T(STRING_NAME), text(s->base && *s->base ? s->base : ""));
    host_mutex_unlock(&scripts_lock);
}

VIRTUAL(script_global_name) {
    SCRIPT;
    host_mutex_lock(&scripts_lock);
    give(r, T(STRING_NAME), text(s->is_global && s->class_name ? s->class_name : ""));
    host_mutex_unlock(&scripts_lock);
}

VIRTUAL(script_instance_create) {
    SCRIPT;
    void *owner = *(void *const *)a[0];
    *(void **)r = NULL;
    if (!find_class(s)) return;
    const gdblood_script_behaviour_t *table = atomic_load(&game);
    if (!table) return;
    host_mutex_lock(&s->members_lock);
    int64_t cid = s->class_id;
    host_mutex_unlock(&s->members_lock);
    if (!cid) return;

    const char *base_name = table->base_of(cid);
    V object = object_value(owner);
    V fits = CALL(&object, "is_class", text(base_name));
    const int64_t is_right = to_int(&fits);
    drop(&object);
    drop(&fits);
    if (!is_right) {
        char *cur_path = script_current_path(s);
        complain(cur_path, 1, "`%s` extends %s, and this object is none", s->class_name ? s->class_name : "?", base_name);
        free(cur_path);
        return;
    }
    void *behaviour = table->attach(cid, owner);
    if (!behaviour) return;
    instance_t *me = (instance_t *)malloc(sizeof(*me));
    if (!me) {
        table->detach(behaviour, owner);
        return;
    }
    *me = (instance_t){s, owner, behaviour, table, table->generation, object_value(s->object)};
    *(void **)r = script_instance_create3(&instance_info, me);
}

VIRTUAL(script_placeholder_create) {
    SCRIPT;
    host_mutex_lock(&scripts_lock);
    void *placeholder = placeholder_script_instance_create(language, s->object, *(void *const *)a[0]);
    void **grown = (void **)realloc(s->placeholders, sizeof(void *) * (size_t)(s->placeholder_count + 1));
    if (grown) {
        s->placeholders = grown;
        s->placeholders[s->placeholder_count++] = placeholder;
    }
    if (!s->is_fallback) {
        P list = {0}, values = {0};
        to_type[T(ARRAY)](&list, &s->properties);
        to_type[T(DICTIONARY)](&values, &s->defaults);
        placeholder_script_instance_update(placeholder, &list, &values);
        destroy_type[T(ARRAY)](&list);
        destroy_type[T(DICTIONARY)](&values);
    }
    host_mutex_unlock(&scripts_lock);
    *(void **)r = placeholder;
}

VIRTUAL(script_placeholder_erased) {
    SCRIPT;
    void *gone = *(void *const *)a[0];
    host_mutex_lock(&scripts_lock);
    for (int i = 0; i < s->placeholder_count; ++i) {
        if (s->placeholders[i] == gone) s->placeholders[i--] = s->placeholders[--s->placeholder_count];
    }
    host_mutex_unlock(&scripts_lock);
}

VIRTUAL(script_has_source) {
    SCRIPT;
    host_mutex_lock(&scripts_lock);
    *(GDExtensionBool *)r = s->source && *s->source;
    host_mutex_unlock(&scripts_lock);
}

VIRTUAL(script_source) {
    SCRIPT;
    host_mutex_lock(&scripts_lock);
    give(r, T(STRING), text(s->source ? s->source : ""));
    host_mutex_unlock(&scripts_lock);
}

VIRTUAL(script_set_source) {
    SCRIPT;
    char *next_src = c_string(a[0]);
    host_mutex_lock(&scripts_lock);
    free(s->source);
    s->source = next_src;
    host_mutex_unlock(&scripts_lock);
}

VIRTUAL(script_reload) {
    SCRIPT;
    sync_game();
    host_mutex_lock(&scripts_lock);
    refresh(s);
    host_mutex_unlock(&scripts_lock);
    *(int64_t *)r = 0;
}

VIRTUAL(script_update_exports) {
    SCRIPT;
    host_mutex_lock(&scripts_lock);
    refresh(s);
    host_mutex_unlock(&scripts_lock);
}

VIRTUAL(script_doc_name) {
    SCRIPT;
    host_mutex_lock(&scripts_lock);
    give(r, T(STRING_NAME), text(s->class_name ? s->class_name : ""));
    host_mutex_unlock(&scripts_lock);
}

VIRTUAL(script_language) { NOBODY; *(void **)r = language; }

VIRTUAL(script_is_fallback) {
    SCRIPT;
    host_mutex_lock(&scripts_lock);
    *(GDExtensionBool *)r = is_editor && s->is_fallback;
    host_mutex_unlock(&scripts_lock);
}

static V named(const V *list, const void *string_name) {
    char *wanted = c_name(string_name);
    V found = nil();
    for (int64_t i = 0, n = size(list); i < n; ++i) {
        V one = at(list, i);
        char *name = take_text(get(&one, "name"));
        if (strcmp(name, wanted) == 0) {
            drop(&found);
            found = copy(&one);
        }
        free(name);
        drop(&one);
    }
    free(wanted);
    return found;
}

static int has_named(const V *list, const void *string_name) {
    V found = named(list, string_name);
    const int is_there = variant_get_type(&found) == T(DICTIONARY);
    drop(&found);
    return is_there;
}

VIRTUAL(script_has_method) {
    SCRIPT;
    host_mutex_lock(&scripts_lock);
    *(GDExtensionBool *)r = has_named(&s->methods, a[0]);
    host_mutex_unlock(&scripts_lock);
}

VIRTUAL(script_method_info) {
    SCRIPT;
    host_mutex_lock(&scripts_lock);
    V one = named(&s->methods, a[0]);
    host_mutex_unlock(&scripts_lock);
    if (variant_get_type(&one) == T(DICTIONARY)) give(r, T(DICTIONARY), one);
    else drop(&one);
}

VIRTUAL(script_has_signal) {
    SCRIPT;
    host_mutex_lock(&scripts_lock);
    *(GDExtensionBool *)r = has_named(&s->signals, a[0]);
    host_mutex_unlock(&scripts_lock);
}

VIRTUAL(script_signal_list) {
    SCRIPT;
    host_mutex_lock(&scripts_lock);
    if (size(&s->signals)) give(r, T(ARRAY), copy(&s->signals));
    host_mutex_unlock(&scripts_lock);
}

VIRTUAL(script_method_list) {
    SCRIPT;
    host_mutex_lock(&scripts_lock);
    if (size(&s->methods)) give(r, T(ARRAY), copy(&s->methods));
    host_mutex_unlock(&scripts_lock);
}

VIRTUAL(script_property_list) {
    SCRIPT;
    host_mutex_lock(&scripts_lock);
    if (size(&s->properties)) give(r, T(ARRAY), copy(&s->properties));
    host_mutex_unlock(&scripts_lock);
}

VIRTUAL(script_member_line) {
    SCRIPT;
    host_mutex_lock(&scripts_lock);
    V one = named(&s->methods, a[0]);
    host_mutex_unlock(&scripts_lock);
    V line = get(&one, "line");
    *(int64_t *)r = variant_get_type(&line) == T(INT) ? to_int(&line) : -1;
    drop(&one);
    drop(&line);
}

// Fixed: check key presence in `s->defaults` rather than `!= NIL`, so exported `Option<T> = .None`
// and `Node = Node.none()` fields properly report having a default value of `null`.
VIRTUAL(script_has_default) {
    SCRIPT;
    char *name = c_name(a[0]);
    host_mutex_lock(&scripts_lock);
    *(GDExtensionBool *)r = dict_has(&s->defaults, name) != 0;
    host_mutex_unlock(&scripts_lock);
    free(name);
}

VIRTUAL(script_default) {
    SCRIPT;
    char *name = c_name(a[0]);
    variant_destroy(r);
    host_mutex_lock(&scripts_lock);
    *(V *)r = get(&s->defaults, name);
    host_mutex_unlock(&scripts_lock);
    free(name);
}

typedef struct { const char *name; GDExtensionClassCallVirtual run; } virtual_t;

static const virtual_t script_virtuals[] = {
    {"_editor_can_reload_from_file", v_true},
    {"_placeholder_erased", script_placeholder_erased},
    {"_can_instantiate", script_can_instantiate},
    {"_get_base_script", v_nothing},
    {"_get_global_name", script_global_name},
    {"_inherits_script", v_false},
    {"_get_instance_base_type", script_base_type},
    {"_instance_create", script_instance_create},
    {"_placeholder_instance_create", script_placeholder_create},
    {"_has_source_code", script_has_source},
    {"_get_source_code", script_source},
    {"_set_source_code", script_set_source},
    {"_reload", script_reload},
    {"_get_doc_class_name", script_doc_name},
    {"_get_documentation", v_nothing},
    {"_get_class_icon_path", v_nothing},
    {"_has_method", script_has_method},
    {"_has_static_method", v_false},
    {"_get_method_info", script_method_info},
    {"_is_tool", v_false},
    {"_is_valid", v_true},
    {"_is_abstract", v_false},
    {"_get_language", script_language},
    {"_has_script_signal", script_has_signal},
    {"_get_script_signal_list", script_signal_list},
    {"_has_property_default_value", script_has_default},
    {"_get_property_default_value", script_default},
    {"_update_exports", script_update_exports},
    {"_get_script_method_list", script_method_list},
    {"_get_script_property_list", script_property_list},
    {"_get_member_line", script_member_line},
    {"_get_constants", v_nothing},
    {"_get_members", v_nothing},
    {"_is_placeholder_fallback_enabled", script_is_fallback},
    {"_get_rpc_config", v_nothing},
    {NULL, NULL},
};

static void *script_create(void *userdata, GDExtensionBool notify) {
    (void)userdata;
    (void)notify;
    script_t *s = (script_t *)calloc(1, sizeof(*s));
    if (!s) return NULL;
    host_mutex_init(&s->members_lock);
    s->object = construct("ScriptExtension");
    s->properties = make(T(ARRAY));
    s->defaults = make(T(DICTIONARY));
    s->methods = make(T(ARRAY));
    s->signals = make(T(ARRAY));
    P name = {0};
    string_name_new_with_utf8_chars(&name, "BloodScript");
    object_set_instance(s->object, &name, s);
    destroy_type[T(STRING_NAME)](&name);
    host_mutex_lock(&scripts_lock);
    s->next = scripts;
    scripts = s;
    host_mutex_unlock(&scripts_lock);
    return s->object;
}

static void script_free(void *userdata, void *data) {
    (void)userdata;
    script_t *s = (script_t *)data;
    host_mutex_lock(&scripts_lock);
    for (script_t **link = &scripts; *link; link = &(*link)->next) {
        if (*link == s) { *link = s->next; break; }
    }
    host_mutex_unlock(&scripts_lock);
    host_mutex_lock(&s->members_lock);
    clear_script_members_locked(s);
    for (size_t i = 0; i < s->signal_name_count; ++i) free(s->signal_names[i]);
    free(s->signal_names);
    s->signal_names = NULL;
    s->signal_name_count = 0;
    host_mutex_unlock(&s->members_lock);
    host_mutex_destroy(&s->members_lock);
    drop(&s->properties);
    drop(&s->defaults);
    drop(&s->methods);
    drop(&s->signals);
    free(s->placeholders);
    free(s->path);
    free(s->source);
    free(s->class_name);
    free(s->base);
    free(s);
}

static script_t *script_of(void *object) {
    script_t *s;
    host_mutex_lock(&scripts_lock);
    for (s = scripts; s && s->object != object; s = s->next) {}
    host_mutex_unlock(&scripts_lock);
    return s;
}

// ---- Loader and Saver ------------------------------------------------------

static int is_blood_file(const char *path) {
    size_t n = strlen(path);
    return n > 6 && strcmp(path + n - 6, ".blood") == 0;
}

VIRTUAL(io_extensions) {
    NOBODY;
    V list = make(T(PACKED_STRING_ARRAY));
    push(&list, text("blood"));
    give(r, T(PACKED_STRING_ARRAY), list);
}

VIRTUAL(loader_handles) {
    NOBODY;
    char *type = c_name(a[0]);
    *(GDExtensionBool *)r = strcmp(type, "Script") == 0 || strcmp(type, "BloodScript") == 0;
    free(type);
}

VIRTUAL(loader_type) {
    NOBODY;
    char *path = c_string(a[0]);
    give(r, T(STRING), text(is_blood_file(path) ? "BloodScript" : ""));
    free(path);
}

VIRTUAL(loader_load) {  // (path, original_path, use_sub_threads, cache_mode) -> Variant
    NOBODY;
    char *path = c_string(a[0]);
    char *original = c_string(a[1]);
    int ok = 0;
    char *src = read_godot_file(path, &ok);
    if (!ok) {
        free(src);
        free(original);
        free(path);
        variant_destroy(r);
        *(V *)r = number(7);  // ERR_FILE_NOT_FOUND
        return;
    }
    void *object = script_create(NULL, 0);
    script_t *s = script_of(object);
    if (s) {
        s->source = src;
        s->path = (original && *original) ? original : host_strdup(path);
        if (!original || !*original) free(original);
        host_mutex_lock(&scripts_lock);
        refresh(s);
        host_mutex_unlock(&scripts_lock);
    } else {
        free(src);
        free(original);
    }
    free(path);
    V made = object_value(object);
    V gone = CALL0(&made, "unreference");
    drop(&gone);
    variant_destroy(r);
    *(V *)r = made;
}

VIRTUAL(saver_recognizes) {
    NOBODY;
    *(GDExtensionBool *)r = script_of(ref_get_object(a[0])) != NULL;
}

VIRTUAL(saver_save) {  // (resource, path, flags) -> Error
    NOBODY;
    script_t *s = script_of(ref_get_object(a[0]));
    char *path = c_string(a[1]);
    if (!s || !path || !*path) {
        free(path);
        *(int64_t *)r = 20;  // ERR_CANT_CREATE
        return;
    }
    host_mutex_lock(&scripts_lock);
    char *src_copy = host_strdup(s->source ? s->source : "");
    host_mutex_unlock(&scripts_lock);

    const int saved = write_godot_file_atomic(path, src_copy);
    free(src_copy);
    *(int64_t *)r = saved ? 0 : 20;
    if (saved) {
        host_mutex_lock(&scripts_lock);
        free(s->path);
        s->path = path;
        path = NULL;
        refresh(s);
        host_mutex_unlock(&scripts_lock);
    }
    free(path);
}

static const virtual_t loader_virtuals[] = {
    {"_get_recognized_extensions", io_extensions},
    {"_handles_type", loader_handles},
    {"_get_resource_type", loader_type},
    {"_load", loader_load},
    {NULL, NULL},
};

static const virtual_t saver_virtuals[] = {
    {"_get_recognized_extensions", io_extensions},
    {"_recognize", saver_recognizes},
    {"_save", saver_save},
    {NULL, NULL},
};

// ---- BloodLanguage ---------------------------------------------------------

VIRTUAL(language_name) { NOBODY; give(r, T(STRING), text("Blood")); }
VIRTUAL(language_type) { NOBODY; give(r, T(STRING), text("BloodScript")); }
VIRTUAL(language_extension) { NOBODY; give(r, T(STRING), text("blood")); }

VIRTUAL(language_frame) {
    NOBODY;
    static int frame = 0;
    if (++frame % 15 == 0) sync_game();
}

static void give_words(void *r, const char *words) {
    V list = make(T(PACKED_STRING_ARRAY));
    const char *p = words;
    while (*p) {
        const char *bar = strchr(p, '|');
        size_t len = bar ? (size_t)(bar - p) : strlen(p);
        char *word = host_strndup(p, len);
        push(&list, text(word));
        free(word);
        if (!bar) break;
        p = bar + 1;
    }
    give(r, T(PACKED_STRING_ARRAY), list);
}

#define FLOW "if|else|match|for|while|loop|return|fail|break|continue|catch|try|defer|errdefer"

VIRTUAL(language_words) {
    NOBODY;
    give_words(r, FLOW "|in|let|mut|move|pub|priv|fn|struct|enum|trait|impl|const|needs|fails|provide|namespace|test|assert|true|false|service|layer|bundle|is|linear|type|use");
}

VIRTUAL(language_flow) {
    NOBODY;
    char *word = c_string(a[0]);
    char among[64];
    snprintf(among, sizeof(among), "|%s|", word);
    *(GDExtensionBool *)r = strstr("|" FLOW "|", among) != NULL;
    free(word);
}

VIRTUAL(language_comments) { NOBODY; give_words(r, "//"); }
VIRTUAL(language_doc_comments) { NOBODY; give_words(r, "///"); }
VIRTUAL(language_strings) { NOBODY; give_words(r, "\" \""); }

VIRTUAL(language_validate) {
    NOBODY;
    V answer = make(T(DICTIONARY));
    set(&answer, "valid", yes_no(1));
    give(r, T(DICTIONARY), answer);
}

VIRTUAL(language_no_answer) {
    NOBODY;
    V answer = make(T(DICTIONARY));
    set(&answer, "result", number(2));  // ERR_UNAVAILABLE
    set(&answer, "type", number(0));
    give(r, T(DICTIONARY), answer);
}

VIRTUAL(language_indent) {
    NOBODY;
    char *code = c_string(a[0]);
    give(r, T(STRING), text(code));
    free(code);
}

VIRTUAL(language_casing) { NOBODY; *(int64_t *)r = 2; }  // snake_case

VIRTUAL(language_handles) {
    NOBODY;
    char *type = c_string(a[0]);
    *(GDExtensionBool *)r = strcmp(type, "BloodScript") == 0;
    free(type);
}

// Parses the `.blood` file directly to discover global script classes (no `scripts.cfg`).
VIRTUAL(language_global_class) {
    NOBODY;
    char *path = c_string(a[0]);
    int ok = 0;
    char *src = read_godot_file(path, &ok);
    if (ok && src && *src) {
        bsp_script_t parsed;
        bsp_parse_source(src, &parsed);
        if (parsed.ok && parsed.is_global && parsed.class_name && *parsed.class_name) {
            V answer = make(T(DICTIONARY));
            set(&answer, "name", text(parsed.class_name));
            set(&answer, "base_type", text(parsed.base_type ? parsed.base_type : ""));
            give(r, T(DICTIONARY), answer);
        }
        bsp_script_free(&parsed);
    }
    free(src);
    free(path);
}

static const char *const template_text =
    "namespace game\n\n/// @script\n@derive(gdblood.Class)\npub struct _CLASS_.State {\n"
    "    pub node: gdblood._BASE_\n"
    "    @gdblood.Class(export) pub speed: f64 = 1.0\n}\n\n"
    "pub fn _CLASS_._ready(me: _CLASS_) needs { gdblood.Godot } {\n}\n\n"
    "pub fn _CLASS_._process(me: _CLASS_, delta: f64) needs { gdblood.Godot } {\n}\n";

static char *replaced(const char *in, const char *what, const char *with) {
    const size_t wlen = strlen(what);
    const size_t rlen = strlen(with);
    const size_t ilen = strlen(in);
    char *out = (char *)calloc(1, ilen * (1 + rlen) + 1);
    if (!out) return host_strdup("");
    char *to = out;
    while (*in) {
        if (wlen > 0 && strncmp(in, what, wlen) == 0) {
            memcpy(to, with, rlen);
            to += rlen;
            in += wlen;
        } else {
            *to++ = *in++;
        }
    }
    *to = '\0';
    return out;
}

VIRTUAL(language_make_template) {  // (template, class_name, base) -> Script
    NOBODY;
    char *content = c_string(a[0]);
    char *file = c_string(a[1]);
    char *base = c_string(a[2]);
    char name[256];
    size_t n = 0;
    int is_start = 1;
    for (const char *c = file; *c && n + 1 < sizeof(name); ++c) {
        if (*c == '_' || *c == '-' || *c == ' ' || *c == '.') { is_start = 1; continue; }
        name[n++] = (is_start && *c >= 'a' && *c <= 'z') ? (char)(*c - 32) : *c;
        is_start = 0;
    }
    name[n] = '\0';
    void *object = script_create(NULL, 0);
    script_t *s = script_of(object);
    char *with_class = replaced(*content ? content : template_text, "_CLASS_", name);
    if (s) {
        s->source = replaced(with_class, "_BASE_", base);
        host_mutex_lock(&scripts_lock);
        refresh(s);
        host_mutex_unlock(&scripts_lock);
    }
    ref_set_object(r, object);
    V made = object_value(object);
    V gone = CALL0(&made, "unreference");
    drop(&gone);
    drop(&made);
    free(with_class);
    free(content);
    free(file);
    free(base);
}

VIRTUAL(language_templates) {
    NOBODY;
    V list = make(T(ARRAY));
    V one = make(T(DICTIONARY));
    V inherit = from(T(STRING_NAME), a[0]);
    set(&one, "inherit", inherit);
    set(&one, "name", text("Default"));
    set(&one, "description", text("A field, _ready and _process"));
    set(&one, "content", text(template_text));
    set(&one, "id", number(0));
    set(&one, "origin", number(0));
    push(&list, one);
    char *type = c_name(a[0]);
    if (strcmp(type, "Node") == 0) give(r, T(ARRAY), list);
    else drop(&list);
    free(type);
}

VIRTUAL(language_create_script) { NOBODY; *(void **)r = script_create(NULL, 1); }

VIRTUAL(language_reload_scripts) {
    NOBODY;
    sync_game();
    V list = from(T(ARRAY), a[0]);
    for (int64_t i = 0, n = size(&list); i < n; ++i) {
        V one = at(&list, i);
        void *object = NULL;
        to_type[T(OBJECT)](&object, &one);
        script_t *s = script_of(object);
        drop(&one);
        if (!s) continue;
        char *cur_path = script_current_path(s);
        if (cur_path && *cur_path) {
            int ok = 0;
            char *read = read_godot_file(cur_path, &ok);
            if (ok) {
                host_mutex_lock(&scripts_lock);
                free(s->source);
                s->source = read;
                refresh(s);
                host_mutex_unlock(&scripts_lock);
            } else {
                free(read);
            }
        }
        free(cur_path);
    }
    drop(&list);
}

static const virtual_t language_virtuals[] = {
    {"_get_name", language_name},
    {"_get_type", language_type},
    {"_get_extension", language_extension},
    {"_frame", language_frame},
    {"_get_reserved_words", language_words},
    {"_is_control_flow_keyword", language_flow},
    {"_get_comment_delimiters", language_comments},
    {"_get_doc_comment_delimiters", language_doc_comments},
    {"_get_string_delimiters", language_strings},
    {"_make_template", language_make_template},
    {"_get_built_in_templates", language_templates},
    {"_is_using_templates", v_true},
    {"_validate", language_validate},
    {"_create_script", language_create_script},
    {"_has_named_classes", v_false},
    {"_supports_builtin_mode", v_false},
    {"_supports_documentation", v_false},
    {"_can_inherit_from_file", v_false},
    {"_can_make_function", v_false},
    {"_overrides_external_editor", v_false},
    {"_open_in_external_editor", v_zero},
    {"_preferred_file_name_casing", language_casing},
    {"_complete_code", language_no_answer},
    {"_lookup_code", language_no_answer},
    {"_auto_indent_code", language_indent},
    {"_debug_get_stack_level_count", v_zero},
    {"_debug_get_stack_level_line", v_zero},
    {"_debug_get_stack_level_instance", v_null},
    {"_find_function", v_zero},
    {"_profiling_get_accumulated_data", v_zero},
    {"_profiling_get_frame_data", v_zero},
    {"_reload_scripts", language_reload_scripts},
    {"_get_recognized_extensions", io_extensions},
    {"_handles_global_class_type", language_handles},
    {"_get_global_class_name", language_global_class},
    {NULL, NULL},
};

// ---- Lifecycle -------------------------------------------------------------

static GDExtensionClassCallVirtual find_virtual(void *userdata, GDExtensionConstStringNamePtr name, uint32_t hash) {
    (void)hash;
    char *wanted = c_name(name);
    const virtual_t *found = (const virtual_t *)userdata;
    while (found->name && strcmp(found->name, wanted) != 0) ++found;
    free(wanted);
    if (found->name) return found->run;
    if (userdata == (void *)(uintptr_t)loader_virtuals || userdata == (void *)(uintptr_t)saver_virtuals) return NULL;
    return v_nothing;
}

static void free_nothing(void *userdata, void *data) { (void)userdata; (void)data; }
static char some_instance;

#define PLAIN(function, cls, base) \
    static void *function(void *userdata, GDExtensionBool notify) { \
        (void)userdata; (void)notify; \
        void *object = construct(base); \
        P name = {0}; \
        string_name_new_with_utf8_chars(&name, cls); \
        object_set_instance(object, &name, &some_instance); \
        destroy_type[T(STRING_NAME)](&name); \
        return object; \
    }

PLAIN(language_create, "BloodLanguage", "ScriptLanguageExtension")
PLAIN(loader_create, "BloodLoader", "ResourceFormatLoader")
PLAIN(saver_create, "BloodSaver", "ResourceFormatSaver")

static void register_class(
    const char *name,
    const char *base,
    const virtual_t *virtuals,
    GDExtensionClassCreateInstance3 create,
    GDExtensionClassFreeInstance free_instance) {
    P n = {0}, b = {0};
    string_name_new_with_utf8_chars(&n, name);
    string_name_new_with_utf8_chars(&b, base);
    GDExtensionClassCreationInfo6 info = {0};
    info.create_instance_func = create;
    info.free_instance_func = free_instance;
    info.get_virtual_func = find_virtual;
    info.class_userdata = (void *)(uintptr_t)virtuals;
    classdb_register_extension_class6(library, &n, &b, &info);
    destroy_type[T(STRING_NAME)](&n);
    destroy_type[T(STRING_NAME)](&b);
}

static V loader, saver;

static void begin(void *userdata, GDExtensionInitializationLevel level) {
    (void)userdata;
    if (level != GDEXTENSION_INITIALIZATION_SCENE) return;
    host_mutex_init(&scripts_lock);
    register_class("BloodScript", "ScriptExtension", script_virtuals, script_create, script_free);
    register_class("BloodLanguage", "ScriptLanguageExtension", language_virtuals, language_create, free_nothing);
    register_class("BloodLoader", "ResourceFormatLoader", loader_virtuals, loader_create, free_nothing);
    register_class("BloodSaver", "ResourceFormatSaver", saver_virtuals, saver_create, free_nothing);

    V engine = singleton("Engine");
    V hint = CALL0(&engine, "is_editor_hint");
    is_editor = (int)to_int(&hint);
    language = language_create(NULL, 1);
    V done = CALL(&engine, "register_script_language", object_value(language));
    drop(&done);
    {
        gdblood_script_on_unload_fn cb = on_game_unload;
        uintptr_t cb_raw = 0;
        memcpy(&cb_raw, &cb, sizeof(cb));
        done = CALL(&engine, "set_meta", sname(GDBLOOD_SCRIPT_UNLOAD_META), number((int64_t)cb_raw));
        drop(&done);
    }

    V resource_loader = singleton("ResourceLoader");
    V resource_saver = singleton("ResourceSaver");
    loader = object_value(loader_create(NULL, 1));
    saver = object_value(saver_create(NULL, 1));
    done = CALL0(&loader, "unreference"); drop(&done);
    done = CALL0(&saver, "unreference"); drop(&done);
    done = CALL(&resource_loader, "add_resource_format_loader", copy(&loader), yes_no(1)); drop(&done);
    done = CALL(&resource_saver, "add_resource_format_saver", copy(&saver), yes_no(1)); drop(&done);

    drop(&resource_loader);
    drop(&resource_saver);
    drop(&engine);
    drop(&hint);
}

static void end(void *userdata, GDExtensionInitializationLevel level) {
    (void)userdata;
    if (level != GDEXTENSION_INITIALIZATION_SCENE) return;
    V resource_loader = singleton("ResourceLoader");
    V resource_saver = singleton("ResourceSaver");
    V engine = singleton("Engine");
    V done = CALL(&resource_loader, "remove_resource_format_loader", copy(&loader)); drop(&done);
    done = CALL(&resource_saver, "remove_resource_format_saver", copy(&saver)); drop(&done);
    drop(&loader);
    drop(&saver);
    done = CALL(&engine, "remove_meta", sname(GDBLOOD_SCRIPT_UNLOAD_META)); drop(&done);
    on_game_unload(0);
    done = CALL(&engine, "unregister_script_language", object_value(language)); drop(&done);
    object_destroy(language);
    language = NULL;
    drop(&resource_loader);
    drop(&resource_saver);
    drop(&engine);

    const char *names[] = {"BloodSaver", "BloodLoader", "BloodLanguage", "BloodScript"};
    for (int i = 0; i < 4; ++i) {
        P n = {0};
        string_name_new_with_utf8_chars(&n, names[i]);
        classdb_unregister_extension_class(library, &n);
        destroy_type[T(STRING_NAME)](&n);
    }
    host_mutex_destroy(&scripts_lock);
}

BLOOD_HOST_EXPORT GDExtensionBool blood_host_init(
    GDExtensionInterfaceGetProcAddress get_proc,
    GDExtensionClassLibraryPtr given,
    GDExtensionInitialization *r) {
    library = given;
#define LOAD(name) \
    do { \
        GDExtensionInterfaceFunctionPtr _fn = get_proc(#name); \
        if (!_fn) { \
            fprintf(stderr, "blood host: Godot has no %s\n", #name); \
            return 0; \
        } \
        memcpy(&name, &_fn, sizeof(name)); \
    } while (0);
    LOAD(variant_call)
    LOAD(variant_new_copy)
    LOAD(variant_new_nil)
    LOAD(variant_destroy)
    LOAD(variant_get_type)
    LOAD(variant_set_keyed)
    LOAD(variant_get_keyed)
    LOAD(variant_get_indexed)
    LOAD(variant_construct)
    LOAD(string_new_with_utf8_chars)
    LOAD(string_to_utf8_chars)
    LOAD(string_name_new_with_utf8_chars)
    LOAD(global_get_singleton)
    LOAD(classdb_construct_object3)
    LOAD(object_set_instance)
    LOAD(object_destroy)
    LOAD(ref_get_object)
    LOAD(ref_set_object)
    LOAD(script_instance_create3)
    LOAD(placeholder_script_instance_create)
    LOAD(placeholder_script_instance_update)
    LOAD(classdb_register_extension_class6)
    LOAD(classdb_unregister_extension_class)
    LOAD(print_error_with_message)
#undef LOAD

    GDExtensionInterfaceGetVariantFromTypeConstructor get_from = NULL;
    GDExtensionInterfaceGetVariantToTypeConstructor get_to = NULL;
    GDExtensionInterfaceVariantGetPtrDestructor get_destructor = NULL;
    {
        GDExtensionInterfaceFunctionPtr p_from = get_proc("get_variant_from_type_constructor");
        GDExtensionInterfaceFunctionPtr p_to = get_proc("get_variant_to_type_constructor");
        GDExtensionInterfaceFunctionPtr p_dest = get_proc("variant_get_ptr_destructor");
        if (!p_from || !p_to || !p_dest) return 0;
        memcpy(&get_from, &p_from, sizeof(get_from));
        memcpy(&get_to, &p_to, sizeof(get_to));
        memcpy(&get_destructor, &p_dest, sizeof(get_destructor));
    }
    for (int i = 1; i < GDEXTENSION_VARIANT_TYPE_VARIANT_MAX; ++i) {
        from_type[i] = get_from((GDExtensionVariantType)i);
        to_type[i] = get_to((GDExtensionVariantType)i);
        destroy_type[i] = get_destructor((GDExtensionVariantType)i);
    }
    r->minimum_initialization_level = GDEXTENSION_INITIALIZATION_SCENE;
    r->initialize = begin;
    r->deinitialize = end;
    return 1;
}
