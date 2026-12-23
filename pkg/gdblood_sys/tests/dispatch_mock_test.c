// Copyright 2026 gdblood authors.
// Standalone C11 unit test harness for gdextension_dispatch.c using a mock
// Godot 4.8 GDExtensionInterfaceGetProcAddress table.

#include "gdextension_dispatch.h"
#include "gdextension_interface.h"

#include <assert.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static int g_live_strings = 0;
static int g_live_string_names = 0;
static int g_live_variants = 0;
static int g_get_method_bind_calls = 0;
static int g_register_class_calls = 0;
static GDExtensionClassCreateInstance3 g_last_create_fn = NULL;
static GDExtensionClassCreationInfo6 g_last_class_info;
static GDExtensionClassMethodCall g_last_method_call_fn = NULL;
static void *g_last_instance = NULL;
static int g_objects_destroyed = 0;
static int g_signals_sent = 0;
static char g_last_error[256];
static char g_last_error_function[256];
static GDExtensionClassMethodPtrCall g_last_method_ptrcall_fn = NULL;
static uint32_t g_last_default_arg_count = 0;
static int g_ptrcall_cb_invocations = 0;
static int g_error_reports = 0;

// Interned mock StringName table so pointer identity matches Godot 4.8 semantics.
#define MOCK_SN_CAP 128
static char g_sn_table[MOCK_SN_CAP][256];
static int g_sn_count = 0;

typedef struct {
    int32_t type;
    union {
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

static void mock_print_error(
    const char *p_desc, const char *p_func, const char *p_file, int32_t p_line, GDExtensionBool p_notify) {
    (void)p_file; (void)p_line; (void)p_notify;
    snprintf(g_last_error, sizeof(g_last_error), "%s", p_desc);
    snprintf(g_last_error_function, sizeof(g_last_error_function), "%s", p_func);
    g_error_reports++;
}

static void mock_print_warning(
    const char *p_desc, const char *p_func, const char *p_file, int32_t p_line, GDExtensionBool p_notify) {
    (void)p_desc; (void)p_func; (void)p_file; (void)p_line; (void)p_notify;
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

static void mock_string_name_new_utf8(
    GDExtensionUninitializedStringNamePtr r_dest, const char *p_contents, GDExtensionInt p_size) {
    size_t n = p_size < 255 ? (size_t)p_size : 255;
    char *entry = NULL;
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
}

static void mock_destroy_string_name(GDExtensionTypePtr p_self) {
    void *p = NULL;
    memcpy(&p, p_self, sizeof(p));
    if (p) {
        p = NULL;
        memcpy(p_self, &p, sizeof(p));
        g_live_string_names--;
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

static void mock_variant_new_nil(GDExtensionUninitializedVariantPtr r_dest) {
    (void)mock_var_alloc(r_dest, GDEXTENSION_VARIANT_TYPE_NIL);
}

static void mock_variant_new_copy(GDExtensionUninitializedVariantPtr r_dest, GDExtensionConstVariantPtr p_src) {
    const mock_variant_t *src = NULL;
    memcpy(&src, p_src, sizeof(src));
    mock_variant_t *dst = mock_var_alloc(r_dest, src ? src->type : GDEXTENSION_VARIANT_TYPE_NIL);
    if (src) {
        dst->data = src->data;
        if ((src->type == GDEXTENSION_VARIANT_TYPE_STRING || src->type == GDEXTENSION_VARIANT_TYPE_STRING_NAME) && src->data.str) {
            size_t len = strlen(src->data.str);
            dst->data.str = (char *)malloc(len + 1);
            memcpy(dst->data.str, src->data.str, len + 1);
        }
    }
}

static void mock_variant_destroy(GDExtensionVariantPtr p_self) {
    mock_variant_t *mv = NULL;
    memcpy(&mv, p_self, sizeof(mv));
    if (mv) {
        if ((mv->type == GDEXTENSION_VARIANT_TYPE_STRING || mv->type == GDEXTENSION_VARIANT_TYPE_STRING_NAME) && mv->data.str) {
            free(mv->data.str);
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
}
static void mock_to_object(GDExtensionTypePtr r_dest, GDExtensionVariantPtr p_src) {
    const mock_variant_t *mv = NULL; memcpy(&mv, p_src, sizeof(mv));
    void *obj = mv ? mv->data.obj : NULL;
    memcpy(r_dest, &obj, sizeof(void *));
}

static GDExtensionPtrDestructor mock_get_destructor(GDExtensionVariantType t) {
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
        default: return NULL;
    }
}

static GDExtensionObjectPtr mock_construct_object3(GDExtensionConstStringNamePtr cls) {
    (void)cls;
    return (GDExtensionObjectPtr)(uintptr_t)0x1000;
}
static GDExtensionMethodBindPtr mock_get_method_bind(
    GDExtensionConstStringNamePtr cls, GDExtensionConstStringNamePtr mth, GDExtensionInt hash) {
    (void)cls; (void)mth;
    g_get_method_bind_calls++;
    return (GDExtensionMethodBindPtr)(uintptr_t)(0x2000 + (uintptr_t)(hash & 0xff));
}
static void mock_register_class6(
    GDExtensionClassLibraryPtr lib, GDExtensionConstStringNamePtr cls,
    GDExtensionConstStringNamePtr parent, const GDExtensionClassCreationInfo6 *info) {
    (void)lib; (void)cls; (void)parent;
    g_register_class_calls++;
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
    (void)lib; (void)cls; (void)info; (void)setter; (void)getter;
}
static void mock_register_signal(
    GDExtensionClassLibraryPtr lib, GDExtensionConstStringNamePtr cls,
    GDExtensionConstStringNamePtr sig, const GDExtensionPropertyInfo *args, GDExtensionInt argc) {
    (void)lib; (void)cls; (void)sig; (void)args; (void)argc;
}
static void mock_unregister_class(GDExtensionClassLibraryPtr lib, GDExtensionConstStringNamePtr cls) {
    (void)lib; (void)cls;
}
static void mock_object_set_instance(
    GDExtensionObjectPtr obj, GDExtensionConstStringNamePtr cls, GDExtensionClassInstancePtr inst) {
    (void)obj; (void)cls;
    g_last_instance = inst;
}
static void mock_object_destroy(GDExtensionObjectPtr obj) {
    (void)obj;
    g_objects_destroyed++;
}
// ClassDB.class_exists, which the shim asks before it registers a class.
#define GDBLOOD_TEST_CLASS_EXISTS_HASH 2619796661LL
static GDExtensionBool g_name_taken = 0;
static void mock_object_ptrcall(
    GDExtensionMethodBindPtr mb, GDExtensionObjectPtr obj,
    const GDExtensionConstTypePtr *args, GDExtensionTypePtr ret) {
    (void)obj;
    uintptr_t tag = (uintptr_t)mb;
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
    } else if (tag == (0x2000 + (GDBLOOD_TEST_CLASS_EXISTS_HASH & 0xff)) && ret) {
        memcpy(ret, &g_name_taken, sizeof(g_name_taken));
    }
}
static void mock_object_call(
    GDExtensionMethodBindPtr mb, GDExtensionObjectPtr obj,
    const GDExtensionConstVariantPtr *args, GDExtensionInt arg_count,
    GDExtensionVariantPtr r_return, GDExtensionCallError *r_error) {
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
    if (strcmp(p_name, "object_set_instance") == 0) return MOCK_FN(mock_object_set_instance);
    if (strcmp(p_name, "object_destroy") == 0) return MOCK_FN(mock_object_destroy);
    if (strcmp(p_name, "object_method_bind_ptrcall") == 0) return MOCK_FN(mock_object_ptrcall);
    if (strcmp(p_name, "object_method_bind_call") == 0) return MOCK_FN(mock_object_call);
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
static int g_freed_while_held = 0;
static uint64_t g_seen_handle = 0;

int32_t blood_cdylib_last_trap(void) { return g_trapped; }
const char *blood_last_trap_msg(void) { return "trap: mock"; }

int64_t gdblood_dispatch(int32_t event, int64_t class_id, int64_t member, uint64_t instance) {
    g_trapped = 0;
    switch (event) {
        case GDBLOOD_EVENT_LOAD:
            assert(gdblood_sys_register_blood_class(1, (const uint8_t *)"Adder", 5, (const uint8_t *)"Node", 4) == 1);
            assert(gdblood_sys_register_blood_class(GDBLOOD_MAX_CLASSES, (const uint8_t *)"X", 1, (const uint8_t *)"Node", 4) == 0);
            int registered = g_register_class_calls;
            g_name_taken = 1;
            assert(gdblood_sys_register_blood_class(2, (const uint8_t *)"Timer", 5, (const uint8_t *)"Node", 4) == 0);
            g_name_taken = 0;
            assert(g_register_class_calls == registered);
            gdblood_sys_method_spec_begin((const uint8_t *)"Adder", 5, (const uint8_t *)"add", 3, 1, 1, 0, 2);
            assert(gdblood_sys_method_spec_commit() == 0);
            return 0;
        case GDBLOOD_EVENT_CREATE:
            assert(class_id == 1 && gdblood_sys_frame_object() != NULL);
            return g_create_fails ? 0 : 77;
        case GDBLOOD_EVENT_FREE:
            assert(instance == 77);
            g_free_events++;
            if (g_hold_during_call) {
                assert(gdblood_sys_state_conflict(instance) == GDBLOOD_STATE_HELD_HERE);
            }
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
            if (member == 2) {
                return 0;
            }
            assert(member == 1);
            if (!gdblood_sys_frame_begin_call(2, GDEXTENSION_VARIANT_TYPE_INT)) {
                return 0;
            }
            if (g_hold_during_call) {
                gdblood_sys_state_hold(instance);
                assert(gdblood_sys_state_conflict(instance) == GDBLOOD_STATE_HELD_HERE);
            }
            if (g_trap_next_call) {
                g_trapped = 1;
                return 0;
            }
            if (!gdblood_sys_frame_arg_is(0, GDEXTENSION_VARIANT_TYPE_INT) ||
                !gdblood_sys_frame_arg_is(1, GDEXTENSION_VARIANT_TYPE_INT)) {
                return 0;
            }
            gdblood_sys_emit_signal_begin((void *)(uintptr_t)0x1000, (const uint8_t *)"added", 5);
            gdblood_sys_emit_signal_push_i64(1);
            int sent_before = g_signals_sent;
            assert(gdblood_sys_emit_signal_commit() == GDEXTENSION_CALL_OK);
            assert(g_signals_sent == sent_before + 1);
            if (g_free_during_call) {
                g_last_class_info.free_instance_func((void *)(intptr_t)1, g_last_instance);
            }
            if (g_hold_during_call) {
                g_freed_while_held = gdblood_sys_state_release();
            }
            gdblood_sys_frame_return_i64(gdblood_sys_frame_arg_i64(0) + gdblood_sys_frame_arg_i64(1));
            return 0;
        default:
            return 0;
    }
}

static void test_blood_classes(void) {
    GDExtensionInitialization init;
    memset(&init, 0, sizeof(init));
    assert(gdblood_sys_library_init((void *)mock_get_proc_address, NULL, &init) == 1);
    init.initialize(init.userdata, GDEXTENSION_INITIALIZATION_SCENE);
    void *class_tag = g_last_class_info.class_userdata;
    void *method_tag = (void *)(intptr_t)1;

    // A struct that cannot be created takes its engine object with it.
    g_create_fails = 1;
    assert(g_last_class_info.create_instance_func(class_tag, 1) == NULL);
    assert(g_objects_destroyed == 1 && gdblood_sys_live_instances() == 0);
    g_create_fails = 0;
    assert(g_last_class_info.create_instance_func(class_tag, 1) != NULL);
    assert(gdblood_sys_live_instances() == 1);

    // Virtuals resolve once by name and hash, then call by member number.
    gdblood_string_name_t ready = {{0}};
    gdblood_sys_string_name_new_utf8(&ready, (const uint8_t *)"_ready", 6);
    assert(g_last_class_info.get_virtual_call_data_func(class_tag, &ready, 7) == NULL);
    void *member = g_last_class_info.get_virtual_call_data_func(class_tag, &ready, 42);
    assert(member == (void *)(intptr_t)2);
    g_last_class_info.call_virtual_with_data_func(g_last_instance, &ready, member, NULL, NULL);
    assert(g_seen_handle == 77);
    gdblood_sys_string_name_destroy(&ready);

    // Typed calls pass raw values; the signal goes out at once.
    int64_t a = 40, b = 2, sum = 0;
    const void *typed[2] = {&a, &b};
    int signals = g_signals_sent;
    g_last_method_ptrcall_fn(method_tag, g_last_instance, typed, &sum);
    assert(sum == 42 && g_signals_sent == signals + 1);

    // Variant calls convert numbers and name the argument that does not fit.
    gdblood_variant_t args[2], result;
    const void *variants[2] = {&args[0], &args[1]};
    GDExtensionCallError error;
    gdblood_sys_variant_from_f64(&args[0], 3.0);
    gdblood_sys_variant_from_i64(&args[1], 4);
    g_last_method_call_fn(method_tag, g_last_instance, (const GDExtensionConstVariantPtr *)variants, 2, &result, &error);
    assert(error.error == GDEXTENSION_CALL_OK && gdblood_sys_variant_to_i64(&result) == 7);
    mock_variant_destroy(&result);
    g_last_method_call_fn(method_tag, g_last_instance, (const GDExtensionConstVariantPtr *)variants, 1, &result, &error);
    assert(error.error == GDEXTENSION_CALL_ERROR_TOO_FEW_ARGUMENTS && error.expected == 2);
    mock_variant_destroy(&result);
    mock_variant_destroy(&args[1]);
    gdblood_sys_string_set_variant(&args[1], (const uint8_t *)"four", 4);
    g_last_method_call_fn(method_tag, g_last_instance, (const GDExtensionConstVariantPtr *)variants, 2, &result, &error);
    assert(error.error == GDEXTENSION_CALL_ERROR_INVALID_ARGUMENT && error.argument == 1);
    assert(error.expected == GDEXTENSION_VARIANT_TYPE_INT);
    // Typed GDScript trusts the declared type even when the call failed.
    assert(gdblood_sys_variant_get_type(&result) == GDEXTENSION_VARIANT_TYPE_INT);
    mock_variant_destroy(&result);
    mock_variant_destroy(&args[0]);
    mock_variant_destroy(&args[1]);

    // A method may free its own object, even while it has the state out: one free, and the
    // method learns that it must drop the state. The signal it emits meanwhile is reported.
    g_free_during_call = 1;
    g_hold_during_call = 1;
    int errors = g_error_reports;
    g_last_method_ptrcall_fn(method_tag, g_last_instance, typed, &sum);
    assert(sum == 42 && g_free_events == 1 && g_freed_while_held == 1);
    assert(g_error_reports == errors + 1 && strcmp(g_last_error_function, "Adder.add") == 0);
    assert(gdblood_sys_live_instances() == 0 && g_live_variants == 0);
    g_free_during_call = 0;

    // A trap that loses the state is reported once, returns zero, and stops later virtuals.
    assert(g_last_class_info.create_instance_func(class_tag, 0) != NULL);
    errors = g_error_reports;
    g_trap_next_call = 1;
    g_last_method_ptrcall_fn(method_tag, g_last_instance, typed, &sum);
    assert(sum == 0 && g_error_reports == errors + 1);
    assert(strcmp(g_last_error, "trap: mock") == 0);
    assert(gdblood_sys_state_conflict(77) == GDBLOOD_STATE_LOST);
    g_hold_during_call = 0;
    g_trap_next_call = 0;
    g_seen_handle = 0;
    g_last_class_info.call_virtual_with_data_func(g_last_instance, NULL, member, NULL, NULL);
    assert(g_seen_handle == 0);
    g_last_class_info.free_instance_func(class_tag, g_last_instance);
    assert(g_free_events == 2 && gdblood_sys_live_instances() == 0);

    init.deinitialize(init.userdata, GDEXTENSION_INITIALIZATION_SCENE);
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
    gdblood_sys_emit_signal_begin((void *)(uintptr_t)0x1000, (const uint8_t *)"sig", 3);
    gdblood_sys_emit_signal_push_f64(1.5);
    gdblood_sys_emit_signal_push_utf8((const uint8_t *)"abc", 3);
    assert(g_live_variants == 2);
    gdblood_sys_emit_signal_begin((void *)(uintptr_t)0x1000, (const uint8_t *)"sig2", 4);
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
    gdblood_sys_ptrcall_begin(mb_v2, (void *)(uintptr_t)0x1000);
    gdblood_sys_ptrcall_commit_vec2_last();
    assert(fabsf(gdblood_sys_last_f32(0) - 3.5f) < 1e-6f);
    assert(fabsf(gdblood_sys_last_f32(1) + 7.25f) < 1e-6f);

    void *mb_str = gdblood_sys_get_method_bind((const uint8_t *)"Node", 4, (const uint8_t *)"label", 5, 0x20);
    gdblood_sys_ptrcall_begin(mb_str, (void *)(uintptr_t)0x1000);
    int64_t slen = gdblood_sys_ptrcall_commit_string_last();
    assert(slen == 11);
    uint8_t sbuf[32] = {0};
    assert(gdblood_sys_last_utf8_copy(sbuf, sizeof(sbuf)) == 11);
    assert(memcmp(sbuf, "hello-godot", 11) == 0);

    void *mb_sum = gdblood_sys_get_method_bind((const uint8_t *)"Math", 4, (const uint8_t *)"sum", 3, 0x30);
    gdblood_sys_ptrcall_begin(mb_sum, (void *)(uintptr_t)0x1000);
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

    // 11. Classes written in Blood go through one dispatch export.
    test_blood_classes();

    // 12. Reset thread caches releases all interned StringNames / Variants / Strings.
    gdblood_sys_reset_thread_caches();
    assert(g_live_variants == 0);
    assert(g_live_strings == 0);
    assert(g_live_string_names == 0);

    puts("ok: gdextension_dispatch mock tests passed");
    return 0;
}
