// Copyright 2026 gdblood authors.
// Standalone C11 unit test harness for gdextension_dispatch.c using a mock
// Godot 4.8 GDExtensionInterfaceGetProcAddress table.

#define _POSIX_C_SOURCE 200809L  // For nanosleep and pthread_barrier_t.

#include "gdextension_dispatch.h"
#include "gdextension_interface.h"

#include <assert.h>
#include <math.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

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
static char g_last_error[256];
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
#define MOCK_RESOURCE 0x4000
#define MOCK_RESOURCE_COUNT 64
static _Atomic int g_resource_references[MOCK_RESOURCE_COUNT];
static int g_node_freed = 0;

static _Atomic int *mock_references(const void *object) {
    uintptr_t index = ((uintptr_t)object - MOCK_RESOURCE) / 0x10;
    return (uintptr_t)object >= MOCK_RESOURCE && index < MOCK_RESOURCE_COUNT ? &g_resource_references[index] : NULL;
}
static void mock_reference(const void *object, int change) {
    _Atomic int *references = mock_references(object);
    if (references) {
        assert(*references > 0);
        *references += change;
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

// Stands in for Array (items) and PackedByteArray (bytes). Copies are deep.
typedef struct {
    void **items;
    int64_t count;
    uint8_t *bytes;
    int64_t byte_count;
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

static void mock_print_error(
    const char *p_desc, const char *p_func, const char *p_file, int32_t p_line, GDExtensionBool p_notify) {
    (void)p_file; (void)p_line; (void)p_notify;
    snprintf(g_last_error, sizeof(g_last_error), "%s", p_desc);
    snprintf(g_last_error_function, sizeof(g_last_error_function), "%s", p_func);
    g_error_reports++;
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
    list->items = (void **)realloc(list->items, (size_t)(list->count + 1) * sizeof(void *));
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
    if (list) {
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
        if (mock_is_list(src->type)) {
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
static void mock_to_array(GDExtensionTypePtr r_dest, GDExtensionVariantPtr p_src) {
    const mock_variant_t *mv = NULL; memcpy(&mv, p_src, sizeof(mv));
    mock_list_t *list = mock_list_copy(mv->data.list);
    memcpy(r_dest, &list, sizeof(list));
}
static GDExtensionPtrConstructor mock_get_constructor(GDExtensionVariantType t, int32_t index) {
    return t == GDEXTENSION_VARIANT_TYPE_ARRAY && index == 0 ? mock_new_list : NULL;
}
static void mock_variant_construct(
    GDExtensionVariantType t, GDExtensionUninitializedVariantPtr r_base,
    const GDExtensionConstVariantPtr *args, int32_t argc, GDExtensionCallError *r_error) {
    (void)args;
    assert(argc == 0 && mock_is_list(t));
    mock_var_alloc(r_base, t)->data.list = mock_list_new();
    r_error->error = GDEXTENSION_CALL_OK;
}
// What an extension keeps in the metadata of the `Engine` singleton.
static GDExtensionBool g_has_engine_meta = 0;
static gdblood_variant_t g_engine_meta;
static void mock_variant_call(
    GDExtensionVariantPtr p_self, GDExtensionConstStringNamePtr p_method,
    const GDExtensionConstVariantPtr *args, GDExtensionInt argc,
    GDExtensionUninitializedVariantPtr r_return, GDExtensionCallError *r_error) {
    const char *method = NULL;
    memcpy(&method, p_method, sizeof(method));
    mock_variant_t *self = NULL;
    memcpy(&self, p_self, sizeof(self));
    r_error->error = GDEXTENSION_CALL_OK;
    if (strcmp(method, "set_meta") == 0) {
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
    } else if (strcmp(method, "push_back") == 0) {
        assert(argc == 1);
        mock_list_append(self->data.list, args[0]);
        mock_variant_new_nil(r_return);
    } else if (strcmp(method, "append_array") == 0) {
        const mock_variant_t *more = NULL;
        memcpy(&more, args[0], sizeof(more));
        for (int64_t i = 0; i < more->data.list->count; ++i) {
            mock_list_append(self->data.list, &more->data.list->items[i]);
        }
        mock_variant_new_nil(r_return);
    } else if (strcmp(method, "resize") == 0) {
        const mock_variant_t *size = NULL;
        memcpy(&size, args[0], sizeof(size));
        self->data.list->bytes = (uint8_t *)calloc(1, (size_t)size->data.i64);
        self->data.list->byte_count = size->data.i64;
        mock_variant_new_nil(r_return);
    } else if (strcmp(method, "size") == 0) {
        int64_t n = self->type == GDEXTENSION_VARIANT_TYPE_ARRAY ? self->data.list->count
            : self->type == GDEXTENSION_VARIANT_TYPE_DICTIONARY ? self->data.list->count / 2 : self->data.list->byte_count;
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
    const mock_variant_t *self = NULL, *key = NULL;
    memcpy(&self, p_self, sizeof(self));
    memcpy(&key, p_key, sizeof(key));
    *r_valid = 0;
    // A dictionary is a list of keys and values in turn, and integer and text keys are looked up.
    for (int64_t i = 0; self && self->type == GDEXTENSION_VARIANT_TYPE_DICTIONARY && i < self->data.list->count; i += 2) {
        const mock_variant_t *found = NULL;
        memcpy(&found, &self->data.list->items[i], sizeof(found));
        if (found->type != key->type) {
            continue;
        }
        if (found->type == GDEXTENSION_VARIANT_TYPE_INT ? found->data.i64 == key->data.i64
            : found->type == GDEXTENSION_VARIANT_TYPE_STRING && strcmp(found->data.str, key->data.str) == 0) {
            *r_valid = 1;
            mock_variant_new_copy(r_ret, &self->data.list->items[i + 1]);
            return;
        }
    }
    mock_variant_new_nil(r_ret);
}
static GDExtensionBool mock_can_convert_strict(GDExtensionVariantType from, GDExtensionVariantType to) {
    return from == to;
}
static void mock_variant_set(
    GDExtensionVariantPtr p_self, GDExtensionConstVariantPtr p_key, GDExtensionConstVariantPtr p_value,
    GDExtensionBool *r_valid) {
    mock_variant_t *self = NULL;
    memcpy(&self, p_self, sizeof(self));
    mock_list_append(self->data.list, p_key);
    mock_list_append(self->data.list, p_value);
    *r_valid = 1;
}
static void *mock_list_in_variant(GDExtensionVariantPtr p_self) {
    mock_variant_t *self = NULL;
    memcpy(&self, p_self, sizeof(self));
    return self->data.list;
}
static GDExtensionVariantGetInternalPtrFunc mock_get_internal_getter(GDExtensionVariantType t) {
    return t == GDEXTENSION_VARIANT_TYPE_PACKED_BYTE_ARRAY ? mock_list_in_variant : NULL;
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
    if (t == GDEXTENSION_VARIANT_TYPE_ARRAY) { return mock_destroy_list; }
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
        case GDEXTENSION_VARIANT_TYPE_VECTOR3: return mock_from_vec3;
        case GDEXTENSION_VARIANT_TYPE_COLOR: return mock_from_color;
        case GDEXTENSION_VARIANT_TYPE_OBJECT: return mock_from_object;
        case GDEXTENSION_VARIANT_TYPE_ARRAY: return mock_from_array;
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
        default: return NULL;
    }
}

static uintptr_t g_next_object = 0x1000;
static const char *g_constructed_class;
static GDExtensionObjectPtr mock_construct_object3(GDExtensionConstStringNamePtr cls) {
    memcpy(&g_constructed_class, cls, sizeof(g_constructed_class));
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
static char g_listing[256];  // The classes that Godot asks for a list of properties.
static void mock_register_class6(
    GDExtensionClassLibraryPtr lib, GDExtensionConstStringNamePtr cls,
    GDExtensionConstStringNamePtr parent, const GDExtensionClassCreationInfo6 *info) {
    (void)lib; (void)parent;
    const char *name = NULL;
    memcpy(&name, cls, sizeof(name));
    snprintf(g_registered_class, sizeof(g_registered_class), "%s", name);
    g_register_class_calls++;
    if (info->get_property_list_func) {
        snprintf(g_listing + strlen(g_listing), sizeof(g_listing) - strlen(g_listing), "%s ", name);
    }
    g_last_create_fn = info->create_instance_func;
    g_last_class_info = *info;
}
// What Godot would hand back with a call of each registered method. Names are interned.
#define MOCK_METHOD_COUNT 64
typedef struct {
    const char *class_name;
    const char *name;
    void *userdata;
} mock_method_t;
static mock_method_t g_methods[MOCK_METHOD_COUNT];
static int g_method_count;

static void *method_of(const char *class_name, const char *name) {
    for (int i = 0; i < g_method_count; ++i) {
        if (strcmp(g_methods[i].class_name, class_name) == 0 && strcmp(g_methods[i].name, name) == 0) {
            return g_methods[i].userdata;
        }
    }
    assert(!"no such method");
    return NULL;
}

static void mock_register_method(
    GDExtensionClassLibraryPtr lib, GDExtensionConstStringNamePtr cls,
    const GDExtensionClassMethodInfo *info) {
    (void)lib;
    mock_method_t method = {NULL, NULL, info->method_userdata};
    memcpy(&method.class_name, cls, sizeof(method.class_name));
    memcpy(&method.name, info->name, sizeof(method.name));
    int place = 0;
    while (place < g_method_count && (g_methods[place].name != method.name || g_methods[place].class_name != method.class_name)) {
        ++place;
    }
    assert(place < MOCK_METHOD_COUNT);
    g_methods[place] = method;
    g_method_count += place == g_method_count;
    g_last_method_ptrcall_fn = info->ptrcall_func;
    g_last_method_call_fn = info->call_func;
    g_last_default_arg_count = info->default_argument_count;
}
static void mock_register_property(
    GDExtensionClassLibraryPtr lib, GDExtensionConstStringNamePtr cls,
    const GDExtensionPropertyInfo *info, GDExtensionConstStringNamePtr setter,
    GDExtensionConstStringNamePtr getter) {
    (void)lib; (void)cls; (void)info; (void)setter; (void)getter;
}
static void mock_register_signal(
    GDExtensionClassLibraryPtr lib, GDExtensionConstStringNamePtr cls,
    GDExtensionConstStringNamePtr sig, const GDExtensionPropertyInfo *args, GDExtensionInt argc) {
    (void)lib; (void)cls; (void)sig; (void)args; (void)argc;
}
static int g_reloading = 0;
static void mock_object_set_instance_binding(
    GDExtensionObjectPtr obj, void *token, void *binding, const GDExtensionInstanceBindingCallbacks *callbacks);
static char g_unregistered[256];
static const char *g_last_instance_class;
static GDExtensionObjectPtr g_last_object;
static void mock_unregister_class(GDExtensionClassLibraryPtr lib, GDExtensionConstStringNamePtr cls) {
    (void)lib;
    g_registered_class[0] = 0;
    const char *name = NULL;
    memcpy(&name, cls, sizeof(name));
    snprintf(g_unregistered + strlen(g_unregistered), sizeof(g_unregistered) - strlen(g_unregistered), "%s ", name);
    // In a reload Godot frees the struct of each open object of the class, and keeps the object.
    if (g_reloading && name == g_last_instance_class) {
        g_last_class_info.free_instance_func(g_last_class_info.class_userdata, g_last_instance);
        mock_object_set_instance_binding(g_last_object, NULL, NULL, NULL);
    }
}
static void mock_object_set_instance(
    GDExtensionObjectPtr obj, GDExtensionConstStringNamePtr cls, GDExtensionClassInstancePtr inst) {
    g_last_object = obj;
    memcpy(&g_last_instance_class, cls, sizeof(g_last_instance_class));
    g_last_instance = inst;
}
static struct { void *object, *instance; } g_bindings[4];
static void mock_object_set_instance_binding(
    GDExtensionObjectPtr obj, void *token, void *binding, const GDExtensionInstanceBindingCallbacks *callbacks) {
    (void)token;
    assert(callbacks || !binding);
    int place = 0;
    while (g_bindings[place].object && g_bindings[place].object != obj) {
        assert(++place < 4);
    }
    g_bindings[place].object = obj;
    g_bindings[place].instance = binding;
}
static void *mock_object_get_instance_binding(
    GDExtensionObjectPtr obj, void *token, const GDExtensionInstanceBindingCallbacks *callbacks) {
    (void)token;
    assert(!callbacks);  // With callbacks Godot would create a binding.
    for (int place = 0; place < 4; ++place) {
        if (g_bindings[place].object == obj) {
            return g_bindings[place].instance;
        }
    }
    return NULL;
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
static void *g_last_called;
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
        const GDExtensionBool is_editor = 1;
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

static GDExtensionInterfaceFunctionPtr mock_get_proc_address(const char *p_name) {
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
    if (strcmp(p_name, "packed_byte_array_operator_index") == 0) return MOCK_FN(mock_packed_byte_index);
    if (strcmp(p_name, "packed_byte_array_operator_index_const") == 0) return MOCK_FN(mock_packed_byte_index_const);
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
static int64_t g_restored = 0;

// In place of library_builds.c, which opens real files: every load is of the build that is running.
int32_t gdblood_open_build(
    void *get_proc_address, void *library, void *r_initialization, gdblood_report_fn report) {
    (void)get_proc_address; (void)library; (void)r_initialization; (void)report;
    return GDBLOOD_BUILD_IS_THIS;
}
static uint8_t g_can_reload = 1;
uint8_t gdblood_can_reload(void) { return g_can_reload; }

int32_t blood_cdylib_last_trap(void) { return g_trapped; }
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

// What Godot hands back with a call of the member.
static void *tag(int member) {
    char name[16];
    snprintf(name, sizeof(name), "member_%d", member);
    return method_of("Adder", name);
}

static void (*g_in_call)(void);

#ifndef GDBLOOD_MOCK_TEST
#error "Compile the mock tests and gdextension_dispatch.c with -DGDBLOOD_MOCK_TEST"
#endif
void (*g_test_race)(int step);

static uint8_t g_is_family;
static int64_t dispatch_family(int32_t event, int64_t class_id, int64_t member, uint64_t instance, uint64_t object, uint64_t cell);

int64_t gdblood_dispatch(int32_t event, int64_t class_id, int64_t member, uint64_t instance, uint64_t object, uint64_t cell) {
    assert(event == GDBLOOD_EVENT_DESCRIBE || event == GDBLOOD_EVENT_EXPLAIN || object == gdblood_sys_frame_object());
    g_trapped = 0;
    if (g_is_family) {
        return dispatch_family(event, class_id, member, instance, object, cell);
    }
    switch (event) {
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
            for (int i = 1; i < MEMBER_COUNT; ++i) {
                char name[16];
                snprintf(name, sizeof(name), "member_%d", i);
                gdblood_sys_method_spec_begin((const uint8_t *)"Adder", 5, (const uint8_t *)name, strlen(name), i, 1, 0, 2);
                assert(gdblood_sys_method_spec_commit() == 0);
            }
            gdblood_sys_listen_notifications(1, 3);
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
            gdblood_sys_unregister_blood_class(1);
            return 0;
        case GDBLOOD_EVENT_RESTORE: {
            assert(instance == 77);
            void *saved = gdblood_sys_state_saved_box();
            g_restored = gdblood_sys_variant_to_i64(saved);
            gdblood_sys_variant_box_free(saved);
            gdblood_sys_reload_note((const uint8_t *)"a field is gone", 15);
            return 0;
        }
        case GDBLOOD_EVENT_FREE:
            assert(instance == 77);
            g_free_events++;
            assert(gdblood_sys_state_is_moving() == g_reloading);
            if (g_reloading) {
                gdblood_sys_value_push_i64(1234);
                gdblood_sys_state_save();
            }
            return 0;
        case GDBLOOD_EVENT_EXPLAIN:
            assert(class_id == 1);
            if (instance == UINT64_MAX) {
                gdblood_sys_frame_explain((const uint8_t *)"too far", 7);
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
        // All of them are known as ours, also those made last.
        const int told = g_member_calls[MEMBER_NOTIFIED];
        for (int i = 0; i < MANY_OBJECTS; ++i) {
            g_last_class_info.notification_func(instances[i], 13, 0);
        }
        assert(g_member_calls[MEMBER_NOTIFIED] == told + MANY_OBJECTS);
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
    // A freed object in the state is no reason to fail.
    assert(keep(cell, (const uint64_t[]){c, b}, 2) == 1);
    gdblood_sys_state_release_dropped();

    g_last_class_info.free_instance_func(class_tag, g_last_instance);
    assert(references[0] == 1 && references[2] == 1 && g_live_variants == 0);
    references[0] = references[2] = 0;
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

    g_reloading = 1;
    init->deinitialize(init->userdata, GDEXTENSION_INITIALIZATION_SCENE);
    g_reloading = 0;
    assert(gdblood_sys_live_instances() == 0 && g_has_engine_meta);
    assert(g_resource_references[0] == 2);  // The saved state holds the resource now.
    // A call that another thread still makes finds the code, and nothing to run it on.
    g_seen_handle = 0;
    EXPECT_RUNS(MEMBER_ADD, 0, g_last_method_ptrcall_fn(tag(MEMBER_ADD), old_instance, typed, &sum));
    assert(g_seen_handle == 0 && gdblood_sys_object_state(mock_get_instance_id(object), (const uint8_t *)"Adder", 5) == 0);

    memset(init, 0, sizeof(*init));
    assert(gdblood_sys_library_init((void *)mock_get_proc_address, NULL, init) == 1);
    init->initialize(init->userdata, GDEXTENSION_INITIALIZATION_SCENE);
    assert(!g_has_engine_meta);
    void *instance = g_last_class_info.recreate_instance_func(class_tag, object);
    assert(instance && instance != old_instance && g_restored == 0);
    // The state is back before the first call.
    int warnings = g_warnings;
    EXPECT_RUNS(MEMBER_ADD, 1, g_last_method_ptrcall_fn(tag(MEMBER_ADD), instance, typed, &sum));
    assert(g_restored == 1234 && g_seen_handle == 77 && sum == 42);
    assert(g_warnings == warnings + 1);
    assert(gdblood_sys_object_state(mock_get_instance_id(object), (const uint8_t *)"Adder", 5) == 77);
    EXPECT_RUNS(MEMBER_ADD, 0, g_last_method_ptrcall_fn(tag(MEMBER_ADD), old_instance, typed, &sum));
    assert(g_resource_references[0] == 1);  // This build kept none.
    g_last_class_info.free_instance_func(class_tag, instance);
    assert(gdblood_sys_live_instances() == 0 && g_live_variants == 0 && gdblood_sys_live_variant_boxes() == 0);
    g_resource_references[0] = 0;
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
    EXPECT_RUNS(MEMBER_STAGE_AND_TRAP, 1, g_last_method_ptrcall_fn(tag(MEMBER_STAGE_AND_TRAP), g_last_instance, NULL, NULL));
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
    void *member = tag(MEMBER_RUN);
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
    void *member = tag(MEMBER_RUN);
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

// Three classes that extend each other, and one that Godot refused. Each writes down what it is asked to do.
enum { ENEMY = 3, BOSS, LAST_BOSS, FAMILY_END };
enum {
    FAMILY_HURT = 1,  // A virtual of Enemy, which Boss replaces.
    FAMILY_READY,     // Of both.
    FAMILY_NOTIFIED,  // Of both.
    FAMILY_PROCESS,   // Of Enemy.
    FAMILY_FAIL,      // Of Enemy. Traps in an edit.
    FAMILY_ROAR,      // Of Boss.
    FAMILY_COUNT,     // Of Enemy, without an object.
    FAMILY_HOOKS,     // Of both: this and the next ones answer Godot's questions.
};
static const char *const g_family_names[FAMILY_END] = {[ENEMY] = "Enemy", [BOSS] = "Boss", [LAST_BOSS] = "LastBoss"};
static char g_told[256];
static _Atomic int g_virtuals_asked;
static GDExtensionClassCreationInfo6 g_enemy_info;
static int64_t g_family_fails_at;    // The class whose struct cannot be made.
static int64_t g_family_frees_at;    // The class that frees the object when it is notified.
static uint8_t g_family_is_smaller;  // Godot refuses LastBoss.
static uint64_t g_family_cells[4][FAMILY_END];  // Of the objects 0x1000 to 0x3000.

#define EXPECT_TOLD(text, call) do { \
        g_told[0] = 0; \
        call; \
        if (strcmp(g_told, text) != 0) { fprintf(stderr, "told: %s\n", g_told); } \
        assert(strcmp(g_told, text) == 0); \
    } while (0)

static void tell(const char *what, int64_t class_id, int64_t member) {
    const size_t used = strlen(g_told);
    char number[24] = "";
    if (member) {
        snprintf(number, sizeof(number), ".%lld", (long long)member);
    }
    snprintf(g_told + used, sizeof(g_told) - used, "%s %s%s, ", what, g_family_names[class_id], number);
}

static uint64_t state_as(uint64_t object, int64_t class_id) {
    return gdblood_sys_object_state(object, (const uint8_t *)g_family_names[class_id], strlen(g_family_names[class_id]));
}

static void register_member(int64_t class_id, const char *name, int64_t member) {
    const char *class_name = g_family_names[class_id];
    gdblood_sys_method_spec_begin(
        (const uint8_t *)class_name, strlen(class_name), (const uint8_t *)name, strlen(name), member, 1, 0, 2);
    assert(gdblood_sys_method_spec_commit() == 0);
}

static uint8_t register_class(int64_t class_id, const char *name, const char *parent) {
    return gdblood_sys_register_blood_class(
        class_id, (const uint8_t *)name, strlen(name), (const uint8_t *)parent, strlen(parent), 1);
}

static void load_family(void) {
    const uint8_t *hurt = (const uint8_t *)"hurt", *roar = (const uint8_t *)"roar";
    if (!register_class(ENEMY, "Enemy", "Node2D")) {
        // This run only asks for the names.
        register_class(BOSS, "Boss", "Enemy");
        register_class(LAST_BOSS, "LastBoss", "Boss");
        return;
    }
    g_enemy_info = g_last_class_info;
    for (int hook = 0; hook < GDBLOOD_HOOK_COUNT; ++hook) {
        gdblood_sys_listen_hook(ENEMY, hook, FAMILY_HOOKS + hook);
        gdblood_sys_listen_hook(BOSS, hook, FAMILY_HOOKS + hook);
    }
    register_member(ENEMY, "count", INT64_C(0x4000000000000000) + ((int64_t)ENEMY << 32) + FAMILY_COUNT);
    gdblood_sys_register_property(
        (const uint8_t *)"Enemy", 5, (const uint8_t *)"health", 6, 2, NULL, 0, 0, NULL, 0, 0, NULL, 0, NULL, 0);
    register_member(ENEMY, "hurt", FAMILY_HURT);
    register_member(ENEMY, "fail", FAMILY_FAIL);
    register_member(ENEMY, "get_health", -2);
    assert(gdblood_sys_declare_virtual(ENEMY, FAMILY_HURT, hurt, 4));
    assert(!gdblood_sys_declare_virtual(ENEMY, FAMILY_FAIL, hurt, 4));
    assert(!gdblood_sys_override_virtual(ENEMY, FAMILY_HURT, hurt, 4));  // Nothing above has one.
    gdblood_sys_listen_notifications(ENEMY, FAMILY_NOTIFIED);

    assert(register_class(BOSS, "Boss", "Enemy"));
    register_member(BOSS, "roar", FAMILY_ROAR);
    assert(gdblood_sys_declare_virtual(BOSS, FAMILY_ROAR, roar, 4));
    assert(gdblood_sys_override_virtual(BOSS, FAMILY_HURT, hurt, 4));
    assert(!gdblood_sys_override_virtual(BOSS, FAMILY_HURT, (const uint8_t *)"heal", 4));
    gdblood_sys_listen_notifications(BOSS, FAMILY_NOTIFIED);

    g_name_taken = g_family_is_smaller;
    assert(register_class(LAST_BOSS, "LastBoss", "Boss") == !g_family_is_smaller);
    g_name_taken = 0;
    // Class 2 was refused, so nothing can extend it.
    const int errors = g_error_reports;
    assert(!register_class(FAMILY_END, "Clock", "Timer") && g_error_reports == errors + 1);
    assert(strstr(g_last_error, "`Timer`, which it extends, was refused"));
}

static void *make_of_class(int64_t class_id) {
    g_last_class_info.create_instance_func((void *)(intptr_t)class_id, 0);
    return g_last_instance;
}

static void push_text(const char *text) {
    gdblood_sys_value_push_text(GDEXTENSION_VARIANT_TYPE_STRING, (const uint8_t *)text, strlen(text));
}

static void push_property(const char *name, int64_t hint) {
    push_text("name"); push_text(name);
    push_text("class_name"); push_text("");
    push_text("type"); gdblood_sys_value_push_i64(2);
    push_text("hint"); gdblood_sys_value_push_i64(hint);
    push_text("hint_string"); push_text("");
    push_text("usage"); gdblood_sys_value_push_i64(6);
    gdblood_sys_value_push_dictionary(6);
}

// Both classes have the property "rage", and only Enemy has "speed".
static void answer_question(int64_t class_id, int hook) {
    char name[32] = "";
    if (hook != GDBLOOD_HOOK_PROPERTY_LIST && hook != GDBLOOD_HOOK_TO_STRING && hook != GDBLOOD_HOOK_VALIDATE_PROPERTY) {
        void *box = gdblood_sys_frame_arg_box(0, GDEXTENSION_VARIANT_TYPE_NIL);
        gdblood_sys_variant_to_utf8_copy(box, (uint8_t *)name, sizeof(name) - 1);
        gdblood_sys_variant_box_free(box);
    }
    const uint8_t has = strcmp(name, "rage") == 0 || (class_id == ENEMY && strcmp(name, "speed") == 0);
    switch (hook) {
        case GDBLOOD_HOOK_GET:
        case GDBLOOD_HOOK_GET_REVERT:
            if (has) {
                gdblood_sys_value_push_i64(class_id);
            }
            gdblood_sys_value_push_array(has);
            break;
        case GDBLOOD_HOOK_SET:
        case GDBLOOD_HOOK_CAN_REVERT:
            gdblood_sys_value_push_bool(has);
            break;
        case GDBLOOD_HOOK_PROPERTY_LIST:
            push_property(class_id == ENEMY ? "speed" : "rage", 0);
            gdblood_sys_value_push_array(1);
            break;
        case GDBLOOD_HOOK_VALIDATE_PROPERTY: {
            void *property = gdblood_sys_frame_arg_box(0, GDEXTENSION_VARIANT_TYPE_NIL);
            gdblood_variant_t key;
            gdblood_sys_string_set_variant(&key, (const uint8_t *)"hint", 4);
            void *hint = gdblood_sys_variant_key_box(property, &key);
            push_property("rage", gdblood_sys_variant_to_i64(hint) * 10 + class_id);
            gdblood_sys_variant_box_free(hint);
            gdblood_sys_variant_box_free(property);
            mock_variant_destroy(&key);
            break;
        }
        default:
            push_text(g_family_names[class_id]);
    }
    gdblood_sys_frame_return_value(GDEXTENSION_VARIANT_TYPE_NIL);
}

static int64_t dispatch_family(int32_t event, int64_t class_id, int64_t member, uint64_t instance, uint64_t object, uint64_t cell) {
    const uint64_t box = 100 + (uint64_t)class_id;
    uint64_t *cells = g_family_cells[object >> 12 & 3];
    switch (event) {
        case GDBLOOD_EVENT_LOAD:
            load_family();
            return 0;
        case GDBLOOD_EVENT_CREATE:
            tell("make", class_id, 0);
            // The structs of the classes above are there already.
            for (int64_t other = ENEMY; other < FAMILY_END; ++other) {
                assert(state_as(object, other) == (other < class_id ? 100 + (uint64_t)other : 0));
                assert(other >= class_id || gdblood_sys_object_cell() == cells[other]);
            }
            cells[class_id] = cell;
            return class_id == g_family_fails_at ? 0 : (int64_t)box;
        case GDBLOOD_EVENT_FREE:
            assert(instance == box && cell == cells[class_id]);
            tell("free", class_id, 0);
            if (gdblood_sys_state_is_moving()) {
                gdblood_sys_value_push_i64(class_id * 11);
                gdblood_sys_state_save();
            }
            return 0;
        case GDBLOOD_EVENT_RESTORE: {
            void *saved = gdblood_sys_state_saved_box();
            assert(instance == box && gdblood_sys_variant_to_i64(saved) == class_id * 11);
            gdblood_sys_variant_box_free(saved);
            tell("restore", class_id, 0);
            return 0;
        }
        case GDBLOOD_EVENT_RECOVER:
            assert(instance == box && cell == cells[class_id]);
            tell("recover", class_id, 0);
            return 0;
        case GDBLOOD_EVENT_FIND_VIRTUAL: {
            const void *name = gdblood_sys_frame_virtual_name();
            g_virtuals_asked++;
            if (class_id != LAST_BOSS && gdblood_sys_string_name_equals_utf8(name, (const uint8_t *)"_ready", 6)) {
                return FAMILY_READY;
            }
            return class_id == ENEMY && gdblood_sys_string_name_equals_utf8(name, (const uint8_t *)"_process", 8)
                ? FAMILY_PROCESS : 0;
        }
        case GDBLOOD_EVENT_CALL:
            tell("call", class_id, member);
            if (member == FAMILY_COUNT) {
                assert(instance == 0 && object == 0);
                return 0;
            }
            assert(instance == box && cell == cells[class_id]);
            if (member >= FAMILY_HOOKS) {
                answer_question(class_id, (int)(member - FAMILY_HOOKS));
                return 0;
            }
            if (member == FAMILY_FAIL) {
                gdblood_sys_state_hold(instance, object, 0);
                g_trapped = 1;
            } else if (member == FAMILY_NOTIFIED && class_id == g_family_frees_at) {
                // Its records go to another object right away.
                g_last_class_info.free_instance_func(g_last_class_info.class_userdata, g_last_instance);
                g_next_object = 0x1000;
                make_of_class(LAST_BOSS);
            }
            return 0;
        default:
            return 0;
    }
}

static void call_method(const char *class_name, const char *name, void *instance) {
    g_last_method_ptrcall_fn(method_of(class_name, name), instance, NULL, NULL);
}

static void *find_process(void *result) {
    gdblood_string_name_t process = {{0}};
    gdblood_sys_string_name_new_utf8(&process, (const uint8_t *)"_process", 8);
    *(void **)result = g_last_class_info.get_virtual_call_data_func((void *)(intptr_t)LAST_BOSS, &process, 1);
    gdblood_sys_string_name_destroy(&process);
    return NULL;
}

static void test_inherited_virtuals(void *enemy, void *last_boss) {
    // Threads that make the first objects of a class get the same tag.
    pthread_t threads[8];
    void *found[8];
    for (int i = 0; i < 8; ++i) {
        assert(pthread_create(&threads[i], NULL, find_process, &found[i]) == 0);
    }
    for (int i = 0; i < 8; ++i) {
        assert(pthread_join(threads[i], NULL) == 0);
        assert(found[i] && found[i] == found[0]);
    }
    EXPECT_TOLD("call Enemy.4, ", g_last_class_info.call_virtual_with_data_func(last_boss, NULL, found[0], NULL, NULL));

    gdblood_string_name_t name = {{0}};
    gdblood_sys_string_name_new_utf8(&name, (const uint8_t *)"_ready", 6);
    void *of_enemy = g_last_class_info.get_virtual_call_data_func((void *)(intptr_t)ENEMY, &name, 1);
    void *of_last_boss = g_last_class_info.get_virtual_call_data_func((void *)(intptr_t)LAST_BOSS, &name, 1);
    gdblood_sys_string_name_destroy(&name);
    EXPECT_TOLD("call Enemy.2, ", g_last_class_info.call_virtual_with_data_func(enemy, NULL, of_enemy, NULL, NULL));
    EXPECT_TOLD("call Boss.2, ", g_last_class_info.call_virtual_with_data_func(last_boss, NULL, of_last_boss, NULL, NULL));
    gdblood_sys_string_name_new_utf8(&name, (const uint8_t *)"_input", 6);
    // Every class of the object is asked for the first object, and none for the next.
    int asked = g_virtuals_asked;
    assert(!g_last_class_info.get_virtual_call_data_func((void *)(intptr_t)LAST_BOSS, &name, 1) && g_virtuals_asked == asked + 3);
    assert(!g_last_class_info.get_virtual_call_data_func((void *)(intptr_t)LAST_BOSS, &name, 1) && g_virtuals_asked == asked + 3);
    assert(!g_last_class_info.get_virtual_call_data_func((void *)(intptr_t)LAST_BOSS, &name, 2) && g_virtuals_asked == asked + 6);
    gdblood_sys_string_name_destroy(&name);
}

static void test_inherited_methods(void *enemy, void *boss, void *last_boss) {
    // A call through the parent's method runs the version of the object's class.
    EXPECT_TOLD("call Enemy.1, ", call_method("Enemy", "hurt", enemy));
    EXPECT_TOLD("call Boss.1, ", call_method("Enemy", "hurt", boss));
    EXPECT_TOLD("call Boss.1, ", call_method("Enemy", "hurt", last_boss));
    EXPECT_TOLD("call Boss.6, ", call_method("Boss", "roar", last_boss));
    EXPECT_TOLD("call Enemy.-2, ", call_method("Enemy", "get_health", last_boss));
    EXPECT_TOLD("call Enemy.7, ", call_method("Enemy", "count", NULL));
    // An object without the class is refused, even though a virtual of it would be at the same place.
    gdblood_variant_t result;
    GDExtensionCallError error;
    EXPECT_TOLD("", g_last_method_call_fn(method_of("Boss", "roar"), enemy, NULL, 0, &result, &error));
    assert(error.error == GDEXTENSION_CALL_ERROR_INVALID_METHOD);

    // A trap in a parent's method ends the edit of the parent's struct, and names the object.
    const int errors = g_error_reports;
    EXPECT_TOLD("call Enemy.5, recover Enemy, ", call_method("Enemy", "fail", last_boss));
    assert(g_error_reports == errors + 1 && strstr(g_last_error, "from before it: LastBoss#12288, in its part from `Enemy`"));
    EXPECT_TOLD("call Enemy.5, recover Enemy, ", call_method("Enemy", "fail", enemy));
    assert(strstr(g_last_error, "from before it: Enemy#") && !strstr(g_last_error, "in its part"));
}

// Godot allows a class of another extension to extend one of ours, and calls our methods with its instances.
static void test_foreign_child(void) {
    void *memory[2] = {&memory, NULL};
    // Some extensions use a number, which is no address at all.
    void *foreign[] = {memory, (void *)(uintptr_t)7, (void *)UINTPTR_MAX};
    const int errors = g_error_reports;
    gdblood_string_name_t name = {{0}};
    gdblood_sys_string_name_new_utf8(&name, (const uint8_t *)"rage", 4);
    for (int i = 0; i < 3; ++i) {
        gdblood_variant_t value;
        uint32_t count = 1;
        mock_variant_new_nil(&value);
        EXPECT_TOLD("", call_method("Enemy", "hurt", foreign[i]));
        EXPECT_TOLD("", g_last_class_info.notification_func(foreign[i], 13, 0));
        EXPECT_TOLD("", assert(!g_last_class_info.get_func(foreign[i], &name, &value)));
        EXPECT_TOLD("", assert(!g_enemy_info.get_property_list_func(foreign[i], &count) && count == 0));
        mock_variant_destroy(&value);
    }
    gdblood_sys_string_name_destroy(&name);
    assert(g_error_reports == errors + 1 && strstr(g_last_error, "a class of another extension extends a Blood class"));
}

// Godot asks the object's own class. The one above is asked if that has no answer.
static void test_inherited_questions(void *last_boss) {
    const char *const names[] = {"rage", "speed", "health", "other"};
    // What is asked, and which class answers: both, only Enemy, a declared property, nobody.
    const char *const gets[] = {"call Boss.8, ", "call Boss.8, call Enemy.8, ", "", "call Boss.8, call Enemy.8, "};
    const char *const sets[] = {"call Boss.9, ", "call Boss.9, call Enemy.9, ", "", "call Boss.9, call Enemy.9, "};
    const char *const can_reverts[] =
        {"call Boss.12, ", "call Boss.12, call Enemy.12, ", "call Boss.12, call Enemy.12, ", "call Boss.12, call Enemy.12, "};
    const char *const reverts[] =
        {"call Boss.13, ", "call Boss.13, call Enemy.13, ", "call Boss.13, call Enemy.13, ", "call Boss.13, call Enemy.13, "};
    const int64_t answers[] = {BOSS, ENEMY, 0, 0};
    const GDExtensionClassCreationInfo6 *info = &g_last_class_info;
    for (int i = 0; i < 4; ++i) {
        gdblood_string_name_t name = {{0}};
        gdblood_variant_t value;
        GDExtensionBool found = 0;
        gdblood_sys_string_name_new_utf8(&name, (const uint8_t *)names[i], strlen(names[i]));
        mock_variant_new_nil(&value);
        EXPECT_TOLD(gets[i], found = info->get_func(last_boss, &name, &value));
        assert(found == (answers[i] != 0) && (!found || gdblood_sys_variant_to_i64(&value) == answers[i]));
        EXPECT_TOLD(sets[i], found = info->set_func(last_boss, &name, &value));
        assert(found == (answers[i] != 0));
        EXPECT_TOLD(can_reverts[i], found = info->property_can_revert_func(last_boss, &name));
        assert(found == (answers[i] != 0));
        EXPECT_TOLD(reverts[i], found = info->property_get_revert_func(last_boss, &name, &value));
        assert(found == (answers[i] != 0) && (!found || gdblood_sys_variant_to_i64(&value) == answers[i]));
        mock_variant_destroy(&value);
        gdblood_sys_string_name_destroy(&name);
    }

    void *text = NULL;
    GDExtensionBool valid = 0;
    EXPECT_TOLD("call Boss.14, ", info->to_string_func(last_boss, &valid, &text));
    assert(valid && strcmp((const char *)text, "Boss") == 0);
    mock_destroy_string(&text);

    // Both can change a description, and the object's own class has the last word.
    gdblood_string_name_t name = {{0}}, class_name = {{0}};
    void *hint_string = NULL;
    gdblood_sys_string_name_new_utf8(&name, (const uint8_t *)"rage", 4);
    gdblood_sys_string_name_new_utf8(&class_name, (const uint8_t *)"", 0);
    mock_string_new_utf8(&hint_string, "", 0);
    GDExtensionPropertyInfo property = {
        .type = GDEXTENSION_VARIANT_TYPE_INT, .name = &name, .class_name = &class_name, .hint_string = &hint_string};
    EXPECT_TOLD("call Enemy.11, call Boss.11, ", assert(info->validate_property_func(last_boss, &property)));
    assert(property.hint == ENEMY * 10 + BOSS);
    mock_destroy_string(&hint_string);
    gdblood_sys_string_name_destroy(&class_name);
    gdblood_sys_string_name_destroy(&name);

    // Godot asks every class that has the callback, with the same instance. Only one has it, and lists each property once.
    assert(strcmp(g_listing, "Enemy ") == 0);
    uint32_t count = 0;
    const GDExtensionPropertyInfo *list = NULL;
    EXPECT_TOLD("call Boss.10, call Enemy.10, ", list = g_enemy_info.get_property_list_func(last_boss, &count));
    assert(count == 2);
    assert(gdblood_sys_string_name_equals_utf8(list[0].name, (const uint8_t *)"rage", 4));
    assert(gdblood_sys_string_name_equals_utf8(list[1].name, (const uint8_t *)"speed", 5));
    g_enemy_info.free_property_list_func(last_boss, list, count);
}

static void test_reload_of_family(GDExtensionInitialization *init) {
    const uint64_t resource = MOCK_RESOURCE;
    void *old_instance = make_of_class(LAST_BOSS);
    g_resource_references[0] = 1;
    assert(keep(g_family_cells[3][ENEMY], &resource, 1));
    g_reloading = 1;
    g_unregistered[0] = 0;
    EXPECT_TOLD("free LastBoss, free Boss, free Enemy, ", init->deinitialize(init->userdata, GDEXTENSION_INITIALIZATION_SCENE));
    g_reloading = 0;
    assert(strcmp(g_unregistered, "LastBoss Boss Enemy ") == 0 && g_resource_references[0] == 2);

    memset(init, 0, sizeof(*init));
    assert(gdblood_sys_library_init((void *)mock_get_proc_address, NULL, init) == 1);
    const int errors = g_error_reports;
    init->initialize(init->userdata, GDEXTENSION_INITIALIZATION_SCENE);
    assert(g_error_reports == errors + 1);  // Only for the class that load_family expects to be refused.
    void *instance;
    EXPECT_TOLD("make Enemy, make Boss, make LastBoss, ",
        instance = g_last_class_info.recreate_instance_func((void *)(intptr_t)LAST_BOSS, (void *)0x3000));
    // Every struct has its own fields back before the first call.
    EXPECT_TOLD("restore Enemy, restore Boss, restore LastBoss, call Boss.1, ", call_method("Enemy", "hurt", instance));
    EXPECT_TOLD("", call_method("Enemy", "hurt", old_instance));
    EXPECT_TOLD("free LastBoss, free Boss, free Enemy, ",
        g_last_class_info.free_instance_func((void *)(intptr_t)LAST_BOSS, instance));
    assert(g_resource_references[0] == 1 && g_live_variants == 0 && gdblood_sys_live_variant_boxes() == 0);
    g_resource_references[0] = 0;

    // A build in which one of the classes is missing says so, with all that it extended.
    make_of_class(LAST_BOSS);
    g_reloading = 1;
    init->deinitialize(init->userdata, GDEXTENSION_INITIALIZATION_SCENE);
    g_reloading = 0;
    assert(gdblood_sys_library_init((void *)mock_get_proc_address, NULL, init) == 1);
    g_family_is_smaller = 1;
    init->initialize(init->userdata, GDEXTENSION_INITIALIZATION_SCENE);
    assert(strstr(g_last_error, "no class `LastBoss` that extends `Boss` that extends `Enemy` that extends `Node2D`, but"));
}

static void test_inheritance(void) {
    GDExtensionInitialization init;
    memset(&init, 0, sizeof(init));
    g_is_family = 1;
    g_listing[0] = 0;
    assert(gdblood_sys_library_init((void *)mock_get_proc_address, NULL, &init) == 1);
    init.initialize(init.userdata, GDEXTENSION_INITIALIZATION_SCENE);

    // Parents first. When one cannot be made, those above it go again.
    const int destroyed = g_objects_destroyed;
    g_family_fails_at = LAST_BOSS;
    EXPECT_TOLD("make Enemy, make Boss, make LastBoss, free Boss, free Enemy, ", make_of_class(LAST_BOSS));
    assert(g_objects_destroyed == destroyed + 1 && gdblood_sys_live_instances() == 0);
    g_family_fails_at = 0;

    void *enemy = NULL, *boss = NULL, *last_boss = NULL;
    g_next_object = 0x1000;
    EXPECT_TOLD("make Enemy, ", enemy = make_of_class(ENEMY));
    g_next_object = 0x2000;
    EXPECT_TOLD("make Enemy, make Boss, ", boss = make_of_class(BOSS));
    g_next_object = 0x3000;
    EXPECT_TOLD("make Enemy, make Boss, make LastBoss, ", last_boss = make_of_class(LAST_BOSS));
    assert(strcmp(g_constructed_class, "Node2D") == 0 && gdblood_sys_live_instances() == 3);

    // Each class has its own struct, and an object is found as any class it belongs to.
    for (int64_t id = ENEMY; id < FAMILY_END; ++id) {
        assert(state_as(0x3000, id) == 100 + (uint64_t)id && gdblood_sys_object_cell() == g_family_cells[3][id]);
        assert(id == LAST_BOSS || g_family_cells[3][id] != g_family_cells[3][id + 1]);
    }
    assert(state_as(0x1000, ENEMY) == 103 && !state_as(0x1000, BOSS) && !state_as(0x2000, LAST_BOSS));

    test_inherited_virtuals(enemy, last_boss);
    test_foreign_child();

    // The parent hears of it first, and last when an object goes.
    EXPECT_TOLD("call Enemy.3, call Boss.3, ", g_last_class_info.notification_func(last_boss, 13, 0));
    EXPECT_TOLD("call Boss.3, call Enemy.3, ", g_last_class_info.notification_func(last_boss, 1, 1));
    test_inherited_methods(enemy, boss, last_boss);
    test_inherited_questions(last_boss);

    // The object keeps the resources of all its structs.
    const uint64_t a = MOCK_RESOURCE, b = MOCK_RESOURCE + 0x10;
    g_resource_references[0] = g_resource_references[1] = 1;
    assert(state_as(0x3000, ENEMY) && keep(gdblood_sys_object_cell(), &a, 1));
    assert(state_as(0x3000, BOSS) && keep(gdblood_sys_object_cell(), &b, 1));
    assert(g_resource_references[0] == 2 && g_resource_references[1] == 2);
    EXPECT_TOLD("free LastBoss, free Boss, free Enemy, ",
        g_last_class_info.free_instance_func((void *)(intptr_t)LAST_BOSS, last_boss));
    assert(g_resource_references[0] == 1 && g_resource_references[1] == 1 && gdblood_sys_live_instances() == 2);
    g_resource_references[0] = g_resource_references[1] = 0;

    g_last_class_info.free_instance_func((void *)(intptr_t)BOSS, boss);
    g_last_class_info.free_instance_func((void *)(intptr_t)ENEMY, enemy);

    // A method of any of its classes can free the object, and the others then hear nothing more.
    static const struct { int64_t frees_at; uint8_t reversed; const char *told; } frees[] = {
        {ENEMY, 0, "call Enemy.3, free LastBoss, free Boss, free Enemy, make Enemy, make Boss, make LastBoss, "},
        {BOSS, 1, "call Boss.3, free LastBoss, free Boss, free Enemy, make Enemy, make Boss, make LastBoss, "},
    };
    for (int i = 0; i < 2; ++i) {
        g_next_object = 0x3000;
        last_boss = make_of_class(LAST_BOSS);
        g_family_frees_at = frees[i].frees_at;
        EXPECT_TOLD(frees[i].told, g_last_class_info.notification_func(last_boss, 13, frees[i].reversed));
        g_family_frees_at = 0;
        g_last_class_info.free_instance_func((void *)(intptr_t)LAST_BOSS, g_last_instance);
    }
    g_next_object = 0x3000;
    assert(gdblood_sys_live_instances() == 0 && g_live_variants == 0);

    test_reload_of_family(&init);
    // As in a game, which gives back all that it kept for its classes.
    g_can_reload = 0;
    init.deinitialize(init.userdata, GDEXTENSION_INITIALIZATION_SCENE);
    g_can_reload = 1;
    g_is_family = 0;
    g_next_object = 0x1000;
}

static void test_blood_classes(void) {
    GDExtensionInitialization init;
    memset(&init, 0, sizeof(init));
    assert(gdblood_sys_library_init((void *)mock_get_proc_address, NULL, &init) == 1);
    init.initialize(init.userdata, GDEXTENSION_INITIALIZATION_SCENE);
    void *class_tag = g_last_class_info.class_userdata;
    void *method_tag = tag(MEMBER_ADD);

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
    assert(member == tag(MEMBER_READY));
    EXPECT_RUNS(MEMBER_READY, 1, g_last_class_info.call_virtual_with_data_func(g_last_instance, &ready, member, NULL, NULL));
    assert(g_seen_handle == 77);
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
    EXPECT_RUNS(MEMBER_ECHO, 1, g_last_method_call_fn(tag(MEMBER_ECHO), g_last_instance, (const GDExtensionConstVariantPtr *)any_args, 1, &echoed, &any_error));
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
        gdblood_sys_state_copied(adder, 5, now += 1000000u, 90000u);  // 9 ms in 0.1 s
    }
    for (int i = 0; i < 19; ++i) {
        gdblood_sys_state_copied(adder, 5, now += 2000000000u, 9000000u);  // each in a second of its own
    }
    gdblood_sys_state_copied((const uint8_t *)"Unknown", 7, now, 9000000000u);
    assert(g_warnings == warnings);
    now += 2000000000u;
    for (int i = 0; i < 300; ++i) {
        gdblood_sys_state_copied(adder, 5, now += 3000000u, 100000u);
    }
    assert(g_warnings == warnings + 1 && strstr(g_last_warning, "state of `Adder` 100 times within a second, which took 10 ms"));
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
    EXPECT_RUNS(MEMBER_MAKE, 1, g_last_method_call_fn(tag(MEMBER_MAKE), g_last_instance, NULL, 0, &made, &made_error));
    assert(gdblood_sys_variant_to_object(&made) == MOCK_RESOURCE && g_resource_references[0] == 1);
    mock_variant_destroy(&made);
    assert(g_resource_references[0] == 0);
    g_trap_next_call = 1;
    EXPECT_RUNS(MEMBER_MAKE, 1, g_last_method_call_fn(tag(MEMBER_MAKE), g_last_instance, NULL, 0, &made, &made_error));
    mock_variant_destroy(&made);
    assert(g_resource_references[0] == 0);
    g_trap_next_call = 0;

    // A trap leaves nothing staged, and the values of a call further out are still there.
    int variants_before = g_live_variants;
    gdblood_sys_value_push_i64(5);
    EXPECT_RUNS(MEMBER_STAGE_AND_TRAP, 1, g_last_method_ptrcall_fn(tag(MEMBER_STAGE_AND_TRAP), g_last_instance, NULL, NULL));
    assert(g_live_variants == variants_before + 1 && g_live_strings == 0);
    gdblood_variant_t outer;
    mock_variant_new_nil(&outer);
    gdblood_sys_value_pop_into(&outer, GDEXTENSION_VARIANT_TYPE_NIL);
    assert(gdblood_sys_variant_to_i64(&outer) == 5);
    mock_variant_destroy(&outer);
    // A freed object in a result that nobody takes does not spoil the next call.
    EXPECT_RUNS(MEMBER_RETURN_FREED, 1, g_last_method_ptrcall_fn(tag(MEMBER_RETURN_FREED), g_last_instance, NULL, NULL));
    gdblood_sys_ptrcall_begin((void *)(uintptr_t)0x2000, MOCK_NODE);
    assert(gdblood_sys_ptrcall_commit_void() == 1);

    test_calls_while_a_trap_is_cleaned_up();
    test_kept_resources(class_tag);
    test_calls_on_itself(class_tag);
    assert(g_free_events == 2 && gdblood_sys_live_instances() == 0);
    test_many_objects(class_tag);
    test_reload(&init);

    g_can_reload = 0;
    init.deinitialize(init.userdata, GDEXTENSION_INITIALIZATION_SCENE);
    g_can_reload = 1;
}

int main(void) {
    GDExtensionInitialization init;
    memset(&init, 0, sizeof(init));

    // 1. Missing required proc address must fail cleanly.
    assert(gdblood_sys_init((void *)incomplete_get_proc_address, NULL, &init, 2, NULL, NULL) == 0);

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
    test_inheritance();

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

    // 20. Reset thread caches releases interned StringNames, Variants, Strings, and values left
    // on the stack.
    gdblood_sys_value_push_i64(1);
    gdblood_sys_reset_thread_caches();
    assert(g_live_variants == 0 && g_live_lists == 0);
    assert(g_live_strings == 0);
    assert(g_live_string_names == 0);

    puts("ok: gdextension_dispatch mock tests passed");
    return 0;
}
