// Copyright 2026 gdblood authors.
// Standalone C11 unit test harness for gdextension_dispatch.c using a mock
// Godot 4.8 GDExtensionInterfaceGetProcAddress table.

#define _POSIX_C_SOURCE 200809L  // For nanosleep and pthread_barrier_t.
#define _DEFAULT_SOURCE  // For _longjmp.

#include "author_lines.h"
#include "gdextension_dispatch.h"
#include "gdextension_interface.h"

#include <assert.h>
#include <stdatomic.h>
#include <math.h>
#include <pthread.h>
#include <sched.h>
#include <setjmp.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

#ifdef __APPLE__
// macOS has every part of pthread but this one.
typedef struct {
    pthread_mutex_t mutex;
    pthread_cond_t opens;
    unsigned size, waiting, round;
} pthread_barrier_t;

static int pthread_barrier_init(pthread_barrier_t *barrier, const void *options, unsigned size) {
    (void)options;
    *barrier = (pthread_barrier_t){PTHREAD_MUTEX_INITIALIZER, PTHREAD_COND_INITIALIZER, size, 0, 0};
    return 0;
}

static int pthread_barrier_wait(pthread_barrier_t *barrier) {
    pthread_mutex_lock(&barrier->mutex);
    const unsigned round = barrier->round;
    if (++barrier->waiting == barrier->size) {
        barrier->waiting = 0;
        barrier->round++;
        pthread_cond_broadcast(&barrier->opens);
    }
    while (round == barrier->round) {
        pthread_cond_wait(&barrier->opens, &barrier->mutex);
    }
    pthread_mutex_unlock(&barrier->mutex);
    return 0;
}

static int pthread_barrier_destroy(pthread_barrier_t *barrier) {
    pthread_cond_destroy(&barrier->opens);
    return pthread_mutex_destroy(&barrier->mutex);
}
#endif

static _Atomic int g_live_strings = 0;
static _Atomic int g_live_string_names = 0;
static _Atomic int g_live_variants = 0;
static _Atomic int g_get_method_bind_calls = 0;
static int g_register_class_calls = 0;
static GDExtensionClassCreateInstance3 g_last_create_fn = NULL;
static GDExtensionClassCreationInfo6 g_last_class_info;
static GDExtensionClassMethodCall g_last_method_call_fn = NULL;
static void *g_last_instance = NULL;
static int g_objects_destroyed = 0;
static int g_signals_sent = 0;
static int64_t g_last_notification = 0;
static char g_last_error[2048];
static char g_last_error_function[256];
static GDExtensionClassMethodPtrCall g_last_method_ptrcall_fn = NULL;
static uint32_t g_last_default_arg_count = 0;
static int g_ptrcall_cb_invocations = 0;
static _Atomic int g_error_reports = 0;
static _Atomic int g_ptrcalls = 0;
static int g_nested_call_ok = 0;

// Objects are their address, which is also their instance id: a node, and resources that count
// the references Variants hold.
#define MOCK_NODE 0x1000
// With the bit that Godot sets in the id of every RefCounted object.
#define MOCK_RESOURCE 0x8000000000004000u
#define MOCK_RESOURCE_COUNT 64
static _Atomic int g_resource_references[MOCK_RESOURCE_COUNT];
static int g_node_freed = 0;

static _Atomic int *mock_references(const void *object) {
    uintptr_t index = ((uintptr_t)object - MOCK_RESOURCE) / 0x10;
    return (uintptr_t)object >= MOCK_RESOURCE && index < MOCK_RESOURCE_COUNT ? &g_resource_references[index] : NULL;
}
// What `set_meta` gave each resource. It goes with the last reference.
static gdblood_variant_t g_resource_meta[MOCK_RESOURCE_COUNT];
static void mock_variant_destroy(GDExtensionVariantPtr p_self);
static void mock_reference(const void *object, int change) {
    _Atomic int *references = mock_references(object);
    if (references) {
        assert(*references > 0);
        if (atomic_fetch_add(references, change) + change == 0) {
            mock_variant_destroy(&g_resource_meta[references - g_resource_references]);
        }
    }
}
static _Atomic int g_objects_looked_up;
static GDExtensionObjectPtr mock_get_instance_from_id(GDObjectInstanceID id) {
    g_objects_looked_up++;
    void *object = (void *)(uintptr_t)id;
    const _Atomic int *references = mock_references(object);
    return (id == MOCK_NODE && g_node_freed) || (references && *references == 0) ? NULL : object;
}
static GDObjectInstanceID mock_get_instance_id(GDExtensionConstObjectPtr object) {
    return (GDObjectInstanceID)(uintptr_t)object;
}

// Interned mock StringName table so pointer identity matches Godot 4.8 semantics.
#define MOCK_SN_CAP 4096
static pthread_mutex_t g_sn_lock = PTHREAD_MUTEX_INITIALIZER;
static char g_sn_table[MOCK_SN_CAP][256];
static int g_sn_count = 0;

// Stands in for Array (items) and PackedByteArray (bytes).
typedef struct {
    gdblood_variant_t *items;  // As far apart as Godot's, because gdblood moves them as bytes.
    int64_t count;
    uint8_t *bytes;
    int64_t byte_count;
    _Atomic int others;  // How many variants share it, besides the first.
} mock_list_t;

typedef struct {
    int32_t type;
    union {
        mock_list_t *list;
        GDExtensionBool b;
        int64_t i64;
        double f64;
        float v[4];
        void *obj;
        char *str;
    } data;
} mock_variant_t;

static void mock_get_godot_version2(GDExtensionGodotVersion2 *r_ver) {
    r_ver->major = 4;
    r_ver->minor = 8;
    r_ver->patch = 0;
    r_ver->hex = 0x040800;
    r_ver->status = "stable";
    r_ver->build = "mock";
    r_ver->hash = "0000000";
    r_ver->timestamp = 0;
    r_ver->string = "Godot Engine v4.8.0.mock";
}

static char g_last_warning[1024];
static _Atomic int g_warnings = 0;

static void (*g_in_print)(void) = NULL;  // As a `Logger` of the game would do.
static void mock_print_error(
    const char *p_desc, const char *p_func, const char *p_file, int32_t p_line, GDExtensionBool p_notify) {
    (void)p_file; (void)p_line; (void)p_notify;
    snprintf(g_last_error, sizeof(g_last_error), "%s", p_desc);
    snprintf(g_last_error_function, sizeof(g_last_error_function), "%s", p_func);
    g_error_reports++;
    if (g_in_print) {
        void (*in_print)(void) = g_in_print;
        g_in_print = NULL;
        in_print();
    }
}

static void mock_print_warning(
    const char *p_desc, const char *p_func, const char *p_file, int32_t p_line, GDExtensionBool p_notify) {
    (void)p_func; (void)p_file; (void)p_line; (void)p_notify;
    snprintf(g_last_warning, sizeof(g_last_warning), "%s", p_desc);
    g_warnings++;
}

static void *mock_mem_alloc2(size_t p_bytes, GDExtensionBool p_pad_align) {
    (void)p_pad_align;
    return calloc(1, p_bytes);
}

static void mock_mem_free2(void *p_ptr, GDExtensionBool p_pad_align) {
    (void)p_pad_align;
    free(p_ptr);
}

static GDExtensionInt mock_string_new_utf8(GDExtensionUninitializedStringPtr r_dest, const char *p_contents, GDExtensionInt p_size) {
    char *copy = (char *)malloc((size_t)p_size + 1);
    assert(copy != NULL);
    if (p_size > 0 && p_contents) {
        memcpy(copy, p_contents, (size_t)p_size);
    }
    copy[p_size] = '\0';
    memcpy(r_dest, &copy, sizeof(copy));
    g_live_strings++;
    return 0;
}

static void mock_destroy_string(GDExtensionTypePtr p_self) {
    char *s = NULL;
    memcpy(&s, p_self, sizeof(s));
    if (s) {
        free(s);
        s = NULL;
        memcpy(p_self, &s, sizeof(s));
        g_live_strings--;
    }
}

static GDExtensionInt mock_string_to_utf8(GDExtensionConstStringPtr p_self, char *r_text, GDExtensionInt p_max_len) {
    const char *s = NULL;
    memcpy(&s, p_self, sizeof(s));
    if (!s) {
        return 0;
    }
    size_t len = strlen(s);
    if (r_text && p_max_len > 0) {
        size_t n = len < (size_t)p_max_len ? len : (size_t)p_max_len;
        memcpy(r_text, s, n);
        return (GDExtensionInt)n;
    }
    return (GDExtensionInt)len;
}

static _Atomic int g_string_names_made = 0;
static void mock_string_name_new_utf8(
    GDExtensionUninitializedStringNamePtr r_dest, const char *p_contents, GDExtensionInt p_size) {
    size_t n = p_size < 255 ? (size_t)p_size : 255;
    char *entry = NULL;
    pthread_mutex_lock(&g_sn_lock);
    for (int i = 0; i < g_sn_count; ++i) {
        if (strlen(g_sn_table[i]) == n && memcmp(g_sn_table[i], p_contents, n) == 0) {
            entry = g_sn_table[i];
            break;
        }
    }
    if (!entry) {
        assert(g_sn_count < MOCK_SN_CAP);
        entry = g_sn_table[g_sn_count++];
        memcpy(entry, p_contents, n);
        entry[n] = '\0';
    }
    memcpy(r_dest, &entry, sizeof(entry));
    g_live_string_names++;
    g_string_names_made++;
    pthread_mutex_unlock(&g_sn_lock);
}

static void mock_destroy_string_name(GDExtensionTypePtr p_self) {
    void *p = NULL;
    memcpy(&p, p_self, sizeof(p));
    if (p) {
        p = NULL;
        memcpy(p_self, &p, sizeof(p));
        pthread_mutex_lock(&g_sn_lock);
        g_live_string_names--;
        pthread_mutex_unlock(&g_sn_lock);
    }
}

static mock_variant_t *mock_var_alloc(GDExtensionUninitializedVariantPtr r_dest, int32_t type) {
    mock_variant_t *mv = (mock_variant_t *)calloc(1, sizeof(mock_variant_t));
    assert(mv != NULL);
    mv->type = type;
    memcpy(r_dest, &mv, sizeof(mv));
    g_live_variants++;
    return mv;
}

static _Atomic int g_live_lists = 0;

static uint8_t mock_is_list(int32_t type) {
    return type == GDEXTENSION_VARIANT_TYPE_ARRAY || type == GDEXTENSION_VARIANT_TYPE_DICTIONARY ||
        type == GDEXTENSION_VARIANT_TYPE_PACKED_BYTE_ARRAY || type == GDEXTENSION_VARIANT_TYPE_PACKED_INT32_ARRAY ||
        type == GDEXTENSION_VARIANT_TYPE_PACKED_INT64_ARRAY;
}
static void mock_variant_new_copy(GDExtensionUninitializedVariantPtr r_dest, GDExtensionConstVariantPtr p_src);
static void mock_variant_destroy(GDExtensionVariantPtr p_self);

static mock_list_t *mock_list_new(void) {
    mock_list_t *list = (mock_list_t *)calloc(1, sizeof(*list));
    assert(list != NULL);
    g_live_lists++;
    return list;
}
static void mock_list_append(mock_list_t *list, const void *variant) {
    list->items = (gdblood_variant_t *)realloc(list->items, (size_t)(list->count + 1) * sizeof(gdblood_variant_t));
    assert(list->items != NULL);
    mock_variant_new_copy(&list->items[list->count++], variant);
}
static mock_list_t *mock_list_copy(const mock_list_t *src) {
    mock_list_t *list = mock_list_new();
    for (int64_t i = 0; src && i < src->count; ++i) {
        mock_list_append(list, &src->items[i]);
    }
    if (src && src->byte_count > 0) {
        list->bytes = (uint8_t *)malloc((size_t)src->byte_count);
        assert(list->bytes != NULL);
        memcpy(list->bytes, src->bytes, (size_t)src->byte_count);
        list->byte_count = src->byte_count;
    }
    return list;
}
static void mock_list_free(mock_list_t *list) {
    if (list && list->others-- == 0) {
        for (int64_t i = 0; i < list->count; ++i) {
            mock_variant_destroy(&list->items[i]);
        }
        free(list->items);
        free(list->bytes);
        free(list);
        g_live_lists--;
    }
}

static void mock_variant_new_nil(GDExtensionUninitializedVariantPtr r_dest) {
    (void)mock_var_alloc(r_dest, GDEXTENSION_VARIANT_TYPE_NIL);
}

static void mock_variant_new_copy(GDExtensionUninitializedVariantPtr r_dest, GDExtensionConstVariantPtr p_src) {
    const mock_variant_t *src = NULL;
    memcpy(&src, p_src, sizeof(src));
    mock_variant_t *dst = mock_var_alloc(r_dest, src ? src->type : GDEXTENSION_VARIANT_TYPE_NIL);
    if (src) {
        dst->data = src->data;
        if (src->type == GDEXTENSION_VARIANT_TYPE_OBJECT) {
            mock_reference(src->data.obj, 1);
        }
        if (src->type == GDEXTENSION_VARIANT_TYPE_ARRAY || src->type == GDEXTENSION_VARIANT_TYPE_DICTIONARY) {
            // In Godot the copies of these are the same list.
            if (src->data.list) {
                src->data.list->others++;
            }
        } else if (mock_is_list(src->type)) {
            dst->data.list = mock_list_copy(src->data.list);
        }
        if ((src->type == GDEXTENSION_VARIANT_TYPE_STRING || src->type == GDEXTENSION_VARIANT_TYPE_STRING_NAME) && src->data.str) {
            size_t len = strlen(src->data.str);
            dst->data.str = (char *)malloc(len + 1);
            memcpy(dst->data.str, src->data.str, len + 1);
        }
    }
}

// Runs once, in the middle of destroying a value, as when that frees an object of a Blood class.
static void (*g_on_variant_destroy)(void);

static void mock_variant_destroy(GDExtensionVariantPtr p_self) {
    if (g_on_variant_destroy) {
        void (*run)(void) = g_on_variant_destroy;
        g_on_variant_destroy = NULL;
        run();
    }
    mock_variant_t *mv = NULL;
    memcpy(&mv, p_self, sizeof(mv));
    if (mv) {
        if ((mv->type == GDEXTENSION_VARIANT_TYPE_STRING || mv->type == GDEXTENSION_VARIANT_TYPE_STRING_NAME) && mv->data.str) {
            free(mv->data.str);
        }
        if (mock_is_list(mv->type)) {
            mock_list_free(mv->data.list);
        }
        if (mv->type == GDEXTENSION_VARIANT_TYPE_OBJECT) {
            mock_reference(mv->data.obj, -1);
        }
        free(mv);
        mv = NULL;
        memcpy(p_self, &mv, sizeof(mv));
        g_live_variants--;
    }
}

static GDExtensionVariantType mock_variant_get_type(GDExtensionConstVariantPtr p_self) {
    const mock_variant_t *mv = NULL;
    memcpy(&mv, p_self, sizeof(mv));
    return mv ? (GDExtensionVariantType)mv->type : GDEXTENSION_VARIANT_TYPE_NIL;
}

static void mock_from_bool(GDExtensionUninitializedVariantPtr r_dest, GDExtensionTypePtr p_src) {
    mock_variant_t *mv = mock_var_alloc(r_dest, GDEXTENSION_VARIANT_TYPE_BOOL);
    mv->data.b = *(const GDExtensionBool *)p_src;
}
static void mock_to_bool(GDExtensionTypePtr r_dest, GDExtensionVariantPtr p_src) {
    const mock_variant_t *mv = NULL; memcpy(&mv, p_src, sizeof(mv));
    *(GDExtensionBool *)r_dest = mv ? mv->data.b : 0;
}
static void mock_from_int(GDExtensionUninitializedVariantPtr r_dest, GDExtensionTypePtr p_src) {
    mock_variant_t *mv = mock_var_alloc(r_dest, GDEXTENSION_VARIANT_TYPE_INT);
    mv->data.i64 = *(const int64_t *)p_src;
}
static void mock_to_int(GDExtensionTypePtr r_dest, GDExtensionVariantPtr p_src) {
    const mock_variant_t *mv = NULL; memcpy(&mv, p_src, sizeof(mv));
    // Godot converts between number types here.
    *(int64_t *)r_dest = !mv ? 0 : mv->type == GDEXTENSION_VARIANT_TYPE_FLOAT ? (int64_t)mv->data.f64 : mv->data.i64;
}
static void mock_from_float(GDExtensionUninitializedVariantPtr r_dest, GDExtensionTypePtr p_src) {
    mock_variant_t *mv = mock_var_alloc(r_dest, GDEXTENSION_VARIANT_TYPE_FLOAT);
    mv->data.f64 = *(const double *)p_src;
}
static void mock_to_float(GDExtensionTypePtr r_dest, GDExtensionVariantPtr p_src) {
    const mock_variant_t *mv = NULL; memcpy(&mv, p_src, sizeof(mv));
    *(double *)r_dest = mv ? mv->data.f64 : 0.0;
}
static void mock_from_string(GDExtensionUninitializedVariantPtr r_dest, GDExtensionTypePtr p_src) {
    mock_variant_t *mv = mock_var_alloc(r_dest, GDEXTENSION_VARIANT_TYPE_STRING);
    const char *s = NULL; memcpy(&s, p_src, sizeof(s));
    if (s) {
        size_t len = strlen(s);
        mv->data.str = (char *)malloc(len + 1);
        memcpy(mv->data.str, s, len + 1);
    }
}
static void mock_to_string(GDExtensionTypePtr r_dest, GDExtensionVariantPtr p_src) {
    const mock_variant_t *mv = NULL; memcpy(&mv, p_src, sizeof(mv));
    const char *s = (mv && mv->data.str) ? mv->data.str : "";
    mock_string_new_utf8(r_dest, s, (GDExtensionInt)strlen(s));
}
static void mock_from_string_name(GDExtensionUninitializedVariantPtr r_dest, GDExtensionTypePtr p_src) {
    mock_variant_t *mv = mock_var_alloc(r_dest, GDEXTENSION_VARIANT_TYPE_STRING_NAME);
    const char *s = NULL; memcpy(&s, p_src, sizeof(s));
    if (s) {
        size_t len = strlen(s);
        mv->data.str = (char *)malloc(len + 1);
        memcpy(mv->data.str, s, len + 1);
    }
}
static void mock_to_string_name(GDExtensionTypePtr r_dest, GDExtensionVariantPtr p_src) {
    const mock_variant_t *mv = NULL; memcpy(&mv, p_src, sizeof(mv));
    const char *s = (mv && mv->data.str) ? mv->data.str : "";
    mock_string_name_new_utf8(r_dest, s, (GDExtensionInt)strlen(s));
}
static void mock_from_vec2(GDExtensionUninitializedVariantPtr r_dest, GDExtensionTypePtr p_src) {
    mock_variant_t *mv = mock_var_alloc(r_dest, GDEXTENSION_VARIANT_TYPE_VECTOR2);
    memcpy(mv->data.v, p_src, sizeof(float) * 2);
}
static void mock_from_vec2i(GDExtensionUninitializedVariantPtr r_dest, GDExtensionTypePtr p_src) {
    mock_variant_t *mv = mock_var_alloc(r_dest, GDEXTENSION_VARIANT_TYPE_VECTOR2I);
    memcpy(mv->data.v, p_src, sizeof(int32_t) * 2);
}
static void mock_to_vec2(GDExtensionTypePtr r_dest, GDExtensionVariantPtr p_src) {
    const mock_variant_t *mv = NULL; memcpy(&mv, p_src, sizeof(mv));
    if (mv) { memcpy(r_dest, mv->data.v, sizeof(float) * 2); }
}
static void mock_from_vec3(GDExtensionUninitializedVariantPtr r_dest, GDExtensionTypePtr p_src) {
    mock_variant_t *mv = mock_var_alloc(r_dest, GDEXTENSION_VARIANT_TYPE_VECTOR3);
    memcpy(mv->data.v, p_src, sizeof(float) * 3);
}
static void mock_to_vec3(GDExtensionTypePtr r_dest, GDExtensionVariantPtr p_src) {
    const mock_variant_t *mv = NULL; memcpy(&mv, p_src, sizeof(mv));
    if (mv) { memcpy(r_dest, mv->data.v, sizeof(float) * 3); }
}
static void mock_from_color(GDExtensionUninitializedVariantPtr r_dest, GDExtensionTypePtr p_src) {
    mock_variant_t *mv = mock_var_alloc(r_dest, GDEXTENSION_VARIANT_TYPE_COLOR);
    memcpy(mv->data.v, p_src, sizeof(float) * 4);
}
static void mock_to_color(GDExtensionTypePtr r_dest, GDExtensionVariantPtr p_src) {
    const mock_variant_t *mv = NULL; memcpy(&mv, p_src, sizeof(mv));
    if (mv) { memcpy(r_dest, mv->data.v, sizeof(float) * 4); }
}
static void mock_from_object(GDExtensionUninitializedVariantPtr r_dest, GDExtensionTypePtr p_src) {
    mock_variant_t *mv = mock_var_alloc(r_dest, GDEXTENSION_VARIANT_TYPE_OBJECT);
    memcpy(&mv->data.obj, p_src, sizeof(void *));
    mock_reference(mv->data.obj, 1);
}
static void mock_to_object(GDExtensionTypePtr r_dest, GDExtensionVariantPtr p_src) {
    const mock_variant_t *mv = NULL; memcpy(&mv, p_src, sizeof(mv));
    void *obj = mv ? mv->data.obj : NULL;
    memcpy(r_dest, &obj, sizeof(void *));
}

static GDObjectInstanceID mock_variant_get_object_id(GDExtensionConstVariantPtr p_self) {
    const mock_variant_t *mv = NULL; memcpy(&mv, p_self, sizeof(mv));
    return mv && mv->type == GDEXTENSION_VARIANT_TYPE_OBJECT ? mock_get_instance_id(mv->data.obj) : 0;
}

static void mock_new_list(GDExtensionUninitializedTypePtr r_dest, const GDExtensionConstTypePtr *p_args) {
    (void)p_args;
    mock_list_t *list = mock_list_new();
    memcpy(r_dest, &list, sizeof(list));
}
static void mock_destroy_list(GDExtensionTypePtr p_self) {
    mock_list_t *list = NULL;
    memcpy(&list, p_self, sizeof(list));
    mock_list_free(list);
    list = NULL;
    memcpy(p_self, &list, sizeof(list));
}
static void mock_from_array(GDExtensionUninitializedVariantPtr r_dest, GDExtensionTypePtr p_src) {
    mock_list_t *list = NULL;
    memcpy(&list, p_src, sizeof(list));
    mock_var_alloc(r_dest, GDEXTENSION_VARIANT_TYPE_ARRAY)->data.list = mock_list_copy(list);
}
static void mock_from_packed_byte(GDExtensionUninitializedVariantPtr r_dest, GDExtensionTypePtr p_src) {
    mock_list_t *list = NULL;
    memcpy(&list, p_src, sizeof(list));
    mock_var_alloc(r_dest, GDEXTENSION_VARIANT_TYPE_PACKED_BYTE_ARRAY)->data.list = mock_list_copy(list);
}
static void mock_from_packed_f32(GDExtensionUninitializedVariantPtr r_dest, GDExtensionTypePtr p_src) {
    mock_list_t *list = NULL;
    memcpy(&list, p_src, sizeof(list));
    mock_var_alloc(r_dest, GDEXTENSION_VARIANT_TYPE_PACKED_FLOAT32_ARRAY)->data.list = mock_list_copy(list);
}
static void mock_to_array(GDExtensionTypePtr r_dest, GDExtensionVariantPtr p_src) {
    const mock_variant_t *mv = NULL; memcpy(&mv, p_src, sizeof(mv));
    mock_list_t *list = mock_list_copy(mv->data.list);
    memcpy(r_dest, &list, sizeof(list));
}
static GDExtensionPtrConstructor mock_get_constructor(GDExtensionVariantType t, int32_t index) {
    return (t == GDEXTENSION_VARIANT_TYPE_ARRAY ||
            t == GDEXTENSION_VARIANT_TYPE_PACKED_BYTE_ARRAY ||
            t == GDEXTENSION_VARIANT_TYPE_PACKED_FLOAT32_ARRAY) && index == 0
        ? mock_new_list : NULL;
}
static void mock_variant_construct(
    GDExtensionVariantType t, GDExtensionUninitializedVariantPtr r_base,
    const GDExtensionConstVariantPtr *args, int32_t argc, GDExtensionCallError *r_error) {
    (void)args;
    assert(argc == 0 && (mock_is_list(t) || t == GDEXTENSION_VARIANT_TYPE_CALLABLE));
    mock_variant_t *made = mock_var_alloc(r_base, t);
    if (mock_is_list(t)) {
        made->data.list = mock_list_new();
    }
    r_error->error = GDEXTENSION_CALL_OK;
}
// What an extension keeps in the metadata of the `Engine` singleton.
static GDExtensionBool g_has_engine_meta = 0;
static uint8_t g_told_kind = 0;  // Whether the right kind of build was told.
static gdblood_variant_t g_engine_meta;
static void mock_answered_job(int64_t result);
// A dictionary is a list of keys and values in turn. Returns the place of the key, or -1.
static int64_t mock_find_key(const mock_variant_t *self, GDExtensionConstVariantPtr p_key) {
    const mock_variant_t *key = NULL;
    memcpy(&key, p_key, sizeof(key));
    const uint8_t is_text = key->type == GDEXTENSION_VARIANT_TYPE_STRING || key->type == GDEXTENSION_VARIANT_TYPE_STRING_NAME;
    for (int64_t i = 0; self && self->type == GDEXTENSION_VARIANT_TYPE_DICTIONARY && i < self->data.list->count; i += 2) {
        const mock_variant_t *found = NULL;
        memcpy(&found, &self->data.list->items[i], sizeof(found));
        const uint8_t found_text =
            found->type == GDEXTENSION_VARIANT_TYPE_STRING || found->type == GDEXTENSION_VARIANT_TYPE_STRING_NAME;
        if (is_text != found_text) {
            continue;
        }
        if (is_text ? strcmp(found->data.str, key->data.str) == 0
                    : found->type == GDEXTENSION_VARIANT_TYPE_INT && found->data.i64 == key->data.i64) {
            return i;
        }
    }
    return -1;
}
static uint8_t g_has_main_loop = 0;
static GDExtensionBool g_mock_is_editor = 1;
static const char *g_mock_display_name = "x11";
static GDExtensionBool g_mock_has_play_server = 0;
static GDExtensionBool g_mock_has_pins_attached = 0;
static GDExtensionBool g_mock_is_scene_tree = 1;
static GDExtensionBool g_mock_root_has_pins_node = 0;
static GDExtensionBool g_mock_os_is_debug = 1;
static GDExtensionBool g_mock_os_has_playtest = 0;
static GDExtensionBool g_mock_res_exists = 1;
static int g_mock_res_exists_calls = 0;
static int g_mock_res_load_calls = 0;
static int g_mock_overlay_new_calls = 0;
static int g_mock_overlay_set_name_calls = 0;
static int g_mock_root_add_child_calls = 0;
static char g_mock_overlay_name[64] = {0};
static void mock_variant_call(
    GDExtensionVariantPtr p_self, GDExtensionConstStringNamePtr p_method,
    const GDExtensionConstVariantPtr *args, GDExtensionInt argc,
    GDExtensionUninitializedVariantPtr r_return, GDExtensionCallError *r_error) {
    const char *method = NULL;
    memcpy(&method, p_method, sizeof(method));
    mock_variant_t *self = NULL;
    memcpy(&self, p_self, sizeof(self));
    r_error->error = GDEXTENSION_CALL_OK;
    if (strcmp(method, "call") == 0) {
        const mock_variant_t *result = NULL;
        memcpy(&result, args[0], sizeof(result));
        assert(argc == 1);
        mock_answered_job(result->data.i64);
        mock_variant_new_nil(r_return);
    } else if (strcmp(method, "set_meta") == 0 && self && self->type == GDEXTENSION_VARIANT_TYPE_OBJECT && mock_references(self->data.obj)) {
        assert(argc == 2);
        mock_variant_new_copy(&g_resource_meta[mock_references(self->data.obj) - g_resource_references], args[1]);
        mock_variant_new_nil(r_return);
    } else if (strcmp(method, "get_meta") == 0 && self && self->type == GDEXTENSION_VARIANT_TYPE_OBJECT && mock_references(self->data.obj)) {
        mock_variant_new_copy(r_return, &g_resource_meta[mock_references(self->data.obj) - g_resource_references]);
    } else if (strcmp(method, "set_meta") == 0 && mock_variant_get_type(args[1]) == GDEXTENSION_VARIANT_TYPE_STRING) {
        const mock_variant_t *kind = NULL;
        memcpy(&kind, args[1], sizeof(kind));
#ifdef __OPTIMIZE__
        g_told_kind = strcmp(kind->data.str, "release") == 0;
#else
        g_told_kind = strcmp(kind->data.str, "debug") == 0;
#endif
        mock_variant_new_nil(r_return);
    } else if ((strcmp(method, "has_meta") == 0 || strcmp(method, "set_meta") == 0 || strcmp(method, "get_meta") == 0 || strcmp(method, "remove_meta") == 0) &&
               argc >= 1 && mock_variant_get_type(args[0]) == GDEXTENSION_VARIANT_TYPE_STRING_NAME) {
        const mock_variant_t *key = NULL;
        memcpy(&key, args[0], sizeof(key));
        const char *kname = key && key->data.str ? key->data.str : "";
        if (strcmp(kname, "gdblood_play_server") == 0) {
            if (strcmp(method, "has_meta") == 0) {
                mock_from_bool(r_return, &g_mock_has_play_server);
            } else {
                mock_variant_new_nil(r_return);
            }
        } else if (strcmp(kname, "gdblood_playtest_pins_attached") == 0) {
            if (strcmp(method, "has_meta") == 0) {
                mock_from_bool(r_return, &g_mock_has_pins_attached);
            } else if (strcmp(method, "set_meta") == 0 && argc == 2) {
                const mock_variant_t *val = NULL;
                memcpy(&val, args[1], sizeof(val));
                g_mock_has_pins_attached = val ? val->data.b : 0;
                mock_variant_new_nil(r_return);
            } else {
                g_mock_has_pins_attached = 0;
                mock_variant_new_nil(r_return);
            }
        } else if (strcmp(kname, "gdblood_script_behaviour") == 0 || strcmp(kname, "gdblood_script_generation") == 0) {
            static int64_t s_script_meta[2];
            const int slot = strcmp(kname, "gdblood_script_generation") == 0 ? 1 : 0;
            if (strcmp(method, "set_meta") == 0 && argc == 2) {
                const mock_variant_t *val = NULL;
                memcpy(&val, args[1], sizeof(val));
                s_script_meta[slot] = val ? val->data.i64 : 0;
                mock_variant_new_nil(r_return);
            } else if (strcmp(method, "get_meta") == 0) {
                mock_from_int(r_return, &s_script_meta[slot]);
            } else {
                s_script_meta[slot] = 0;
                mock_variant_new_nil(r_return);
            }
        } else if (strcmp(method, "has_meta") == 0) {
            mock_from_bool(r_return, &g_has_engine_meta);
        } else if (strcmp(method, "set_meta") == 0) {
            assert(argc == 2 && !g_has_engine_meta);
            g_has_engine_meta = 1;
            mock_variant_new_copy(&g_engine_meta, args[1]);
            mock_variant_new_nil(r_return);
        } else if (strcmp(method, "get_meta") == 0) {
            mock_variant_new_copy(r_return, &g_engine_meta);
        } else {
            g_has_engine_meta = 0;
            mock_variant_destroy(&g_engine_meta);
            mock_variant_new_nil(r_return);
        }
    } else if (strcmp(method, "get_name") == 0) {
        mock_var_alloc(r_return, GDEXTENSION_VARIANT_TYPE_STRING)->data.str = strdup(g_mock_display_name);
    } else if (strcmp(method, "is_class") == 0) {
        mock_from_bool(r_return, &g_mock_is_scene_tree);
    } else if (strcmp(method, "get_root") == 0) {
        mock_var_alloc(r_return, GDEXTENSION_VARIANT_TYPE_OBJECT)->data.obj = (void *)(uintptr_t)0x3100;
    } else if (strcmp(method, "has_node") == 0) {
        mock_from_bool(r_return, &g_mock_root_has_pins_node);
    } else if (strcmp(method, "is_debug_build") == 0) {
        mock_from_bool(r_return, &g_mock_os_is_debug);
    } else if (strcmp(method, "has_feature") == 0) {
        const mock_variant_t *feat = NULL;
        memcpy(&feat, args[0], sizeof(feat));
        GDExtensionBool ok = feat && feat->data.str && strcmp(feat->data.str, "playtest") == 0 && g_mock_os_has_playtest;
        mock_from_bool(r_return, &ok);
    } else if (strcmp(method, "exists") == 0) {
        g_mock_res_exists_calls++;
        mock_from_bool(r_return, &g_mock_res_exists);
    } else if (strcmp(method, "load") == 0) {
        g_mock_res_load_calls++;
        mock_var_alloc(r_return, GDEXTENSION_VARIANT_TYPE_OBJECT)->data.obj = (void *)(uintptr_t)0x3200;
    } else if (strcmp(method, "new") == 0) {
        g_mock_overlay_new_calls++;
        mock_var_alloc(r_return, GDEXTENSION_VARIANT_TYPE_OBJECT)->data.obj = (void *)(uintptr_t)0x3300;
    } else if (strcmp(method, "set_name") == 0) {
        g_mock_overlay_set_name_calls++;
        const mock_variant_t *nm = NULL;
        memcpy(&nm, args[0], sizeof(nm));
        snprintf(g_mock_overlay_name, sizeof(g_mock_overlay_name), "%s", nm && nm->data.str ? nm->data.str : "");
        mock_variant_new_nil(r_return);
    } else if (strcmp(method, "add_child") == 0) {
        g_mock_root_add_child_calls++;
        mock_variant_new_nil(r_return);
    } else if (strcmp(method, "set_meta") == 0) {
        assert(argc == 2 && !g_has_engine_meta);
        g_has_engine_meta = 1;
        mock_variant_new_copy(&g_engine_meta, args[1]);
        mock_variant_new_nil(r_return);
    } else if (strcmp(method, "has_meta") == 0) {
        mock_from_bool(r_return, &g_has_engine_meta);
    } else if (strcmp(method, "get_meta") == 0) {
        mock_variant_new_copy(r_return, &g_engine_meta);
    } else if (strcmp(method, "remove_meta") == 0) {
        g_has_engine_meta = 0;
        mock_variant_destroy(&g_engine_meta);
        mock_variant_new_nil(r_return);
    } else if (strcmp(method, "keys") == 0) {
        mock_list_t *keys = mock_list_new();
        for (int64_t i = 0; i < self->data.list->count; i += 2) {
            mock_list_append(keys, &self->data.list->items[i]);
        }
        mock_var_alloc(r_return, GDEXTENSION_VARIANT_TYPE_ARRAY)->data.list = keys;
    } else if (strcmp(method, "has") == 0) {
        GDExtensionBool has = mock_find_key(self, args[0]) >= 0;
        mock_from_bool(r_return, &has);
    } else if (strcmp(method, "erase") == 0) {
        const int64_t at = mock_find_key(self, args[0]);
        if (at >= 0) {
            mock_list_t *list = self->data.list;
            mock_variant_destroy(&list->items[at]);
            mock_variant_destroy(&list->items[at + 1]);
            memmove(&list->items[at], &list->items[at + 2], (size_t)(list->count - at - 2) * sizeof(list->items[0]));
            list->count -= 2;
        }
        mock_variant_new_nil(r_return);
    } else if (strcmp(method, "get_main_loop") == 0 && g_has_main_loop) {
        mock_var_alloc(r_return, GDEXTENSION_VARIANT_TYPE_OBJECT)->data.obj = (void *)(uintptr_t)MOCK_NODE;
    } else if (strcmp(method, "class_get_property_list") == 0 || strcmp(method, "class_get_signal_list") == 0) {
        mock_var_alloc(r_return, GDEXTENSION_VARIANT_TYPE_ARRAY)->data.list = mock_list_new();
    } else if (strcmp(method, "push_back") == 0) {
        assert(argc == 1);
        mock_list_append(self->data.list, args[0]);
        mock_variant_new_nil(r_return);
    } else if (strcmp(method, "resize") == 0) {
        const mock_variant_t *size = NULL;
        memcpy(&size, args[0], sizeof(size));
        self->data.list->bytes = (uint8_t *)calloc(1, (size_t)size->data.i64);
        self->data.list->byte_count = size->data.i64;
        mock_variant_new_nil(r_return);
    } else if (strcmp(method, "size") == 0) {
        int64_t n = self->type == GDEXTENSION_VARIANT_TYPE_ARRAY ? self->data.list->count : self->data.list->byte_count;
        mock_var_alloc(r_return, GDEXTENSION_VARIANT_TYPE_INT)->data.i64 = n;
    } else if (strcmp(method, "to_int32_array") == 0 || strcmp(method, "to_byte_array") == 0) {
        int32_t t = method[3] == 'i' ? GDEXTENSION_VARIANT_TYPE_PACKED_INT32_ARRAY
                                     : GDEXTENSION_VARIANT_TYPE_PACKED_BYTE_ARRAY;
        mock_var_alloc(r_return, t)->data.list = mock_list_copy(self->data.list);
    } else {
        mock_variant_new_nil(r_return);
        r_error->error = GDEXTENSION_CALL_ERROR_INVALID_METHOD;
    }
}
static void mock_variant_get_indexed(
    GDExtensionConstVariantPtr p_self, GDExtensionInt index, GDExtensionUninitializedVariantPtr r_ret,
    GDExtensionBool *r_valid, GDExtensionBool *r_oob) {
    const mock_variant_t *self = NULL;
    memcpy(&self, p_self, sizeof(self));
    *r_oob = index < 0 || index >= self->data.list->count;
    *r_valid = !*r_oob;
    if (*r_oob) {
        mock_variant_new_nil(r_ret);
    } else {
        mock_variant_new_copy(r_ret, &self->data.list->items[index]);
    }
}
static void mock_variant_get(
    GDExtensionConstVariantPtr p_self, GDExtensionConstVariantPtr p_key,
    GDExtensionUninitializedVariantPtr r_ret, GDExtensionBool *r_valid) {
    const mock_variant_t *self = NULL;
    memcpy(&self, p_self, sizeof(self));
    const int64_t at = mock_find_key(self, p_key);
    *r_valid = at >= 0;
    if (at >= 0) {
        mock_variant_new_copy(r_ret, &self->data.list->items[at + 1]);
    } else {
        mock_variant_new_nil(r_ret);
    }
}
static GDExtensionBool mock_can_convert_strict(GDExtensionVariantType from, GDExtensionVariantType to) {
    return from == to;
}
static void mock_variant_set(
    GDExtensionVariantPtr p_self, GDExtensionConstVariantPtr p_key, GDExtensionConstVariantPtr p_value,
    GDExtensionBool *r_valid) {
    mock_variant_t *self = NULL;
    memcpy(&self, p_self, sizeof(self));
    *r_valid = 1;
    const mock_variant_t *key = NULL;
    memcpy(&key, p_key, sizeof(key));
    const uint8_t is_array = self->type == GDEXTENSION_VARIANT_TYPE_ARRAY;
    const int64_t at = is_array ? key->data.i64 : mock_find_key(self, p_key) + 1;
    if (is_array || at > 0) {
        mock_variant_destroy(&self->data.list->items[at]);
        mock_variant_new_copy(&self->data.list->items[at], p_value);
        return;
    }
    mock_list_append(self->data.list, p_key);
    mock_list_append(self->data.list, p_value);
}
static void *mock_list_in_variant(GDExtensionVariantPtr p_self) {
    mock_variant_t *self = NULL;
    memcpy(&self, p_self, sizeof(self));
    return self->data.list;
}
// An Array is a pointer to its list, in a variant as well.
static void *mock_array_in_variant(GDExtensionVariantPtr p_self) {
    mock_variant_t *mv = NULL; memcpy(&mv, p_self, sizeof(mv));
    return &mv->data.list;
}
static uint8_t *mock_array_index(GDExtensionTypePtr p_self, GDExtensionInt index) {
    mock_list_t *list = NULL; memcpy(&list, p_self, sizeof(list));
    assert(index >= 0 && index < list->count);
    return (uint8_t *)&list->items[index];
}
static const uint8_t *mock_array_index_const(GDExtensionConstTypePtr p_self, GDExtensionInt index) {
    return mock_array_index((GDExtensionTypePtr)(uintptr_t)p_self, index);
}
static void mock_array_size(
    GDExtensionTypePtr base, const GDExtensionConstTypePtr *args, GDExtensionTypePtr ret, int count) {
    (void)args; (void)count;
    mock_list_t *list = NULL; memcpy(&list, base, sizeof(list));
    memcpy(ret, &list->count, sizeof(list->count));
}
static uint8_t g_resize_fails = 0;
// New items are zeros, as a null is in Godot, and need not be destroyed before others take their place.
static void mock_array_resize(
    GDExtensionTypePtr base, const GDExtensionConstTypePtr *args, GDExtensionTypePtr ret, int count) {
    mock_list_t *list = NULL; memcpy(&list, base, sizeof(list));
    const int64_t error = g_resize_fails ? 1 : 0;
    memcpy(ret, &error, sizeof(error));
    if (error) {
        return;
    }
    assert(count == 1 && list->count == 0);
    memcpy(&list->count, args[0], sizeof(list->count));
    list->items = (gdblood_variant_t *)calloc((size_t)list->count, sizeof(gdblood_variant_t));
    assert(list->items != NULL);
}
static void mock_dictionary_list(GDExtensionTypePtr base, GDExtensionTypePtr ret, int64_t first) {
    mock_list_t *entries = NULL; memcpy(&entries, base, sizeof(entries));
    mock_list_t *list = NULL; memcpy(&list, ret, sizeof(list));
    for (int64_t i = first; i < entries->count; i += 2) {
        mock_list_append(list, &entries->items[i]);
    }
}
static void mock_dictionary_keys(
    GDExtensionTypePtr base, const GDExtensionConstTypePtr *args, GDExtensionTypePtr ret, int count) {
    (void)args; (void)count;
    mock_dictionary_list(base, ret, 0);
}
static void mock_dictionary_values(
    GDExtensionTypePtr base, const GDExtensionConstTypePtr *args, GDExtensionTypePtr ret, int count) {
    (void)args; (void)count;
    mock_dictionary_list(base, ret, 1);
}
static GDExtensionVariantGetInternalPtrFunc mock_get_internal_getter(GDExtensionVariantType t) {
    if (t == GDEXTENSION_VARIANT_TYPE_ARRAY || t == GDEXTENSION_VARIANT_TYPE_PACKED_FLOAT32_ARRAY) {
        return mock_array_in_variant;
    }
    return t == GDEXTENSION_VARIANT_TYPE_PACKED_BYTE_ARRAY ? mock_list_in_variant : NULL;
}
static float *mock_packed_f32_index(GDExtensionTypePtr p_self, GDExtensionInt index) {
    mock_list_t *list = NULL; memcpy(&list, p_self, sizeof(list));
    assert(index >= 0 && (size_t)(index + 1) * sizeof(float) <= (size_t)list->byte_count);
    return (float *)list->bytes + index;
}
static const float *mock_packed_f32_index_const(GDExtensionConstTypePtr p_self, GDExtensionInt index) {
    return mock_packed_f32_index((GDExtensionTypePtr)(uintptr_t)p_self, index);
}
static void mock_packed_f32_size(
    GDExtensionTypePtr base, const GDExtensionConstTypePtr *args, GDExtensionTypePtr ret, int count) {
    (void)args; (void)count;
    mock_list_t *list = NULL; memcpy(&list, base, sizeof(list));
    int64_t n = list ? list->byte_count / (int64_t)sizeof(float) : 0;
    memcpy(ret, &n, sizeof(n));
}
static void mock_packed_f32_resize(
    GDExtensionTypePtr base, const GDExtensionConstTypePtr *args, GDExtensionTypePtr ret, int count) {
    mock_list_t *list = NULL; memcpy(&list, base, sizeof(list));
    const int64_t error = g_resize_fails ? 1 : 0;
    memcpy(ret, &error, sizeof(error));
    if (error) {
        return;
    }
    assert(count == 1 && list != NULL);
    int64_t n = 0;
    memcpy(&n, args[0], sizeof(n));
    list->byte_count = n * (int64_t)sizeof(float);
    list->bytes = (uint8_t *)realloc(list->bytes, list->byte_count > 0 ? (size_t)list->byte_count : 1);
    assert(list->bytes != NULL);
}
static uint8_t *mock_packed_byte_index(GDExtensionTypePtr p_self, GDExtensionInt index) {
    return ((mock_list_t *)p_self)->bytes + index;
}
static const uint8_t *mock_packed_byte_index_const(GDExtensionConstTypePtr p_self, GDExtensionInt index) {
    return ((const mock_list_t *)p_self)->bytes + index;
}
static void mock_ref_set_object(GDExtensionRefPtr p_ref, GDExtensionObjectPtr p_object) {
    memcpy(p_ref, &p_object, sizeof(p_object));
}

static GDExtensionPtrDestructor mock_get_destructor(GDExtensionVariantType t) {
    if (t == GDEXTENSION_VARIANT_TYPE_ARRAY || t == GDEXTENSION_VARIANT_TYPE_DICTIONARY ||
        t == GDEXTENSION_VARIANT_TYPE_PACKED_BYTE_ARRAY || t == GDEXTENSION_VARIANT_TYPE_PACKED_FLOAT32_ARRAY) {
        return mock_destroy_list;
    }
    if (t == GDEXTENSION_VARIANT_TYPE_STRING) { return mock_destroy_string; }
    if (t == GDEXTENSION_VARIANT_TYPE_STRING_NAME) { return mock_destroy_string_name; }
    return NULL;
}

static GDExtensionVariantFromTypeConstructorFunc mock_get_from_type(GDExtensionVariantType t) {
    switch (t) {
        case GDEXTENSION_VARIANT_TYPE_BOOL: return mock_from_bool;
        case GDEXTENSION_VARIANT_TYPE_INT: return mock_from_int;
        case GDEXTENSION_VARIANT_TYPE_FLOAT: return mock_from_float;
        case GDEXTENSION_VARIANT_TYPE_STRING: return mock_from_string;
        case GDEXTENSION_VARIANT_TYPE_STRING_NAME: return mock_from_string_name;
        case GDEXTENSION_VARIANT_TYPE_VECTOR2: return mock_from_vec2;
        case GDEXTENSION_VARIANT_TYPE_VECTOR2I: return mock_from_vec2i;
        case GDEXTENSION_VARIANT_TYPE_VECTOR3: return mock_from_vec3;
        case GDEXTENSION_VARIANT_TYPE_COLOR: return mock_from_color;
        case GDEXTENSION_VARIANT_TYPE_OBJECT: return mock_from_object;
        case GDEXTENSION_VARIANT_TYPE_ARRAY: return mock_from_array;
        case GDEXTENSION_VARIANT_TYPE_PACKED_BYTE_ARRAY: return mock_from_packed_byte;
        case GDEXTENSION_VARIANT_TYPE_PACKED_FLOAT32_ARRAY: return mock_from_packed_f32;
        default: return NULL;
    }
}

static GDExtensionTypeFromVariantConstructorFunc mock_get_to_type(GDExtensionVariantType t) {
    switch (t) {
        case GDEXTENSION_VARIANT_TYPE_BOOL: return mock_to_bool;
        case GDEXTENSION_VARIANT_TYPE_INT: return mock_to_int;
        case GDEXTENSION_VARIANT_TYPE_FLOAT: return mock_to_float;
        case GDEXTENSION_VARIANT_TYPE_STRING: return mock_to_string;
        case GDEXTENSION_VARIANT_TYPE_STRING_NAME: return mock_to_string_name;
        case GDEXTENSION_VARIANT_TYPE_VECTOR2: return mock_to_vec2;
        case GDEXTENSION_VARIANT_TYPE_VECTOR3: return mock_to_vec3;
        case GDEXTENSION_VARIANT_TYPE_COLOR: return mock_to_color;
        case GDEXTENSION_VARIANT_TYPE_OBJECT: return mock_to_object;
        case GDEXTENSION_VARIANT_TYPE_ARRAY: return mock_to_array;
        case GDEXTENSION_VARIANT_TYPE_DICTIONARY: return mock_to_array;
        case GDEXTENSION_VARIANT_TYPE_PACKED_BYTE_ARRAY: return mock_to_array;
        case GDEXTENSION_VARIANT_TYPE_PACKED_FLOAT32_ARRAY: return mock_to_array;
        default: return NULL;
    }
}

static uintptr_t g_next_object = 0x1000;
static GDExtensionObjectPtr mock_construct_object3(GDExtensionConstStringNamePtr cls) {
    (void)cls;
    return (GDExtensionObjectPtr)g_next_object;
}
static int g_godot_lacks_methods = 0;
static GDExtensionMethodBindPtr mock_get_method_bind(
    GDExtensionConstStringNamePtr cls, GDExtensionConstStringNamePtr mth, GDExtensionInt hash) {
    (void)cls; (void)mth;
    pthread_mutex_lock(&g_sn_lock);
    g_get_method_bind_calls++;
    pthread_mutex_unlock(&g_sn_lock);
    return g_godot_lacks_methods ? NULL : (GDExtensionMethodBindPtr)(uintptr_t)(0x2000 + (uintptr_t)(hash & 0xff));
}
static char g_registered_class[64];
static GDExtensionClassCreationInfo6 g_stand_in_info;  // Of the class `Gone`.
static int g_stand_in_properties = 0, g_stand_in_signals = 0;
static void mock_register_class6(
    GDExtensionClassLibraryPtr lib, GDExtensionConstStringNamePtr cls,
    GDExtensionConstStringNamePtr parent, const GDExtensionClassCreationInfo6 *info) {
    (void)lib; (void)parent;
    const char *name = NULL;
    memcpy(&name, cls, sizeof(name));
    snprintf(g_registered_class, sizeof(g_registered_class), "%s", name);
    g_register_class_calls++;
    if (strcmp(name, "Gone") == 0) {
        g_stand_in_info = *info;
        return;
    }
    g_last_create_fn = info->create_instance_func;
    g_last_class_info = *info;
}
static void mock_register_method(
    GDExtensionClassLibraryPtr lib, GDExtensionConstStringNamePtr cls,
    const GDExtensionClassMethodInfo *info) {
    (void)lib; (void)cls;
    g_last_method_ptrcall_fn = info->ptrcall_func;
    g_last_method_call_fn = info->call_func;
    g_last_default_arg_count = info->default_argument_count;
}
static void mock_register_property(
    GDExtensionClassLibraryPtr lib, GDExtensionConstStringNamePtr cls,
    const GDExtensionPropertyInfo *info, GDExtensionConstStringNamePtr setter,
    GDExtensionConstStringNamePtr getter) {
    (void)lib; (void)info; (void)setter; (void)getter;
    const char *name = NULL;
    memcpy(&name, cls, sizeof(name));
    g_stand_in_properties += strcmp(name, "Gone") == 0;
}
static void mock_register_signal(
    GDExtensionClassLibraryPtr lib, GDExtensionConstStringNamePtr cls,
    GDExtensionConstStringNamePtr sig, const GDExtensionPropertyInfo *args, GDExtensionInt argc) {
    (void)lib; (void)sig; (void)args; (void)argc;
    const char *name = NULL;
    memcpy(&name, cls, sizeof(name));
    g_stand_in_signals += strcmp(name, "Gone") == 0;
}
static int g_reloading = 0;
static void *g_open_stand_in = NULL;
static void mock_object_set_instance_binding(
    GDExtensionObjectPtr obj, void *token, void *binding, const GDExtensionInstanceBindingCallbacks *callbacks);
static void mock_unregister_class(GDExtensionClassLibraryPtr lib, GDExtensionConstStringNamePtr cls) {
    (void)lib;
    const char *name = NULL;
    memcpy(&name, cls, sizeof(name));
    if (strcmp(name, "Gone") == 0) {
        if (g_open_stand_in) {
            g_stand_in_info.free_instance_func(g_stand_in_info.class_userdata, g_open_stand_in);
            g_open_stand_in = NULL;
        }
        return;
    }
    g_registered_class[0] = 0;
    // In a reload Godot frees the struct of each open object of the class, and keeps the object.
    if (g_reloading) {
        g_last_class_info.free_instance_func(g_last_class_info.class_userdata, g_last_instance);
        mock_object_set_instance_binding((GDExtensionObjectPtr)(uintptr_t)MOCK_NODE, NULL, NULL, NULL);
    }
}
static void mock_object_set_instance(
    GDExtensionObjectPtr obj, GDExtensionConstStringNamePtr cls, GDExtensionClassInstancePtr inst) {
    (void)obj; (void)cls;
    g_last_instance = inst;
}
static void *g_bound_object = NULL;
static void *g_bound_instance = NULL;
static void mock_object_set_instance_binding(
    GDExtensionObjectPtr obj, void *token, void *binding, const GDExtensionInstanceBindingCallbacks *callbacks) {
    (void)token;
    assert(callbacks || !binding);
    g_bound_object = obj;
    g_bound_instance = binding;
}
static void *mock_object_get_instance_binding(
    GDExtensionObjectPtr obj, void *token, const GDExtensionInstanceBindingCallbacks *callbacks) {
    (void)token;
    assert(!callbacks);  // With callbacks Godot would create a binding.
    return obj == g_bound_object ? g_bound_instance : NULL;
}
static void mock_object_destroy(GDExtensionObjectPtr obj) {
    (void)obj;
    g_objects_destroyed++;
}
// ClassDB.class_exists, which the shim asks before it registers a class.
#define GDBLOOD_TEST_CLASS_EXISTS_HASH 2619796661LL
#define GDBLOOD_TEST_IS_EDITOR_HINT_HASH 36873697LL
#define GDBLOOD_TEST_UNREFERENCE_HASH 2240911060LL
static GDExtensionBool g_name_taken = 0;
static _Atomic(void *) g_last_called;
static void mock_object_ptrcall(
    GDExtensionMethodBindPtr mb, GDExtensionObjectPtr obj,
    const GDExtensionConstTypePtr *args, GDExtensionTypePtr ret) {
    uintptr_t tag = (uintptr_t)mb;
    g_ptrcalls++;
    g_last_called = obj;
    if (tag == (0x2000 + 0x10) && ret) {
        float v[2] = {3.5f, -7.25f};
        memcpy(ret, v, sizeof(v));
    } else if (tag == (0x2000 + 0x20) && ret) {
        mock_string_new_utf8(ret, "hello-godot", 11);
    } else if (tag == (0x2000 + 0x30) && args && ret) {
        double a = *(const double *)args[0];
        int64_t b = *(const int64_t *)args[1];
        double sum = a + (double)b;
        memcpy(ret, &sum, sizeof(sum));
    } else if (tag == (0x2000 + 0x40)) {
        // Like Node.add_child running _ready: the callee makes its own staged call
        // before it has finished with the arguments of this one.
        gdblood_sys_ptrcall_begin((void *)(uintptr_t)(0x2000 + 0x50), MOCK_NODE);
        gdblood_sys_ptrcall_push_string_utf8((const uint8_t *)"inner", 5);
        gdblood_sys_ptrcall_commit_void();
        const char *outer = NULL;
        memcpy(&outer, args[0], sizeof(outer));
        assert(outer && strcmp(outer, "outer") == 0);
        g_nested_call_ok = 1;
    } else if (tag == (0x2000 + 0x60) && args && ret) {
        // Echoes an Array argument; Godot assigns over an initialized return slot.
        mock_list_t *arg = NULL;
        memcpy(&arg, args[0], sizeof(arg));
        mock_destroy_list(ret);
        mock_list_t *copy = mock_list_copy(arg);
        memcpy(ret, &copy, sizeof(copy));

    } else if (tag == (0x2000 + (GDBLOOD_TEST_UNREFERENCE_HASH & 0xff))) {
        mock_reference(obj, -1);
    } else if (tag == (0x2000 + (GDBLOOD_TEST_IS_EDITOR_HINT_HASH & 0xff)) && ret) {
        const GDExtensionBool is_editor = g_mock_is_editor;
        memcpy(ret, &is_editor, sizeof(is_editor));
    } else if (tag == (0x2000 + (GDBLOOD_TEST_CLASS_EXISTS_HASH & 0xff)) && ret) {
        const char *name = NULL;
        memcpy(&name, args[0], sizeof(name));
        const GDExtensionBool exists = g_name_taken || strcmp(name, g_registered_class) == 0;
        memcpy(ret, &exists, sizeof(exists));
    }
}
static void mock_object_call(
    GDExtensionMethodBindPtr mb, GDExtensionObjectPtr obj,
    const GDExtensionConstVariantPtr *args, GDExtensionInt arg_count,
    GDExtensionVariantPtr r_return, GDExtensionCallError *r_error) {
    (void)mb; (void)obj;
    if (arg_count > 0) {
        mock_variant_destroy(r_return);
        mock_variant_new_copy(r_return, args[arg_count - 1]);
    }

    (void)mb; (void)obj; (void)args; (void)arg_count; (void)r_return;
    g_signals_sent++;
    if (r_error) {
        r_error->error = GDEXTENSION_CALL_OK;
    }
}
static GDExtensionObjectPtr mock_get_singleton(GDExtensionConstStringNamePtr name) {
    (void)name;
    return (GDExtensionObjectPtr)(uintptr_t)0x3000;
}

static int g_utility_lookups = 0;
static void mock_utility_sum(GDExtensionTypePtr ret, const GDExtensionConstTypePtr *args, int count) {
    double sum = 0.0;
    for (int i = 0; i < count; ++i) {
        sum += *(const double *)args[i];
    }
    memcpy(ret, &sum, sizeof(sum));
}
// Returns the last of its values, as a String for `last_text`.
static void mock_utility_last(GDExtensionTypePtr ret, const GDExtensionConstTypePtr *args, int count) {
    mock_variant_destroy(ret);
    mock_variant_new_copy(ret, args[count - 1]);
}
static void mock_utility_last_text(GDExtensionTypePtr ret, const GDExtensionConstTypePtr *args, int count) {
    (void)args;
    assert(count == 20);
    mock_destroy_string(ret);
    mock_string_new_utf8(ret, "twenty", 6);
}
// Calls back into the library, which stages calls of its own, before it looks at its own arguments.
static void mock_utility_nested(GDExtensionTypePtr ret, const GDExtensionConstTypePtr *args, int count) {
    void *sum = gdblood_sys_get_utility_function((const uint8_t *)"sum", 3, 5);
    gdblood_sys_ptrcall_begin_utility(sum);
    gdblood_sys_ptrcall_push_f64(100.0);
    assert(gdblood_sys_ptrcall_commit_f64() == 100.0);
    gdblood_sys_value_push_i64(5);
    gdblood_sys_variant_box_free(gdblood_sys_utility_call_values(
        gdblood_sys_get_utility_function((const uint8_t *)"last", 4, 5), 1, 0));
    mock_utility_last(ret, args, count);
}
static GDExtensionPtrUtilityFunction mock_get_utility(GDExtensionConstStringNamePtr p_name, GDExtensionInt hash) {
    const char *name = NULL;
    memcpy(&name, p_name, sizeof(name));
    g_utility_lookups++;
    if (hash != 5) return NULL;
    if (strcmp(name, "sum") == 0) return mock_utility_sum;
    if (strcmp(name, "last") == 0) return mock_utility_last;
    if (strcmp(name, "nested") == 0) return mock_utility_nested;
    if (strcmp(name, "last_text") == 0) return mock_utility_last_text;
    return NULL;
}

// Methods, constructors and operators of a Vector2, which is two floats.
static int g_value_method_lookups = 0;
static void mock_vector2_scaled_sum(
    GDExtensionTypePtr base, const GDExtensionConstTypePtr *args, GDExtensionTypePtr ret, int count) {
    assert(count == 1);
    const float *v = base;
    double sum = (double)(v[0] + v[1]) * *(const double *)args[0];
    memcpy(ret, &sum, sizeof(sum));
}
static void mock_vector2_from_angle(
    GDExtensionTypePtr base, const GDExtensionConstTypePtr *args, GDExtensionTypePtr ret, int count) {
    assert(!base && count == 1);
    const float v[2] = {(float)*(const double *)args[0], 1.0f};
    memcpy(ret, v, sizeof(v));
}
static GDExtensionPtrBuiltInMethod mock_get_builtin_method(
    GDExtensionVariantType type, GDExtensionConstStringNamePtr p_name, GDExtensionInt hash) {
    const char *name = NULL;
    memcpy(&name, p_name, sizeof(name));
    g_value_method_lookups++;
    if (type == GDEXTENSION_VARIANT_TYPE_ARRAY && strcmp(name, "size") == 0) return mock_array_size;
    if (type == GDEXTENSION_VARIANT_TYPE_ARRAY && strcmp(name, "resize") == 0) return mock_array_resize;
    if (type == GDEXTENSION_VARIANT_TYPE_PACKED_FLOAT32_ARRAY && strcmp(name, "size") == 0) return mock_packed_f32_size;
    if (type == GDEXTENSION_VARIANT_TYPE_PACKED_FLOAT32_ARRAY && strcmp(name, "resize") == 0) return mock_packed_f32_resize;
    if (type == GDEXTENSION_VARIANT_TYPE_DICTIONARY && strcmp(name, "keys") == 0) return mock_dictionary_keys;
    if (type == GDEXTENSION_VARIANT_TYPE_DICTIONARY && strcmp(name, "values") == 0) return mock_dictionary_values;
    if (type != GDEXTENSION_VARIANT_TYPE_VECTOR2 || hash != 5) return NULL;
    if (strcmp(name, "scaled_sum") == 0) return mock_vector2_scaled_sum;
    if (strcmp(name, "from_angle") == 0) return mock_vector2_from_angle;
    return NULL;
}
static void mock_vector2_minus(GDExtensionConstTypePtr left, GDExtensionConstTypePtr right, GDExtensionTypePtr ret) {
    const float *a = left, *b = right;
    const float v[2] = {a[0] - b[0], a[1] - b[1]};
    memcpy(ret, v, sizeof(v));
}
static GDExtensionPtrOperatorEvaluator mock_get_operator(
    GDExtensionVariantOperator op, GDExtensionVariantType left, GDExtensionVariantType right) {
    return op == GDEXTENSION_VARIANT_OP_SUBTRACT && left == GDEXTENSION_VARIANT_TYPE_VECTOR2 && right == left
        ? mock_vector2_minus : NULL;
}

#define MOCK_FN(fn) ((GDExtensionInterfaceFunctionPtr)(uintptr_t)(fn))

static void mock_variant_evaluate(
    GDExtensionVariantOperator op, GDExtensionConstVariantPtr a, GDExtensionConstVariantPtr b,
    GDExtensionUninitializedVariantPtr r_return, GDExtensionBool *r_valid) {
    (void)op; (void)a; (void)b; (void)r_return; (void)r_valid;
    assert(!"no test compares Variants");
}
static GDExtensionMainLoopStartupCallback g_main_loop_startup = NULL;
static GDExtensionMainLoopFrameCallback g_after_frame = NULL;
static void mock_register_main_loop(GDExtensionClassLibraryPtr library, const GDExtensionMainLoopCallbacks *callbacks) {
    (void)library;
    g_main_loop_startup = callbacks->startup_func;
    g_after_frame = callbacks->frame_func;
}

static GDExtensionInterfaceFunctionPtr mock_get_proc_address(const char *p_name) {
    if (strcmp(p_name, "variant_evaluate") == 0) return MOCK_FN(mock_variant_evaluate);
    if (strcmp(p_name, "register_main_loop_callbacks") == 0) return MOCK_FN(mock_register_main_loop);
    if (strcmp(p_name, "get_godot_version2") == 0) return MOCK_FN(mock_get_godot_version2);
    if (strcmp(p_name, "print_warning") == 0) return MOCK_FN(mock_print_warning);
    if (strcmp(p_name, "print_error") == 0) return MOCK_FN(mock_print_error);
    if (strcmp(p_name, "mem_alloc2") == 0) return MOCK_FN(mock_mem_alloc2);
    if (strcmp(p_name, "mem_free2") == 0) return MOCK_FN(mock_mem_free2);
    if (strcmp(p_name, "string_new_with_utf8_chars_and_len2") == 0) return MOCK_FN(mock_string_new_utf8);
    if (strcmp(p_name, "string_to_utf8_chars") == 0) return MOCK_FN(mock_string_to_utf8);
    if (strcmp(p_name, "string_name_new_with_utf8_chars_and_len") == 0) return MOCK_FN(mock_string_name_new_utf8);
    if (strcmp(p_name, "variant_get_ptr_utility_function") == 0) return MOCK_FN(mock_get_utility);
    if (strcmp(p_name, "variant_get_ptr_builtin_method") == 0) return MOCK_FN(mock_get_builtin_method);
    if (strcmp(p_name, "variant_get_ptr_operator_evaluator") == 0) return MOCK_FN(mock_get_operator);
    if (strcmp(p_name, "variant_get_ptr_destructor") == 0) return MOCK_FN(mock_get_destructor);
    if (strcmp(p_name, "variant_new_nil") == 0) return MOCK_FN(mock_variant_new_nil);
    if (strcmp(p_name, "variant_new_copy") == 0) return MOCK_FN(mock_variant_new_copy);
    if (strcmp(p_name, "variant_destroy") == 0) return MOCK_FN(mock_variant_destroy);
    if (strcmp(p_name, "variant_get_type") == 0) return MOCK_FN(mock_variant_get_type);
    if (strcmp(p_name, "get_variant_from_type_constructor") == 0) return MOCK_FN(mock_get_from_type);
    if (strcmp(p_name, "get_variant_to_type_constructor") == 0) return MOCK_FN(mock_get_to_type);
    if (strcmp(p_name, "classdb_construct_object3") == 0) return MOCK_FN(mock_construct_object3);
    if (strcmp(p_name, "classdb_get_method_bind") == 0) return MOCK_FN(mock_get_method_bind);
    if (strcmp(p_name, "classdb_register_extension_class6") == 0) return MOCK_FN(mock_register_class6);
    if (strcmp(p_name, "classdb_register_extension_class_method") == 0) return MOCK_FN(mock_register_method);
    if (strcmp(p_name, "classdb_register_extension_class_property") == 0) return MOCK_FN(mock_register_property);
    if (strcmp(p_name, "classdb_register_extension_class_signal") == 0) return MOCK_FN(mock_register_signal);
    if (strcmp(p_name, "classdb_unregister_extension_class") == 0) return MOCK_FN(mock_unregister_class);
    if (strcmp(p_name, "object_get_instance_from_id") == 0) return MOCK_FN(mock_get_instance_from_id);
    if (strcmp(p_name, "object_get_instance_id") == 0) return MOCK_FN(mock_get_instance_id);
    if (strcmp(p_name, "variant_get_object_instance_id") == 0) return MOCK_FN(mock_variant_get_object_id);
    if (strcmp(p_name, "object_set_instance") == 0) return MOCK_FN(mock_object_set_instance);
    if (strcmp(p_name, "object_set_instance_binding") == 0) return MOCK_FN(mock_object_set_instance_binding);
    if (strcmp(p_name, "object_get_instance_binding") == 0) return MOCK_FN(mock_object_get_instance_binding);
    if (strcmp(p_name, "object_destroy") == 0) return MOCK_FN(mock_object_destroy);
    if (strcmp(p_name, "object_method_bind_ptrcall") == 0) return MOCK_FN(mock_object_ptrcall);
    if (strcmp(p_name, "object_method_bind_call") == 0) return MOCK_FN(mock_object_call);
    if (strcmp(p_name, "variant_get_ptr_constructor") == 0) return MOCK_FN(mock_get_constructor);
    if (strcmp(p_name, "variant_construct") == 0) return MOCK_FN(mock_variant_construct);
    if (strcmp(p_name, "variant_call") == 0) return MOCK_FN(mock_variant_call);
    if (strcmp(p_name, "variant_get") == 0) return MOCK_FN(mock_variant_get);
    if (strcmp(p_name, "variant_can_convert_strict") == 0) return MOCK_FN(mock_can_convert_strict);
    if (strcmp(p_name, "variant_set") == 0) return MOCK_FN(mock_variant_set);
    if (strcmp(p_name, "variant_get_indexed") == 0) return MOCK_FN(mock_variant_get_indexed);
    if (strcmp(p_name, "variant_get_ptr_internal_getter") == 0) return MOCK_FN(mock_get_internal_getter);
    if (strcmp(p_name, "array_operator_index") == 0) return MOCK_FN(mock_array_index);
    if (strcmp(p_name, "array_operator_index_const") == 0) return MOCK_FN(mock_array_index_const);
    if (strcmp(p_name, "packed_byte_array_operator_index") == 0) return MOCK_FN(mock_packed_byte_index);
    if (strcmp(p_name, "packed_byte_array_operator_index_const") == 0) return MOCK_FN(mock_packed_byte_index_const);
    if (strcmp(p_name, "packed_float32_array_operator_index") == 0) return MOCK_FN(mock_packed_f32_index);
    if (strcmp(p_name, "packed_float32_array_operator_index_const") == 0) return MOCK_FN(mock_packed_f32_index_const);
    if (strcmp(p_name, "ref_set_object") == 0) return MOCK_FN(mock_ref_set_object);
    if (strcmp(p_name, "global_get_singleton") == 0) return MOCK_FN(mock_get_singleton);
    return NULL;
}

static GDExtensionInterfaceFunctionPtr incomplete_get_proc_address(const char *p_name) {
    if (strcmp(p_name, "object_method_bind_ptrcall") == 0) {
        return NULL;
    }
    return mock_get_proc_address(p_name);
}

// What a Godot without one of the functions that read an Array or a Dictionary would answer.
static const char *g_left_out = NULL;
static GDExtensionPtrBuiltInMethod mock_get_builtin_method_but_one(
    GDExtensionVariantType type, GDExtensionConstStringNamePtr p_name, GDExtensionInt hash) {
    const char *name = NULL;
    memcpy(&name, p_name, sizeof(name));
    return strcmp(name, g_left_out) == 0 ? NULL : mock_get_builtin_method(type, p_name, hash);
}
static GDExtensionInterfaceFunctionPtr get_proc_address_but_one(const char *p_name) {
    if (strcmp(p_name, g_left_out) == 0) return NULL;
    if (strcmp(p_name, "variant_get_ptr_builtin_method") == 0) return MOCK_FN(mock_get_builtin_method_but_one);
    return mock_get_proc_address(p_name);
}

static void *dummy_create(int64_t tag, uint8_t notify) {
    (void)tag; (void)notify;
    return NULL;
}
static void dummy_ptrcall(int64_t tag, void *inst, const void *const *args, void *ret) {
    (void)tag; (void)inst; (void)args; (void)ret;
    g_ptrcall_cb_invocations++;
}

// Stands in for the exports of a Blood extension with one class and one method:
// `add(a: int, b: int) -> int`, which also emits a signal.
static int g_create_fails = 0;
static int g_trap_next_call = 0;
static int g_trapped = 0;
static int g_free_events = 0;
static int g_free_during_call = 0;
static int g_hold_during_call = 0;
static uint8_t g_edit_in_place = 0;
static int g_recover_events = 0;
static int g_boxes_made = 0;
static int g_boxes_freed = 0;
static const char *g_trap_message = "trap: mock";
static uint64_t g_seen_handle = 0;
// The box with the text of an error, which is there once.
enum { REASON = 5001 };
static int g_reason_taken = 0;
static int64_t g_restored = 0;

// In place of library_builds.c, which opens real files: every load is of the build that is running.
int32_t gdblood_open_build(
    void *get_proc_address, void *library, void *r_initialization, gdblood_report_fn report) {
    (void)get_proc_address; (void)library; (void)r_initialization; (void)report;
    return GDBLOOD_BUILD_IS_THIS;
}
uint8_t gdblood_can_reload(void) { return 1; }

// In place of live_answers.c, which stays out of the way unless `gdblood watch` started the game.
void gdblood_answers_begin(void) {}
void gdblood_resources_add_loader(void) {}
void gdblood_resources_remove_loader(void) {}
void gdblood_look_at_resources(void) {}

const char *blood_last_trap_msg(void) { return g_trap_message; }

// The members of the mocked class, by their number.
enum {
    MEMBER_ADD = 1,
    MEMBER_READY,
    MEMBER_NOTIFIED,
    MEMBER_ECHO,            // Returns an argument of any type.
    MEMBER_MAKE,            // Makes a resource and returns it, giving up its own reference.
    MEMBER_STAGE_AND_TRAP,  // Ends in the middle of a call.
    MEMBER_RETURN_FREED,
    MEMBER_RUN,             // Calls `g_in_call`.
    MEMBER_CHANGED,         // Runs by itself, and calls `g_in_changed`.
    MEMBER_COUNT,
};
static _Atomic int g_member_calls[MEMBER_COUNT];

// Calls through Godot, and proves that it was this member that ran, so many times. A test whose callback
// never runs would pass without testing anything.
#define EXPECT_RUNS(member, times, call) do { \
        int before = g_member_calls[member], all_before = all_member_calls(); \
        call; \
        assert(g_member_calls[member] == before + (times) && all_member_calls() == all_before + (times)); \
    } while (0)

static int all_member_calls(void) {
    int all = 0;
    for (int i = 0; i < MEMBER_COUNT; ++i) {
        all += g_member_calls[i];
    }
    return all;
}

static void (*g_in_call)(void);
static void (*g_in_changed)(void);

#ifndef GDBLOOD_MOCK_TEST
#error "Compile the mock tests and gdextension_dispatch.c with -DGDBLOOD_MOCK_TEST"
#endif
void (*g_test_race)(int step);

// thread_priority_test.c tests the real one, without the sanitizers, which have a `pthread_create` of their own here.
void gdblood_lower_new_threads(void) {}

// Jobs: the input is a number, and the result its double. `JOB_WAITS` steps until it is cancelled.
#define JOB_DOUBLES 1
#define JOB_WAITS 2
#define JOB_TRAPS 3
#define JOB_KEEPS 4  // Makes a value for Godot, which is nested too deep.
#define JOB_HIDES 5  // Puts an object into its value.
#define JOB_IS_LEFT 6  // Has made one value when Godot stops, and makes another long after.
static uint64_t g_kept_by_job = 0;
static _Atomic int g_left_step = 0;
// Its memory is lost on purpose, so the leak check does not count what is allocated in between. NULL without that check.
void __lsan_disable(void) __attribute__((weak));
void __lsan_enable(void) __attribute__((weak));
static void lose_memory(int is_lost) {
    void (*say)(void) = is_lost ? __lsan_disable : __lsan_enable;
    if (say) {
        say();
    }
}
static int64_t g_rest_milliseconds = 1;
static _Thread_local int g_job_trapped = 0;
static pthread_t g_main;
static int g_results_dropped = 0;
static int g_inputs_dropped = 0;
static int g_no_thread = 0;
static _Atomic int g_jobs_running = 0;
static _Atomic int g_most_running = 0;
static _Atomic int g_jobs_run = 0;
static int g_threads = 0;
static int g_most_threads = 0;
static int64_t g_milliseconds = 1;
// Only the class has values under 600 and from 1000 on, and only a job those between 600 and 700.
static uint64_t g_dropped_box = 0;
static int g_frozen_dropped = 0;
static int64_t mock_drop_frozen(uint64_t box, uint64_t end) {
    if (box < 1000 && (box < 500 || box >= end)) {
        return 0;
    }
    g_dropped_box = box;
    g_frozen_dropped++;
    return 1;
}
// What errors left of a value was given back. It has to be before the value is dropped.
static uint64_t g_mended_box = 0;
static int g_frozen_mended = 0;
static int g_mends_refused = 0;  // As if somebody might have the value.
static int64_t mock_mend_frozen(uint64_t box, uint64_t end) {
    if (box < 1000 && (box < 500 || box >= end)) {
        return 0;
    }
    // The main thread may be reading the value while another one asks for this.
    assert(pthread_equal(pthread_self(), g_main));
    assert(g_dropped_box != box);
    if (g_mends_refused > 0) {
        g_mends_refused--;
        return 0;
    }
    g_mended_box = box;
    g_frozen_mended++;
    return 1;
}
uint64_t gdblood_background(int32_t request, uint64_t function, uint64_t job, uint64_t box) {
    if (request == GDBLOOD_JOB_DROP_FROZEN) {
        assert(function == 0 && job == 0);
        return (uint64_t)mock_drop_frozen(box, 700);
    }
    if (request == GDBLOOD_JOB_MEND_FROZEN) {
        return (uint64_t)mock_mend_frozen(box, 700);
    }
    if (request != GDBLOOD_JOB_RUN) {
        *(request == GDBLOOD_JOB_DROP_INPUT ? &g_inputs_dropped : &g_results_dropped) += 1;
        return 0;
    }
    g_job_trapped = function == JOB_TRAPS;
    g_jobs_run++;
    const int running = ++g_jobs_running;
    for (int most = g_most_running; most < running && !atomic_compare_exchange_weak(&g_most_running, &most, running);) {}
    gdblood_sys_job_total(job, 1u << 20);
    while (function == JOB_WAITS && gdblood_sys_job_step(job)) {
        nanosleep(&(struct timespec){0, 1000000}, NULL);
    }
    if (function == JOB_KEEPS || function == JOB_HIDES) {
        assert(gdblood_sys_job_enter_godot(job));
        gdblood_sys_value_push_i64(7);
        if (function == JOB_KEEPS) {
            gdblood_sys_value_push_too_deep();
        } else {
            gdblood_sys_value_push_object(MOCK_NODE);
        }
        gdblood_sys_value_push_array(2);
        gdblood_sys_job_leave_godot(job);
        g_kept_by_job = gdblood_sys_job_keep_value(job);
    }
    if (function == JOB_IS_LEFT) {
        lose_memory(1);
        assert(gdblood_sys_job_enter_godot(job));
        gdblood_sys_value_push_i64(7);
        gdblood_sys_job_leave_godot(job);
        assert(gdblood_sys_job_keep_value(job) != 0);
        // Godot stops in the middle of the second value.
        assert(gdblood_sys_job_enter_godot(job));
        gdblood_sys_value_push_i64(8);
        gdblood_sys_job_leave_godot(job);
        lose_memory(0);
        g_left_step = 1;
        while (g_left_step < 2) {
            nanosleep(&(struct timespec){0, 1000000}, NULL);
        }
        const int variants = g_live_variants;
        assert(!gdblood_sys_job_enter_godot(job) && gdblood_sys_job_keep_value(job) == 0);
        assert(g_live_variants == variants);
        g_left_step = 3;
    }
    g_jobs_running--;
    return box * 2;
}
// Of the calling thread, like Blood's own. The jobs come first: they never see the main thread's.
int32_t blood_cdylib_last_trap(void) { return g_job_trapped || (pthread_equal(pthread_self(), g_main) && g_trapped); }

static void *run_jobs(void *thread) {
    gdblood_sys_job_work((uint64_t)(uintptr_t)thread);
    return NULL;
}

static void *g_freed_in_unload = NULL;
static void *free_from_thread(void *instance) {
    g_last_class_info.free_instance_func(g_last_class_info.class_userdata, instance);
    return NULL;
}

static int g_state_mends = 0;
static int g_tick_calls = 0;
static int64_t g_tick_class_id = 0;
static int64_t g_tick_member = 0;
static double g_tick_delta = 0.0;
static int64_t g_tick_return = 0;
static int g_tick_trap = 0;

static void alloc_float_buffer_then_trap(void) {
    void *fb = gdblood_sys_float_buffer_new(16);
    assert(fb != NULL && gdblood_sys_live_float_buffers() == 1);
    gdblood_sys_float_buffer_set(fb, 0, 42.0f);
    g_trapped = 1;
    g_trap_message = "trap holding FloatBuffer";
}

int64_t gdblood_dispatch_tick(
    int64_t class_id, int64_t member, uint64_t instance, uint64_t object, uint64_t cell, double delta,
    uint64_t *words, size_t word_count) {
    (void)instance;
    (void)object;
    (void)cell;
    (void)words;
    (void)word_count;
    g_trapped = 0;
    g_tick_calls++;
    g_tick_class_id = class_id;
    g_tick_member = member;
    g_tick_delta = delta;
    if (g_tick_trap) {
        g_trapped = 1;
        g_trap_message = "tick trap in State._process";
        return 0;
    }
    return g_tick_return;
}

int64_t gdblood_dispatch(int32_t event, int64_t class_id, int64_t member, uint64_t instance, uint64_t object, uint64_t cell) {
    assert(event == GDBLOOD_EVENT_DESCRIBE || event == GDBLOOD_EVENT_EXPLAIN || object == gdblood_sys_frame_object());
    g_trapped = 0;
    switch (event) {
        case GDBLOOD_EVENT_START_JOB_THREAD: {
            assert(class_id == GDBLOOD_JOBS_CLASS_ID);
            pthread_t *thread = (pthread_t *)malloc(sizeof(*thread));
            if (g_no_thread) {
                free(thread);
                return 0;
            }
            g_most_threads = ++g_threads > g_most_threads ? g_threads : g_most_threads;
            assert(pthread_create(thread, NULL, run_jobs, (void *)(uintptr_t)member) == 0);
            return (int64_t)(uintptr_t)thread;
        }
        case GDBLOOD_EVENT_JOIN_JOB_THREAD:
            g_threads--;
            assert(pthread_join(*(pthread_t *)(uintptr_t)member, NULL) == 0);
            free((void *)(uintptr_t)member);
            return 0;
        case GDBLOOD_EVENT_CLOCK_FOR_JOBS:
            return g_milliseconds;
        case GDBLOOD_EVENT_REST_FOR_JOBS:
            assert(nanosleep(&(struct timespec){0, 1000000}, NULL) == 0);
            return g_milliseconds += g_rest_milliseconds;
        case GDBLOOD_EVENT_LOAD:
            // Some runs only ask for the names.
            if (!gdblood_sys_register_blood_class(1, (const uint8_t *)"Adder", 5, (const uint8_t *)"Node", 4, 1)) {
                assert(gdblood_sys_class_inherits((const uint8_t *)"Adder", 5, (const uint8_t *)"Node", 4) == 1);
                return 0;
            }
            assert(!g_last_class_info.is_runtime && !gdblood_sys_class_is_dormant((const uint8_t *)"Adder", 5));
            assert(gdblood_sys_register_blood_class(GDBLOOD_MAX_CLASSES, (const uint8_t *)"X", 1, (const uint8_t *)"Node", 4, 1) == 0);
            int registered = g_register_class_calls;
            g_name_taken = 1;
            assert(gdblood_sys_register_blood_class(2, (const uint8_t *)"Timer", 5, (const uint8_t *)"Node", 4, 1) == 0);
            g_name_taken = 0;
            assert(g_register_class_calls == registered);
            gdblood_sys_method_spec_begin((const uint8_t *)"Adder", 5, (const uint8_t *)"add", 3, 1, 1, 0, 2);
            assert(gdblood_sys_method_spec_commit() == 0);
            gdblood_sys_listen_notifications(1, 3);
            return 0;
        case GDBLOOD_EVENT_DROP_FROZEN:
            assert(instance == 0);
            return class_id == 1 ? mock_drop_frozen((uint64_t)member, 600) : 0;
        case GDBLOOD_EVENT_MEND_FROZEN:
            return class_id == 1 ? mock_mend_frozen((uint64_t)member, 600) : 0;
        case GDBLOOD_EVENT_MEND_STATES:
            assert(class_id == 1 && instance == 77);
            g_state_mends++;
            return 0;
        case GDBLOOD_EVENT_CREATE:
            assert(class_id == 1 && gdblood_sys_frame_object() == g_next_object);
            assert(instance == 0 || instance == 77);
            if (g_create_fails) {
                return 0;
            }
            if (instance == 0) {
                assert(gdblood_sys_frame_block_size() > (cell & 0xffff));
                g_boxes_made++;
            }
            return 77;
        case GDBLOOD_EVENT_FREE_BLOCK:
            assert(instance == 77);
            g_boxes_freed++;
            return 0;
        case GDBLOOD_EVENT_UNLOAD:
            if (g_freed_in_unload) {
                pthread_t thread;
                assert(pthread_create(&thread, NULL, free_from_thread, g_freed_in_unload) == 0);
                assert(pthread_join(thread, NULL) == 0);
                g_freed_in_unload = NULL;
            }
            gdblood_sys_unregister_blood_class(1);
            return 0;
        case GDBLOOD_EVENT_TRY:
            assert(instance == 0);
            return 1;
        case GDBLOOD_EVENT_RESTORE: {
            assert(instance == 77);
            void *saved = gdblood_sys_state_saved_box();
            g_restored = gdblood_sys_variant_to_i64(saved);
            gdblood_sys_variant_box_free(saved);
            gdblood_sys_reload_note((const uint8_t *)"a field is gone", 15);
            return 0;
        }
        case GDBLOOD_EVENT_FREE: {
            assert(instance == 77);
            const uint8_t mode = gdblood_sys_state_is_moving();
            if (mode == GDBLOOD_STATE_IS_READ) {
                gdblood_sys_value_push_i64(4321);
                gdblood_sys_state_save((const uint8_t *)"", 0);
                return 0;
            }
            if (mode == GDBLOOD_STATE_IS_VERSION) {
                gdblood_sys_value_push_i64(77);
                gdblood_sys_state_save((const uint8_t *)"", 0);
                return 0;
            }
            if (mode == GDBLOOD_STATE_IS_FIELD) {
                uint8_t field[64] = {0};
                const int64_t len = gdblood_sys_state_field_copy(field, sizeof(field));
                gdblood_sys_value_push_i64(len == 5 && memcmp(field, "count", 5) == 0 ? 555 : -1);
                gdblood_sys_state_save((const uint8_t *)"", 0);
                return 0;
            }
            if (mode == GDBLOOD_STATE_IS_FIELD_NAMES) {
                gdblood_sys_value_push_i64(888);
                gdblood_sys_state_save((const uint8_t *)"", 0);
                return 0;
            }
            g_free_events++;
            assert(mode == g_reloading);
            if (g_reloading) {
                gdblood_sys_value_push_i64(1234);
                gdblood_sys_state_save((const uint8_t *)"", 0);
            }
            return 0;
        }
        case GDBLOOD_EVENT_EXPLAIN:
            assert(class_id == 1);
            if (instance == UINT64_MAX) {
                gdblood_sys_frame_explain((const uint8_t *)"too far", 7);
            } else if (instance == REASON && !g_reason_taken) {
                gdblood_sys_frame_explain((const uint8_t *)"the reason", 10);
                g_reason_taken = member == 0;
            }
            return 0;
        case GDBLOOD_EVENT_RECOVER:
            assert(class_id == 1 && instance == 77 && gdblood_sys_frame_object() == MOCK_NODE);
            g_recover_events++;
            return 0;
        case GDBLOOD_EVENT_DESCRIBE:
            g_trapped = 0;
            gdblood_sys_frame_explain((const uint8_t *)"add", 3);
            return 0;
        case GDBLOOD_EVENT_FIND_VIRTUAL:
            return gdblood_sys_string_name_equals_utf8(
                gdblood_sys_frame_virtual_name(), (const uint8_t *)"_ready", 6) &&
                gdblood_sys_frame_virtual_hash() == 42 ? 2 : 0;
        case GDBLOOD_EVENT_CALL:
            g_seen_handle = instance;
            assert(member > 0 && member < MEMBER_COUNT);
            g_member_calls[member]++;
            if (member == MEMBER_READY) {
                return 0;
            }
            if (member == MEMBER_CHANGED) {
                if (g_in_changed) {
                    g_in_changed();
                }
                return 0;
            }
            if (member == MEMBER_RUN) {
                g_in_call();
                return 0;
            }
            if (member == MEMBER_NOTIFIED) {
                g_last_notification = gdblood_sys_frame_arg_i64(0);
                return 0;
            }
            if (member == MEMBER_ECHO) {
                void *box = gdblood_sys_frame_arg_box(0, GDEXTENSION_VARIANT_TYPE_NIL);
                gdblood_sys_value_push_i64(gdblood_sys_variant_to_i64(box));
                gdblood_sys_variant_box_free(box);
                gdblood_sys_frame_return_value(GDEXTENSION_VARIANT_TYPE_NIL);
                return 0;
            }
            if (member == MEMBER_STAGE_AND_TRAP || member == MEMBER_RETURN_FREED) {
                // The id is of no object.
                gdblood_sys_value_push_object(MOCK_RESOURCE + 0x10);
                if (member == MEMBER_RETURN_FREED) {
                    gdblood_sys_frame_return_value(GDEXTENSION_VARIANT_TYPE_NIL);
                    return 0;
                }
                gdblood_sys_ptrcall_begin((void *)(uintptr_t)0x2000, MOCK_NODE);
                gdblood_sys_ptrcall_push_string_utf8((const uint8_t *)"staged", 6);
                gdblood_sys_emit_signal_begin(MOCK_NODE, (const uint8_t *)"added", 5);
                gdblood_sys_emit_signal_push_i64(1);
                g_trapped = 1;
                return 0;
            }
            if (member == MEMBER_MAKE) {
                g_resource_references[0] = 1;
                gdblood_sys_frame_take_reference(MOCK_RESOURCE);
                assert(g_resource_references[0] == 1);
                g_trapped = g_trap_next_call;
                if (!g_trapped) {
                    gdblood_sys_frame_return_object(MOCK_RESOURCE);
                }
                return 0;
            }
            assert(member == MEMBER_ADD);
            if (!gdblood_sys_frame_begin_call(2, GDEXTENSION_VARIANT_TYPE_INT)) {
                return 0;
            }
            if (g_hold_during_call) {
                gdblood_sys_state_hold(instance, MOCK_NODE, g_edit_in_place);
            }
            if (g_trap_next_call) {
                g_trapped = 1;
                return 0;
            }
            if (!gdblood_sys_frame_arg_is(0, GDEXTENSION_VARIANT_TYPE_INT) ||
                !gdblood_sys_frame_arg_is(1, GDEXTENSION_VARIANT_TYPE_INT)) {
                return 0;
            }
            gdblood_sys_emit_signal_begin(MOCK_NODE, (const uint8_t *)"added", 5);
            gdblood_sys_emit_signal_push_i64(1);
            int sent_before = g_signals_sent;
            assert(gdblood_sys_emit_signal_commit() == GDEXTENSION_CALL_OK);
            assert(g_signals_sent == sent_before + 1);
            if (g_free_during_call) {
                g_last_class_info.free_instance_func((void *)(intptr_t)1, g_last_instance);
            }
            if (g_hold_during_call) {
                gdblood_sys_state_release();
            }
            gdblood_sys_frame_return_i64(gdblood_sys_frame_arg_i64(0) + gdblood_sys_frame_arg_i64(1));
            return 0;
        default:
            return 0;
    }
}

#define NUMBERED(number, name, hash) number, (const uint8_t *)name, sizeof(name) - 1, hash

static void expect_refused(const char *message) {
    if (strcmp(g_last_error, message) != 0) {
        fprintf(stderr, "expected `%s`, got `%s`\n", message, g_last_error);
        abort();
    }
}

// A call on or with a freed object is reported with the method's name and never reaches Godot.
static void test_freed_objects(void) {
    void *set_x = gdblood_sys_get_method_bind((const uint8_t *)"Node2D", 6, (const uint8_t *)"set_x", 5, 0x70);
    assert(gdblood_sys_object_is_alive(MOCK_NODE) && !gdblood_sys_object_is_alive(0));
    gdblood_variant_t variant;
    gdblood_sys_variant_from_object(&variant, MOCK_NODE);
    assert(gdblood_sys_variant_to_object(&variant) == MOCK_NODE);

    g_node_freed = 1;
    int calls = g_ptrcalls, signals = g_signals_sent, destroyed = g_objects_destroyed;
    assert(!gdblood_sys_object_is_alive(MOCK_NODE));
    assert(gdblood_sys_variant_to_object(&variant) == 0);
    mock_variant_destroy(&variant);
    gdblood_sys_ptrcall_void_f64(set_x, MOCK_NODE, 1.0);
    expect_refused("`Node2D.set_x` called on a freed object");
    assert(gdblood_sys_ptrcall_obj_0(set_x, MOCK_NODE) == 0);
    gdblood_sys_ptrcall_begin(set_x, MOCK_NODE);
    gdblood_sys_ptrcall_push_string_utf8((const uint8_t *)"text", 4);
    assert(gdblood_sys_ptrcall_commit_void() == 0);
    gdblood_sys_ptrcall_void_obj(set_x, 0x3000, MOCK_NODE);
    expect_refused("`Node2D.set_x` not called: argument 1 is a freed object");
    gdblood_sys_ptrcall_begin(set_x, 0x3000);
    gdblood_sys_ptrcall_push_i64(1);
    gdblood_sys_ptrcall_push_obj(MOCK_NODE);
    assert(gdblood_sys_ptrcall_commit_void() == 0);
    expect_refused("`Node2D.set_x` not called: argument 2 is a freed object");
    gdblood_sys_ptrcall_begin(set_x, 0x3000);
    gdblood_sys_value_push_object(MOCK_NODE);
    gdblood_sys_ptrcall_push_value(GDEXTENSION_VARIANT_TYPE_NIL);
    assert(gdblood_sys_ptrcall_commit_void() == 0);
    expect_refused("`Node2D.set_x` not called: an argument holds a freed object");
    gdblood_sys_variant_box_free(gdblood_sys_object_call_values(set_x, MOCK_NODE, 0));
    expect_refused("`Node2D.set_x` called on a freed object");
    gdblood_sys_object_destroy(MOCK_NODE);
    expect_refused("`free` called on a freed object");
    gdblood_sys_emit_signal_begin(MOCK_NODE, (const uint8_t *)"moved", 5);
    gdblood_sys_emit_signal_push_i64(1);
    assert(gdblood_sys_emit_signal_commit() != GDEXTENSION_CALL_OK);
    expect_refused("signal `moved` emitted on a freed object");
    assert(g_ptrcalls == calls && g_signals_sent == signals && g_objects_destroyed == destroyed);

    // Nor does an emission that was refused before anyone looked at its arguments.
    gdblood_sys_emit_signal_begin(MOCK_NODE, (const uint8_t *)"moved", 5);
    gdblood_sys_emit_signal_push_object(MOCK_NODE);
    assert(gdblood_sys_emit_signal_commit() != GDEXTENSION_CALL_OK);
    gdblood_sys_ptrcall_begin(set_x, 0x3000);
    assert(gdblood_sys_ptrcall_commit_void() == 1);
    gdblood_sys_emit_signal_begin(0x3000, (const uint8_t *)"moved", 5);
    for (int i = 0; i < 17; ++i) {
        gdblood_sys_emit_signal_push_object(i ? 0 : MOCK_NODE);
    }
    assert(gdblood_sys_emit_signal_commit() == GDEXTENSION_CALL_ERROR_TOO_MANY_ARGUMENTS);
    gdblood_sys_ptrcall_begin(set_x, 0x3000);
    assert(gdblood_sys_ptrcall_commit_void() == 1);
    calls += 2;

    // Null stays an allowed argument, and one refusal does not spoil the next call.
    gdblood_sys_ptrcall_void_obj(set_x, 0x3000, 0);
    assert(g_ptrcalls == calls + 1);
    g_node_freed = 0;
    gdblood_sys_ptrcall_void_f64(set_x, MOCK_NODE, 1.0);
    assert(g_ptrcalls == calls + 2);
    assert(g_live_variants == 0 && g_live_strings == 0);
}

static void *find_utility(const char *name) {
    return gdblood_sys_get_utility_function((const uint8_t *)name, strlen(name), 5);
}

// `lerp`, `print` and their like: found once by name, called with no object.
static void test_utility_functions(void) {
    void *sum = find_utility("sum"), *last = find_utility("last"), *last_text = find_utility("last_text");
    int lookups = g_utility_lookups;
    assert(sum && last && last_text && find_utility("sum") == sum && g_utility_lookups == lookups);
    gdblood_sys_ptrcall_begin_utility(sum);
    gdblood_sys_ptrcall_push_f64(1.5);
    gdblood_sys_ptrcall_push_f64(2.0);
    assert(gdblood_sys_ptrcall_commit_f64() == 3.5);

    // As many values as the caller likes.
    for (int i = 0; i < 20; ++i) gdblood_sys_value_push_i64(i);
    void *box = gdblood_sys_utility_call_values(last, 20, 0);
    assert(gdblood_sys_variant_to_i64(box) == 19);
    gdblood_sys_variant_box_free(box);
    for (int i = 0; i < 20; ++i) gdblood_sys_value_push_i64(i);
    box = gdblood_sys_utility_call_values(last_text, 20, GDEXTENSION_VARIANT_TYPE_STRING);
    assert(gdblood_sys_variant_read_utf8(box) == 6);
    gdblood_sys_variant_box_free(box);

    // A function that calls back keeps the arguments it was given.
    gdblood_sys_value_push_i64(1);
    gdblood_sys_value_push_i64(2);
    box = gdblood_sys_utility_call_values(find_utility("nested"), 2, 0);
    assert(gdblood_sys_variant_to_i64(box) == 2);
    gdblood_sys_variant_box_free(box);

    // An unknown function and a freed object are reported.
    assert(!find_utility("missing"));
    gdblood_sys_ptrcall_begin_utility(NULL);
    gdblood_sys_ptrcall_push_f64(1.0);
    assert(gdblood_sys_ptrcall_commit_f64() == 0.0);
    expect_refused("method not found in the running Godot version");
    g_node_freed = 1;
    gdblood_sys_value_push_object(MOCK_NODE);
    gdblood_sys_variant_box_free(gdblood_sys_utility_call_values(last, 1, 0));
    expect_refused("`last` not called: an argument holds a freed object");
    g_node_freed = 0;
    gdblood_sys_value_push_too_deep();
    gdblood_sys_variant_box_free(gdblood_sys_utility_call_values(last, 1, 0));
    expect_refused("`last` not called: an argument is nested over 100 deep");
    assert(g_live_variants == 0 && g_live_strings == 0 && gdblood_sys_live_variant_boxes() == 0);
}

static void *find_value_method(const char *name) {
    return gdblood_sys_get_value_method(
        GDEXTENSION_VARIANT_TYPE_VECTOR2, (const uint8_t *)"Vector2", 7, (const uint8_t *)name, strlen(name), 5);
}

// The value is the first argument of its method, and a static method has none.
static void test_value_methods(void) {
    void *scaled_sum = find_value_method("scaled_sum");
    int lookups = g_value_method_lookups;
    assert(scaled_sum && find_value_method("scaled_sum") == scaled_sum && g_value_method_lookups == lookups);
    gdblood_sys_ptrcall_begin_value_method(scaled_sum);
    gdblood_sys_ptrcall_push_vec2(1.0f, 2.0f);
    gdblood_sys_ptrcall_push_f64(4.0);
    assert(gdblood_sys_ptrcall_commit_f64() == 12.0);

    gdblood_sys_ptrcall_begin_static_value_method(find_value_method("from_angle"));
    gdblood_sys_ptrcall_push_f64(0.5);
    gdblood_sys_ptrcall_commit_pod_last();
    assert(gdblood_sys_last_f32(0) == 0.5f && gdblood_sys_last_f32(1) == 1.0f);

    gdblood_sys_ptrcall_begin_value_operator(gdblood_sys_get_value_operator(
        GDEXTENSION_VARIANT_OP_SUBTRACT, GDEXTENSION_VARIANT_TYPE_VECTOR2, GDEXTENSION_VARIANT_TYPE_VECTOR2));
    gdblood_sys_ptrcall_push_vec2(5.0f, 7.0f);
    gdblood_sys_ptrcall_push_vec2(1.0f, 2.0f);
    gdblood_sys_ptrcall_commit_pod_last();
    assert(gdblood_sys_last_f32(0) == 4.0f && gdblood_sys_last_f32(1) == 5.0f);

    // One that this Godot does not have is reported and gives zero.
    void *missing[] = {find_value_method("missing"), gdblood_sys_get_value_operator(0, 0, 0)};
    for (int i = 0; i < 2; ++i) {
        if (i == 0) gdblood_sys_ptrcall_begin_value_method(missing[i]);
        else gdblood_sys_ptrcall_begin_value_operator(missing[i]);
        gdblood_sys_ptrcall_push_vec2(1.0f, 2.0f);
        assert(gdblood_sys_ptrcall_commit_f64() == 0.0);
        expect_refused("method not found in the running Godot version");
    }
}

static void change(void *box, const uint8_t *method, size_t method_len, int64_t arg_count) {
    gdblood_sys_variant_box_free(gdblood_sys_variant_box_call(box, method, method_len, arg_count));
}

// A box shares its array with everybody who has it, so a change in it is one for all.
static void test_changes_in_place(void) {
    gdblood_sys_value_push_i64(7);
    gdblood_sys_value_push_array(1);
    gdblood_sys_ptrcall_begin((void *)(uintptr_t)(0x2000 + 0x60), MOCK_NODE);
    gdblood_sys_ptrcall_push_value(GDEXTENSION_VARIANT_TYPE_ARRAY);
    void *list = gdblood_sys_ptrcall_commit_value(GDEXTENSION_VARIANT_TYPE_ARRAY);
    gdblood_sys_value_push_i64(8);
    change(list, (const uint8_t *)"push_back", 9, 1);
    void *added = gdblood_sys_variant_index_box(list, 1);
    assert(gdblood_sys_variant_to_i64(added) == 8);
    change(list, (const uint8_t *)"fly", 3, 0);
    expect_refused("`fly` on a held value did nothing: it has no such method, or not for these arguments");
    // Godot would end the program over an index that is not there.
    const int64_t missing[] = {2, -1, INT64_C(1) << 32};
    for (size_t i = 0; i < 3; ++i) {
        gdblood_sys_value_push_i64(missing[i]);
        gdblood_sys_value_push_i64(9);
        change(list, (const uint8_t *)"set", 3, 2);
        expect_refused("`set` on a held value did nothing: the Array has no item with this index");
    }
    gdblood_sys_value_push_i64(9);
    change(added, (const uint8_t *)"push_back", 9, 1);
    expect_refused("`push_back` on a held value did nothing: it is no Array or Dictionary");
    gdblood_sys_variant_box_free(added);
    gdblood_sys_variant_box_free(list);
    assert(g_live_variants == 0 && g_live_lists == 0);
}

static uint64_t last_cell(void) {
    assert(gdblood_sys_object_state(MOCK_NODE, (const uint8_t *)"Adder", 5) == 77);
    return gdblood_sys_object_cell();
}

#define MANY_OBJECTS 200000

// Any number of objects, in few boxes. What they used is given back but for one box, and none is made or
// freed when an object comes and goes.
static void test_many_objects(void *class_tag) {
    static void *instances[MANY_OBJECTS];
    static uint8_t seen[1 << 16][1 << 7];
    // Objects made close together are in different boxes, so that threads that share them out do not meet.
    static uint64_t last_blocks[8];
    const int made = g_boxes_made, freed = g_boxes_freed;
    const int64_t live = gdblood_sys_live_instances();
    for (int round = 0; round < 2; ++round) {
        memset(seen, 0, sizeof(seen));
        for (int i = 0; i < MANY_OBJECTS; ++i) {
            assert(g_last_class_info.create_instance_func(class_tag, 0));
            instances[i] = g_last_instance;
            const uint64_t cell = last_cell(), block = cell >> 16, index = cell & 0xffff;
            for (int back = 0; back < 8; ++back) {
                assert(i < 8 || last_blocks[back] != block);
            }
            last_blocks[i % 8] = block;
            assert(block < (1 << 16) && index < 1024 && !(seen[block][index / 8] & (1 << index % 8)));
            seen[block][index / 8] |= (uint8_t)(1 << index % 8);
        }
        assert(gdblood_sys_live_instances() == live + MANY_OBJECTS && g_boxes_made - g_boxes_freed < 45000);
        // Every third first, so that all boxes have room for a while.
        for (int step = 0; step < 3; ++step) {
            for (int i = step; i < MANY_OBJECTS; i += 3) {
                g_last_class_info.free_instance_func(class_tag, instances[i]);
            }
        }
        assert(gdblood_sys_live_instances() == live && (g_boxes_made - made) - (g_boxes_freed - freed) <= 1);
    }
    const int made_before = g_boxes_made, freed_before = g_boxes_freed;
    for (int i = 0; i < 1000; ++i) {
        assert(g_last_class_info.create_instance_func(class_tag, 0));
        g_last_class_info.free_instance_func(class_tag, g_last_instance);
    }
    assert(g_boxes_made == made_before && g_boxes_freed == freed_before);
}

// What Blood does to keep resources. Returns whether anything changed.
static uint8_t keep(uint64_t cell, const uint64_t *object_ids, size_t count) {
    if (gdblood_sys_state_keeps(cell, object_ids, count)) {
        return 0;
    }
    gdblood_sys_state_prepare(object_ids, count);
    gdblood_sys_state_exchange(cell);
    assert(gdblood_sys_state_keeps(cell, object_ids, count));
    return 1;
}

// The resources in an object's state are referenced from here, whatever happens to the state.
static void test_kept_resources(void *class_tag) {
    const uint64_t a = MOCK_RESOURCE, b = MOCK_RESOURCE + 0x10, c = MOCK_RESOURCE + 0x20;
    _Atomic int *references = g_resource_references;
    const uint64_t cell = last_cell();
    references[0] = references[1] = references[2] = 1;
    assert(keep(cell, NULL, 0) == 0);
    assert(keep(cell, (const uint64_t[]){a, b, b}, 3) == 1);
    assert(references[0] == 2 && references[1] == 3);
    assert(keep(cell, (const uint64_t[]){a, b, b}, 3) == 0);
    assert(references[0] == 2 && references[1] == 3);

    // Dropped references wait until the state is back; one that only moved never reaches zero.
    mock_reference((void *)(uintptr_t)b, -1);
    assert(keep(cell, (const uint64_t[]){b, c}, 2) == 1);
    gdblood_sys_state_release_dropped();
    assert(references[0] == 1 && references[1] == 1 && references[2] == 2);
    assert(keep(cell, (const uint64_t[]){c}, 1) == 1);
    gdblood_sys_state_release_dropped();
    assert(references[1] == 0 && !gdblood_sys_object_is_alive(b));
    // Outside of a callback nothing can hold it for the caller.
    assert(keep(cell, (const uint64_t[]){c, a}, 2) == 1 && references[0] == 2);
    assert(keep(cell, (const uint64_t[]){c}, 1) == 1);
    gdblood_sys_state_hold_dropped();
    gdblood_sys_state_release_dropped();
    assert(references[0] == 1);
    // A freed object in the state is no reason to fail.
    assert(keep(cell, (const uint64_t[]){c, b}, 2) == 1);
    gdblood_sys_state_release_dropped();

    g_last_class_info.free_instance_func(class_tag, g_last_instance);
    assert(references[0] == 1 && references[2] == 1 && g_live_variants == 0);
    references[0] = references[2] = 0;
}

static uint64_t g_changed_cell;
static void change_and_trap(void) {
    // As when another thread holds the object for too long, in a method that sets a field.
    const uint64_t list[] = {MOCK_RESOURCE + 0x20, MOCK_RESOURCE + 0x20};
    assert(!gdblood_sys_state_keeps(g_changed_cell, list, 2));
    gdblood_sys_state_prepare(list, 2);
    g_trapped = 1;
}

// An error between taking the references of a change and the change itself leaves nothing for the next one.
static void test_kept_resources_after_a_trap(void *class_tag) {
    _Atomic int *references = g_resource_references;
    const int free_events = g_free_events;
    references[0] = references[1] = references[2] = 1;
    g_last_class_info.create_instance_func(class_tag, 0);
    g_changed_cell = last_cell();
    const uint64_t list[] = {MOCK_RESOURCE, MOCK_RESOURCE + 0x10, MOCK_RESOURCE + 0x20};
    assert(keep(g_changed_cell, list, 2) == 1);
    g_in_call = change_and_trap;
    g_last_method_ptrcall_fn((void *)(intptr_t)MEMBER_RUN, g_last_instance, NULL, NULL);
    assert(references[0] == 2 && references[1] == 2 && references[2] == 1);
    // Nor would one that nobody cleaned up after.
    change_and_trap();
    g_trapped = 0;
    assert(references[2] == 3);
    assert(keep(g_changed_cell, list, 3) == 1);
    gdblood_sys_state_release_dropped();
    assert(references[0] == 2 && references[1] == 2 && references[2] == 2);
    g_last_class_info.free_instance_func(class_tag, g_last_instance);
    assert(references[0] == 1 && references[1] == 1 && references[2] == 1 && g_live_variants == 0);
    references[0] = references[1] = references[2] = 0;
    g_free_events = free_events;
}

static uint64_t g_new_frozen = 0;
static void make_frozen(void) {
    gdblood_sys_frozen_new(g_new_frozen);
    // Such as a modal dialog that a callback opens.
    g_after_frame();
    assert(g_frozen_dropped == 0);
}

static pthread_barrier_t g_reads_frozen;
static void read_frozen(void) {
    pthread_barrier_wait(&g_reads_frozen);
    pthread_barrier_wait(&g_reads_frozen);
}
static void *call_from_thread(void *instance) {
    g_last_method_ptrcall_fn((void *)(intptr_t)MEMBER_RUN, instance, NULL, NULL);
    return NULL;
}

static void make_frozen_and_trap(void) {
    make_frozen();
    g_trapped = 1;
}
static void make_frozen_with(uint64_t box, uint8_t traps) {
    g_new_frozen = box;
    g_frozen_dropped = g_frozen_mended = 0;
    g_in_call = traps ? make_frozen_and_trap : make_frozen;
    g_last_method_ptrcall_fn((void *)(intptr_t)MEMBER_RUN, g_last_instance, NULL, NULL);
}

// An error in a callback that read the value leaves its reference behind, which would keep the value forever.
static void test_errors_with_frozen_values(void *class_tag) {
    g_last_class_info.create_instance_func(class_tag, 0);
    make_frozen_with(1100, 0);
    g_after_frame();
    assert(g_frozen_dropped == 1 && g_frozen_mended == 0);
    make_frozen_with(1101, 1);
    assert(g_frozen_mended == 0);
    g_after_frame();
    assert(g_frozen_dropped == 1 && g_frozen_mended == 1 && g_mended_box == 1101);
    // Only a job knows the type.
    make_frozen_with(601, 1);
    g_after_frame();
    assert(g_frozen_dropped == 1 && g_frozen_mended == 1 && g_mended_box == 601);
    g_last_class_info.free_instance_func(class_tag, g_last_instance);
    g_after_frame();

    // Blood's number lies before the value, as far away as its alignment asks for.
    _Alignas(16) uint64_t memory[4] = {5, 6, 7, 8};
    const uint64_t place = gdblood_sys_place_of(&memory[2], 1);
    assert(gdblood_sys_counter(place, 8, 0) == 6 && gdblood_sys_counter(place, 1, 0) == 6);
    assert(gdblood_sys_counter(place, 16, 2) == 5 && memory[0] == 2 && memory[1] == 6);
    assert(gdblood_sys_place_of(NULL, 0) == 0 && gdblood_sys_counter(0, 8, 2) == 0);
}

static void trap_in_call(void) { g_trapped = 1; }
static void *call_and_trap(void *instance) {
    g_last_method_ptrcall_fn((void *)(intptr_t)MEMBER_RUN, instance, NULL, NULL);
    return NULL;
}
static void trap_in_inner_call(void) {
    const int before = g_state_mends;
    g_in_call = trap_in_call;
    call_and_trap(g_last_instance);
    // The callback further out may be reading the state.
    assert(g_state_mends == before);
    g_trapped = 0;
}

// Right after a mend: no number changes while another thread runs a callback, which may have the value.
static void expect_no_mend_beside_callbacks(void *instance) {
    uint64_t memory[2] = {3, 0};
    pthread_t thread;
    assert(pthread_barrier_init(&g_reads_frozen, NULL, 2) == 0);
    g_in_call = read_frozen;
    assert(pthread_create(&thread, NULL, call_from_thread, instance) == 0);
    pthread_barrier_wait(&g_reads_frozen);
    assert(gdblood_sys_counter(gdblood_sys_place_of(&memory[1], 1), 8, 2) == 0 && memory[0] == 3);
    pthread_barrier_wait(&g_reads_frozen);
    assert(pthread_join(thread, NULL) == 0 && pthread_barrier_destroy(&g_reads_frozen) == 0);
}

// References that errors leave are given back when no callback runs: right after the outermost one, or after the frame.
static void test_errors_with_states(void *class_tag) {
    g_last_class_info.create_instance_func(class_tag, 0);
    g_state_mends = 0;
    g_after_frame();
    assert(g_state_mends == 0);
    g_in_call = trap_in_call;
    call_and_trap(g_last_instance);
    assert(g_state_mends == 1);
    g_after_frame();
    assert(g_state_mends == 1);
    g_in_call = trap_in_inner_call;
    call_and_trap(g_last_instance);
    assert(g_state_mends == 1);
    g_after_frame();
    assert(g_state_mends == 2);
    expect_no_mend_beside_callbacks(g_last_instance);
    g_last_class_info.free_instance_func(class_tag, g_last_instance);
    g_after_frame();

    uint64_t memory[2] = {3, 0};
    const uint64_t place = gdblood_sys_place_of(&memory[1], 1);
    assert(gdblood_sys_counter(place, 8, 0) == 3);
    assert(gdblood_sys_counter(place, 8, 2) == 3 && memory[0] == 2);
}

// A frozen value goes when no state has it, and never while a callback runs that may still name it.
static void test_frozen_values(void *class_tag) {
    g_last_class_info.create_instance_func(class_tag, 0);
    void *other = g_last_instance;
    const uint64_t other_cell = last_cell();
    g_last_class_info.create_instance_func(class_tag, 0);
    void *instance = g_last_instance;
    const uint64_t cell = last_cell();
    g_frozen_dropped = 0;
    g_new_frozen = 500;
    g_in_call = make_frozen;
    g_last_method_ptrcall_fn((void *)(intptr_t)MEMBER_RUN, instance, NULL, NULL);
    // Two objects have it. One of them has it twice.
    assert(keep(cell, (const uint64_t[]){500, 500}, 2) == 1);
    assert(keep(other_cell, (const uint64_t[]){500}, 1) == 1);
    g_after_frame();
    assert(keep(cell, (const uint64_t[]){500}, 1) == 1);
    gdblood_sys_state_release_dropped();
    assert(keep(other_cell, NULL, 0) == 1);
    gdblood_sys_state_release_dropped();
    g_after_frame();
    assert(g_frozen_dropped == 0);

    // Another thread may have read the field before it got a new value.
    pthread_t thread;
    assert(pthread_barrier_init(&g_reads_frozen, NULL, 2) == 0);
    g_in_call = read_frozen;
    assert(pthread_create(&thread, NULL, call_from_thread, instance) == 0);
    pthread_barrier_wait(&g_reads_frozen);
    assert(keep(cell, (const uint64_t[]){501}, 1) == 1);
    gdblood_sys_state_release_dropped();
    g_after_frame();
    assert(g_frozen_dropped == 0);
    pthread_barrier_wait(&g_reads_frozen);
    assert(pthread_join(thread, NULL) == 0 && pthread_barrier_destroy(&g_reads_frozen) == 0);
    g_after_frame();
    assert(g_frozen_dropped == 1 && g_dropped_box == 500);

    // A history of many: what leaves the list goes, wherever it was, and nothing else does.
    enum { HISTORY = 300 };
    uint64_t history[HISTORY];
    g_frozen_dropped = 0;
    for (int i = 0; i < HISTORY; ++i) {
        history[i] = 1000 + (uint64_t)i;
        assert(keep(other_cell, history, (size_t)i + 1) == 1);
        gdblood_sys_state_release_dropped();
    }
    g_after_frame();
    assert(g_frozen_dropped == 0);
    for (int i = 0; i < 3; ++i) {
        const int at = (int[]){0, 150, HISTORY - 1}[i];
        history[at] += 5000;
        assert(keep(other_cell, history, HISTORY) == 1);
        gdblood_sys_state_release_dropped();
        g_after_frame();
        assert(g_frozen_dropped == i + 1 && g_dropped_box == (uint64_t)(1000 + at));
    }
    assert(keep(other_cell, history + 1, HISTORY - 2) == 1);
    gdblood_sys_state_release_dropped();
    g_after_frame();
    assert(g_frozen_dropped == 5);
    assert(keep(other_cell, (const uint64_t[]){history[7]}, 1) == 1);
    gdblood_sys_state_release_dropped();
    g_after_frame();
    assert(g_frozen_dropped == HISTORY + 2);
    // An object that is freed while its new list waits.
    assert(!gdblood_sys_state_keeps(other_cell, (const uint64_t[]){history[7], 9000}, 2));
    gdblood_sys_state_prepare((const uint64_t[]){history[7], 9000}, 2);
    gdblood_sys_state_release_dropped();
    g_after_frame();
    assert(g_frozen_dropped == HISTORY + 3 && g_dropped_box == 9000);
    assert(keep(other_cell, NULL, 0) == 1);
    gdblood_sys_state_release_dropped();
    g_after_frame();
    assert(g_frozen_dropped == HISTORY + 4 && g_dropped_box == history[7]);
    g_frozen_dropped = 1;

    // The object goes with the last one.
    g_last_class_info.free_instance_func(class_tag, other);
    g_last_class_info.free_instance_func(class_tag, instance);
    g_after_frame();
    assert(g_frozen_dropped == 2 && g_dropped_box == 501);

    // No field ever had these: a job knows the type of one, and nobody that of the other.
    g_last_class_info.create_instance_func(class_tag, 0);
    const int warnings = g_warnings;
    g_in_call = make_frozen;
    for (int i = 0; i < 2; ++i) {
        g_frozen_dropped = 0;
        g_new_frozen = i == 0 ? 600 : 700;
        g_last_method_ptrcall_fn((void *)(intptr_t)MEMBER_RUN, g_last_instance, NULL, NULL);
        g_after_frame();
        assert(g_frozen_dropped == 1 - i && g_warnings == warnings + i);
    }
    g_last_class_info.free_instance_func(class_tag, g_last_instance);
    g_after_frame();
    assert(g_live_variants == 0);
}

// `gdblood play` reads the fields of an object under this name, from a debug build that was asked to give them.
static void test_inspection(void *instance) {
    gdblood_string_name_t names[2] = {0};
    gdblood_sys_string_name_new_utf8(&names[0], (const uint8_t *)"gdblood_fields", 14);
    gdblood_sys_string_name_new_utf8(&names[1], (const uint8_t *)"position", 8);
    const int freed = g_free_events;
    gdblood_variant_t fields = {{0}};
    assert(!g_last_class_info.get_func(instance, &names[1], &fields));
#ifdef __OPTIMIZE__
    assert(!g_last_class_info.get_func(instance, &names[0], &fields) && g_free_events == freed);
#else
    assert(g_last_class_info.get_func(instance, &names[0], &fields));
    assert(gdblood_sys_variant_to_i64(&fields) == 4321 && g_free_events == freed);
    mock_variant_destroy(&fields);
    // Who looks at the fields takes the frozen values out for a moment. What an error left is given back before, once.
    const uint64_t box = 1102;
    g_last_instance = instance;
    assert(keep(last_cell(), &box, 1) == 1);
    make_frozen_with(1103, 1);
    // The class cannot now, nor can the jobs. So there is a next time.
    g_mends_refused = 2;
    for (int i = 0; i < 3; ++i) {
        assert(g_last_class_info.get_func(instance, &names[0], &fields));
        mock_variant_destroy(&fields);
        assert(g_mends_refused == 0 && g_frozen_mended == (i > 0) && (i == 0 || g_mended_box == box));
    }
    expect_no_mend_beside_callbacks(instance);
    // No job has this number.
    gdblood_string_name_t asked = {0};
    gdblood_sys_string_name_new_utf8(&asked, (const uint8_t *)"gdblood_run_999", 15);
    assert(g_last_class_info.get_func(instance, &asked, &fields));
    mock_variant_destroy(&fields);
    gdblood_sys_string_name_destroy(&asked);
    gdblood_sys_string_name_new_utf8(&asked, (const uint8_t *)"gdblood_called", 14);
    assert(g_last_class_info.get_func(instance, &asked, &fields));
    char called[256] = {0};
    const int64_t length = gdblood_sys_variant_to_utf8_len(&fields);
    assert(length > 0 && length < (int64_t)sizeof(called));
    gdblood_sys_variant_to_utf8_copy(&fields, (uint8_t *)called, (size_t)length);
    assert(strstr(called, "Adder.add"));
    mock_variant_destroy(&fields);
    gdblood_sys_string_name_destroy(&asked);
    // Targeted single-field read, field names, and O(1) version counter.
    gdblood_sys_string_name_new_utf8(&asked, (const uint8_t *)"gdblood_state_version", 21);
    assert(g_last_class_info.get_func(instance, &asked, &fields));
    assert(gdblood_sys_variant_to_i64(&fields) == 77 && g_free_events == freed);
    mock_variant_destroy(&fields);
    gdblood_sys_string_name_destroy(&asked);
    gdblood_sys_string_name_new_utf8(&asked, (const uint8_t *)"gdblood_field:count", 19);
    assert(g_last_class_info.get_func(instance, &asked, &fields));
    assert(gdblood_sys_variant_to_i64(&fields) == 555 && g_free_events == freed);
    mock_variant_destroy(&fields);
    gdblood_sys_string_name_destroy(&asked);
    gdblood_sys_string_name_new_utf8(&asked, (const uint8_t *)"gdblood_field_names", 19);
    assert(g_last_class_info.get_func(instance, &asked, &fields));
    assert(gdblood_sys_variant_to_i64(&fields) == 888 && g_free_events == freed);
    mock_variant_destroy(&fields);
    gdblood_sys_string_name_destroy(&asked);
    gdblood_sys_string_name_new_utf8(&asked, (const uint8_t *)"gdblood_field:", 14);
    assert(!g_last_class_info.get_func(instance, &asked, &fields));
    gdblood_sys_string_name_destroy(&asked);
    gdblood_sys_string_name_new_utf8(&asked, (const uint8_t *)"gdblood_field:*", 15);
    assert(!g_last_class_info.get_func(instance, &asked, &fields));
    gdblood_sys_string_name_destroy(&asked);
#endif
#ifdef __OPTIMIZE__
    gdblood_string_name_t targeted = {0};
    gdblood_sys_string_name_new_utf8(&targeted, (const uint8_t *)"gdblood_state_version", 21);
    assert(!g_last_class_info.get_func(instance, &targeted, &fields));
    gdblood_sys_string_name_destroy(&targeted);
    gdblood_sys_string_name_new_utf8(&targeted, (const uint8_t *)"gdblood_field:count", 19);
    assert(!g_last_class_info.get_func(instance, &targeted, &fields));
    gdblood_sys_string_name_destroy(&targeted);
    gdblood_sys_string_name_new_utf8(&targeted, (const uint8_t *)"gdblood_field_names", 19);
    assert(!g_last_class_info.get_func(instance, &targeted, &fields));
    gdblood_sys_string_name_destroy(&targeted);
#endif
    gdblood_sys_string_name_destroy(&names[1]);
    gdblood_sys_string_name_destroy(&names[0]);
}

// A reload frees the struct and keeps the object, whose state the next build gets back.
static void test_reload(GDExtensionInitialization *init) {
    const uint64_t resource = MOCK_RESOURCE;
    void *class_tag = g_last_class_info.class_userdata;
    void *object = g_last_class_info.create_instance_func(class_tag, 0);
    void *old_instance = g_last_instance;
    g_resource_references[0] = 1;
    assert(keep(last_cell(), &resource, 1) == 1 && g_resource_references[0] == 2);
    int64_t a = 40, b = 2, sum = 0;
    const void *typed[2] = {&a, &b};
    const uint64_t object_id = mock_get_instance_id(object);
    const uint8_t *cycle = (const uint8_t *)"cycle";
    const uint8_t *close = (const uint8_t *)"close";
    const int64_t run = gdblood_sys_steps_new_run() + 5;
    assert(gdblood_sys_steps_run(object_id, cycle, 5) == 0);
    gdblood_sys_steps_set_run(object_id, cycle, 5, 1);
    gdblood_sys_steps_set_run(object_id, close, 5, -2);
    gdblood_sys_steps_set_run(object_id, cycle, 5, run);
    // An error left a reference to a frozen value, which would not come out of its box to be saved.
    const uint64_t kept[] = {resource, 1101};
    assert(keep(last_cell(), kept, 2) == 1);
    gdblood_sys_state_release_dropped();
    make_frozen_with(1100, 1);
    g_after_frame();
    assert(g_frozen_mended == 1 && g_mended_box == 1100 && g_frozen_dropped == 1);

    g_reloading = 1;
    init->deinitialize(init->userdata, GDEXTENSION_INITIALIZATION_SCENE);
    g_reloading = 0;
    assert(gdblood_sys_live_instances() == 0 && g_has_engine_meta);
    assert(g_frozen_mended == 2 && g_mended_box == 1101 && g_frozen_dropped == 2 && g_dropped_box == 1101);
    assert(g_resource_references[0] == 2);  // The saved state holds the resource now.
    // A call that another thread still makes finds the code, and nothing to run it on.
    g_seen_handle = 0;
    EXPECT_RUNS(MEMBER_ADD, 0, g_last_method_ptrcall_fn((void *)(intptr_t)MEMBER_ADD, old_instance, typed, &sum));
    assert(g_seen_handle == 0 && gdblood_sys_object_state(mock_get_instance_id(object), (const uint8_t *)"Adder", 5) == 0);

    memset(init, 0, sizeof(*init));
    assert(setenv("GDBLOOD_INSPECT", "1", 1) == 0 && setenv("GDBLOOD_SAY_BUILD", "quietly", 1) == 0);
    assert(gdblood_sys_library_init((void *)mock_get_proc_address, NULL, init) == 1);
    init->initialize(init->userdata, GDEXTENSION_INITIALIZATION_SCENE);
    assert(!g_has_engine_meta && g_told_kind);
    void *instance = g_last_class_info.recreate_instance_func(class_tag, object);
    assert(instance && instance != old_instance && g_restored == 0);
    // The state is back before the first call.
    int warnings = g_warnings;
    EXPECT_RUNS(MEMBER_ADD, 1, g_last_method_ptrcall_fn((void *)(intptr_t)MEMBER_ADD, instance, typed, &sum));
    assert(g_restored == 1234 && g_seen_handle == 77 && sum == 42);
    assert(gdblood_sys_steps_run(object_id, cycle, 5) == run && gdblood_sys_steps_run(object_id, close, 5) == -2);
    assert(gdblood_sys_steps_new_run() > run);
    assert(g_warnings == warnings + 1);
    assert(gdblood_sys_object_state(mock_get_instance_id(object), (const uint8_t *)"Adder", 5) == 77);
    test_inspection(instance);
    EXPECT_RUNS(MEMBER_ADD, 0, g_last_method_ptrcall_fn((void *)(intptr_t)MEMBER_ADD, old_instance, typed, &sum));
    assert(g_resource_references[0] == 1);  // This build kept none.
    g_last_class_info.free_instance_func(class_tag, instance);
    assert(gdblood_sys_live_instances() == 0 && g_live_variants == 0 && gdblood_sys_live_variant_boxes() == 0);
    g_resource_references[0] = 0;
}

static const mock_variant_t *mock_of(const void *variant) {
    const mock_variant_t *mock = NULL;
    memcpy(&mock, variant, sizeof(mock));
    return mock;
}

static void push_named(const char *name) {
    gdblood_sys_value_push_text(GDEXTENSION_VARIANT_TYPE_STRING, (const uint8_t *)name, strlen(name));
}

// Reads the only property of a stand-in's object.
static int64_t count_of(void *kept) {
    gdblood_string_name_t name;
    mock_string_name_new_utf8(&name, "count", 5);
    gdblood_variant_t value = {{0}};
    mock_variant_new_nil(&value);
    assert(g_stand_in_info.get_func(kept, &name, &value));
    const int64_t count = mock_of(&value)->data.i64;
    mock_variant_destroy(&value);
    mock_destroy_string_name(&name);
    return count;
}

static uint8_t set_number(void *kept, const char *property, int64_t number) {
    gdblood_string_name_t name;
    mock_string_name_new_utf8(&name, property, (GDExtensionInt)strlen(property));
    gdblood_variant_t value = {{0}};
    mock_var_alloc(&value, GDEXTENSION_VARIANT_TYPE_INT)->data.i64 = number;
    const uint8_t is_known = g_stand_in_info.set_func(kept, &name, &value);
    mock_variant_destroy(&value);
    mock_destroy_string_name(&name);
    return is_known;
}

static void start_next_build(GDExtensionInitialization *init) {
    memset(init, 0, sizeof(*init));
    assert(gdblood_sys_library_init((void *)mock_get_proc_address, NULL, init) == 1);
    init->initialize(init->userdata, GDEXTENSION_INITIALIZATION_SCENE);
}

// A class of the last build that this one lacks keeps its name, and its objects keep their values.
static void test_stand_ins(GDExtensionInitialization *init) {
    void *object = (void *)(uintptr_t)MOCK_NODE;
    const int64_t id = (int64_t)mock_get_instance_id(object);
    gdblood_sys_value_push_i64(0);  // The classes.
    push_named("Gone");
    push_named("name"), push_named("count");
    push_named("type"), gdblood_sys_value_push_i64(GDEXTENSION_VARIANT_TYPE_INT);
    push_named("class_name"), push_named("");
    push_named("hint"), gdblood_sys_value_push_i64(0);
    push_named("hint_string"), push_named("");
    push_named("usage"), gdblood_sys_value_push_i64(6);
    push_named("default"), gdblood_sys_value_push_i64(5);
    gdblood_sys_value_push_dictionary(7);
    gdblood_sys_value_push_array(1);
    push_named("name"), push_named("opened");
    push_named("args"), gdblood_sys_value_push_array(0);
    gdblood_sys_value_push_dictionary(2);
    gdblood_sys_value_push_array(1);
    push_named("Node");
    gdblood_sys_value_push_i64(1);
    gdblood_sys_value_push_array(5);
    gdblood_sys_value_push_array(1);
    gdblood_sys_value_push_i64(id);  // An open object, with its fields.
    push_named("Gone");
    push_named("count"), gdblood_sys_value_push_i64(9);
    push_named("hidden"), gdblood_sys_value_push_i64(7);
    gdblood_sys_value_push_dictionary(2);
    gdblood_sys_value_push_array(0);
    push_named("Node");
    gdblood_sys_value_push_array(4);
    gdblood_sys_value_push_dictionary(2);
    gdblood_variant_t saved = {{0}};
    mock_variant_new_nil(&saved);
    gdblood_sys_value_pop_into(&saved, GDEXTENSION_VARIANT_TYPE_NIL);
    init->deinitialize(init->userdata, GDEXTENSION_INITIALIZATION_SCENE);
    assert(!g_has_engine_meta);
    mock_variant_new_copy(&g_engine_meta, &saved);
    g_has_engine_meta = 1;
    mock_variant_destroy(&saved);

    g_has_main_loop = 1;
    for (int build = 1; build <= 2; ++build) {
        memset(&g_stand_in_info, 0, sizeof(g_stand_in_info));
        start_next_build(init);
        assert(g_stand_in_info.set_func && g_stand_in_properties == build && g_stand_in_signals == build);
        void *kept = g_stand_in_info.recreate_instance_func(g_stand_in_info.class_userdata, object);
        assert(count_of(kept) == 5);  // Until Godot gives back what was set.
        assert(set_number(kept, "count", 3) && !set_number(kept, "hidden", 3) && count_of(kept) == 3);
        g_open_stand_in = kept;
        g_reloading = 1;
        g_last_instance = NULL;
        init->deinitialize(init->userdata, GDEXTENSION_INITIALIZATION_SCENE);
        g_reloading = 0;
        assert(!g_open_stand_in && g_has_engine_meta);
    }
    // The object's own build gets what only it knows, and the property as it was last.
    gdblood_variant_t key = {{0}}, entry = {{0}}, fields = {{0}};
    GDExtensionBool valid = 0, out_of_bounds = 0;
    mock_var_alloc(&key, GDEXTENSION_VARIANT_TYPE_INT)->data.i64 = id;
    mock_variant_get(&g_engine_meta, &key, &entry, &valid);
    assert(valid);
    mock_variant_get_indexed(&entry, 1, &fields, &valid, &out_of_bounds);
    const mock_list_t *left = mock_of(&fields)->data.list;
    assert(left->count == 4 && strcmp(mock_of(&left->items[0])->data.str, "hidden") == 0);
    assert(mock_of(&left->items[3])->data.i64 == 3);
    mock_variant_destroy(&fields);
    mock_variant_destroy(&entry);
    mock_variant_destroy(&key);
    g_has_main_loop = 0;
    g_has_engine_meta = 0;
    mock_variant_destroy(&g_engine_meta);
    start_next_build(init);
    assert(g_live_variants == 0 && gdblood_sys_live_variant_boxes() == 0);
}

static void run_thread(void *(*body)(void *)) {
    pthread_t thread;
    assert(pthread_create(&thread, NULL, body, NULL) == 0 && pthread_join(thread, NULL) == 0);
}

#define MANY_METHODS 3000

// 60 classes with 50 methods each, half of them under a long class name.
static void *look_up_many_methods(void *first) {
    for (int64_t i = (int64_t)(intptr_t)first; i < MANY_METHODS; ++i) {
        char class_name[200], method_name[16];
        int class_len = snprintf(class_name, sizeof(class_name), "%0*d", i % 2 ? 150 : 3, (int)(i / 50));
        int method_len = snprintf(method_name, sizeof(method_name), "m%d", (int)(i % 50));
        void *found = gdblood_sys_get_method_bind(
            (const uint8_t *)class_name, (size_t)class_len, (const uint8_t *)method_name, (size_t)method_len, i);
        assert(found == (void *)(uintptr_t)(0x2000 + (i & 0xff)));
    }
    return NULL;
}

// Godot is asked for each method once, however many there are and whichever thread calls them.
static void test_many_methods(void) {
    look_up_many_methods(NULL);
    int calls = g_get_method_bind_calls;
    look_up_many_methods(NULL);
    assert(g_get_method_bind_calls == calls);
    run_thread(look_up_many_methods);
    assert(g_get_method_bind_calls == calls);
}

// Godot's next level begins, which has more classes. An editor also ends it.
static void next_level(GDExtensionInitialization *init) {
    init->initialize(init->userdata, GDEXTENSION_INITIALIZATION_EDITOR);
    init->deinitialize(init->userdata, GDEXTENSION_INITIALIZATION_EDITOR);
}

// A method this Godot lacks is asked for once too, until Godot has registered more classes.
static void test_missing_method(GDExtensionInitialization *init) {
    const uint8_t *class_name = (const uint8_t *)"Later", *method_name = (const uint8_t *)"run";
    g_godot_lacks_methods = 1;
    int calls = g_get_method_bind_calls;
    assert(!gdblood_sys_get_method_bind(class_name, 5, method_name, 3, 7));
    assert(!gdblood_sys_get_method_bind(class_name, 5, method_name, 3, 7));
    assert(g_get_method_bind_calls == calls + 1);
    g_godot_lacks_methods = 0;
    next_level(init);
    assert(gdblood_sys_get_method_bind(class_name, 5, method_name, 3, 7));
}

static uint64_t g_copy_start_ns;

// Copies for 2 ms, and adds up what was counted.
static void *copy_once(void *counted_ns) {
    struct timespec run;
    uint64_t begun = gdblood_sys_state_copy_begins(g_copy_start_ns), first, last;
    clock_gettime(CLOCK_THREAD_CPUTIME_ID, &run);
    first = (uint64_t)run.tv_sec * 1000000000u + (uint64_t)run.tv_nsec;
    do {
        clock_gettime(CLOCK_THREAD_CPUTIME_ID, &run);
        last = (uint64_t)run.tv_sec * 1000000000u + (uint64_t)run.tv_nsec;
    } while (last - first < 2000000u);
    *(uint64_t *)counted_ns += gdblood_sys_state_copy_ends(g_copy_start_ns += 2000000u, begun, 10000u);
    return NULL;
}

// Copies count although each is the only one of its thread.
static void test_copies_of_many_threads(void) {
    g_copy_start_ns = 1000000000000u;
    uint64_t counted_ns = 0;
    for (int i = 0; i < 40; ++i) {
        pthread_t thread;
        assert(pthread_create(&thread, NULL, copy_once, &counted_ns) == 0 && pthread_join(thread, NULL) == 0);
    }
    assert(counted_ns >= 39u * 2000000u);
}

static int g_calls_while_destroying;

static void call_while_destroying(void) {
    for (int i = 0; i < 100; ++i) {
        gdblood_sys_value_push_i64(i);
    }
    for (int i = 0; i < 100; ++i) {
        gdblood_variant_t value = {{0}};
        mock_variant_new_nil(&value);
        gdblood_sys_value_pop_into(&value, GDEXTENSION_VARIANT_TYPE_NIL);
        mock_variant_destroy(&value);
    }
    gdblood_sys_ptrcall_begin((void *)(uintptr_t)0x2000, MOCK_NODE);
    gdblood_sys_ptrcall_push_string_utf8((const uint8_t *)"inner", 5);
    assert(gdblood_sys_ptrcall_commit_void() == 1);
    gdblood_sys_emit_signal_begin(MOCK_NODE, (const uint8_t *)"added", 5);
    gdblood_sys_emit_signal_push_i64(1);
    gdblood_sys_emit_signal_commit();
    g_calls_while_destroying++;
}

// Letting go of what a trap left can free an object of a Blood class, which makes calls of its own.
static void test_calls_while_a_trap_is_cleaned_up(void) {
    int variants = g_live_variants, strings = g_live_strings;
    g_on_variant_destroy = call_while_destroying;
    EXPECT_RUNS(MEMBER_STAGE_AND_TRAP, 1, g_last_method_ptrcall_fn((void *)(intptr_t)MEMBER_STAGE_AND_TRAP, g_last_instance, NULL, NULL));
    // Again for what is left in a stage, which holds the value itself.
    for (int stage = 0; stage < 2; ++stage) {
        if (stage == 0) {
            gdblood_sys_value_push_i64(1);
            gdblood_sys_ptrcall_begin((void *)(uintptr_t)0x2000, MOCK_NODE);
            gdblood_sys_ptrcall_push_value(GDEXTENSION_VARIANT_TYPE_NIL);
            g_on_variant_destroy = call_while_destroying;
            gdblood_sys_ptrcall_begin((void *)(uintptr_t)0x2000, MOCK_NODE);
        } else {
            gdblood_sys_emit_signal_begin(MOCK_NODE, (const uint8_t *)"added", 5);
            gdblood_sys_emit_signal_push_i64(1);
            g_on_variant_destroy = call_while_destroying;
            gdblood_sys_emit_signal_begin(MOCK_NODE, (const uint8_t *)"added", 5);
            gdblood_sys_emit_signal_commit();
        }
    }
    assert(g_calls_while_destroying == 3 && g_live_variants == variants && g_live_strings == strings);
}

// Threads that call by number while the numbers are forgotten.
static _Atomic int g_stop_calls;
static void *call_until_stopped(void *unused) {
    while (!g_stop_calls) {
        gdblood_sys_numbered_method(NUMBERED(9, "Node2D.set_y", 0x71));
    }
    return unused;
}

static void test_numbers_forgotten_meanwhile(GDExtensionInitialization *init) {
    pthread_t threads[4];
    for (int i = 0; i < 4; ++i) {
        assert(pthread_create(&threads[i], NULL, call_until_stopped, NULL) == 0);
    }
    for (int i = 0; i < 200; ++i) {
        next_level(init);
        assert(gdblood_sys_numbered_method(NUMBERED(9, "Node2D.set_y", 0x71)) == (void *)0x2071);
    }
    g_stop_calls = 1;
    for (int i = 0; i < 4; ++i) {
        assert(pthread_join(threads[i], NULL) == 0);
    }
    next_level(init);
}

// Threads that find and add methods while the list grows.
static void test_methods_from_many_threads(void) {
    pthread_t threads[8];
    for (intptr_t i = 0; i < 8; ++i) {
        assert(pthread_create(&threads[i], NULL, look_up_many_methods, (void *)(i * 100)) == 0);
    }
    for (int i = 0; i < 8; ++i) {
        assert(pthread_join(threads[i], NULL) == 0);
    }
    assert(gdblood_sys_method_bind_cache_size() == MANY_METHODS);
}

static void keep_a_name(void) {
    // Used as an argument, and dropped with the staged call.
    gdblood_sys_ptrcall_begin(NULL, 0);
    gdblood_sys_ptrcall_push_string_name_utf8((const uint8_t *)"of_a_thread", 11);
    gdblood_sys_ptrcall_begin(NULL, 0);
}

// Leaves something in everything a thread keeps. What is not freed when it ends, LeakSanitizer reports.
static void *use_thread_memory(void *unused) {
    gdblood_sys_state_hold(1, 1, 0);
    gdblood_sys_state_release();
    gdblood_sys_value_push_i64(1);
    gdblood_variant_t value;
    mock_variant_new_nil(&value);
    gdblood_sys_value_pop_into(&value, GDEXTENSION_VARIANT_TYPE_NIL);
    mock_variant_destroy(&value);

    char text[2000];
    memset(text, 'x', sizeof(text));
    gdblood_sys_string_set_variant(&value, (const uint8_t *)text, sizeof(text));
    assert(gdblood_sys_variant_read_utf8(&value) == sizeof(text));
    mock_variant_destroy(&value);

    keep_a_name();
    return unused;
}

static pthread_barrier_t g_godot_stops;

static void *outlive_godot(void *unused) {
    keep_a_name();
    pthread_barrier_wait(&g_godot_stops);
    pthread_barrier_wait(&g_godot_stops);
    return unused;
}

// A thread frees what it kept, but touches no StringName once Godot may be gone.
static void test_thread_end(GDExtensionInitialization *init) {
    init->initialize(init->userdata, GDEXTENSION_INITIALIZATION_SCENE);
    int names = g_live_string_names, variants = g_live_variants;
    run_thread(use_thread_memory);
    assert(g_live_string_names == names && g_live_variants == variants && g_live_strings == 0);

    pthread_t thread;
    assert(pthread_barrier_init(&g_godot_stops, NULL, 2) == 0);
    assert(pthread_create(&thread, NULL, outlive_godot, NULL) == 0);
    pthread_barrier_wait(&g_godot_stops);
    init->deinitialize(init->userdata, GDEXTENSION_INITIALIZATION_SCENE);
    pthread_barrier_wait(&g_godot_stops);
    assert(pthread_join(thread, NULL) == 0);
    assert(g_live_string_names == names + 1);
    g_live_string_names--;

    // The same build starts again and again. It takes no thread-local key for good, of which a process has 1,024.
    for (int i = 0; i < 2000; ++i) {
        init->initialize(init->userdata, GDEXTENSION_INITIALIZATION_SCENE);
        if (i % 100 == 0 || i > 1900) {
            run_thread(use_thread_memory);
        }
        keep_a_name();
        assert(g_live_string_names <= names + 1);
        init->deinitialize(init->userdata, GDEXTENSION_INITIALIZATION_SCENE);
    }
    init->initialize(init->userdata, GDEXTENSION_INITIALIZATION_SCENE);
}

// Methods by number: Godot is asked once for all threads, and what is refused is reported with its name.
static void *call_by_number(void *unused) {
    gdblood_sys_call_void_f64(NUMBERED(5, "Node2D.set_y", 0x71), MOCK_NODE, 1.0);
    return unused;
}

static void test_numbered_calls(GDExtensionInitialization *init) {
    int asked = g_get_method_bind_calls, calls = g_ptrcalls;
    call_by_number(NULL);
    call_by_number(NULL);
    run_thread(call_by_number);
    assert(g_get_method_bind_calls == asked + 1 && g_ptrcalls == calls + 3);
    // A number past the end is slower but works.
    gdblood_sys_call0_void(NUMBERED(4000000000u, "Node2D.set_z", 0x72), MOCK_NODE);
    assert(g_ptrcalls == calls + 4);

    // Results by value, and arguments in cells: f64 and i64.
    gdblood_vec2_t v = gdblood_sys_call0_vec2(NUMBERED(6, "Node2D.get_position", 0x10), MOCK_NODE);
    assert(v.x == 3.5f && v.y == -7.25f);
    uint64_t half;
    memcpy(&half, &(double){0.5}, 8);
    assert(gdblood_sys_call4_f64(NUMBERED(7, "Node2D.sum", 0x30), MOCK_NODE, 5, half, (uint64_t)-3, 0, 0) == -2.5);

    // Freed, null, and freed arguments. A null argument is allowed.
    g_node_freed = 1;
    calls = g_ptrcalls;
    call_by_number(NULL);
    expect_refused("`Node2D.set_y` called on a freed object");
    v = gdblood_sys_call0_vec2(NUMBERED(6, "Node2D.get_position", 0x10), MOCK_NODE);
    assert(v.x == 0.0f && v.y == 0.0f);
    gdblood_sys_call0_void(NUMBERED(5, "Node2D.set_y", 0x71), 0);
    expect_refused("`Node2D.set_y` called on a null object");
    gdblood_sys_call4_void(NUMBERED(5, "Node2D.set_y", 0x71), 0x3000, 9, 1, MOCK_NODE, 0, 0);
    expect_refused("`Node2D.set_y` not called: argument 2 is a freed object");
    assert(g_ptrcalls == calls);
    gdblood_sys_call4_void(NUMBERED(5, "Node2D.set_y", 0x71), 0x3000, 9, 1, 0, 0, 0);
    assert(g_ptrcalls == calls + 1);
    g_node_freed = 0;

    // An edit that is still open is reported.
    int errors = g_error_reports;
    gdblood_sys_state_hold(1, 1, 0);
    call_by_number(NULL);
    gdblood_sys_state_release();
    assert(g_error_reports == errors + 1);

    // A method this Godot lacks, until it has registered more classes.
    g_godot_lacks_methods = 1;
    gdblood_sys_call0_void(NUMBERED(8, "Late.run", 0x73), MOCK_NODE);
    expect_refused("`Late.run` not found in the running Godot version");
    g_godot_lacks_methods = 0;
    next_level(init);
    calls = g_ptrcalls;
    gdblood_sys_call0_void(NUMBERED(8, "Late.run", 0x73), MOCK_NODE);
    assert(g_ptrcalls == calls + 1);

    // A signal from the value stack.
    int signals = g_signals_sent;
    gdblood_sys_value_push_i64(1);
    assert(gdblood_sys_emit_values(MOCK_NODE, (const uint8_t *)"moved", 5, 1) == GDEXTENSION_CALL_OK && g_signals_sent == signals + 1);
    g_node_freed = 1;
    gdblood_sys_value_push_i64(1);
    assert(gdblood_sys_emit_values(MOCK_NODE, (const uint8_t *)"moved", 5, 1) != GDEXTENSION_CALL_OK && g_signals_sent == signals + 1);
    expect_refused("signal `moved` emitted on a freed object");
    g_node_freed = 0;
    assert(g_live_variants == 0);
}

// Once a method, a signal and a name are known, using them again asks Godot for nothing by name.
static void test_known_names_are_kept(void) {
    uint64_t lookups = 0;
    int made = 0, asked = 0;
    for (int round = 0; round < 3; ++round) {
        if (round == 1) {
            lookups = gdblood_sys_name_lookups();
            made = g_string_names_made;
            asked = g_get_method_bind_calls;
        }
        call_by_number(NULL);
        gdblood_sys_call0_vec2(NUMBERED(6, "Node2D.get_position", 0x10), MOCK_NODE);
        gdblood_sys_call4_void(NUMBERED(5, "Node2D.set_y", 0x71), 0x3000, 9, 1, MOCK_NODE, 0, 0);
        gdblood_sys_begin_numbered(NUMBERED(5, "Node2D.set_y", 0x71), MOCK_NODE);
        gdblood_sys_ptrcall_push_string_name_utf8((const uint8_t *)"go", 2);
        gdblood_sys_ptrcall_commit_void();
        gdblood_sys_value_push_i64(1);
        gdblood_sys_emit_values(MOCK_NODE, (const uint8_t *)"moved", 5, 1);
        gdblood_sys_numbered_singleton(3, (const uint8_t *)"Input", 5);
    }
    assert(gdblood_sys_name_lookups() == lookups);
    assert(g_string_names_made == made && g_get_method_bind_calls == asked);
    // And the count does notice a look-up.
    gdblood_sys_get_method_bind((const uint8_t *)"Node2D", 6, (const uint8_t *)"set_y", 5, 0x71);
    assert(gdblood_sys_name_lookups() > lookups);
}

// An object's calls on itself need no look-up, and stop as soon as it is freed.
static void call_self(void) {
    int looked_up = g_objects_looked_up, calls = g_ptrcalls;
    call_by_number(NULL);
    assert(g_ptrcalls == calls + 1 && g_objects_looked_up == looked_up);
    gdblood_sys_call0_void(NUMBERED(5, "Node2D.set_y", 0x71), 0x3000);
    assert(g_objects_looked_up == looked_up + 1);
    if (g_free_during_call) {
        g_last_class_info.free_instance_func((void *)(intptr_t)1, g_last_instance);
        g_node_freed = 1;
        call_by_number(NULL);
        assert(g_ptrcalls == calls + 2);
        expect_refused("`Node2D.set_y` called on a freed object");
        g_node_freed = 0;
    }
}

static pthread_barrier_t g_other_thread;

static void *free_elsewhere(void *instance) {
    pthread_barrier_wait(&g_other_thread);
    g_last_class_info.free_instance_func((void *)(intptr_t)1, instance);
    g_node_freed = 1;
    pthread_barrier_wait(&g_other_thread);
    return NULL;
}

static void call_self_freed_elsewhere(void) {
    call_by_number(NULL);
    pthread_barrier_wait(&g_other_thread);
    pthread_barrier_wait(&g_other_thread);
    int calls = g_ptrcalls;
    call_by_number(NULL);
    assert(g_ptrcalls == calls);
}

// One thread runs a method of 0x1000. Another frees that object, and its record goes to 0x3000. Each stops before
// each of its steps, and the test tries every way to mix them.
static pthread_mutex_t g_step_lock = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t g_step_changed = PTHREAD_COND_INITIALIZER;
static _Thread_local int g_is_replacing;
static int g_replacing_step;  // The step that thread has reached.
static int g_replacing_may;   // It waits before this one.
static int g_replaced_before[3];  // How far it gets before the call reads the id, the address, and the id again.
static int g_places_reached;

static void stop_at_step(int step) {
    if (g_is_replacing != (step <= GDBLOOD_RACE_DONE)) {
        return;
    }
    pthread_mutex_lock(&g_step_lock);
    if (g_is_replacing) {
        g_replacing_step = step;
        pthread_cond_broadcast(&g_step_changed);
        while (step >= g_replacing_may && step != GDBLOOD_RACE_DONE) {
            pthread_cond_wait(&g_step_changed, &g_step_lock);
        }
    } else {
        int place = step - GDBLOOD_RACE_READ_ID;
        g_places_reached |= 1 << place;
        if (g_replacing_may < g_replaced_before[place]) {
            g_replacing_may = g_replaced_before[place];
        }
        pthread_cond_broadcast(&g_step_changed);
        while (g_replacing_step < g_replacing_may) {
            pthread_cond_wait(&g_step_changed, &g_step_lock);
        }
    }
    pthread_mutex_unlock(&g_step_lock);
}

static void *replace_instance(void *instance) {
    g_is_replacing = 1;
    g_last_class_info.free_instance_func((void *)(intptr_t)1, instance);
    assert(g_last_class_info.create_instance_func(g_last_class_info.class_userdata, 0) == (void *)0x3000);
    assert(g_last_instance == instance);
    stop_at_step(GDBLOOD_RACE_DONE);
    return NULL;
}

static uint64_t g_wanted;
static int g_orders_run;

// A call reaches the object it names, or none. 0x1000 can only be reached while it still has its record: Godot does
// not find it any more, as if it had been freed right after its struct.
static void call_in_race(void) {
    pthread_t thread;
    int calls = g_ptrcalls;
    g_replacing_step = -1;
    g_replacing_may = g_places_reached = 0;
    g_next_object = 0x3000;
    g_node_freed = 1;
    g_test_race = stop_at_step;
    assert(pthread_create(&thread, NULL, replace_instance, g_last_instance) == 0);
    gdblood_sys_call0_void(NUMBERED(5, "Node2D.set_y", 0x71), g_wanted);
    g_orders_run++;
    if (g_wanted == MOCK_NODE) {
        int is_still_there = g_replaced_before[2] <= GDBLOOD_RACE_CLEAR_ID;
        assert(g_ptrcalls == calls + is_still_there);
        if (!is_still_there) {
            expect_refused("`Node2D.set_y` called on a freed object");
        }
    } else {
        assert(g_ptrcalls == calls + 1);
    }
    assert(g_ptrcalls == calls || g_last_called == (void *)(uintptr_t)g_wanted);
    assert(g_places_reached & 1);

    pthread_mutex_lock(&g_step_lock);
    g_replacing_may = GDBLOOD_RACE_DONE;
    pthread_cond_broadcast(&g_step_changed);
    pthread_mutex_unlock(&g_step_lock);
    assert(pthread_join(thread, NULL) == 0);
    g_test_race = NULL;

    // The method is still that of the old object, although the record is now another's.
    assert(gdblood_sys_frame_object() == MOCK_NODE);
    calls = g_ptrcalls;
    gdblood_sys_call0_void(NUMBERED(5, "Node2D.set_y", 0x71), MOCK_NODE);
    assert(g_ptrcalls == calls);
    expect_refused("`Node2D.set_y` called on a freed object");
}

static void test_calls_in_every_order(void *class_tag) {
    void *member = (void *)(intptr_t)MEMBER_RUN;
    const uint64_t wanted[] = {MOCK_NODE, 0x3000};
    g_in_call = call_in_race;
    for (int w = 0; w < 2; ++w)
    for (int id = 0; id <= GDBLOOD_RACE_DONE; ++id)
    for (int address = id; address <= GDBLOOD_RACE_DONE; ++address)
    for (int again = address; again <= GDBLOOD_RACE_DONE; ++again) {
        g_wanted = wanted[w];
        g_replaced_before[0] = id;
        g_replaced_before[1] = address;
        g_replaced_before[2] = again;
        g_next_object = MOCK_NODE;
        g_node_freed = 0;
        assert(g_last_class_info.create_instance_func(class_tag, 0) != NULL);
        EXPECT_RUNS(MEMBER_RUN, 1, g_last_class_info.call_virtual_with_data_func(g_last_instance, NULL, member, NULL, NULL));
        g_last_class_info.free_instance_func((void *)(intptr_t)1, g_last_instance);
    }
    assert(g_orders_run == 2 * 84);
}

static void test_calls_on_itself(void *class_tag) {
    int free_events = g_free_events;
    void *member = (void *)(intptr_t)MEMBER_RUN;
    assert(g_last_class_info.create_instance_func(class_tag, 0) != NULL);
    g_in_call = call_self;
    EXPECT_RUNS(MEMBER_RUN, 1, g_last_class_info.call_virtual_with_data_func(g_last_instance, NULL, member, NULL, NULL));
    g_free_during_call = 1;
    EXPECT_RUNS(MEMBER_RUN, 1, g_last_class_info.call_virtual_with_data_func(g_last_instance, NULL, member, NULL, NULL));
    g_free_during_call = 0;

    // The next object may get the same record.
    assert(g_last_class_info.create_instance_func(class_tag, 0) != NULL);
    g_in_call = call_self_freed_elsewhere;
    pthread_t thread;
    assert(pthread_barrier_init(&g_other_thread, NULL, 2) == 0);
    assert(pthread_create(&thread, NULL, free_elsewhere, g_last_instance) == 0);
    EXPECT_RUNS(MEMBER_RUN, 1, g_last_class_info.call_virtual_with_data_func(g_last_instance, NULL, member, NULL, NULL));
    assert(pthread_join(thread, NULL) == 0);
    g_node_freed = 0;

    test_calls_in_every_order(class_tag);
    g_node_freed = 0;
    g_next_object = 0x1000;
    assert(gdblood_sys_live_instances() == 0);
    g_free_events = free_events;
}

// Ends as Blood does with an error on this thread.
__attribute__((noinline)) static void raise_trap(const char *message) {
    jmp_buf back;
    g_trap_message = message;
    if (_setjmp(back) == 0) {
        _longjmp(back, 1);
    }
}
static void *trap_on_thread(void *message) {
    raise_trap((const char *)message);
    return NULL;
}
static pthread_barrier_t g_all_trapped;
static void *trap_and_wait(void *message) {
    raise_trap((const char *)message);
    pthread_barrier_wait(&g_all_trapped);
    return NULL;
}
// The same from another function, so that not one step of the stack is the same.
static void *trap_and_wait_elsewhere(void *message) {
    jmp_buf back;
    if (_setjmp(back) == 0) {
        _longjmp(back, 1);
    }
    pthread_barrier_wait(&g_all_trapped);
    return message;
}
static void trap_on(void *(*body)(void *), const char *message) {
    pthread_t thread;
    assert(pthread_create(&thread, NULL, body, (void *)(uintptr_t)message) == 0 && pthread_join(thread, NULL) == 0);
}

#define OUT_OF_BOUNDS "trap: index_out_of_bounds"
static const char *const ANYWHERE = OUT_OF_BOUNDS " in <std.rt> (a closure ended)";
static const char *const WITH_REASON = OUT_OF_BOUNDS " in game.a at game/a.blood:3:5: index 5001 out of bounds for len 0";
static const char *const PLAIN = OUT_OF_BOUNDS " in game.b at game/a.blood:9:5: index 7 out of bounds for len 3";

static void trap_in_two_closures(void) {
    trap_on(trap_on_thread, WITH_REASON);
    trap_on(trap_on_thread, PLAIN);
    raise_trap(ANYWHERE);
    g_trapped = 1;
}
static void trap_in_one_closure(void) {
    trap_on(trap_on_thread, PLAIN);
    raise_trap(ANYWHERE);
    g_trapped = 1;
}
static void trap_after_another_callback(void) {
    g_in_call = trap_in_one_closure;
    g_last_method_ptrcall_fn((void *)(intptr_t)MEMBER_RUN, g_last_instance, NULL, NULL);
    trap_on(trap_on_thread, OUT_OF_BOUNDS " in game.c at game/a.blood:20:5: index 1 out of bounds for len 1");
    raise_trap(ANYWHERE);
    g_trapped = 1;
}

// Errors of closures on other threads: each is named once, with its reason, and in the callback that it ended.
static void test_errors_in_closures(void *class_tag) {
    g_last_class_info.create_instance_func(class_tag, 0);
    const char *message = g_trap_message;
    const int free_events = g_free_events;
    const uint64_t before = gdblood_trap_count();
    raise_trap(PLAIN);
    // Not on every system.
    if (gdblood_trap_count() > before) {
        g_reason_taken = 0;
        g_in_call = trap_in_two_closures;
        g_last_method_ptrcall_fn((void *)(intptr_t)MEMBER_RUN, g_last_instance, NULL, NULL);
        assert(strstr(g_last_error, "several threads") && strstr(g_last_error, "a.blood:9:5: index 7"));
        // It may be the reason of a job, which will ask for it.
        assert(strstr(g_last_error, "the reason") && !strstr(g_last_error, "index 5001") && !g_reason_taken);

        g_in_call = trap_after_another_callback;
        g_last_method_ptrcall_fn((void *)(intptr_t)MEMBER_RUN, g_last_instance, NULL, NULL);
        assert(strstr(g_last_error, "a.blood:20:5") && !strstr(g_last_error, "a.blood:9:5"));

        // What the stacks of all threads have in common is nothing, also if the third is like the first.
        const uint64_t since = gdblood_trap_count();
        pthread_t threads[3];
        g_trap_message = PLAIN;
        assert(pthread_barrier_init(&g_all_trapped, NULL, 4) == 0);
        for (uint64_t i = 0; i < 3; ++i) {
            assert(pthread_create(&threads[i], NULL, i == 1 ? trap_and_wait_elsewhere : trap_and_wait, (void *)(uintptr_t)PLAIN) == 0);
            while (gdblood_trap_count() < since + i + 1) {
                sched_yield();
            }
        }
        pthread_barrier_wait(&g_all_trapped);
        for (int i = 0; i < 3; ++i) {
            assert(pthread_join(threads[i], NULL) == 0);
        }
        assert(pthread_barrier_destroy(&g_all_trapped) == 0);
        gdblood_stack_t two = {.count = 0};
        char *better = gdblood_trap_elsewhere(ANYWHERE, since, &two);
        assert(better && strcmp(better, PLAIN) == 0);
        free(better);
        assert(two.count == 0);
    }
    g_trap_message = message;
    g_trapped = 0;
    g_last_class_info.free_instance_func(class_tag, g_last_instance);
    g_free_events = free_events;
}

static int64_t g_answers = 0;
static int64_t g_last_answer = -1;
static int64_t g_answer_sum = 0;
static uint64_t g_start_in_answer = 0;
static const uint64_t g_shared_boxes[3] = {1200, 1201, 1200};
static size_t g_shared_count = 0;
static uint64_t start_job(uint64_t function, uint64_t input) {
    gdblood_sys_value_push_i64(0);  // In place of a Callable.
    return gdblood_sys_job_start(function, input, g_shared_boxes, g_shared_count, MOCK_NODE, (const uint8_t *)"job", 3);
}
static gdblood_variant_t g_given_by_handler;
static void mock_answered_job(int64_t result) {
    g_answers++;
    if (g_kept_by_job) {
        gdblood_sys_value_push_kept_callable(g_kept_by_job);
        gdblood_sys_value_pop_into(&g_given_by_handler, 0);
    }
    g_last_answer = result;
    g_answer_sum += result;
    if (g_start_in_answer) {
        uint64_t input = g_start_in_answer;
        g_start_in_answer = 0;
        start_job(JOB_DOUBLES, input);
        // As a modal dialog would.
        g_after_frame();
    }
}
static void run_frames_until(int64_t answers) {
    while (g_answers < answers) {
        g_after_frame();
        sched_yield();
    }
    assert(g_answers == answers);
}

static void let_go_of_jobs(void) {
    gdblood_sys_job_fields(MOCK_NODE, NULL, 0);
}

static void test_jobs(void) {
    const int variants = g_live_variants;
    uint64_t run = start_job(JOB_DOUBLES, 21);
    assert(run != 0 && gdblood_sys_job_is_running(run) && g_answers == 0);
    run_frames_until(1);
    // The mock's handler takes no box, so the result is dropped after it.
    assert(g_last_answer == 42 && g_results_dropped == 1);
    assert(!gdblood_sys_job_is_running(run) && gdblood_sys_job_progress(run) == 1.0);
    assert(!gdblood_sys_job_is_running(0) && gdblood_sys_job_progress(0) == 0.0);

    // Progress is read, and the job cancelled, while it runs.
    run = start_job(JOB_WAITS, 21);
    while (gdblood_sys_job_progress(run) == 0.0) {
        g_after_frame();
    }
    gdblood_sys_job_cancel(run);
    run_frames_until(2);
    assert(g_last_answer == 1);

    // There was no room for the input. The handler hears of it, but not before the next frame.
    const int run_before = g_jobs_run, dropped_before = g_inputs_dropped;
    run = start_job(JOB_DOUBLES, 0);
    start_job(JOB_DOUBLES, 21);
    assert(run != 0 && gdblood_sys_job_is_running(run) && g_answers == 2);
    run_frames_until(4);
    assert(g_answer_sum >= 42 && !gdblood_sys_job_is_running(run));
    assert(g_jobs_run == run_before + 1 && g_inputs_dropped == dropped_before);
    g_answers = 2;
    g_results_dropped = 1;

    // A trap, and no thread to have.
    int reports = g_error_reports;
    start_job(JOB_TRAPS, 21);
    run_frames_until(3);
    assert(g_last_answer == 0 && g_error_reports == reports + 1);
    assert(strcmp(g_last_error_function, "job") == 0);
    // The thread of the last job could still take the next one.
    while (g_threads > 0) {
        g_after_frame();
        sched_yield();
    }
    g_no_thread = 1;
    start_job(JOB_DOUBLES, 21);
    run_frames_until(4);
    g_no_thread = 0;
    assert(g_last_answer == 0 && g_error_reports == reports + 2 && g_inputs_dropped == 1);

    // A field has room for one job. The one before is not heard, whether it runs, waits or has ended.
    const int64_t before = g_answers;
    for (int round = 0; round < 300; ++round) {
        const uint64_t first = start_job(round % 2 ? JOB_WAITS : JOB_DOUBLES, 21);
        gdblood_sys_job_fields(MOCK_NODE, (const uint64_t[]){0, first}, 2);
        nanosleep(&(struct timespec){0, round % 7 * 20000}, NULL);
        const uint64_t second = start_job(JOB_DOUBLES, 30);
        // In the other field too it is the same job.
        gdblood_sys_job_fields(MOCK_NODE, (const uint64_t[]){first, second}, 2);
        assert(gdblood_sys_job_is_running(first));
        gdblood_sys_job_fields(MOCK_NODE + 1, NULL, 0);
        assert(gdblood_sys_job_is_running(first));
        gdblood_sys_job_fields(MOCK_NODE, (const uint64_t[]){0, second}, 2);
        assert(!gdblood_sys_job_is_running(first) && gdblood_sys_job_progress(first) == 1.0);
        run_frames_until(before + round + 1);
        assert(g_last_answer == 60);
    }
    while (g_threads > 0) {
        g_after_frame();
        sched_yield();
    }
    // A trap in a job that nobody hears of is reported all the same.
    run = start_job(JOB_TRAPS, 21);
    gdblood_sys_job_fields(MOCK_NODE, &run, 1);
    gdblood_sys_job_fields(MOCK_NODE, NULL, 0);
    while (g_threads > 0) {
        g_after_frame();
        sched_yield();
    }
    // Nor does anybody hear of it if the job is let go while its error is printed.
    run = start_job(JOB_TRAPS, 21);
    gdblood_sys_job_fields(MOCK_NODE, &run, 1);
    g_in_print = let_go_of_jobs;
    while (g_threads > 0) {
        g_after_frame();
        sched_yield();
    }
    assert(!g_in_print && g_answers == before + 300);
    g_answers = before;
    g_inputs_dropped = 1;
    // Two values that jobs share stay until the last of them has ended, also if one is lent twice.
    g_frozen_dropped = 0;
    g_shared_count = 3;
    run = start_job(JOB_WAITS, 21);
    start_job(JOB_TRAPS, 21);
    run_frames_until(5);
    g_shared_count = 0;
    g_after_frame();
    assert(g_frozen_dropped == 0);
    gdblood_sys_job_cancel(run);
    run_frames_until(6);
    g_after_frame();
    assert(g_frozen_dropped == 2);
    g_answers -= 2;

    // A value that a job made ready for Godot lives until the handler has returned, or as long as somebody has it.
    reports = g_error_reports;
    const uintptr_t next_object = g_next_object;
    g_next_object = MOCK_RESOURCE + 0x30;
    g_resource_references[3] = 1;
    start_job(JOB_KEEPS, 21);
    run_frames_until(5);
    assert(g_kept_by_job == g_next_object && g_resource_references[3] == 0);
    const mock_variant_t *given = NULL;
    memcpy(&given, &g_given_by_handler, sizeof(given));
    assert(given->type == GDEXTENSION_VARIANT_TYPE_ARRAY && given->data.list->count == 2);
    mock_variant_destroy(&g_given_by_handler);
    assert(g_error_reports == reports + 1);
    expect_refused("the job `job` made a `GodotValue` that is nested over 100 deep, and what is deeper arrives as null");
    // Afterwards it is lost, and that is said.
    gdblood_sys_value_push_kept_callable(g_kept_by_job);
    gdblood_sys_value_pop_into(&g_given_by_handler, 0);
    mock_variant_destroy(&g_given_by_handler);
    assert(g_error_reports == reports + 2 && strstr(g_last_error, "`GodotValue` that no field keeps any more, and arrives empty"));
    // The scene may free any object while a job runs, so none gets into a value.
    g_resource_references[3] = 1;
    start_job(JOB_HIDES, 21);
    run_frames_until(6);
    memcpy(&given, &g_given_by_handler, sizeof(given));
    assert(given->type == GDEXTENSION_VARIANT_TYPE_ARRAY && mock_of(&given->data.list->items[1])->data.obj == NULL);
    mock_variant_destroy(&g_given_by_handler);
    assert(g_error_reports == reports + 3 && strstr(g_last_error, "the job `job` put an object into a `GodotValue`"));
    g_kept_by_job = 0;
    g_next_object = next_object;
    g_answers -= 2;

    // Many, one of which starts another as it ends.
    g_start_in_answer = 100;
    for (uint64_t i = 1; i <= 8; ++i) {
        start_job(JOB_DOUBLES, i);
    }
    run_frames_until(13);

    // The object goes while its job runs: nobody hears of it.
    const int dropped = g_results_dropped;
    start_job(JOB_WAITS, 21);
    // Otherwise it is cancelled before it has a result.
    while (g_jobs_running == 0) {
        sched_yield();
    }
    g_node_freed = 1;
    while (g_results_dropped == dropped) {
        g_after_frame();
        sched_yield();
    }
    g_node_freed = 0;
    assert(g_answers == 13 && g_live_variants == variants);

    // A thousand in one frame: no more than 16 threads are there at once, and each job is answered once.
    int64_t sum = 0;
    g_answer_sum = 0;
    for (uint64_t i = 1; i <= 1000; ++i) {
        assert(start_job(JOB_DOUBLES, i) != 0);
        sum += 2 * (int64_t)i;
    }
    run_frames_until(1013);
    assert(g_answer_sum == sum && g_most_threads == 16);

    // The threads are all busy, so the ones that wait hear at once that they are cancelled, and never run.
    uint64_t waits[1000];
    g_most_running = 0;
    for (int i = 0; i < 16; ++i) {
        waits[i] = start_job(JOB_WAITS, 21);
    }
    // A thread of the jobs before may have ended just now, which the next frame finds out.
    while (g_jobs_running < 16) {
        g_after_frame();
        sched_yield();
    }
    const int ran = g_jobs_run, unused = g_inputs_dropped;
    for (int i = 16; i < 1000; ++i) {
        waits[i] = start_job(JOB_DOUBLES, 21);
        assert(gdblood_sys_job_is_running(waits[i]) && gdblood_sys_job_progress(waits[i]) == 0.0);
    }
    for (int i = 16; i < 1000; ++i) {
        gdblood_sys_job_cancel(waits[i]);
    }
    run_frames_until(1013 + 984);
    assert(g_last_answer == 1 && g_jobs_run == ran && g_inputs_dropped == unused + 984 && g_most_running == 16);
    // Sixteen that never end hold up the others for a second, and not again after that.
    const int64_t answered = g_answers;
    g_answer_sum = 0;
    for (int i = 0; i < 3; ++i) {
        start_job(JOB_DOUBLES, 5);
    }
    for (int i = 0; i < 20; ++i) {
        g_after_frame();
    }
    g_milliseconds += 999;
    g_after_frame();
    assert(g_threads == 16 && g_answers == answered);
    g_milliseconds += 1;
    run_frames_until(answered + 3);
    assert(g_answer_sum == 30 && g_most_threads == 17 && g_jobs_running == 16);
    while (g_threads > 16) {
        g_after_frame();
        sched_yield();
    }
    start_job(JOB_DOUBLES, 5);
    run_frames_until(answered + 4);

    // One of them ends just when the next may pass them: every job is answered once, and no more run than have to.
    int64_t heard = answered + 4;
    for (int round = 0; round < 200; ++round) {
        uint64_t *one = &waits[1 + round % 15];
        // With fewer than 16 threads for a moment, no more than 16 are allowed again.
        gdblood_sys_job_cancel(*one);
        run_frames_until(++heard);
        while (g_threads > 15) {
            g_after_frame();
            sched_yield();
        }
        *one = start_job(JOB_WAITS, 21);
        while (g_jobs_running < 16) {
            sched_yield();
        }
        start_job(JOB_DOUBLES, 5);
        g_after_frame();
        assert(g_threads == 16);
        gdblood_sys_job_cancel(*one);
        nanosleep(&(struct timespec){0, round * 8000}, NULL);
        g_milliseconds += 1000;
        heard += 2;
        run_frames_until(heard);
        *one = start_job(JOB_WAITS, 21);
        while (g_jobs_running < 16) {
            g_after_frame();
            sched_yield();
        }
    }
    assert(g_most_threads == 17 && g_jobs_running == 16);
    g_answers = answered + 4;

    // Very many of them are named in a warning, once.
    uint64_t endless[60];
    const int warnings = g_warnings;
    for (int i = 0; i < 60; ++i) {
        endless[i] = start_job(JOB_WAITS, 21);
    }
    while (g_jobs_running < 16 + 60) {
        g_after_frame();
        g_milliseconds += 100;
        sched_yield();
    }
    assert(g_warnings == warnings + 1 && strstr(g_last_warning, "have run for long") && strstr(g_last_warning, "`gdblood.Progress`."));
    for (int i = 0; i < 60; ++i) {
        gdblood_sys_job_cancel(endless[i]);
    }
    run_frames_until(answered + 4 + 60);
    g_answers -= 64;
    for (int i = 1; i < 16; ++i) {
        gdblood_sys_job_cancel(waits[i]);
    }
    run_frames_until(1013 + 984 + 15);
    // That the system has no thread for another does not matter while one runs, which comes to it.
    g_no_thread = 1;
    start_job(JOB_DOUBLES, 4);
    g_no_thread = 0;
    gdblood_sys_job_cancel(waits[0]);
    g_answer_sum = 0;
    run_frames_until(1013 + 984 + 17);
    assert(g_answer_sum == 1 + 8);
    assert(g_live_variants == variants && g_jobs_running == 0);
}

// A job that does not stop is left behind. It must not get at Godot, which may be gone, and what it made so far goes.
static void test_job_that_is_left(GDExtensionInitialization *init) {
    const uintptr_t next_object = g_next_object;
    const int64_t answers = g_answers;
    g_next_object = MOCK_RESOURCE + 0x30;
    g_resource_references[3] = 1;
    lose_memory(1);
    start_job(JOB_IS_LEFT, 21);
    lose_memory(0);
    while (g_left_step < 1) {
        sched_yield();
    }
    assert(g_resource_references[3] == 1);
    g_rest_milliseconds = 1000;
    init->deinitialize(init->userdata, GDEXTENSION_INITIALIZATION_SCENE);
    g_rest_milliseconds = 1;
    assert(g_resource_references[3] == 0 && strstr(g_last_warning, "did not stop within 5 seconds"));
    // Not in a thread's stack of values, which is lost, but for the 8 that it has.
    assert(g_live_variants == 1);
    g_left_step = 2;
    while (g_left_step < 3) {
        sched_yield();
    }
    g_next_object = next_object;
    start_next_build(init);
    while (g_threads > 0) {
        g_after_frame();
        sched_yield();
    }
    assert(g_answers == answers);
    g_live_variants--;
}

static void run_member(int member) {
    g_last_class_info.call_virtual_with_data_func(g_last_instance, NULL, (void *)(intptr_t)member, NULL, NULL);
}

static uint64_t g_shown_cell;
static void change_it(void) { gdblood_sys_state_changed(g_shown_cell); }

static void change_twice(void) {
    change_it();
    run_member(MEMBER_READY);
    change_it();
}

static void change_once_more(void) {
    if (g_member_calls[MEMBER_CHANGED] == 1) {
        change_it();
    }
}

static void call_what_changes(void) {
    g_in_call = change_it;
    run_member(MEMBER_RUN);
}

static void show_while_held(void) {
    change_it();
    gdblood_sys_state_hold(77, MOCK_NODE, 0);
    assert(gdblood_sys_show_changes());
    gdblood_sys_state_release();
}

static void show_within(void) { assert(!gdblood_sys_show_changes()); }

static void free_itself(void) { g_last_class_info.free_instance_func((void *)(intptr_t)1, g_last_instance); }

static void *only_change_it(void *unused) {
    (void)unused;
    change_it();
    return NULL;
}

static void change_elsewhere(void) {
    pthread_t thread;
    assert(pthread_create(&thread, NULL, only_change_it, NULL) == 0);
    assert(pthread_join(thread, NULL) == 0);
}

uint8_t gdblood_test_wake(void);

static void call_and_draw(void (*in_call)(void)) {
    g_in_call = in_call;
    run_member(MEMBER_RUN);
    gdblood_test_wake();
    g_after_frame();
}

// A modal dialog draws frames in the middle of a call.
static void draw_within(void) {
    change_it();
    assert(gdblood_test_wake());
    g_after_frame();
    assert(g_member_calls[MEMBER_CHANGED] == 0);
}

static int times_shown(void) {
    const int times = g_member_calls[MEMBER_CHANGED];
    g_member_calls[MEMBER_CHANGED] = 0;
    return times;
}

// `changed` runs from Godot's queue, however often the object changed before.
static void test_showing(void *class_tag) {
    const int free_events = g_free_events;
    gdblood_sys_listen_changes(1, MEMBER_CHANGED, 0);
    assert(g_last_class_info.create_instance_func(class_tag, 0) != NULL);
    g_shown_cell = last_cell();
    assert(gdblood_test_wake() && times_shown() == 1);
    g_in_call = change_twice;
    run_member(MEMBER_RUN);
    assert(times_shown() == 0);
    assert(gdblood_test_wake() && times_shown() == 1);
    // Godot empties its queue several times a frame.
    run_member(MEMBER_RUN);
    assert(gdblood_test_wake() && times_shown() == 1);
    assert(!gdblood_test_wake());
    g_after_frame();
    run_member(MEMBER_READY);
    assert(!gdblood_test_wake());

    const struct {
        void (*in_changed)(void);
        int times;
        const char *error;  // The mock calls every member `add`.
    } cases[] = {{change_once_more, 2, NULL}, {change_it, 8, "It changes the object itself"},
                 {call_what_changes, 8, "Something it does runs `Adder.add`"}};
    for (size_t i = 0; i < sizeof(cases) / sizeof(cases[0]); ++i) {
        const int errors = g_error_reports;
        g_in_changed = cases[i].in_changed;
        call_and_draw(change_it);
        assert(times_shown() == cases[i].times && g_error_reports == errors);
        if (cases[i].error) {
            // It goes on in the next frame. In the third one it is a mistake, which is said once until it has settled.
            for (int frame = 2; frame < 6; ++frame) {
                call_and_draw(change_it);
                assert(times_shown() == 8 && g_error_reports == errors + (frame >= 3));
            }
            assert(strstr(g_last_error, cases[i].error));
            g_in_changed = NULL;
            call_and_draw(change_it);
            assert(times_shown() == 1);
        }
        g_in_changed = NULL;
        assert(!gdblood_test_wake());
        g_after_frame();
        g_after_frame();
    }
    // One that asks for another go each time does not keep Godot from drawing.
    const int errors = g_error_reports;
    for (int frame = 1; frame < 5; ++frame) {
        int shown = 0;
        change_it();
        while (gdblood_test_wake()) {
            shown += times_shown();
            change_it();
        }
        assert(shown == 100 && g_error_reports == errors + (frame >= 3));
        g_after_frame();
    }
    assert(gdblood_test_wake() && times_shown() == 1);

    // Asked for at once, but not inside another `changed`, on another thread or for an object that is being changed.
    change_it();
    g_in_changed = show_within;
    assert(gdblood_sys_show_changes() && times_shown() == 1);
    g_in_changed = NULL;
    call_and_draw(show_while_held);
    assert(times_shown() == 0);
    assert(gdblood_test_wake() && times_shown() == 1);
    g_in_call = draw_within;
    run_member(MEMBER_RUN);
    assert(gdblood_test_wake() && times_shown() == 1);
    g_after_frame();

    // What another thread changes during `changed` is not another round. It waits for the next frame, each time.
    change_elsewhere();
    assert(times_shown() == 0);
    g_in_changed = change_elsewhere;
    for (int i = 0; i < 20; ++i) {
        assert(gdblood_test_wake() && times_shown() == 1);
        g_after_frame();
    }
    g_in_changed = NULL;
    assert(gdblood_test_wake() && times_shown() == 1);
    g_after_frame();
    assert(!gdblood_test_wake());

    // Freed by its own `changed`, and before it.
    g_in_changed = free_itself;
    call_and_draw(change_it);
    assert(times_shown() == 1 && gdblood_sys_live_instances() == 0);
    g_in_changed = NULL;
    assert(g_last_class_info.create_instance_func(class_tag, 0) != NULL);
    free_itself();
    gdblood_test_wake();
    assert(times_shown() == 0);

    // A class without `changed` calls nothing.
    gdblood_sys_listen_changes(1, 0, 0);
    assert(g_last_class_info.create_instance_func(class_tag, 0) != NULL);
    run_member(MEMBER_READY);
    g_after_frame();
    assert(!gdblood_test_wake() && times_shown() == 0);
    free_itself();
    g_free_events = free_events;
}

static void test_blood_classes(void) {
    GDExtensionInitialization init;
    memset(&init, 0, sizeof(init));
    assert(gdblood_sys_library_init((void *)mock_get_proc_address, NULL, &init) == 1);
    init.initialize(init.userdata, GDEXTENSION_INITIALIZATION_SCENE);
    void *class_tag = g_last_class_info.class_userdata;
    void *method_tag = (void *)(intptr_t)MEMBER_ADD;

    // A struct that cannot be created takes its engine object with it.
    g_create_fails = 1;
    assert(g_last_class_info.create_instance_func(class_tag, 1) == NULL);
    assert(g_objects_destroyed == 1 && gdblood_sys_live_instances() == 0);
    g_create_fails = 0;
    void *object = g_last_class_info.create_instance_func(class_tag, 1);
    assert(object != NULL);
    assert(gdblood_sys_live_instances() == 1);

    // The struct is found again from its object, but only as its own class.
    assert(gdblood_sys_object_state(mock_get_instance_id(object), (const uint8_t *)"Adder", 5) == 77);
    assert(gdblood_sys_object_state(mock_get_instance_id(object), (const uint8_t *)"Other", 5) == 0);
    assert(gdblood_sys_object_state(mock_get_instance_id(&init), (const uint8_t *)"Adder", 5) == 0);
    assert(gdblood_sys_object_state(0, (const uint8_t *)"Adder", 5) == 0);

    // Virtuals resolve once by name and hash, then call by member number.
    gdblood_string_name_t ready = {{0}};
    gdblood_sys_string_name_new_utf8(&ready, (const uint8_t *)"_ready", 6);
    assert(g_last_class_info.get_virtual_call_data_func(class_tag, &ready, 7) == NULL);
    void *member = g_last_class_info.get_virtual_call_data_func(class_tag, &ready, 42);
    assert(member == (void *)(intptr_t)MEMBER_READY);
    EXPECT_RUNS(MEMBER_READY, 1, g_last_class_info.call_virtual_with_data_func(g_last_instance, &ready, member, NULL, NULL));
    assert(g_seen_handle == 77);

    // Direct plain-state virtual fast path (tagged with GDBLOOD_VIRTUAL_FAST_F64_BIT = 1 << 30).
    {
        void *fast_member = (void *)((uintptr_t)MEMBER_READY | ((uintptr_t)1 << 30));
        const double dt = 0.0165;
        const void *dt_args[1] = {&dt};

        // status = 0: handled directly without invoking gdblood_dispatch.
        g_tick_calls = 0;
        g_tick_return = 0;
        g_tick_trap = 0;
        int calls_before = all_member_calls();
        g_last_class_info.call_virtual_with_data_func(g_last_instance, &ready, fast_member, dt_args, NULL);
        assert(g_tick_calls == 1 && g_tick_member == MEMBER_READY && fabs(g_tick_delta - dt) < 1e-12 && all_member_calls() == calls_before);

        // status = 1: handled directly and queues change notification.
        g_tick_return = 1;
        g_last_class_info.call_virtual_with_data_func(g_last_instance, &ready, fast_member, dt_args, NULL);
        assert(g_tick_calls == 2 && all_member_calls() == calls_before);

        // status = -1: falls back cleanly to full gdblood_run_frame / gdblood_dispatch.
        g_tick_return = -1;
        EXPECT_RUNS(MEMBER_READY, 1, g_last_class_info.call_virtual_with_data_func(g_last_instance, &ready, fast_member, dt_args, NULL));
        assert(g_tick_calls == 3);

        // Trap in gdblood_dispatch_tick reports error and does not fall back to gdblood_dispatch.
        const char *saved_trap_msg = g_trap_message;
        g_tick_return = 0;
        g_tick_trap = 1;
        int errs = g_error_reports;
        calls_before = all_member_calls();
        g_last_class_info.call_virtual_with_data_func(g_last_instance, &ready, fast_member, dt_args, NULL);
        assert(g_tick_calls == 4 && all_member_calls() == calls_before && g_error_reports == errs + 1);
        g_tick_trap = 0;
        g_trap_message = saved_trap_msg;
    }

    // FloatBuffer allocated inside a callback that traps is automatically freed (0 leaks).
    {
        const char *saved_trap_msg = g_trap_message;
        assert(gdblood_sys_live_float_buffers() == 0);
        int errs = g_error_reports;
        g_in_call = alloc_float_buffer_then_trap;
        g_last_method_ptrcall_fn((void *)(intptr_t)MEMBER_RUN, g_last_instance, NULL, NULL);
        g_in_call = NULL;
        g_trap_message = saved_trap_msg;
        assert(g_error_reports == errs + 1);
        assert(gdblood_sys_live_float_buffers() == 0);
    }
    gdblood_sys_string_name_destroy(&ready);

    // A notification reaches the member that listens for it.
    EXPECT_RUNS(MEMBER_NOTIFIED, 1, g_last_class_info.notification_func(g_last_instance, 13, 0));
    assert(g_last_notification == 13);

    // An untyped argument and result cross as Variants.
    gdblood_variant_t any, echoed;
    const void *any_args[1] = {&any};
    GDExtensionCallError any_error;
    gdblood_sys_variant_from_i64(&any, 9);
    mock_variant_new_nil(&echoed);
    EXPECT_RUNS(MEMBER_ECHO, 1, g_last_method_call_fn((void *)(intptr_t)MEMBER_ECHO, g_last_instance, (const GDExtensionConstVariantPtr *)any_args, 1, &echoed, &any_error));
    assert(gdblood_sys_variant_to_i64(&echoed) == 9 && gdblood_sys_live_variant_boxes() == 0);
    mock_variant_destroy(&echoed);
    mock_variant_destroy(&any);

    // Typed calls pass raw values; the signal goes out at once.
    int64_t a = 40, b = 2, sum = 0;
    const void *typed[2] = {&a, &b};
    int signals = g_signals_sent;
    EXPECT_RUNS(MEMBER_ADD, 1, g_last_method_ptrcall_fn(method_tag, g_last_instance, typed, &sum));
    assert(sum == 42 && g_signals_sent == signals + 1);

    // Variant calls convert numbers and name the argument that does not fit.
    gdblood_variant_t args[2], result;
    const void *variants[2] = {&args[0], &args[1]};
    GDExtensionCallError error;
    gdblood_sys_variant_from_f64(&args[0], 3.0);
    gdblood_sys_variant_from_i64(&args[1], 4);
    EXPECT_RUNS(MEMBER_ADD, 1, g_last_method_call_fn(method_tag, g_last_instance, (const GDExtensionConstVariantPtr *)variants, 2, &result, &error));
    assert(error.error == GDEXTENSION_CALL_OK && gdblood_sys_variant_to_i64(&result) == 7);
    mock_variant_destroy(&result);
    EXPECT_RUNS(MEMBER_ADD, 1, g_last_method_call_fn(method_tag, g_last_instance, (const GDExtensionConstVariantPtr *)variants, 1, &result, &error));
    assert(error.error == GDEXTENSION_CALL_ERROR_TOO_FEW_ARGUMENTS && error.expected == 2);
    mock_variant_destroy(&result);
    mock_variant_destroy(&args[1]);
    gdblood_sys_string_set_variant(&args[1], (const uint8_t *)"four", 4);
    EXPECT_RUNS(MEMBER_ADD, 1, g_last_method_call_fn(method_tag, g_last_instance, (const GDExtensionConstVariantPtr *)variants, 2, &result, &error));
    assert(error.error == GDEXTENSION_CALL_ERROR_INVALID_ARGUMENT && error.argument == 1);
    assert(error.expected == GDEXTENSION_VARIANT_TYPE_INT);
    // Typed GDScript trusts the declared type even when the call failed.
    assert(gdblood_sys_variant_get_type(&result) == GDEXTENSION_VARIANT_TYPE_INT);
    mock_variant_destroy(&result);
    mock_variant_destroy(&args[0]);
    mock_variant_destroy(&args[1]);

    // A method may free its own object, even while it is editing it: one free. The signal it emits
    // meanwhile is reported.
    g_free_during_call = 1;
    g_hold_during_call = 1;
    int errors = g_error_reports;
    EXPECT_RUNS(MEMBER_ADD, 1, g_last_method_ptrcall_fn(method_tag, g_last_instance, typed, &sum));
    assert(sum == 42 && g_free_events == 1);
    assert(g_error_reports == errors + 1 && strcmp(g_last_error_function, "Adder.add") == 0);
    assert(gdblood_sys_live_instances() == 0 && g_live_variants == 0);
    g_free_during_call = 0;

    // A trap in an edit is reported once, with what became of the values, and returns zero. The
    // object stays in use. A trap that gdblood caused says only why.
    assert(g_last_class_info.create_instance_func(class_tag, 0) != NULL);
    errors = g_error_reports;
    g_trap_next_call = 1;
    EXPECT_RUNS(MEMBER_ADD, 1, g_last_method_ptrcall_fn(method_tag, g_last_instance, typed, &sum));
    assert(sum == 0 && g_error_reports == errors + 1 && g_recover_events == 1);
    assert(strstr(g_last_error, "trap: mock\n") == g_last_error);
    assert(strstr(g_last_error, "keeps the values from before it: Adder#"));
    g_edit_in_place = 1;
    g_trap_message = "trap: bounds_check in 0a1b (expr 1): index 18446744073709551615 out of bounds for len 0";
    EXPECT_RUNS(MEMBER_ADD, 1, g_last_method_ptrcall_fn(method_tag, g_last_instance, typed, &sum));
    assert(g_recover_events == 2 && strstr(g_last_error, "too far\n") == g_last_error);
    assert(strstr(g_last_error, "back to their defaults: Adder#"));
    // The author's own wrong index stays as it is.
    g_trap_message = "trap: bounds_check in a.b at a.blood:1: index 3 out of bounds for len 0";
    EXPECT_RUNS(MEMBER_ADD, 1, g_last_method_ptrcall_fn(method_tag, g_last_instance, typed, &sum));
    assert(g_recover_events == 3 && strstr(g_last_error, g_trap_message) == g_last_error);
    g_trap_message = "trap: mock";
    g_hold_during_call = 0;
    g_trap_next_call = 0;
    g_seen_handle = 0;
    EXPECT_RUNS(MEMBER_READY, 1, g_last_class_info.call_virtual_with_data_func(g_last_instance, NULL, member, NULL, NULL));
    assert(g_seen_handle == 77);
    // Long copies are reported once, when 20 of them take 10 ms of one second.
    const uint8_t *adder = (const uint8_t *)"Adder";
    int warnings = g_warnings;
    uint64_t now = 5000000000u;
    for (int i = 0; i < 100; ++i) {
        assert(gdblood_sys_state_copied(adder, 5, now += 1000000u, 90000u) == 0);  // 9 ms in 0.1 s
    }
    for (int i = 0; i < 19; ++i) {
        assert(gdblood_sys_state_copied(adder, 5, now += 2000000000u, 9000000u) == 0);  // each in a second of its own
    }
    assert(gdblood_sys_state_copied((const uint8_t *)"Unknown", 7, now, 9000000000u) == 0);
    now += 2000000000u;
    for (int i = 0; i < 300; ++i) {
        const uint64_t told = gdblood_sys_state_copied(adder, 5, now += 3000000u, 100000u);
        assert(told == (i == 99 ? ((uint64_t)100 << 32 | 10) : 0));
    }
    assert(g_warnings == warnings);
    gdblood_sys_warn_of_copies((const uint8_t *)"copied it, twice", 9);
    assert(g_warnings == warnings + 1 && strcmp(g_last_warning, "`edit` copied it") == 0);
    // Time that a thread waited is not time spent on a copy, and copies are measured only after a long one.
    assert(gdblood_sys_state_copy_begins(now) == 0);
    assert(gdblood_sys_state_copy_ends(now, 0, 10000u) == 0);
    uint64_t begun = gdblood_sys_state_copy_begins(now + 1000000u);
    assert(begun != 0);
    assert(nanosleep(&(struct timespec){0, 20000000}, NULL) == 0);
    assert(gdblood_sys_state_copy_ends(now + 21000000u, begun, 10000000u) == 0);
    assert(gdblood_sys_state_copy_ends(now + 21000000u, 1, 10000u) > 10000u);
    assert(gdblood_sys_state_copy_begins(now + 120000000u) != 0 && gdblood_sys_state_copy_begins(now + 121000000u) == 0);
    // A resource made by a method lives until its result is Godot's, and not past a trap.
    gdblood_variant_t made;
    GDExtensionCallError made_error;
    EXPECT_RUNS(MEMBER_MAKE, 1, g_last_method_call_fn((void *)(intptr_t)MEMBER_MAKE, g_last_instance, NULL, 0, &made, &made_error));
    assert(gdblood_sys_variant_to_object(&made) == MOCK_RESOURCE && g_resource_references[0] == 1);
    mock_variant_destroy(&made);
    assert(g_resource_references[0] == 0);
    g_trap_next_call = 1;
    EXPECT_RUNS(MEMBER_MAKE, 1, g_last_method_call_fn((void *)(intptr_t)MEMBER_MAKE, g_last_instance, NULL, 0, &made, &made_error));
    mock_variant_destroy(&made);
    assert(g_resource_references[0] == 0);
    g_trap_next_call = 0;

    // A trap leaves nothing staged, and the values of a call further out are still there.
    int variants_before = g_live_variants;
    gdblood_sys_value_push_i64(5);
    EXPECT_RUNS(MEMBER_STAGE_AND_TRAP, 1, g_last_method_ptrcall_fn((void *)(intptr_t)MEMBER_STAGE_AND_TRAP, g_last_instance, NULL, NULL));
    assert(g_live_variants == variants_before + 1 && g_live_strings == 0);
    gdblood_variant_t outer;
    mock_variant_new_nil(&outer);
    gdblood_sys_value_pop_into(&outer, GDEXTENSION_VARIANT_TYPE_NIL);
    assert(gdblood_sys_variant_to_i64(&outer) == 5);
    mock_variant_destroy(&outer);
    // A freed object in a result that nobody takes does not spoil the next call.
    EXPECT_RUNS(MEMBER_RETURN_FREED, 1, g_last_method_ptrcall_fn((void *)(intptr_t)MEMBER_RETURN_FREED, g_last_instance, NULL, NULL));
    gdblood_sys_ptrcall_begin((void *)(uintptr_t)0x2000, MOCK_NODE);
    assert(gdblood_sys_ptrcall_commit_void() == 1);

    test_calls_while_a_trap_is_cleaned_up();
    test_kept_resources(class_tag);
    test_kept_resources_after_a_trap(class_tag);
    test_calls_on_itself(class_tag);
    test_showing(class_tag);
    test_frozen_values(class_tag);
    test_errors_with_frozen_values(class_tag);
    test_errors_with_states(class_tag);
    test_errors_in_closures(class_tag);
    assert(g_free_events == 7 && gdblood_sys_live_instances() == 0);
    test_many_objects(class_tag);
    test_reload(&init);
    test_jobs();
    test_job_that_is_left(&init);
    test_stand_ins(&init);

    // Unloading waits for the jobs, and lets the objects that are left hear of it.
    const int64_t answers = g_answers;
    const int unused = g_inputs_dropped;
    // More of them than usual run, and one still waits.
    for (int i = 0; i < 20; ++i) {
        start_job(JOB_WAITS, 21);
    }
    while (g_jobs_running < 19) {
        g_after_frame();
        g_milliseconds += g_jobs_running < 19 ? 100 : 0;
        sched_yield();
    }
    // Another thread frees an object meanwhile. An error had left a reference to a value of it.
    g_last_class_info.create_instance_func(g_last_class_info.class_userdata, 0);
    assert(keep(last_cell(), (const uint64_t[]){1400}, 1) == 1);
    make_frozen_with(1401, 1);
    g_freed_in_unload = g_last_instance;
    init.deinitialize(init.userdata, GDEXTENSION_INITIALIZATION_SCENE);
    assert(!g_freed_in_unload && g_frozen_mended == 2 && g_frozen_dropped == 2);
    assert(g_answers == answers + 20 && g_last_answer == 1 && g_threads == 0);
    assert(start_job(JOB_DOUBLES, 21) == 0 && g_inputs_dropped >= unused + 1);
}

#if defined(GDBLOOD_HAS_AUTHOR_LINES) && defined(__x86_64__)
static gdblood_stack_t g_taken;
__attribute__((used)) static void take_stack(void) { gdblood_stack_take(&g_taken); }
// A function without unwind tables, as Blood and some linkers write them.
void without_tables(void);
__asm__(".text\n.type without_tables, @function\nwithout_tables:\n subq $8, %rsp\n call take_stack\n addq $8, %rsp\n ret\n");

// An array of any size makes the compiler keep a frame pointer.
__attribute__((noinline)) static int with_frame_pointer(int size) {
    volatile char room[size];
    room[0] = 1;
    without_tables();
    return room[0];
}

__attribute__((noinline)) static void calls_with_frame_pointer(int size) {
    const int result = with_frame_pointer(size);
    assert(result == 1);
}

// The way up goes on behind code that `backtrace` cannot pass.
static void test_stack_without_tables(void) {
    calls_with_frame_pointer(16);
    int is_found = 0;
    for (int i = 0; i < g_taken.count; ++i) {
        const uintptr_t past = (uintptr_t)g_taken.addresses[i] - (uintptr_t)&calls_with_frame_pointer;
        is_found |= past < 512;
    }
    assert(is_found);
}
#endif

static void test_fast_signals_and_packed_scratch(void) {
    gdblood_sys_reset_thread_caches();
    assert(g_live_variants == 0 && g_live_lists == 0 && g_live_string_names == 0);

    // 1. Fast 0-arg and 4-arg emits cache StringName once and leave zero live variants.
    const char *sig0 = "fast_zero";
    uint64_t h0 = 1469598103934665603ULL;
    for (size_t i = 0; i < strlen(sig0); ++i) {
        h0 = (h0 ^ (uint64_t)(uint8_t)sig0[i]) * 1099511628211ULL;
    }
    int sent_before = g_signals_sent;
    assert(gdblood_sys_emit_fast(MOCK_NODE, (const uint8_t *)sig0, strlen(sig0), h0, 0, 0, 0, 0, 0) == GDEXTENSION_CALL_OK);
    assert(g_signals_sent == sent_before + 1 && g_live_variants == 0);
    uint64_t lookups_after_first = gdblood_sys_name_lookups();
    int names_after_first = g_string_names_made;
    for (int i = 0; i < 100; ++i) {
        assert(gdblood_sys_emit_fast(MOCK_NODE, (const uint8_t *)sig0, strlen(sig0), h0, 0, 0, 0, 0, 0) == GDEXTENSION_CALL_OK);
    }
    assert(gdblood_sys_name_lookups() == lookups_after_first);
    assert(g_string_names_made == names_after_first);
    assert(g_live_variants == 0);

    // 4-arg mixed fast emit: BOOL, INT, FLOAT, VEC2, then OBJECT + VEC2I + NIL.
    double fval = 3.25;
    uint64_t fbits = 0;
    memcpy(&fbits, &fval, sizeof(fbits));
    float vx = 1.5f, vy = -2.5f;
    uint32_t vxb = 0, vyb = 0;
    memcpy(&vxb, &vx, 4);
    memcpy(&vyb, &vy, 4);
    uint64_t v2bits = (uint64_t)vxb | ((uint64_t)vyb << 32);
    uint32_t tags4 = 4u | (1u << 4) | (2u << 8) | (3u << 12) | (5u << 16);
    assert(gdblood_sys_emit_fast(
        MOCK_NODE, (const uint8_t *)"fast_four", 9, 0, tags4,
        1, (uint64_t)(int64_t)-42, fbits, v2bits) == GDEXTENSION_CALL_OK);
    assert(g_live_variants == 0);

    uint64_t v2ibits = (uint64_t)(uint32_t)(-5) | ((uint64_t)(uint32_t)9 << 32);
    uint32_t tags3 = 3u | (4u << 4) | (6u << 8) | (7u << 12);
    assert(gdblood_sys_emit_fast(
        MOCK_NODE, (const uint8_t *)"fast_obj", 8, 0, tags3,
        MOCK_NODE, v2ibits, 0, 0) == GDEXTENSION_CALL_OK);
    assert(g_live_variants == 0);

    // Error paths: null emitter, freed emitter, freed object arg, invalid count > 4.
    assert(gdblood_sys_emit_fast(0, (const uint8_t *)sig0, strlen(sig0), h0, 0, 0, 0, 0, 0) == GDEXTENSION_CALL_ERROR_INSTANCE_IS_NULL);
    expect_refused("signal `fast_zero` emitted on a null object");
    g_node_freed = 1;
    assert(gdblood_sys_emit_fast(MOCK_NODE, (const uint8_t *)sig0, strlen(sig0), h0, 0, 0, 0, 0, 0) == GDEXTENSION_CALL_ERROR_INSTANCE_IS_NULL);
    expect_refused("signal `fast_zero` emitted on a freed object");
    g_node_freed = 0;

    // Freed object arg reports bad value and clears g_bad_value cleanly.
    int errs = g_error_reports;
    assert(gdblood_sys_emit_fast(
        MOCK_NODE, (const uint8_t *)"fast_obj", 8, 0, 1u | (4u << 4),
        MOCK_RESOURCE, 0, 0, 0) == GDEXTENSION_CALL_OK);
    assert(g_error_reports == errs + 1);
    assert(gdblood_sys_emit_fast(MOCK_NODE, (const uint8_t *)sig0, strlen(sig0), h0, 0, 0, 0, 0, 0) == GDEXTENSION_CALL_OK);
    assert(g_error_reports == errs + 1);

    // Invalid count > 4 returns TOO_MANY_ARGUMENTS.
    assert(gdblood_sys_emit_fast(MOCK_NODE, (const uint8_t *)sig0, strlen(sig0), h0, 5u, 0, 0, 0, 0) == GDEXTENSION_CALL_ERROR_TOO_MANY_ARGUMENTS);
    assert(g_live_variants == 0);

    // 2. 120 distinct signal names all stay cached in the 256-slot TLS cache, plus explicit hash collision,
    // embedded-NUL, and non-NUL-terminated slice checks.
    for (int round = 0; round < 2; ++round) {
        uint64_t l_before = gdblood_sys_name_lookups();
        int sn_before = g_string_names_made;
        for (int i = 0; i < 120; ++i) {
            char name[32];
            int n = snprintf(name, sizeof(name), "sig_many_%d", i);
            assert(gdblood_sys_emit_fast(MOCK_NODE, (const uint8_t *)name, (size_t)n, 0, 0, 0, 0, 0, 0) == GDEXTENSION_CALL_OK);
        }
        if (round == 1) {
            assert(gdblood_sys_name_lookups() == l_before);
            assert(g_string_names_made == sn_before);
        }
    }
    // Forced hash collision: two distinct names with the same pre_hash probe safely without colliding.
    const uint64_t forced_hash = 0x123456789ABCDEF0ULL;
    assert(gdblood_sys_emit_fast(MOCK_NODE, (const uint8_t *)"collide_a", 9, forced_hash, 0, 0, 0, 0, 0) == GDEXTENSION_CALL_OK);
    assert(gdblood_sys_emit_fast(MOCK_NODE, (const uint8_t *)"collide_b", 9, forced_hash, 0, 0, 0, 0, 0) == GDEXTENSION_CALL_OK);
    {
        uint64_t l_col = gdblood_sys_name_lookups();
        assert(gdblood_sys_emit_fast(MOCK_NODE, (const uint8_t *)"collide_a", 9, forced_hash, 0, 0, 0, 0, 0) == GDEXTENSION_CALL_OK);
        assert(gdblood_sys_emit_fast(MOCK_NODE, (const uint8_t *)"collide_b", 9, forced_hash, 0, 0, 0, 0, 0) == GDEXTENSION_CALL_OK);
        assert(gdblood_sys_name_lookups() == l_col);
    }
    // Embedded NULs and non-NUL-terminated buffers.
    const uint8_t nul_a[5] = {'a', 'b', '\0', 'c', 'd'};
    const uint8_t nul_b[5] = {'a', 'b', '\0', 'e', 'f'};
    assert(gdblood_sys_emit_fast(MOCK_NODE, nul_a, sizeof(nul_a), 0, 0, 0, 0, 0, 0) == GDEXTENSION_CALL_OK);
    assert(gdblood_sys_emit_fast(MOCK_NODE, nul_b, sizeof(nul_b), 0, 0, 0, 0, 0, 0) == GDEXTENSION_CALL_OK);
    const uint8_t raw_non_nul[4] = {'p', 'i', 'n', 'g'};
    assert(gdblood_sys_emit_fast(MOCK_NODE, raw_non_nul, sizeof(raw_non_nul), 0, 0, 0, 0, 0, 0) == GDEXTENSION_CALL_OK);
    assert(g_live_variants == 0);

    // 3. Direct ptrcall_push_packed_f32 + packed scratch reuse (f32 and raw bytes), resize, empty, and resize failure.
    const float f4[4] = {1.0f, 2.5f, -3.0f, 4.25f};
    const float f8[8] = {0.5f, 1.5f, 2.5f, 3.5f, 4.5f, 5.5f, 6.5f, 7.5f};
    void *mb = (void *)(uintptr_t)0x4000;
    for (int i = 0; i < 3; ++i) {
        gdblood_sys_ptrcall_begin(mb, MOCK_NODE);
        gdblood_sys_ptrcall_push_packed_f32(GDEXTENSION_VARIANT_TYPE_PACKED_FLOAT32_ARRAY, f4, 4);
        assert(gdblood_sys_ptrcall_commit_void() == 1);

        gdblood_sys_ptrcall_begin(mb, MOCK_NODE);
        gdblood_sys_ptrcall_push_packed_f32(GDEXTENSION_VARIANT_TYPE_PACKED_BYTE_ARRAY, f4, 4);
        assert(gdblood_sys_ptrcall_commit_void() == 1);
    }
    // Resize up and empty buffer.
    gdblood_sys_ptrcall_begin(mb, MOCK_NODE);
    gdblood_sys_ptrcall_push_packed_f32(GDEXTENSION_VARIANT_TYPE_PACKED_FLOAT32_ARRAY, f8, 8);
    assert(gdblood_sys_ptrcall_commit_void() == 1);
    gdblood_sys_ptrcall_begin(mb, MOCK_NODE);
    gdblood_sys_ptrcall_push_packed_f32(GDEXTENSION_VARIANT_TYPE_PACKED_FLOAT32_ARRAY, NULL, 0);
    assert(gdblood_sys_ptrcall_commit_void() == 1);
    // Resize failure on reused scratch resets cleanly without leaking.
    g_resize_fails = 1;
    gdblood_sys_ptrcall_begin(mb, MOCK_NODE);
    gdblood_sys_ptrcall_push_packed_f32(GDEXTENSION_VARIANT_TYPE_PACKED_FLOAT32_ARRAY, f4, 4);
    assert(gdblood_sys_ptrcall_commit_void() == 1);
    g_resize_fails = 0;

    // 4. Zero-copy FloatBuffer: create, mutate, transforms, borrowed ptrcall, CoW, resize, overflow, and leak check.
    assert(gdblood_sys_live_float_buffers() == 0);
    void *fb = gdblood_sys_float_buffer_new(24);
    assert(fb != NULL && gdblood_sys_live_float_buffers() == 1);
    assert(gdblood_sys_float_buffer_len(fb) == 24);
    assert(gdblood_sys_float_buffer_get(fb, 0) == 0.0f && gdblood_sys_float_buffer_get(fb, 23) == 0.0f);
    gdblood_sys_float_buffer_set_identity_transforms3d(fb, 2);
    assert(gdblood_sys_float_buffer_get(fb, 0) == 1.0f && gdblood_sys_float_buffer_get(fb, 5) == 1.0f && gdblood_sys_float_buffer_get(fb, 10) == 1.0f);
    assert(gdblood_sys_float_buffer_get(fb, 12) == 1.0f && gdblood_sys_float_buffer_get(fb, 17) == 1.0f && gdblood_sys_float_buffer_get(fb, 22) == 1.0f);
    const gdblood_vec3_t pos2[2] = {{1.5f, -2.0f, 3.25f}, {4.0f, 5.5f, -6.0f}};
    gdblood_sys_float_buffer_set_translations3d(fb, 0, pos2, 2);
    assert(gdblood_sys_float_buffer_get(fb, 3) == 1.5f && gdblood_sys_float_buffer_get(fb, 7) == -2.0f && gdblood_sys_float_buffer_get(fb, 11) == 3.25f);
    assert(gdblood_sys_float_buffer_get(fb, 15) == 4.0f && gdblood_sys_float_buffer_get(fb, 19) == 5.5f && gdblood_sys_float_buffer_get(fb, 23) == -6.0f);
    // Borrowed ptrcall push does not destroy buffer and marks shared for CoW detach on next write.
    gdblood_sys_ptrcall_begin(mb, MOCK_NODE);
    gdblood_sys_ptrcall_push_float_buffer(fb);
    assert(gdblood_sys_ptrcall_commit_void() == 1);
    // Subsequent write triggers CoW detach and updates cleanly.
    gdblood_sys_float_buffer_set(fb, 3, 9.5f);
    assert(gdblood_sys_float_buffer_get(fb, 3) == 9.5f);
    // Push raw bytes view (for Image.create_from_float_buffer / set_data_float_buffer).
    gdblood_sys_ptrcall_begin(mb, MOCK_NODE);
    gdblood_sys_ptrcall_push_float_buffer_bytes(fb);
    assert(gdblood_sys_ptrcall_commit_void() == 1);
    // Transform3D (basis rows + origin) and Transform2D (x, y, origin).
    const float t3d[12] = {1.0f, 2.0f, 3.0f, 4.0f, 5.0f, 6.0f, 7.0f, 8.0f, 9.0f, 10.0f, 20.0f, 30.0f};
    gdblood_sys_float_buffer_set_transform3d(fb, 1, t3d);
    assert(gdblood_sys_float_buffer_get(fb, 12) == 1.0f && gdblood_sys_float_buffer_get(fb, 15) == 10.0f);
    assert(gdblood_sys_float_buffer_get(fb, 16) == 4.0f && gdblood_sys_float_buffer_get(fb, 19) == 20.0f);
    assert(gdblood_sys_float_buffer_get(fb, 20) == 7.0f && gdblood_sys_float_buffer_get(fb, 23) == 30.0f);
    const float t2d[6] = {1.0f, 2.0f, 3.0f, 4.0f, 5.0f, 6.0f};
    gdblood_sys_float_buffer_set_transform2d(fb, 0, t2d);
    assert(gdblood_sys_float_buffer_get(fb, 0) == 1.0f && gdblood_sys_float_buffer_get(fb, 1) == 3.0f && gdblood_sys_float_buffer_get(fb, 3) == 5.0f);
    assert(gdblood_sys_float_buffer_get(fb, 4) == 2.0f && gdblood_sys_float_buffer_get(fb, 5) == 4.0f && gdblood_sys_float_buffer_get(fb, 7) == 6.0f);
    // Resize grow zero-fills tail, shrink keeps prefix, slice copy round-trips.
    assert(gdblood_sys_float_buffer_resize(fb, 30) == 1 && gdblood_sys_float_buffer_len(fb) == 30);
    assert(gdblood_sys_float_buffer_get(fb, 24) == 0.0f && gdblood_sys_float_buffer_get(fb, 29) == 0.0f);
    gdblood_sys_float_buffer_set_slice(fb, 24, f4, 4);
    float out4[4] = {0};
    assert(gdblood_sys_float_buffer_copy_into(fb, 24, out4, 4) == 1 && memcmp(out4, f4, sizeof(f4)) == 0);
    gdblood_sys_float_buffer_fill(fb, -1.25f);
    assert(gdblood_sys_float_buffer_get(fb, 0) == -1.25f && gdblood_sys_float_buffer_get(fb, 29) == -1.25f);
    // Out-of-bounds and overflow lengths fail cleanly without crashing.
    assert(gdblood_sys_float_buffer_resize(fb, UINT64_MAX) == 0);
    assert(gdblood_sys_float_buffer_copy_into(fb, 28, out4, 4) == 0);
    gdblood_sys_float_buffer_free(fb);
    void *fb_filled = gdblood_sys_float_buffer_filled(8, 3.5f);
    assert(gdblood_sys_float_buffer_len(fb_filled) == 8 && gdblood_sys_float_buffer_get(fb_filled, 7) == 3.5f);
    gdblood_sys_float_buffer_free(fb_filled);
    void *fb_overflow = gdblood_sys_float_buffer_new(UINT64_MAX);
    assert(gdblood_sys_float_buffer_len(fb_overflow) == 0);
    gdblood_sys_float_buffer_free(fb_overflow);
    assert(gdblood_sys_live_float_buffers() == 0);

    gdblood_sys_reset_thread_caches();
    assert(g_live_variants == 0 && g_live_lists == 0 && g_live_strings == 0 && g_live_string_names == 0);
    assert(gdblood_sys_live_float_buffers() == 0);
}

#ifndef __OPTIMIZE__
static void *trace_worker_thread(void *arg) {
    int64_t tid = (int64_t)(intptr_t)arg;
    for (int i = 0; i < 200; ++i) {
        if ((i & 1) == 0) {
            gdblood_sys_trace((const uint8_t *)"mt", 2, tid * 1000 + i, (const uint8_t *)"tick", 4);
        } else {
            gdblood_sys_trace_decision(
                (const uint8_t *)"ai", 2, tid, (const uint8_t *)"act", 3, (const uint8_t *)"ok", 2);
        }
    }
    return NULL;
}
#endif

static void test_trace_ring_buffer(void) {
    gdblood_sys_trace_clear();
    assert(gdblood_sys_trace_count() == 0);
    assert(gdblood_sys_trace_dropped() == 0);

    const char *msg = "hit \"wall\"\nnext\\step";
    gdblood_sys_trace((const uint8_t *)"physics", 7, 42, (const uint8_t *)msg, strlen(msg));
    gdblood_sys_trace_decision(
        (const uint8_t *)"ai", 2, -7,
        (const uint8_t *)"retreat", 7,
        (const uint8_t *)"low hp", 6);

#ifdef __OPTIMIZE__
    // Release builds compile tracing out completely.
    assert(gdblood_sys_trace_enabled() == 0);
    assert(gdblood_sys_trace_count() == 0);
    assert(gdblood_sys_trace_dropped() == 0);
    assert(gdblood_sys_trace_dump_json(NULL, 0) == 0);
#else
    assert(gdblood_sys_trace_enabled() == 1);
    assert(gdblood_sys_trace_count() == 2);
    assert(gdblood_sys_trace_dropped() == 0);
    int64_t needed = gdblood_sys_trace_dump_json(NULL, 0);
    assert(needed > 0);
    char *json = (char *)malloc((size_t)needed + 1);
    assert(json != NULL);
    int64_t wrote = gdblood_sys_trace_dump_json((uint8_t *)json, (size_t)needed);
    assert(wrote == needed);
    json[needed] = '\0';
    assert(strstr(json, "\"tag\":\"physics\"") != NULL);
    assert(strstr(json, "\"actor\":42") != NULL);
    assert(strstr(json, "hit \\\"wall\\\"\\nnext\\\\step") != NULL);
    assert(strstr(json, "\"actor\":-7") != NULL);
    assert(strstr(json, "\"decision\":\"retreat\"") != NULL);
    assert(strstr(json, "\"msg\":\"low hp\"") != NULL);
    free(json);

    // 64-bit INT64_MIN and large Godot ObjectID actors never truncate JSON formatting.
    gdblood_sys_trace_clear();
    gdblood_sys_trace((const uint8_t *)"extreme", 7, INT64_MIN, (const uint8_t *)"min", 3);
    gdblood_sys_trace((const uint8_t *)"objid", 5, 1234567890123456789LL, (const uint8_t *)"big", 3);
    needed = gdblood_sys_trace_dump_json(NULL, 0);
    assert(needed > 0);
    json = (char *)malloc((size_t)needed + 1);
    assert(json != NULL);
    assert(gdblood_sys_trace_dump_json((uint8_t *)json, (size_t)needed) == needed);
    json[needed] = '\0';
    assert(strstr(json, "\"actor\":-9223372036854775808,\"tag\":\"extreme\",\"msg\":\"min\"") != NULL);
    assert(strstr(json, "\"actor\":1234567890123456789,\"tag\":\"objid\",\"msg\":\"big\"") != NULL);
    free(json);

    // Embedded NUL bytes escape as \u0000 and multi-byte UTF-8 never truncates mid-codepoint.
    gdblood_sys_trace_clear();
    const uint8_t nul_tag[3] = {'t', 0, 'g'};
    const uint8_t nul_msg[5] = {'a', 'b', 0, 'c', 'd'};
    gdblood_sys_trace(nul_tag, sizeof(nul_tag), 1, nul_msg, sizeof(nul_msg));
    uint8_t utf8_tag[49];
    memset(utf8_tag, 'a', 46);
    utf8_tag[46] = 0xE2;
    utf8_tag[47] = 0x82;
    utf8_tag[48] = 0xAC;  // 3-byte UTF-8 '€' straddling the 47-byte cap
    uint8_t utf8_msg[193];
    memset(utf8_msg, 'b', 190);
    utf8_msg[190] = 0xE2;
    utf8_msg[191] = 0x82;
    utf8_msg[192] = 0xAC;  // 3-byte UTF-8 '€' straddling the 191-byte cap
    gdblood_sys_trace(utf8_tag, sizeof(utf8_tag), 2, utf8_msg, sizeof(utf8_msg));
    needed = gdblood_sys_trace_dump_json(NULL, 0);
    assert(needed > 0);
    json = (char *)malloc((size_t)needed + 1);
    assert(json != NULL);
    assert(gdblood_sys_trace_dump_json((uint8_t *)json, (size_t)needed) == needed);
    json[needed] = '\0';
    assert(strstr(json, "\"tag\":\"t\\u0000g\"") != NULL);
    assert(strstr(json, "\"msg\":\"ab\\u0000cd\"") != NULL);
    assert(strstr(json, "\"tag\":\"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\"") != NULL);
    // Must not contain orphaned UTF-8 lead/continuation bytes (0xE2 or 0x82).
    assert(memchr(json, 0xE2, (size_t)needed) == NULL);
    assert(memchr(json, 0x82, (size_t)needed) == NULL);
    free(json);

    // Wrap-around past capacity (512).
    gdblood_sys_trace_clear();
    for (int i = 0; i < 600; ++i) {
        char buf[32];
        int n = snprintf(buf, sizeof(buf), "step_%d", i);
        gdblood_sys_trace((const uint8_t *)"loop", 4, i, (const uint8_t *)buf, (size_t)n);
    }
    assert(gdblood_sys_trace_count() == 512);
    assert(gdblood_sys_trace_dropped() == 88);
    needed = gdblood_sys_trace_dump_json(NULL, 0);
    json = (char *)malloc((size_t)needed + 1);
    assert(json != NULL);
    gdblood_sys_trace_dump_json((uint8_t *)json, (size_t)needed);
    json[needed] = '\0';
    assert(strstr(json, "\"dropped\":88") != NULL);
    assert(strstr(json, "\"msg\":\"step_88\"") != NULL);
    assert(strstr(json, "\"msg\":\"step_599\"") != NULL);
    assert(strstr(json, "\"msg\":\"step_87\"") == NULL);
    free(json);

    // Concurrent multi-thread writes (TSan/ASan clean).
    gdblood_sys_trace_clear();
    pthread_t threads[4];
    for (int t = 0; t < 4; ++t) {
        assert(pthread_create(&threads[t], NULL, trace_worker_thread, (void *)(intptr_t)(t + 1)) == 0);
    }
    for (int t = 0; t < 4; ++t) {
        assert(pthread_join(threads[t], NULL) == 0);
    }
    assert(gdblood_sys_trace_count() == 512);
    assert(gdblood_sys_trace_dropped() == 288);
    gdblood_sys_trace_clear();
    assert(gdblood_sys_trace_count() == 0);
#endif
}

typedef struct {
    uint64_t handle;
    uint64_t cell;
    uint64_t object_id;
    _Atomic uint8_t stop;
} plain_race_ctx_t;

static void *plain_race_reader(void *arg) {
    plain_race_ctx_t *ctx = (plain_race_ctx_t *)arg;
    uint64_t words[4];
    while (!atomic_load_explicit(&ctx->stop, memory_order_relaxed)) {
        const int64_t rc = gdblood_sys_plain_read(ctx->handle, ctx->cell, ctx->object_id, words, 4);
        if (rc == 1) {
            // Invariant written by editor: words[1] == words[0] + 100 && words[2] == words[0] * 3.
            assert(words[1] == words[0] + 100u);
            assert(words[2] == words[0] * 3u);
            assert(words[3] == 0xCAFEu);
        }
    }
    return NULL;
}

typedef struct {
    uint64_t handle;
    uint64_t cell;
    _Atomic uint64_t current_oid;
    _Atomic uint8_t stop;
} plain_recycle_ctx_t;

static void *plain_recycle_editor(void *arg) {
    plain_recycle_ctx_t *ctx = (plain_recycle_ctx_t *)arg;
    uint64_t words[4];
    uint64_t cmp[4];
    uint64_t iter = 0;
    while (!atomic_load_explicit(&ctx->stop, memory_order_relaxed)) {
        const uint64_t oid = atomic_load_explicit(&ctx->current_oid, memory_order_acquire);
        if (oid == 0) {
            continue;
        }
        const uint8_t in_place = (uint8_t)((iter++ & 7u) == 0u);
        if (gdblood_sys_plain_begin_edit(ctx->handle, ctx->cell, oid, in_place, words, 4) == 1) {
            assert(words[0] == oid);
            assert(words[1] == words[0] + 100u);
            assert(words[2] == words[0] * 3u);
            assert(words[3] == 0xCAFEu);
            if (!in_place) {
                const int64_t crc = gdblood_sys_plain_read_for_compare(ctx->handle, ctx->cell, oid, cmp, 4);
                if (crc == 1) {
                    assert(cmp[0] == oid);
                    assert(cmp[1] == cmp[0] + 100u);
                    assert(cmp[2] == cmp[0] * 3u);
                    assert(cmp[3] == 0xCAFEu);
                }
            }
            if ((iter & 15u) == 0u) {
                (void)gdblood_sys_plain_recover(ctx->handle, ctx->cell, oid);
                gdblood_sys_state_release();
            } else {
                gdblood_sys_plain_end_edit(ctx->handle, ctx->cell, oid, words, 4);
            }
        }
    }
    return NULL;
}

static void *plain_recycle_reader(void *arg) {
    plain_recycle_ctx_t *ctx = (plain_recycle_ctx_t *)arg;
    uint64_t words[4];
    while (!atomic_load_explicit(&ctx->stop, memory_order_relaxed)) {
        const uint64_t oid = atomic_load_explicit(&ctx->current_oid, memory_order_acquire);
        if (oid == 0) {
            continue;
        }
        if (gdblood_sys_plain_read(ctx->handle, ctx->cell, oid, words, 4) == 1) {
            assert(words[0] == oid);
            assert(words[1] == words[0] + 100u);
            assert(words[2] == words[0] * 3u);
            assert(words[3] == 0xCAFEu);
        }
    }
    return NULL;
}

static void test_plain_state_slab(void) {
    const uint64_t h = gdblood_sys_plain_block_new(8, 4);
    assert(h != 0 && (h & (1ULL << 63)) != 0);
    const uint64_t cell = 3;
    const uint64_t oid = 123456;
    const uint64_t init_w[4] = {10, 110, 30, 0xCAFEu};

    // object_id == 0 is always rejected so unoccupied slots (owner == 0) never match.
    uint64_t out[4] = {0};
    assert(gdblood_sys_plain_read(h, cell, 0, out, 4) == 0);
    assert(gdblood_sys_plain_begin_edit(h, cell, 0, 0, out, 4) == 0);
    assert(gdblood_sys_plain_version(h, cell, 0) == -1);
    assert(gdblood_sys_plain_free(h, cell, 0, 1, 0, 0, out, 4) == 0);
    assert(gdblood_sys_plain_restore(h, cell, 0, init_w, 4) == 0);

    gdblood_sys_plain_cell_init(h, cell, oid, init_w, 4);
    assert(gdblood_sys_plain_version(h, cell, oid) == 0);
    assert(gdblood_sys_plain_version(h, cell, oid + 1) == -1);

    assert(gdblood_sys_plain_read(h, cell, oid, out, 4) == 1);
    assert(out[0] == 10 && out[1] == 110 && out[2] == 30 && out[3] == 0xCAFEu);
    assert(gdblood_sys_plain_read(h, cell, oid + 1, out, 4) == 0);

    // Normal edit + re-entrant rejection + compare + commit.
    assert(gdblood_sys_plain_begin_edit(h, cell, oid, 0, out, 4) == 1);
    assert(out[0] == 10);
    assert(gdblood_sys_plain_begin_edit(h, cell, oid, 0, out, 4) == -1);
    assert(gdblood_sys_plain_read(h, cell, oid, out, 4) == -1);
    uint64_t cmp_w[4] = {0};
    assert(gdblood_sys_plain_read_for_compare(h, cell, oid, cmp_w, 4) == 1 && cmp_w[0] == 10);
    out[0] = 20; out[1] = 120; out[2] = 60; out[3] = 0xCAFEu;
    gdblood_sys_plain_end_edit(h, cell, oid, out, 4);
    assert(gdblood_sys_plain_version(h, cell, oid) == 1);

    // edit_in_place trap recovery + restore defaults.
    assert(gdblood_sys_plain_begin_edit(h, cell, oid, 1, out, 4) == 1);
    assert(gdblood_sys_plain_read_for_compare(h, cell, oid, cmp_w, 4) == -1);
    assert(gdblood_sys_plain_recover(h, cell, oid) == 1);
    gdblood_sys_state_release();
    assert(gdblood_sys_plain_read(h, cell, oid, out, 4) == -3);
    const uint64_t defs[4] = {0, 100, 0, 0xCAFEu};
    assert(gdblood_sys_plain_restore(h, cell, oid, defs, 4) == 1);
    assert(gdblood_sys_plain_read(h, cell, oid, out, 4) == 1 && out[0] == 0 && out[1] == 100);

    // Freeing an object during its own edit releases cleanly and lets the cell be re-initialized without deadlock.
    assert(gdblood_sys_plain_begin_edit(h, cell, oid, 0, out, 4) == 1);
    assert(gdblood_sys_plain_free(h, cell, oid, 1, 0, 0, out, 4) == 2 && out[1] == 100);
    const uint64_t oid2 = 123457;
    gdblood_sys_plain_cell_init(h, cell, oid2, init_w, 4);
    gdblood_sys_plain_end_edit(h, cell, oid, defs, 4);
    assert(gdblood_sys_plain_read(h, cell, oid2, out, 4) == 1 && out[0] == 10 && out[1] == 110);
    assert(gdblood_sys_plain_free(h, cell, oid2, 0, 0, 0, NULL, 4) == 0);
    gdblood_sys_plain_cell_init(h, cell, oid, defs, 4);

    // changed(me, s, was) lazy last_words storage.
    assert(gdblood_sys_plain_take_last(h, cell, oid, out, 4) == 0);
    gdblood_sys_plain_set_last(h, cell, oid, defs, 4);
    assert(gdblood_sys_plain_take_last(h, cell, oid, out, 4) == 1 && out[1] == 100);

    // Concurrent seqlock stress: reader verifies atomic snapshot consistency across 5,000 edits.
    plain_race_ctx_t ctx = {h, cell, oid, 0};
    pthread_t reader;
    assert(pthread_create(&reader, NULL, plain_race_reader, &ctx) == 0);
    for (uint64_t k = 1; k <= 5000; ++k) {
        assert(gdblood_sys_plain_begin_edit(h, cell, oid, 0, out, 4) == 1);
        out[0] = k; out[1] = k + 100u; out[2] = k * 3u; out[3] = 0xCAFEu;
        gdblood_sys_plain_end_edit(h, cell, oid, out, 4);
    }
    atomic_store_explicit(&ctx.stop, 1, memory_order_relaxed);
    assert(pthread_join(reader, NULL) == 0);

    // Inspector read (is_read=1) keeps owner alive; reload save+free (is_read=0, saves=1) returns final words.
    assert(gdblood_sys_plain_free(h, cell, oid, 1, 1, 0, out, 4) == 1 && out[0] == 5000);
    assert(gdblood_sys_plain_free(h, cell, oid, 1, 0, 0, out, 4) == 1 && out[0] == 5000);
    assert(gdblood_sys_plain_read(h, cell, oid, out, 4) == 0);

    // Concurrent cell-recycling stress: rapid cell_init + plain_free(saves=0) racing with
    // concurrent editors (begin_edit / read_for_compare / end_edit / recover) and readers.
    plain_recycle_ctx_t rctx = {h, cell, 0, 0};
    pthread_t rec_ed1, rec_ed2, rec_rd;
    assert(pthread_create(&rec_ed1, NULL, plain_recycle_editor, &rctx) == 0);
    assert(pthread_create(&rec_ed2, NULL, plain_recycle_editor, &rctx) == 0);
    assert(pthread_create(&rec_rd, NULL, plain_recycle_reader, &rctx) == 0);
    for (uint64_t k = 1; k <= 20000; ++k) {
        const uint64_t w[4] = {k, k + 100u, k * 3u, 0xCAFEu};
        gdblood_sys_plain_cell_init(h, cell, k, w, 4);
        atomic_store_explicit(&rctx.current_oid, k, memory_order_release);
        (void)gdblood_sys_plain_read(h, cell, k, out, 4);
        (void)gdblood_sys_plain_free(h, cell, k, 0, 0, 0, NULL, 4);
    }
    atomic_store_explicit(&rctx.stop, 1, memory_order_relaxed);
    assert(pthread_join(rec_ed1, NULL) == 0);
    assert(pthread_join(rec_ed2, NULL) == 0);
    assert(pthread_join(rec_rd, NULL) == 0);

    // Block free recycles on per-size freelist.
    gdblood_sys_plain_block_free(h);
    const uint64_t h2 = gdblood_sys_plain_block_new(8, 4);
    assert(h2 == h);
    gdblood_sys_plain_block_free(h2);
}

static void reset_pins_mock(void) {
    g_mock_is_editor = 0;
    g_has_main_loop = 1;
    g_mock_display_name = "x11";
    g_mock_has_play_server = 0;
    g_mock_has_pins_attached = 0;
    g_mock_is_scene_tree = 1;
    g_mock_root_has_pins_node = 0;
    g_mock_os_is_debug = 1;
    g_mock_os_has_playtest = 0;
    g_mock_res_exists = 1;
    g_mock_res_exists_calls = 0;
    g_mock_res_load_calls = 0;
    g_mock_overlay_new_calls = 0;
    g_mock_overlay_set_name_calls = 0;
    g_mock_root_add_child_calls = 0;
    g_mock_overlay_name[0] = '\0';
    unsetenv("GDBLOOD_PINS");
    unsetenv("GDBLOOD_PLAY_SOCKET");
    unsetenv("GDBLOOD_CHECK_REPORT");
    unsetenv("GDBLOOD_PIN_OUTBOX");
    unsetenv("GDBLOOD_SAY_BUILD");
}

static void test_playtest_pins_startup(void) {
    // 1. gdblood_tell_kind() ALWAYS sets Engine.set_meta("gdblood_build", ...) even without GDBLOOD_SAY_BUILD.
    unsetenv("GDBLOOD_SAY_BUILD");
    g_told_kind = 0;
    g_main_loop_startup = NULL;
    GDExtensionInitialization init;
    memset(&init, 0, sizeof(init));
    assert(gdblood_sys_library_init((void *)mock_get_proc_address, (void *)(uintptr_t)0x5555, &init) == 1);
    init.initialize(init.userdata, GDEXTENSION_INITIALIZATION_SCENE);
    assert(g_told_kind == 1);
    assert(g_main_loop_startup != NULL);

    // 2. Guard: editor mode short-circuits before ResourceLoader.
    reset_pins_mock();
    g_mock_is_editor = 1;
    g_main_loop_startup();
    assert(g_mock_res_exists_calls == 0 && g_mock_res_load_calls == 0 && g_mock_root_add_child_calls == 0);
    assert(g_live_variants == 0 && g_live_strings == 0);

    // 3. Guard: GDBLOOD_PINS=0.
    reset_pins_mock();
    assert(setenv("GDBLOOD_PINS", "0", 1) == 0);
    g_main_loop_startup();
    assert(g_mock_res_exists_calls == 0 && g_mock_res_load_calls == 0 && g_mock_root_add_child_calls == 0);
    assert(g_live_variants == 0 && g_live_strings == 0);

    // 4. Guard: GDBLOOD_PLAY_SOCKET non-empty (prevents double-binding F9 in `gdblood play`).
    reset_pins_mock();
    assert(setenv("GDBLOOD_PLAY_SOCKET", "/tmp/gdblood-play.sock", 1) == 0);
    g_main_loop_startup();
    assert(g_mock_res_exists_calls == 0 && g_mock_res_load_calls == 0 && g_mock_root_add_child_calls == 0);
    assert(g_live_variants == 0 && g_live_strings == 0);

    // 5. Guard: GDBLOOD_CHECK_REPORT non-empty.
    reset_pins_mock();
    assert(setenv("GDBLOOD_CHECK_REPORT", "/tmp/gdblood-check.json", 1) == 0);
    g_main_loop_startup();
    assert(g_mock_res_exists_calls == 0 && g_mock_res_load_calls == 0 && g_mock_root_add_child_calls == 0);
    assert(g_live_variants == 0 && g_live_strings == 0);

    // 6. Guard: DisplayServer.get_name() == "headless" (zero GDScript compile cost in check/test/CI).
    reset_pins_mock();
    g_mock_display_name = "headless";
    g_main_loop_startup();
    assert(g_mock_res_exists_calls == 0 && g_mock_res_load_calls == 0 && g_mock_root_add_child_calls == 0);
    assert(g_live_variants == 0 && g_live_strings == 0);

    // 7. Guard: Engine.has_meta("gdblood_play_server") and Engine.has_meta("gdblood_playtest_pins_attached").
    reset_pins_mock();
    g_mock_has_play_server = 1;
    g_main_loop_startup();
    assert(g_mock_res_exists_calls == 0 && g_mock_res_load_calls == 0 && g_mock_root_add_child_calls == 0);
    reset_pins_mock();
    g_mock_has_pins_attached = 1;
    g_main_loop_startup();
    assert(g_mock_res_exists_calls == 0 && g_mock_res_load_calls == 0 && g_mock_root_add_child_calls == 0);
    assert(g_live_variants == 0 && g_live_strings == 0);

    // 8. Guard: non-SceneTree MainLoop and already-attached root node.
    reset_pins_mock();
    g_mock_is_scene_tree = 0;
    g_main_loop_startup();
    assert(g_mock_res_exists_calls == 0 && g_mock_root_add_child_calls == 0);
    reset_pins_mock();
    g_mock_root_has_pins_node = 1;
    g_main_loop_startup();
    assert(g_mock_res_exists_calls == 0 && g_mock_root_add_child_calls == 0);
    assert(g_live_variants == 0 && g_live_strings == 0);

    // 9. Guard: pure release build without playtest feature or outbox.
    reset_pins_mock();
    g_mock_os_is_debug = 0;
    g_mock_os_has_playtest = 0;
    g_main_loop_startup();
    assert(g_mock_res_exists_calls == 0 && g_mock_res_load_calls == 0 && g_mock_root_add_child_calls == 0);
    assert(g_live_variants == 0 && g_live_strings == 0);

    // 10. Guard: ResourceLoader.exists == false (stripped shipping PCK).
    reset_pins_mock();
    g_mock_res_exists = 0;
    g_main_loop_startup();
    assert(g_mock_res_exists_calls == 1 && g_mock_res_load_calls == 0 && g_mock_root_add_child_calls == 0);
    assert(g_live_variants == 0 && g_live_strings == 0);

    // 11. Happy path via OS.has_feature("playtest") on release build + idempotent second startup call.
    reset_pins_mock();
    g_mock_os_is_debug = 0;
    g_mock_os_has_playtest = 1;
    g_main_loop_startup();
    assert(g_mock_res_exists_calls == 1 && g_mock_res_load_calls == 1);
    assert(g_mock_overlay_new_calls == 1 && g_mock_overlay_set_name_calls == 1 && g_mock_root_add_child_calls == 1);
    assert(strcmp(g_mock_overlay_name, "_GdBloodPlaytestPins") == 0);
    assert(g_mock_has_pins_attached == 1);
    assert(g_live_variants == 0 && g_live_strings == 0);

    // Second invocation (e.g. second GDExtension in same process) must short-circuit cleanly.
    g_main_loop_startup();
    assert(g_mock_res_exists_calls == 1 && g_mock_res_load_calls == 1 && g_mock_root_add_child_calls == 1);
    assert(g_live_variants == 0 && g_live_strings == 0);

    // 12. Happy path via explicit GDBLOOD_PIN_OUTBOX even on non-debug / non-playtest build.
    reset_pins_mock();
    g_mock_os_is_debug = 0;
    g_mock_os_has_playtest = 0;
    assert(setenv("GDBLOOD_PIN_OUTBOX", "/tmp/gdblood-outbox", 1) == 0);
    g_main_loop_startup();
    assert(g_mock_res_exists_calls == 1 && g_mock_res_load_calls == 1 && g_mock_root_add_child_calls == 1);
    assert(g_mock_has_pins_attached == 1);
    assert(g_live_variants == 0 && g_live_strings == 0);

    // Clean up and restore mock defaults.
    reset_pins_mock();
    g_mock_is_editor = 1;
    g_has_main_loop = 0;
    init.deinitialize(init.userdata, GDEXTENSION_INITIALIZATION_SCENE);
    assert(g_live_variants == 0 && g_live_strings == 0);
}

int main(void) {
    g_main = pthread_self();
    GDExtensionInitialization init;
    memset(&init, 0, sizeof(init));

    // 1. Missing required proc address must fail cleanly.
    assert(gdblood_sys_init((void *)incomplete_get_proc_address, NULL, &init, 2, NULL, NULL) == 0);
    const char *const needed[] = {"keys", "values", "size", "array_operator_index", "array_operator_index_const"};
    for (size_t i = 0; i < sizeof(needed) / sizeof(needed[0]); ++i) {
        g_left_out = needed[i];
        assert(gdblood_sys_init((void *)get_proc_address_but_one, NULL, &init, 2, NULL, NULL) == 0);
    }

    // 2. Complete mock init succeeds and reports version + single precision.
    assert(gdblood_sys_init((void *)mock_get_proc_address, NULL, &init, 2, NULL, NULL) == 1);
    assert(gdblood_sys_is_single_precision() == 1);
    assert(gdblood_sys_godot_version_major() == 4);
    assert(gdblood_sys_godot_version_minor() == 8);

    // 3. MethodBind cache prevents redundant Godot lookups.
    int calls_before = g_get_method_bind_calls;
    void *mb1 = gdblood_sys_get_method_bind((const uint8_t *)"Node2D", 6, (const uint8_t *)"set_rotation", 12, 373806689);
    void *mb2 = gdblood_sys_get_method_bind((const uint8_t *)"Node2D", 6, (const uint8_t *)"set_rotation", 12, 373806689);
    assert(mb1 != NULL && mb1 == mb2);
    assert(g_get_method_bind_calls == calls_before + 1);
    assert(gdblood_sys_method_bind_cache_size() == 1);
    assert(gdblood_sys_method_bind_cache_hits() == 1);

    // 4. Staged emit_signal cleans up live Variants when aborted before commit.
    gdblood_sys_emit_signal_begin(MOCK_NODE, (const uint8_t *)"sig", 3);
    gdblood_sys_emit_signal_push_f64(1.5);
    gdblood_sys_emit_signal_push_utf8((const uint8_t *)"abc", 3);
    assert(g_live_variants == 2);
    gdblood_sys_emit_signal_begin(MOCK_NODE, (const uint8_t *)"sig2", 4);
    assert(g_live_variants == 0);

    // 5. Overflowing emit_signal returns error instead of silently dropping args.
    for (int i = 0; i < 17; ++i) {
        gdblood_sys_emit_signal_push_i64(i);
    }
    assert(gdblood_sys_emit_signal_commit() == (int32_t)GDEXTENSION_CALL_ERROR_TOO_MANY_ARGUMENTS);
    assert(g_live_variants == 0);
    assert(g_error_reports >= 1);

    // 6. Abstract classes do not receive create_instance_func.
    gdblood_sys_set_dispatch_callbacks(dummy_create, NULL, NULL, NULL, NULL, NULL, NULL);
    gdblood_sys_set_extended_callbacks(NULL, NULL, NULL, NULL, NULL, dummy_ptrcall);
    gdblood_sys_register_class((const uint8_t *)"Base", 4, (const uint8_t *)"Node", 4, 1, 0, 1, 1, 0);
    assert(g_register_class_calls == 1);
    assert(g_last_create_fn == NULL);
    gdblood_sys_register_class((const uint8_t *)"Concrete", 8, (const uint8_t *)"Node", 4, 2, 0, 0, 1, 0);
    assert(g_last_create_fn != NULL);

    // 7. Method registration wires ptrcall_func and default arguments.
    gdblood_sys_method_spec_begin((const uint8_t *)"Concrete", 8, (const uint8_t *)"foo", 3, 7, 1, 1, 3);
    gdblood_sys_method_spec_add_arg((const uint8_t *)"x", 1, 3);
    gdblood_sys_method_spec_add_default_f64(2.5);
    assert(gdblood_sys_method_spec_commit() == 0);
    assert(g_last_method_ptrcall_fn != NULL);
    g_last_method_ptrcall_fn((void *)(intptr_t)7, NULL, NULL, NULL);
    assert(g_ptrcall_cb_invocations == 1);
    assert(g_last_default_arg_count == 1);
    assert(g_live_variants == 0);

    // What only `gdblood play` may call is not there in any other game.
    g_last_method_ptrcall_fn = NULL;
    gdblood_sys_method_spec_begin((const uint8_t *)"Concrete", 8, (const uint8_t *)"_play_load_save", 15, 7, 1, 1, 3);
    assert(gdblood_sys_method_spec_commit() == 0 && g_last_method_ptrcall_fn == NULL);

    // 8. Staged generic ptrcall returns Vector2, String, and multi-arg scalar.
    void *mb_v2 = gdblood_sys_get_method_bind((const uint8_t *)"Node2D", 6, (const uint8_t *)"get_pos", 7, 0x10);
    gdblood_sys_ptrcall_begin(mb_v2, MOCK_NODE);
    gdblood_sys_ptrcall_commit_vec2_last();
    assert(fabsf(gdblood_sys_last_f32(0) - 3.5f) < 1e-6f);
    assert(fabsf(gdblood_sys_last_f32(1) + 7.25f) < 1e-6f);

    void *mb_str = gdblood_sys_get_method_bind((const uint8_t *)"Node", 4, (const uint8_t *)"label", 5, 0x20);
    gdblood_sys_ptrcall_begin(mb_str, MOCK_NODE);
    int64_t slen = gdblood_sys_ptrcall_commit_string_last();
    assert(slen == 11);
    uint8_t sbuf[32] = {0};
    assert(gdblood_sys_last_utf8_copy(sbuf, sizeof(sbuf)) == 11);
    assert(memcmp(sbuf, "hello-godot", 11) == 0);

    void *mb_sum = gdblood_sys_get_method_bind((const uint8_t *)"Math", 4, (const uint8_t *)"sum", 3, 0x30);
    gdblood_sys_ptrcall_begin(mb_sum, MOCK_NODE);
    gdblood_sys_ptrcall_push_f64(1.25);
    gdblood_sys_ptrcall_push_i64(4);
    assert(fabs(gdblood_sys_ptrcall_commit_f64() - 5.25) < 1e-9);

    // 9. Interned StringName equality check.
    gdblood_string_name_t sn = {{0}};
    gdblood_sys_string_name_new_utf8(&sn, (const uint8_t *)"spin_speed", 10);
    assert(gdblood_sys_string_name_equals_utf8(&sn, (const uint8_t *)"spin_speed", 10) == 1);
    assert(gdblood_sys_string_name_equals_utf8(&sn, (const uint8_t *)"other", 5) == 0);
    gdblood_sys_string_name_destroy(&sn);

    // 10. Alignment-safe unaligned slot & deref/write access.
    uint8_t raw_buf[32];
    memset(raw_buf, 0, sizeof(raw_buf));
    gdblood_sys_slot_write_f64(raw_buf, 3, 42.5);
    assert(gdblood_sys_slot_read_f64(raw_buf, 3) == 42.5);
    gdblood_sys_write_i64(raw_buf + 11, -987654321LL);
    assert(gdblood_sys_deref_i64(raw_buf + 11) == -987654321LL);

    // 11. A call made while another call is running leaves the outer arguments intact.
    gdblood_sys_ptrcall_begin((void *)(uintptr_t)(0x2000 + 0x40), MOCK_NODE);
    gdblood_sys_ptrcall_push_string_utf8((const uint8_t *)"outer", 5);
    assert(gdblood_sys_ptrcall_commit_void() == 1);
    assert(g_nested_call_ok == 1);
    assert(g_live_strings == 0);

    // 12. A missing method or a null object is reported, not called.
    int errors_before = g_error_reports;
    gdblood_sys_ptrcall_begin(NULL, MOCK_NODE);
    gdblood_sys_ptrcall_push_string_utf8((const uint8_t *)"x", 1);
    assert(gdblood_sys_ptrcall_commit_void() == 0);
    gdblood_sys_ptrcall_begin(mb_str, 0);
    assert(gdblood_sys_ptrcall_commit_void() == 0);
    assert(g_error_reports == errors_before + 2);
    assert(g_live_strings == 0);

    // 13. Array argument and boxed Array result, read back element by element.
    gdblood_sys_ptrcall_begin((void *)(uintptr_t)(0x2000 + 0x60), MOCK_NODE);
    gdblood_sys_value_push_i64(7);
    gdblood_sys_value_push_text(GDEXTENSION_VARIANT_TYPE_STRING, (const uint8_t *)"two", 3);
    gdblood_sys_value_push_array(2);
    gdblood_sys_ptrcall_push_value(GDEXTENSION_VARIANT_TYPE_ARRAY);
    void *list_box = gdblood_sys_ptrcall_commit_value(GDEXTENSION_VARIANT_TYPE_ARRAY);
    void *size_box = gdblood_sys_variant_call_box(list_box, (const uint8_t *)"size", 4);
    assert(gdblood_sys_variant_to_i64(size_box) == 2);
    void *first = gdblood_sys_variant_index_box(list_box, 0);
    assert(gdblood_sys_variant_to_i64(first) == 7);
    assert(gdblood_sys_live_variant_boxes() == 3);
    gdblood_sys_variant_box_free(first);
    gdblood_sys_variant_box_free(size_box);
    gdblood_sys_variant_box_free(list_box);
    assert(gdblood_sys_live_variant_boxes() == 0);
    assert(g_live_variants == 0 && g_live_lists == 0 && g_live_strings == 0);

    // An Array that Godot does not make longer in one step gets its values one after the other, and none is lost.
    for (int fails = 0; fails <= 1; ++fails) {
        g_resize_fails = (uint8_t)fails;
        gdblood_sys_value_push_i64(7);
        gdblood_sys_value_push_text(GDEXTENSION_VARIANT_TYPE_STRING, (const uint8_t *)"two", 3);
        gdblood_sys_value_push_array(2);
        gdblood_sys_value_push_array(0);
        gdblood_sys_value_push_dictionary(1);
        gdblood_variant_t made = {{0}};
        gdblood_sys_value_pop_into(&made, GDEXTENSION_VARIANT_TYPE_NIL);
        void *keys = gdblood_sys_dictionary_list_box(&made, 0);
        void *values = gdblood_sys_dictionary_list_box(&made, 1);
        assert(gdblood_sys_packed_len(keys, GDEXTENSION_VARIANT_TYPE_ARRAY) == 1);
        const void *key = gdblood_sys_array_item(keys, 0);
        assert(gdblood_sys_packed_len(key, GDEXTENSION_VARIANT_TYPE_ARRAY) == 2);
        assert(gdblood_sys_variant_to_i64(gdblood_sys_array_item(key, 0)) == 7);
        assert(gdblood_sys_packed_len(gdblood_sys_array_item(values, 0), GDEXTENSION_VARIANT_TYPE_ARRAY) == 0);
        gdblood_sys_variant_box_free(values);
        gdblood_sys_variant_box_free(keys);
        mock_variant_destroy(&made);
        assert(g_live_variants == 0 && g_live_lists == 0 && g_live_strings == 0);
    }
    g_resize_fails = 0;

    // 14. Packed arrays round-trip as bytes, including the empty one.
    const int32_t numbers[3] = {1, -2, 3};
    int32_t copied[3] = {0};
    gdblood_sys_value_push_packed_i32(numbers, 3);
    void *echo = gdblood_sys_object_call_values((void *)(uintptr_t)0x2000, MOCK_NODE, 1);
    assert(gdblood_sys_variant_get_type(echo) == GDEXTENSION_VARIANT_TYPE_PACKED_INT32_ARRAY);
    void *bytes = gdblood_sys_variant_call_box(echo, (const uint8_t *)"to_byte_array", 13);
    gdblood_sys_variant_copy_bytes_i32(bytes, copied, 3);
    assert(memcmp(numbers, copied, sizeof(numbers)) == 0);
    gdblood_sys_variant_box_free(bytes);
    gdblood_sys_variant_box_free(echo);
    gdblood_sys_value_push_packed_i32(NULL, 0);
    gdblood_sys_variant_box_free(
        gdblood_sys_object_call_values((void *)(uintptr_t)0x2000, MOCK_NODE, 1));
    assert(g_live_variants == 0 && g_live_lists == 0);

    // 15. Plain value types up to 64 bytes survive staging; out-of-range indices are ignored.
    float rect[4] = {0};
    gdblood_sys_stage_f32x4(0, 1.0f, 2.0f, 3.0f, 4.0f);
    gdblood_sys_stage_f32x4(13, 9.0f, 9.0f, 9.0f, 9.0f);
    gdblood_sys_store_staged_pod(rect, sizeof(rect));
    gdblood_sys_load_pod(rect, sizeof(rect));
    assert(gdblood_sys_last_f32(0) == 1.0f && gdblood_sys_last_f32(3) == 4.0f);
    assert(gdblood_sys_last_f32(16) == 0.0f);

    // 16. Popping an empty value stack reports an error and yields nil.
    errors_before = g_error_reports;
    gdblood_variant_t nil_slot = {{0}};
    mock_variant_new_nil(&nil_slot);
    gdblood_sys_value_pop_into(&nil_slot, 0);
    assert(g_error_reports == errors_before + 1);
    assert(gdblood_sys_variant_get_type(&nil_slot) == GDEXTENSION_VARIANT_TYPE_NIL);
    mock_variant_destroy(&nil_slot);

    test_freed_objects();
    test_numbered_calls(&init);
    test_known_names_are_kept();
    test_utility_functions();
    test_value_methods();
    test_changes_in_place();

    // 17. Classes written in Blood go through one dispatch export.
    test_blood_classes();

    // 18. Methods are found once, and again after the extension starts anew.
    test_many_methods();
    test_missing_method(&init);
    test_copies_of_many_threads();
    test_numbers_forgotten_meanwhile(&init);
    assert(gdblood_sys_init((void *)mock_get_proc_address, NULL, &init, 2, NULL, NULL) == 1);
    assert(gdblood_sys_method_bind_cache_size() == 0);
    test_methods_from_many_threads();

    // 19. A thread that ends leaves nothing behind.
    test_thread_end(&init);

#if defined(GDBLOOD_HAS_AUTHOR_LINES) && defined(__x86_64__)
    test_stack_without_tables();
#endif

    // 20. Embedded ownership marker stays intact and readable from the exported accessor.
    assert(gdblood_owned_marker() != NULL);
    assert(strcmp(gdblood_owned_marker(), "GDBLOOD_OWNED_LIBRARY_V1") == 0);

    // 21. Reset thread caches releases interned StringNames, Variants, Strings, and values left
    // on the stack.
    test_plain_state_slab();
    test_trace_ring_buffer();
    test_fast_signals_and_packed_scratch();
    test_playtest_pins_startup();
    gdblood_sys_value_push_i64(1);
    gdblood_sys_reset_thread_caches();
    assert(g_live_variants == 0 && g_live_lists == 0);
    assert(g_live_strings == 0);
    assert(g_live_string_names == 0);

    puts("ok: gdextension_dispatch mock tests passed");
    return 0;
}
