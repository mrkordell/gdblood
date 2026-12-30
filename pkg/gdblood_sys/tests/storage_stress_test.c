// Copyright 2026 gdblood authors.
// Runs a real extension without Godot, so that TSan and AddressSanitizer see all of it. Many threads change,
// trap, free and make objects of `callback_checks.Tally`, and each knows what its objects have to hold.
//
//     storage_stress_test <library> mixed <seed> <threads> <objects each> <steps>
//     storage_stress_test <library> frozen <seed> <threads> <objects each> <steps>
//     storage_stress_test <library> apart <threads> <objects> <rounds>
//     storage_stress_test <library> reload <threads> <objects each> <second copy of the library>
//
// scripts/storage_stress_test.sh builds the library and runs all four.

#define _GNU_SOURCE  // For MAP_ANONYMOUS and RUSAGE_SELF.

// The functions that stand in for Godot. Those for objects are replaced below, because here there are many.
#define main dispatch_mock_main
#include "dispatch_mock_test.c"
#undef main

#include <dlfcn.h>
#include <sched.h>
#include <stdarg.h>
#include <stdatomic.h>
#include <sys/mman.h>
#include <sys/resource.h>
#include <unistd.h>

#define MAX_THREADS 64
#define FIRST_ID 0x100000
#define MAX_OBJECTS 60000000

// An object is its place in this table, and that is its id. None is used twice, as in Godot.
typedef struct {
    _Atomic uintptr_t instance;  // Its lowest bit is the number of the build that made it.
    _Atomic(void *) binding;
    _Atomic int alive;
    _Atomic int is_tally;  // And not the object that the library has for itself.
} object_t;

static object_t *g_objects;
static _Atomic uint64_t g_next_id = FIRST_ID;
// The class and its method, of the first build and of the one that replaces it.
static GDExtensionClassCreationInfo6 g_tally[2];
static GDExtensionClassMethodInfo g_op[2];
static GDExtensionClassMethodInfo g_page_op[2];
static GDExtensionClassCreationInfo6 g_plain[2];
static GDExtensionClassMethodInfo g_plain_op[2];
static int g_build;
static _Atomic long g_bad;
static _Thread_local int t_errors;
static _Thread_local char t_error[512];
static int g_is_frozen_test;
static _Atomic long g_mixed_pages;  // Jobs that found one.
static void run_hook(void);
static void report_bad(const char *format, ...);

static GDExtensionObjectPtr stress_get_instance_from_id(GDObjectInstanceID id) {
    if (id >> 63) {
        return mock_get_instance_from_id(id);
    }
    if (id < FIRST_ID) {
        return (void *)(uintptr_t)id;
    }
    return id < MAX_OBJECTS && atomic_load(&g_objects[id].alive) ? &g_objects[id] : NULL;
}

static GDObjectInstanceID stress_get_instance_id(GDExtensionConstObjectPtr object) {
    if (mock_references(object)) {
        return (uintptr_t)object;
    }
    return (uintptr_t)object < FIRST_ID ? (uintptr_t)object : (uint64_t)((const object_t *)object - g_objects);
}

static GDObjectInstanceID stress_variant_get_object_id(GDExtensionConstVariantPtr variant) {
    void *object = NULL;
    mock_to_object(&object, (GDExtensionVariantPtr)variant);
    return object ? stress_get_instance_id(object) : 0;
}

static GDExtensionObjectPtr stress_construct(GDExtensionConstStringNamePtr class_name) {
    (void)class_name;
    const uint64_t id = atomic_fetch_add(&g_next_id, 1);
    assert(id < MAX_OBJECTS);
    atomic_store(&g_objects[id].alive, 1);
    return &g_objects[id];
}

static void stress_destroy(GDExtensionObjectPtr object) { atomic_store(&((object_t *)object)->alive, 0); }

static void stress_set_instance(
    GDExtensionObjectPtr object, GDExtensionConstStringNamePtr class_name, GDExtensionClassInstancePtr instance) {
    // The library has an object of its own as well, whose struct is not for the functions of `Tally`.
    const char *name = NULL;
    memcpy(&name, class_name, sizeof(name));
    if (strcmp(name, "Tally") == 0) {
        atomic_store(&((object_t *)object)->is_tally, 1);
        atomic_store(&((object_t *)object)->instance, (uintptr_t)instance | (uintptr_t)g_build);
    } else if (strcmp(name, "PlainCounter") == 0) {
        atomic_store(&((object_t *)object)->is_tally, 2);
        atomic_store(&((object_t *)object)->instance, (uintptr_t)instance | (uintptr_t)g_build);
    }
}

static void stress_set_binding(
    GDExtensionObjectPtr object, void *token, void *binding, const GDExtensionInstanceBindingCallbacks *callbacks) {
    (void)token; (void)callbacks;
    atomic_store(&((object_t *)object)->binding, binding);
}

static void *stress_get_binding(
    GDExtensionObjectPtr object, void *token, const GDExtensionInstanceBindingCallbacks *callbacks) {
    (void)token; (void)callbacks;
    return (uintptr_t)object < FIRST_ID ? NULL : atomic_load(&((object_t *)object)->binding);
}

static void stress_register_class(
    GDExtensionClassLibraryPtr library, GDExtensionConstStringNamePtr class_name, GDExtensionConstStringNamePtr parent,
    const GDExtensionClassCreationInfo6 *info) {
    (void)library; (void)parent;
    const char *name = NULL;
    memcpy(&name, class_name, sizeof(name));
    snprintf(g_registered_class, sizeof(g_registered_class), "%s", name);
    if (strcmp(name, "Tally") == 0) {
        g_tally[g_build] = *info;
    } else if (strcmp(name, "PlainCounter") == 0) {
        g_plain[g_build] = *info;
    }
}

static void stress_register_method(
    GDExtensionClassLibraryPtr library, GDExtensionConstStringNamePtr class_name, const GDExtensionClassMethodInfo *info) {
    (void)library;
    const char *owner = NULL, *name = NULL;
    memcpy(&owner, class_name, sizeof(owner));
    memcpy(&name, info->name, sizeof(name));
    if (strcmp(owner, "Tally") == 0 && strcmp(name, "op") == 0) {
        g_op[g_build] = *info;
    }
    if (strcmp(owner, "Tally") == 0 && strcmp(name, "page_op") == 0) {
        g_page_op[g_build] = *info;
    }
    if (strcmp(owner, "PlainCounter") == 0 && strcmp(name, "stress_op") == 0) {
        g_plain_op[g_build] = *info;
    }
}

// In a reload, two threads may want to do this at once.
static void free_struct(object_t *object) {
    const uintptr_t instance = atomic_exchange(&object->instance, 0);
    atomic_store(&object->binding, NULL);
    if (instance) {
        const int kind = atomic_load(&object->is_tally);
        const GDExtensionClassCreationInfo6 *cls = kind == 2 ? &g_plain[instance & 1] : &g_tally[instance & 1];
        cls->free_instance_func(cls->class_userdata, (void *)(instance & ~(uintptr_t)1));
    }
}

// In a reload, Godot frees the struct of each open object.
static void stress_unregister_class(GDExtensionClassLibraryPtr library, GDExtensionConstStringNamePtr class_name) {
    (void)library;
    const char *name = NULL;
    memcpy(&name, class_name, sizeof(name));
    if (!g_reloading || strcmp(name, "Tally") != 0) {
        return;
    }
    for (uint64_t id = FIRST_ID; id < atomic_load(&g_next_id); ++id) {
        if (atomic_load(&g_objects[id].alive)) {
            free_struct(&g_objects[id]);
        }
    }
}

static void stress_print_error(
    const char *text, const char *function, const char *file, int32_t line, GDExtensionBool notify) {
    (void)file; (void)line; (void)notify;
    // Expected each time an object calls Godot in its own `edit`.
    if (!strstr(text, "engine call inside")) {
        t_errors++;
        // Nothing else in a job asserts.
        atomic_fetch_add(&g_mixed_pages, g_is_frozen_test && strstr(text, "assertion_failed") != NULL);
        snprintf(t_error, sizeof(t_error), "%s: %s", function, text);
    }
}

static void stress_print_warning(
    const char *text, const char *function, const char *file, int32_t line, GDExtensionBool notify) {
    (void)function; (void)file; (void)line; (void)notify;
    // A reload has one for each value that is lost. The one about copies comes from a slow machine.
    if (!strstr(text, "copied the state of")) {
        report_bad("a warning: %s", text);
    }
}

static void stress_call(
    GDExtensionMethodBindPtr method, GDExtensionObjectPtr object, const GDExtensionConstVariantPtr *args,
    GDExtensionInt count, GDExtensionUninitializedVariantPtr result, GDExtensionCallError *error) {
    (void)method; (void)object; (void)args; (void)count;
    mock_variant_new_nil(result);
    error->error = GDEXTENSION_CALL_OK;
    run_hook();
}

// The one call that a job's start makes: `has_method`.
static void stress_ptrcall(
    GDExtensionMethodBindPtr method, GDExtensionObjectPtr object, const GDExtensionConstTypePtr *args, GDExtensionTypePtr result) {
    if (!g_is_frozen_test) {
        mock_object_ptrcall(method, object, args, result);
    } else if (result) {
        *(GDExtensionBool *)result = 1;
    }
}

// A job's handler, which has nothing to do.
static void stress_variant_call(
    GDExtensionVariantPtr self, GDExtensionConstStringNamePtr method, const GDExtensionConstVariantPtr *args,
    GDExtensionInt count, GDExtensionUninitializedVariantPtr result, GDExtensionCallError *error) {
    if (!g_is_frozen_test) {
        mock_variant_call(self, method, args, count, result, error);
        return;
    }
    mock_variant_new_nil(result);
    error->error = GDEXTENSION_CALL_OK;
}

// A packed array from an Array, for the values a reload saves.
static void stress_variant_construct(
    GDExtensionVariantType type, GDExtensionUninitializedVariantPtr result, const GDExtensionConstVariantPtr *args,
    int32_t count, GDExtensionCallError *error) {
    if (count == 0) {
        mock_variant_construct(type, result, args, count, error);
        return;
    }
    if (type == GDEXTENSION_VARIANT_TYPE_CALLABLE) {
        // Of a job's handler. `stress_variant_call` does not look at it.
        mock_variant_new_nil(result);
        error->error = GDEXTENSION_CALL_OK;
        return;
    }
    mock_variant_new_copy(result, args[0]);
    mock_variant_t *made = NULL;
    memcpy(&made, result, sizeof(made));
    assert(count == 1 && mock_is_list((int32_t)made->type) && mock_is_list((int32_t)type));
    made->type = type;
    error->error = GDEXTENSION_CALL_OK;
}

// A PackedInt64Array, whose numbers are read and written in one go. Its `list` has bytes, and no items.
static void ints_from(GDExtensionUninitializedVariantPtr to, GDExtensionTypePtr from) {
    mock_from_array(to, from);
    mock_variant_t *made = NULL;
    memcpy(&made, to, sizeof(made));
    made->type = GDEXTENSION_VARIANT_TYPE_PACKED_INT64_ARRAY;
}
static void ints_size(GDExtensionTypePtr base, const GDExtensionConstTypePtr *args, GDExtensionTypePtr result, int count) {
    (void)args; (void)count;
    const mock_list_t *list = NULL;
    memcpy(&list, base, sizeof(list));
    const int64_t size = list->byte_count / (int64_t)sizeof(int64_t);
    memcpy(result, &size, sizeof(size));
}
static void ints_resize(GDExtensionTypePtr base, const GDExtensionConstTypePtr *args, GDExtensionTypePtr result, int count) {
    mock_list_t *list = NULL;
    memcpy(&list, base, sizeof(list));
    assert(count == 1 && !list->bytes);
    memcpy(&list->byte_count, args[0], sizeof(list->byte_count));
    list->byte_count *= (int64_t)sizeof(int64_t);
    list->bytes = calloc(1, (size_t)list->byte_count);
    assert(list->bytes);
    memset(result, 0, sizeof(int64_t));
}
static uint8_t *ints_at(GDExtensionTypePtr base, GDExtensionInt index) {
    const mock_list_t *list = NULL;
    memcpy(&list, base, sizeof(list));
    assert(index >= 0 && index < list->byte_count / (int64_t)sizeof(int64_t));
    return list->bytes + (size_t)index * sizeof(int64_t);
}
static const uint8_t *ints_at_const(GDExtensionConstTypePtr base, GDExtensionInt index) {
    return ints_at((GDExtensionTypePtr)(uintptr_t)base, index);
}

#define IS_INTS(type) ((type) == GDEXTENSION_VARIANT_TYPE_PACKED_INT64_ARRAY)
static GDExtensionVariantFromTypeConstructorFunc stress_get_from_type(GDExtensionVariantType type) {
    return IS_INTS(type) ? ints_from : mock_get_from_type(type);
}
static GDExtensionPtrConstructor stress_get_constructor(GDExtensionVariantType type, int32_t index) {
    return mock_get_constructor(IS_INTS(type) ? GDEXTENSION_VARIANT_TYPE_ARRAY : type, index);
}
static GDExtensionPtrDestructor stress_get_destructor(GDExtensionVariantType type) {
    return mock_get_destructor(IS_INTS(type) ? GDEXTENSION_VARIANT_TYPE_ARRAY : type);
}
static GDExtensionVariantGetInternalPtrFunc stress_get_internal_getter(GDExtensionVariantType type) {
    return IS_INTS(type) ? mock_array_in_variant : mock_get_internal_getter(type);
}
static GDExtensionPtrBuiltInMethod stress_get_builtin_method(
    GDExtensionVariantType type, GDExtensionConstStringNamePtr method, GDExtensionInt hash) {
    const char *name = NULL;
    memcpy(&name, method, sizeof(name));
    if (IS_INTS(type)) {
        return strcmp(name, "size") == 0 ? ints_size : strcmp(name, "resize") == 0 ? ints_resize : NULL;
    }
    return mock_get_builtin_method(type, method, hash);
}

// Saved fields are in a dictionary with their names.
static void stress_variant_get(
    GDExtensionConstVariantPtr variant, GDExtensionConstVariantPtr key, GDExtensionUninitializedVariantPtr result,
    GDExtensionBool *valid) {
    const mock_variant_t *self = NULL, *wanted = NULL;
    memcpy(&self, variant, sizeof(self));
    memcpy(&wanted, key, sizeof(wanted));
    if (wanted->type == GDEXTENSION_VARIANT_TYPE_INT || self->type != GDEXTENSION_VARIANT_TYPE_DICTIONARY) {
        mock_variant_get(variant, key, result, valid);
        return;
    }
    for (int64_t i = 0; i < self->data.list->count; i += 2) {
        const mock_variant_t *found = NULL;
        memcpy(&found, &self->data.list->items[i], sizeof(found));
        if (found->type == wanted->type && strcmp(found->data.str, wanted->data.str) == 0) {
            *valid = 1;
            mock_variant_new_copy(result, &self->data.list->items[i + 1]);
            return;
        }
    }
    *valid = 0;
    mock_variant_new_nil(result);
}

static GDExtensionInterfaceFunctionPtr stress_get_proc_address(const char *name) {
    static const struct { const char *name; GDExtensionInterfaceFunctionPtr function; } own[] = {
        {"object_get_instance_from_id", (GDExtensionInterfaceFunctionPtr)stress_get_instance_from_id},
        {"object_get_instance_id", (GDExtensionInterfaceFunctionPtr)stress_get_instance_id},
        {"variant_get_object_instance_id", (GDExtensionInterfaceFunctionPtr)stress_variant_get_object_id},
        {"classdb_construct_object3", (GDExtensionInterfaceFunctionPtr)stress_construct},
        {"object_destroy", (GDExtensionInterfaceFunctionPtr)stress_destroy},
        {"object_set_instance", (GDExtensionInterfaceFunctionPtr)stress_set_instance},
        {"object_set_instance_binding", (GDExtensionInterfaceFunctionPtr)stress_set_binding},
        {"object_get_instance_binding", (GDExtensionInterfaceFunctionPtr)stress_get_binding},
        {"classdb_register_extension_class6", (GDExtensionInterfaceFunctionPtr)stress_register_class},
        {"classdb_register_extension_class_method", (GDExtensionInterfaceFunctionPtr)stress_register_method},
        {"classdb_unregister_extension_class", (GDExtensionInterfaceFunctionPtr)stress_unregister_class},
        {"print_error", (GDExtensionInterfaceFunctionPtr)stress_print_error},
        {"print_warning", (GDExtensionInterfaceFunctionPtr)stress_print_warning},
        {"get_variant_from_type_constructor", (GDExtensionInterfaceFunctionPtr)stress_get_from_type},
        {"variant_get_ptr_constructor", (GDExtensionInterfaceFunctionPtr)stress_get_constructor},
        {"variant_get_ptr_destructor", (GDExtensionInterfaceFunctionPtr)stress_get_destructor},
        {"variant_get_ptr_internal_getter", (GDExtensionInterfaceFunctionPtr)stress_get_internal_getter},
        {"variant_get_ptr_builtin_method", (GDExtensionInterfaceFunctionPtr)stress_get_builtin_method},
        {"packed_int64_array_operator_index", (GDExtensionInterfaceFunctionPtr)ints_at},
        {"packed_int64_array_operator_index_const", (GDExtensionInterfaceFunctionPtr)ints_at_const},
        {"variant_get", (GDExtensionInterfaceFunctionPtr)stress_variant_get},
        {"variant_construct", (GDExtensionInterfaceFunctionPtr)stress_variant_construct},
        {"object_method_bind_call", (GDExtensionInterfaceFunctionPtr)stress_call},
        {"object_method_bind_ptrcall", (GDExtensionInterfaceFunctionPtr)stress_ptrcall},
        {"variant_call", (GDExtensionInterfaceFunctionPtr)stress_variant_call},
    };
    for (size_t i = 0; i < sizeof(own) / sizeof(own[0]); ++i) {
        if (strcmp(own[i].name, name) == 0) {
            return own[i].function;
        }
    }
    return mock_get_proc_address(name);
}

static object_t *make_object(void) {
    object_t *object = g_tally[g_build].create_instance_func(g_tally[g_build].class_userdata, 0);
    assert(object);
    return object;
}

static void free_object(object_t *object) {
    atomic_store(&object->alive, 0);
    free_struct(object);
}

// What `Tally.op` does for each number.
enum {
    SET_TAG, EDIT, EDIT_IN_PLACE, ADD_BY_FIELD, READ, GET_TAG, GET_COUNT, EDIT_TWO, TRAP_IN_EDIT, TRAP_IN_PLACE,
    SET_PARTNER, READ_PARTNER, EDIT_PARTNER, ADD_TO_PARTNER, ADD_WHILE_READ, HOOK_IN_EDIT, HOOK_IN_READ, HOOK_IN_PLACE,
    KEEP_STYLE, EDIT_STYLE, GET_LENGTH,
};
#define NO_ANSWER (-9999)

static int64_t call_method(const GDExtensionClassMethodInfo *methods, object_t *object, int64_t kind, int64_t value, uint64_t other_id) {
    const int64_t other = (int64_t)other_id;
    const void *args[3] = {&kind, &value, &other};
    int64_t result = NO_ANSWER;
    const uintptr_t instance = atomic_load(&object->instance);
    if (instance) {
        const GDExtensionClassMethodInfo *method = &methods[instance & 1];
        method->ptrcall_func(method->method_userdata, (void *)(instance & ~(uintptr_t)1), args, &result);
    }
    return result;
}

static int64_t op(object_t *object, int64_t kind, int64_t value, uint64_t other_id) {
    return call_method(g_op, object, kind, value, other_id);
}

// What an object must hold.
typedef struct {
    object_t *object;
    uint64_t id;
    int64_t tag, a, count;
    int style;  // Index + 1 of the resource, or 0.
    enum { NO_PARTNER, SHARED_PARTNER, OWN_PARTNER } partner_kind;
    uint64_t partner;
} model_t;

typedef struct {
    int number;
    uint64_t random;
    model_t *models;
    long references[MOCK_RESOURCE_COUNT];
    long traps, stale, hooks, frees;
} worker_t;

#define SHARED_COUNT 7
static uint64_t g_seed;
static int g_threads;
static long g_own, g_steps;
static model_t g_shared[SHARED_COUNT];
static _Atomic int64_t g_shared_added[SHARED_COUNT];
static _Thread_local worker_t *t_worker;
static _Thread_local model_t *t_current;
static _Thread_local int t_hook;

static void report_bad(const char *format, ...) {
    char text[768];
    va_list args;
    va_start(args, format);
    vsnprintf(text, sizeof(text), format, args);
    va_end(args);
    fprintf(stderr, "BAD (seed %lu, thread %d): %s\n", (unsigned long)g_seed, t_worker ? t_worker->number : -1, text);
    if (atomic_fetch_add(&g_bad, 1) > 20) {
        _exit(3);
    }
}

static void expect(int64_t got, int64_t wanted, const char *what) {
    if (got != wanted) {
        report_bad("%s is %ld, not %ld", what, (long)got, (long)wanted);
    }
}

static void expect_errors(int count, const char *after) {
    if (t_errors != count) {
        report_bad("%d errors after %s, not %d: %s", t_errors, after, count, t_error);
    }
    t_errors = 0;
}

static uint64_t next_random(uint64_t *state) {
    uint64_t z = (*state += 0x9e3779b97f4a7c15ull);
    z = (z ^ (z >> 30)) * 0xbf58476d1ce4e5b9ull;
    z = (z ^ (z >> 27)) * 0x94d049bb133111ebull;
    return z ^ (z >> 31);
}

static int64_t random_below(int64_t limit) { return (int64_t)(next_random(&t_worker->random) % (uint64_t)limit); }

static model_t *pick(void) { return &t_worker->models[random_below(g_own)]; }

static void start_model(model_t *model) {
    memset(model, 0, sizeof(*model));
    model->object = make_object();
    model->id = stress_get_instance_id(model->object);
    model->tag = (int64_t)model->id * 7 + 1;
    expect(op(model->object, GET_COUNT, 0, 0), 0, "the count of a new object");
    expect(op(model->object, GET_TAG, 0, 0), 0, "the tag of a new object");
    op(model->object, SET_TAG, model->tag, 0);
}

static void check_model(const model_t *model, const char *when) {
    expect(op(model->object, READ, 0, 0), model->a, when);
    expect(op(model->object, GET_TAG, 0, 0), model->tag, when);
    expect(op(model->object, GET_COUNT, 0, 0), model->count, when);
}

static void change_style(model_t *model, int style) {
    t_worker->references[model->style]--;
    t_worker->references[style]++;
    model->style = style;
}

static void replace_object(model_t *model) {
    t_worker->frees++;
    change_style(model, 0);
    free_object(model->object);
    start_model(model);
}

// What Godot does when an object calls it in the middle of an edit or a read.
static void run_hook(void) {
    t_worker->hooks++;
    if (t_hook == 1) {
        // Frees the object itself. A new one may get its place, and the edit that still runs must not reach that.
        model_t made[3];
        change_style(t_current, 0);
        t_worker->frees++;
        free_object(t_current->object);
        for (int i = 0; i < 3; ++i) {
            start_model(&made[i]);
        }
        *t_current = made[0];
        free_object(made[1].object);
        free_object(made[2].object);
    } else if (t_hook == 2) {
        for (int i = 0; i < 4; ++i) {
            model_t *other = pick();
            if (other != t_current) {
                other->a = random_below(1000000);
                op(other->object, EDIT, other->a, 0);
                other->count += 5;
                op(other->object, ADD_BY_FIELD, 5, 0);
                check_model(other, "a number seen in a hook");
            }
        }
    } else {
        model_t *other = pick();
        if (other != t_current) {
            replace_object(other);
        }
    }
}

static void use_partner(model_t *model, int64_t value) {
    const int kind = random_below(2) ? EDIT_PARTNER : ADD_TO_PARTNER;
    const int64_t tag = op(model->object, READ_PARTNER, 0, 0);
    if (model->partner_kind == SHARED_PARTNER) {
        expect(tag, g_shared[model->partner].tag, "the tag of a shared partner");
        op(model->object, kind, value, 0);
        atomic_fetch_add(&g_shared_added[model->partner], value);
    } else if (atomic_load(&g_objects[model->partner].alive)) {
        expect(tag, (int64_t)model->partner * 7 + 1, "the tag of a partner");
    } else {
        t_worker->stale++;
        expect(tag, 0, "the tag of a freed partner");
        expect_errors(1, "reading a freed partner");
        op(model->object, kind, value, 0);
        expect_errors(1, "changing a freed partner");
    }
}

static void run_step(model_t *model) {
    object_t *object = model->object;
    const int64_t value = random_below(1000000);
    switch (random_below(16)) {
        case 0: case 1:
            model->a = value;
            expect(op(object, EDIT, value, 0), model->tag, "the tag in an edit");
            break;
        case 2:
            model->a = value;
            expect(op(object, EDIT_IN_PLACE, value, 0), model->tag, "the tag in an edit in place");
            break;
        case 3: case 4:
            model->count += value;
            expect(op(object, ADD_BY_FIELD, value, 0), model->tag, "the tag after a field method");
            break;
        case 5: {
            model_t *other = pick();
            if (other != model) {
                model->a = other->a = value;
                model->count++;
                other->count++;
                expect(op(object, EDIT_TWO, value, other->id), 0, "an edit in an edit");
                check_model(other, "a number after an edit in an edit");
            }
            break;
        }
        case 6:
            t_worker->traps++;
            op(object, TRAP_IN_EDIT, value, 0);
            expect_errors(1, "a trap in an edit");
            break;
        case 7:
            if (random_below(4) == 0) {
                t_worker->traps++;
                op(object, TRAP_IN_PLACE, value, 0);
                expect_errors(1, "a trap in an edit in place");
                change_style(model, 0);
                model->a = model->count = 0;
                model->partner_kind = NO_PARTNER;
                expect(op(object, GET_TAG, 0, 0), 0, "the tag after the values were lost");
                op(object, SET_TAG, model->tag, 0);
            }
            break;
        case 8:
            model->partner_kind = SHARED_PARTNER;
            model->partner = (uint64_t)random_below(SHARED_COUNT);
            op(object, SET_PARTNER, 0, g_shared[model->partner].id);
            break;
        case 9:
            model->partner_kind = OWN_PARTNER;
            model->partner = pick()->id;
            op(object, SET_PARTNER, 0, model->partner);
            break;
        case 10: case 11:
            if (model->partner_kind != NO_PARTNER) {
                use_partner(model, value);
            }
            break;
        case 12:
            model->count += value;
            expect(op(object, ADD_WHILE_READ, value, 0), model->count, "the count changed during a read");
            break;
        case 13: {
            const int kind = HOOK_IN_EDIT + (int)random_below(3);
            t_hook = 1 + (int)random_below(3);
            const uint64_t id = model->id;
            expect(op(object, kind, value, 0), 0, "a call with a hook");
            if (model->id == id && kind != HOOK_IN_READ) {
                model->a = value;
            }
            break;
        }
        case 14: {
            const int style = (int)random_below(MOCK_RESOURCE_COUNT);
            // `Tally.op` puts the highest bit back, which no i64 can carry as a positive number.
            const int64_t resource = style ? (int64_t)((MOCK_RESOURCE + 0x10 * (uint64_t)style) << 1 >> 1) : 0;
            op(object, random_below(2) ? KEEP_STYLE : EDIT_STYLE, resource, 0);
            change_style(model, style);
            break;
        }
        case 15:
            replace_object(model);
            break;
    }
    expect_errors(0, "a step");
    check_model(model, "a number after a step");
}

static void *run_mixed(void *worker) {
    t_worker = worker;
    for (long i = 0; i < g_own; ++i) {
        start_model(&t_worker->models[i]);
        if (i % 50 == 0) {
            sched_yield();
        }
    }
    for (long i = 0; i < g_steps; ++i) {
        t_current = pick();
        run_step(t_current);
        check_model(pick(), "a number of another object");
    }
    for (long i = 0; i < g_own; ++i) {
        check_model(&t_worker->models[i], "a number at the end");
    }
    return NULL;
}

static long voluntary_switches(void) {
    struct rusage usage;
    getrusage(RUSAGE_SELF, &usage);
    return usage.ru_nvcsw;
}

static void start_threads(void *(*body)(void *), worker_t *workers, pthread_t *threads) {
    for (int i = 0; i < g_threads; ++i) {
        workers[i].number = i;
        workers[i].random = g_seed * 1000003 + (uint64_t)i;
        workers[i].models = calloc((size_t)g_own, sizeof(model_t));
        assert(pthread_create(&threads[i], NULL, body, &workers[i]) == 0);
    }
}

static void run_threads(void *(*body)(void *), worker_t *workers) {
    pthread_t threads[MAX_THREADS];
    start_threads(body, workers, threads);
    for (int i = 0; i < g_threads; ++i) {
        assert(pthread_join(threads[i], NULL) == 0);
    }
}

static void test_mixed(void) {
    worker_t workers[MAX_THREADS] = {0}, main_worker = {.number = -1};
    t_worker = &main_worker;
    for (int i = 0; i < SHARED_COUNT; ++i) {
        start_model(&g_shared[i]);
    }
    run_threads(run_mixed, workers);
    t_worker = &main_worker;
    worker_t sum = {0};
    for (int i = 0; i < g_threads; ++i) {
        sum.traps += workers[i].traps;
        sum.stale += workers[i].stale;
        sum.hooks += workers[i].hooks;
        sum.frees += workers[i].frees;
        for (int r = 0; r < MOCK_RESOURCE_COUNT; ++r) {
            sum.references[r] += workers[i].references[r];
        }
    }
    for (int r = 1; r < MOCK_RESOURCE_COUNT; ++r) {
        expect(g_resource_references[r] - 1, sum.references[r], "the references to a resource");
    }
    for (int i = 0; i < SHARED_COUNT; ++i) {
        g_shared[i].count = g_shared_added[i];
        check_model(&g_shared[i], "a number of a shared object");
        free_object(g_shared[i].object);
    }
    for (int i = 0; i < g_threads; ++i) {
        for (long n = 0; n < g_own; ++n) {
            free_object(workers[i].models[n].object);
        }
        free(workers[i].models);
    }
    for (int r = 1; r < MOCK_RESOURCE_COUNT; ++r) {
        expect(g_resource_references[r], 1, "the references once all objects are gone");
    }
    printf("mixed, seed %lu: %ld objects, %ld traps, %ld calls on freed ones, %ld hooks, %ld frees, %ld switches\n",
        (unsigned long)g_seed, (long)(g_next_id - FIRST_ID), sum.traps, sum.stale, sum.hooks, sum.frees,
        voluntary_switches());
}

// What `Tally.page_op` does for each number.
enum { FREEZE, READ_PAGE, MISREAD_PAGE, SHARE_PAGE, TAKE_PAGE, DROP_PAGES };

static _Atomic int g_frozen_threads;

static int64_t page_op(const model_t *model, int64_t kind, int64_t value, uint64_t other_id) {
    return call_method(g_page_op, model->object, kind, value, other_id);
}

// `a` is the number of the object's page, or 0 if it has none.
static void check_page(const model_t *model) {
    if (model->a == 0) {
        page_op(model, READ_PAGE, 0, 0);
        expect_errors(1, "reading no page");
    } else {
        expect(page_op(model, READ_PAGE, 0, 0), model->a, "the page of an object");
    }
}

// Pages are made, read, given to other objects and to jobs, and dropped, while the main thread runs frames.
static void *run_frozen(void *worker) {
    t_worker = worker;
    for (long i = 0; i < g_own; ++i) {
        start_model(&t_worker->models[i]);
    }
    for (long i = 0; i < g_steps; ++i) {
        model_t *model = pick(), *other = pick();
        switch (random_below(12)) {
            case 0: case 1: case 2:
                // Jobs go wrong with number 1.
                model->a = 1 + random_below(random_below(4) ? 1000000 : 2);
                page_op(model, FREEZE, model->a, 0);
                break;
            case 3:
                page_op(model, MISREAD_PAGE, 0, 0);
                expect_errors(1, "an error in a read");
                t_worker->traps++;
                break;
            case 4: case 5: case 6:
                if (model->a != 0) {
                    page_op(model, SHARE_PAGE, 1 + random_below(20), 0);
                    t_worker->hooks++;
                }
                break;
            case 7: case 8:
                model->a = other->a;
                page_op(model, TAKE_PAGE, 0, other->id);
                break;
            case 9:
                model->a = 0;
                page_op(model, DROP_PAGES, 0, 0);
                break;
            case 10:
                replace_object(model);
                break;
            default:
                check_page(other);
        }
        expect_errors(0, "a step with pages");
        check_page(model);
    }
    for (long i = 0; i < g_own; ++i) {
        check_page(&t_worker->models[i]);
        free_object(t_worker->models[i].object);
    }
    atomic_fetch_sub(&g_frozen_threads, 1);
    return NULL;
}

static void test_frozen(void) {
    g_is_frozen_test = 1;
    worker_t workers[MAX_THREADS] = {0};
    pthread_t threads[MAX_THREADS];
    g_frozen_threads = g_threads;
    start_threads(run_frozen, workers, threads);
    while (atomic_load(&g_frozen_threads) > 0) {
        g_after_frame();
        sched_yield();
    }
    long traps = 0, jobs = 0;
    for (int i = 0; i < g_threads; ++i) {
        assert(pthread_join(threads[i], NULL) == 0);
        traps += workers[i].traps;
        jobs += workers[i].hooks;
        free(workers[i].models);
    }
    // The last jobs take well under a millisecond each.
    for (int i = 0; i < 200; ++i) {
        g_after_frame();
        nanosleep(&(struct timespec){0, 1000000}, NULL);
    }
    // Those of jobs, which the main thread hears of.
    const int errors = t_errors;
    t_errors = 0;
    expect(g_mixed_pages, 0, "jobs that found another page than theirs");
    printf("frozen, seed %lu: %ld errors in reads, %ld jobs, %d errors in jobs\n", (unsigned long)g_seed, traps, jobs, errors);
    expect(errors > 0 && errors < jobs, 1, "whether jobs went wrong");
}

static object_t **g_apart;

// Each thread has every g_threads-th object, made one after the other.
static void *run_apart(void *worker) {
    for (long round = 0; round < g_steps; ++round) {
        for (long i = ((worker_t *)worker)->number; i < g_own; i += g_threads) {
            op(g_apart[i], ADD_BY_FIELD, 1, 0);
        }
    }
    return NULL;
}

// Objects that only one thread uses must hardly ever make it wait, however many share Blood's boxes.
static void test_apart(void) {
    worker_t workers[MAX_THREADS] = {0};
    g_apart = calloc((size_t)g_own, sizeof(*g_apart));
    for (long i = 0; i < g_own; ++i) {
        g_apart[i] = make_object();
    }
    const long before = voluntary_switches();
    run_threads(run_apart, workers);
    const long switches = voluntary_switches() - before;
    for (long i = 0; i < g_own; ++i) {
        expect(op(g_apart[i], GET_COUNT, 0, 0), g_steps, "the count of an object only one thread used");
        free_object(g_apart[i]);
    }
    const long calls = g_own * g_steps;
    printf("apart: %d threads, %ld objects, %ld calls, %ld switches\n", g_threads, g_own, calls, switches);
    // Up to this many objects have a box each (gdblood_next_block_size). Of more, some share one, and a thread that
    // the system stops with a box open holds up whoever wants the same one.
    const long allowed = 100 + (g_own < 32000 ? calls / 10000 : calls / 100);
    if (switches > allowed) {
        report_bad("the threads waited for each other, more than %ld times", allowed);
    }
}

static void open_library(const char *path, GDExtensionInitialization *init) {
    void *library = dlopen(path, RTLD_NOW | RTLD_LOCAL);
    if (!library) {
        fprintf(stderr, "%s\n", dlerror());
        exit(2);
    }
    GDExtensionInitializationFunction start = NULL;
    *(void **)&start = dlsym(library, "gdblood_library_init");
    memset(init, 0, sizeof(*init));
    assert(start && start(stress_get_proc_address, library, init));
    for (int level = 0; level <= GDEXTENSION_INITIALIZATION_SCENE; ++level) {
        init->initialize(init->userdata, (GDExtensionInitializationLevel)level);
    }
    // This Godot does not know which engine class extends which, so some other classes complain.
    t_errors = 0;
    assert(g_tally[g_build].create_instance_func && g_op[g_build].ptrcall_func);
}

static void close_library(GDExtensionInitialization *init) {
    for (int level = GDEXTENSION_INITIALIZATION_SCENE; level >= 0; --level) {
        init->deinitialize(init->userdata, (GDExtensionInitializationLevel)level);
    }
}

static _Atomic int g_reload_step;

// Calls its objects all through a reload and frees some. A call that comes while a struct is moving is refused,
// or ends with an error after it added. So each knows the least an object can have, and how much more it may.
static void *run_through_reload(void *worker) {
    t_worker = worker;
    for (long i = 0; i < g_own; ++i) {
        start_model(&t_worker->models[i]);
    }
    atomic_fetch_add(&g_reload_step, 1);
    for (long calls = 0; atomic_load(&g_reload_step) <= g_threads || calls < 20 * g_own; ++calls) {
        model_t *model = &t_worker->models[calls % g_own];
        if (!model->object) {
            continue;
        }
        if (op(model->object, ADD_BY_FIELD, 1, 0) == model->tag) {
            model->count++;
        } else {
            model->a++;
        }
        t_errors = 0;
        // Of every four objects, one goes at some time.
        if (calls % g_own % 4 == 0 && random_below(20) == 0) {
            t_worker->frees++;
            free_object(model->object);
            model->object = NULL;
        }
    }
    return NULL;
}

// The main thread of Godot, while the others run.
static void replace_build(const char *second_library, GDExtensionInitialization *init) {
    while (atomic_load(&g_reload_step) < g_threads) {
        sched_yield();
    }
    g_reloading = 1;
    close_library(init);
    g_reloading = 0;
    g_build = 1;
    open_library(second_library, init);
    for (uint64_t id = FIRST_ID; id < atomic_load(&g_next_id); ++id) {
        object_t *object = &g_objects[id];
        if (!atomic_load(&object->alive) || !atomic_load(&object->is_tally)) {
            continue;
        }
        void *instance = g_tally[1].recreate_instance_func(g_tally[1].class_userdata, object);
        assert(instance);
        atomic_store(&object->instance, (uintptr_t)instance | 1);
        if (!atomic_load(&object->alive)) {
            free_struct(object);
        }
    }
    // The first call from this thread gives all of them their values back.
    model_t first;
    start_model(&first);
    free_object(first.object);
    atomic_fetch_add(&g_reload_step, 1);
}

static void test_reload_under_load(const char *second_library, GDExtensionInitialization *init) {
    worker_t workers[MAX_THREADS] = {0}, main_worker = {.number = -1};
    pthread_t threads[MAX_THREADS];
    t_worker = &main_worker;
    // Nobody calls these meanwhile, so all that they hold is known.
    model_t still[50];
    const int still_count = (int)(sizeof(still) / sizeof(still[0]));
    for (int i = 0; i < still_count; ++i) {
        start_model(&still[i]);
        for (int length = 0; length < i % 7; ++length) {
            still[i].a = 1000 * i + length;
            op(still[i].object, EDIT, still[i].a, 0);
        }
    }
    start_threads(run_through_reload, workers, threads);
    replace_build(second_library, init);
    for (int i = 0; i < still_count; ++i) {
        check_model(&still[i], "an object that waited for the reload");
        expect(op(still[i].object, GET_LENGTH, 0, 0), i % 7, "the length of its list");
        free_object(still[i].object);
    }
    long frees = 0, refused = 0, calls = 0;
    for (int i = 0; i < g_threads; ++i) {
        assert(pthread_join(threads[i], NULL) == 0);
    }
    for (int i = 0; i < g_threads; ++i) {
        frees += workers[i].frees;
        for (long n = 0; n < g_own; ++n) {
            const model_t *model = &workers[i].models[n];
            if (!model->object) {
                continue;
            }
            const int64_t count = op(model->object, GET_COUNT, 0, 0);
            if (count < model->count || count > model->count + model->a) {
                report_bad("a count after the reload is %ld, not %ld to %ld",
                    (long)count, (long)model->count, (long)(model->count + model->a));
            }
            expect(op(model->object, GET_TAG, 0, 0), model->tag, "the tag after the reload");
            expect(op(model->object, READ, 0, 0), 0, "an object that was called during the reload");
            // Else a call ended with an error after it added, and maybe before it put anything into the list, which is emptied at 41.
            if (count == model->count) {
                expect(op(model->object, GET_LENGTH, 0, 0), count % 41, "the length of the list of an object that was called");
            }
            calls += model->count;
            refused += model->a;
            free_object(model->object);
        }
        free(workers[i].models);
    }
    expect_errors(0, "the reload");
    printf("reload: %d threads, %ld objects each, %ld freed meanwhile, %ld calls, %ld refused\n",
        g_threads, g_own, frees, calls, refused);
}

static object_t *make_plain_object(void) {
    object_t *object = g_plain[g_build].create_instance_func(g_plain[g_build].class_userdata, 0);
    assert(object);
    return object;
}

static int64_t plain_op(object_t *object, int64_t kind, int64_t value) {
    return call_method(g_plain_op, object, kind, value, 0);
}

static object_t **g_plain_shared;
static long g_plain_shared_count;

static void *run_plain_worker(void *argument) {
    worker_t *me = argument;
    t_worker = me;
    uint64_t rng = g_seed ^ ((uint64_t)(me->number + 1) * 0x9e3779b97f4a7c15ULL);
    object_t **own = calloc((size_t)g_own, sizeof(*own));
    int64_t *expected = calloc((size_t)g_own, sizeof(*expected));
    assert(own && expected);
    for (long i = 0; i < g_own; ++i) {
        own[i] = make_plain_object();
    }
    for (long step = 0; step < g_steps; ++step) {
        rng = rng * 6364136223846793005ULL + 1442695040888963407ULL;
        const uint64_t pick = rng >> 32;
        if ((pick % 5) == 0 && g_plain_shared_count > 0) {
            object_t *target = g_plain_shared[pick % (uint64_t)g_plain_shared_count];
            const int64_t op_kind = (int64_t)((pick / 5) % 8);
            const int64_t res = plain_op(target, op_kind, 1);
            if (op_kind == 3 && res != 1) {
                report_bad("shared plain invariant broken");
            }
            t_errors = 0;
            continue;
        }
        const long idx = (long)(pick % (uint64_t)g_own);
        const int64_t op_kind = (int64_t)((pick / 7) % 9);
        if (op_kind == 0 || op_kind == 1) {
            const int64_t got = plain_op(own[idx], op_kind, 1);
            expected[idx] += 1;
            expect(got, expected[idx], "plain edit result");
        } else if (op_kind == 2) {
            const int64_t got = plain_op(own[idx], 2, 1);
            expected[idx] += 1;
            expect(got, expected[idx], "plain field change result");
        } else if (op_kind == 3) {
            expect(plain_op(own[idx], 3, 0), 1, "plain invariant");
        } else if (op_kind == 4) {
            plain_op(own[idx], 4, 0);
            t_errors = 0;
            expect(plain_op(own[idx], 8, 0), expected[idx], "plain kept value after trap_in_edit");
        } else if (op_kind == 5) {
            plain_op(own[idx], 5, 0);
            t_errors = 0;
            expected[idx] = 0;
            expect(plain_op(own[idx], 8, 0), 0, "plain restored default after trap_in_edit_in_place");
        } else if (op_kind == 6) {
            plain_op(own[idx], 6, 0);
            t_errors = 0;
            expect(plain_op(own[idx], 8, 0), expected[idx], "plain kept value after trap_in_read");
        } else if (op_kind == 7) {
            plain_op(own[idx], 7, 0);
            t_errors = 0;
            expect(plain_op(own[idx], 8, 0), expected[idx], "plain kept value after trap_in_change_field");
        } else {
            free_object(own[idx]);
            own[idx] = make_plain_object();
            expected[idx] = 0;
        }
    }
    for (long i = 0; i < g_own; ++i) {
        expect(plain_op(own[i], 3, 0), 1, "plain final invariant");
        free_object(own[i]);
    }
    free(own);
    free(expected);
    return NULL;
}

static void test_plain(void) {
    assert(g_plain[g_build].create_instance_func && g_plain_op[g_build].ptrcall_func);
    g_plain_shared_count = 8;
    g_plain_shared = calloc((size_t)g_plain_shared_count, sizeof(*g_plain_shared));
    assert(g_plain_shared);
    for (long i = 0; i < g_plain_shared_count; ++i) {
        g_plain_shared[i] = make_plain_object();
    }
    worker_t workers[MAX_THREADS] = {0};
    pthread_t threads[MAX_THREADS];
    for (int i = 0; i < g_threads; ++i) {
        workers[i].number = i;
        assert(pthread_create(&threads[i], NULL, run_plain_worker, &workers[i]) == 0);
    }
    for (int i = 0; i < g_threads; ++i) {
        assert(pthread_join(threads[i], NULL) == 0);
    }
    for (long i = 0; i < g_plain_shared_count; ++i) {
        if (plain_op(g_plain_shared[i], 3, 0) != 1) {
            report_bad("shared plain final invariant broken");
        }
        free_object(g_plain_shared[i]);
    }
    free(g_plain_shared);
    g_plain_shared = NULL;
    g_plain_shared_count = 0;
    printf("plain: %d threads, %ld objects each, %ld steps\n", g_threads, g_own, g_steps);
}

int main(int count, char **arguments) {
    if (count < 6 || (count < 7 && (strcmp(arguments[2], "mixed") == 0 || strcmp(arguments[2], "frozen") == 0 || strcmp(arguments[2], "plain") == 0))) {
        fprintf(stderr, "see the top of storage_stress_test.c\n");
        return 2;
    }
    const char *test = arguments[2];
    const int is_mixed = strcmp(test, "mixed") == 0, is_reload = strcmp(test, "reload") == 0,
        is_frozen = strcmp(test, "frozen") == 0, is_plain = strcmp(test, "plain") == 0,
        has_seed = is_mixed || is_frozen || is_plain;
    g_seed = has_seed ? strtoull(arguments[3], NULL, 10) : 1;
    g_threads = atoi(arguments[has_seed ? 4 : 3]);
    g_own = atol(arguments[has_seed ? 5 : 4]);
    g_steps = is_reload ? 0 : atol(arguments[has_seed ? 6 : 5]);
    assert(g_threads > 0 && g_threads <= MAX_THREADS && g_own > 0);
    g_objects = mmap(NULL, sizeof(object_t) * MAX_OBJECTS, PROT_READ | PROT_WRITE,
        MAP_PRIVATE | MAP_ANONYMOUS | MAP_NORESERVE, -1, 0);
    assert(g_objects != MAP_FAILED);
    for (int i = 0; i < MOCK_RESOURCE_COUNT; ++i) {
        g_resource_references[i] = 1;
    }
    GDExtensionInitialization init;
    open_library(arguments[1], &init);
    if (is_mixed) {
        test_mixed();
    } else if (is_frozen) {
        test_frozen();
    } else if (is_plain) {
        test_plain();
    } else if (is_reload) {
        test_reload_under_load(arguments[5], &init);
    } else {
        test_apart();
    }
    close_library(&init);
    return g_bad ? 1 : 0;
}
