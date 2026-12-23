// Copyright 2026 gdblood authors.
// Minimal C11 dispatch layer over Godot's gdextension_interface.h (4.7+).

#include "gdextension_dispatch.h"
#include "gdextension_interface.h"

#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#ifdef _WIN32
#include <windows.h>
#else
#include <sched.h>
#endif

// Method hash constants from third_party/godot/4.7-stable/extension_api.json.
#define GDBLOOD_HASH_UTILITY_PRINT 2648703342LL
#define GDBLOOD_HASH_OBJECT_EMIT_SIGNAL 4047867050LL
#define GDBLOOD_HASH_OBJECT_NOTIFICATION 4023243586LL
#define GDBLOOD_HASH_CLASSDB_CLASS_EXISTS 2619796661LL

#define GDBLOOD_MAX_STAGED_ARGS 16
#define GDBLOOD_MAX_NAME_BYTES 128
#define GDBLOOD_METHOD_BIND_CACHE_CAP 512
#define GDBLOOD_STRING_NAME_CACHE_CAP 64

typedef struct {
    float x;
    float y;
} gdblood_vec2_t;

typedef struct {
    float x;
    float y;
    float z;
} gdblood_vec3_t;

typedef struct {
    float r;
    float g;
    float b;
    float a;
} gdblood_color_t;

_Static_assert(sizeof(gdblood_string_t) == 8, "String size mismatch for float_64 ABI");
_Static_assert(sizeof(gdblood_string_name_t) == 8, "StringName size mismatch for float_64 ABI");
_Static_assert(sizeof(gdblood_variant_t) == 24, "Variant size mismatch for float_64 ABI");
_Static_assert(sizeof(gdblood_vec2_t) == 8, "Vector2 size mismatch for float_64 ABI");
_Static_assert(sizeof(gdblood_vec3_t) == 12, "Vector3 size mismatch for float_64 ABI");
_Static_assert(sizeof(gdblood_color_t) == 16, "Color size mismatch for float_64 ABI");

// Cross-check C header struct sizes/alignments against pkg/gdblood_sys/gdextension_abi.blood.
_Static_assert(sizeof(GDExtensionCallError) == 12, "GDExtensionCallError size mismatch");
_Static_assert(_Alignof(GDExtensionCallError) == 4, "GDExtensionCallError align mismatch");
_Static_assert(sizeof(GDExtensionInstanceBindingCallbacks) == 24, "GDExtensionInstanceBindingCallbacks size mismatch");
_Static_assert(_Alignof(GDExtensionInstanceBindingCallbacks) == 8, "GDExtensionInstanceBindingCallbacks align mismatch");
_Static_assert(sizeof(GDExtensionPropertyInfo) == 48, "GDExtensionPropertyInfo size mismatch");
_Static_assert(_Alignof(GDExtensionPropertyInfo) == 8, "GDExtensionPropertyInfo align mismatch");
_Static_assert(sizeof(GDExtensionClassCreationInfo6) == 160, "GDExtensionClassCreationInfo6 size mismatch");
_Static_assert(_Alignof(GDExtensionClassCreationInfo6) == 8, "GDExtensionClassCreationInfo6 align mismatch");
_Static_assert(sizeof(GDExtensionClassMethodInfo) == 88, "GDExtensionClassMethodInfo size mismatch");
_Static_assert(_Alignof(GDExtensionClassMethodInfo) == 8, "GDExtensionClassMethodInfo align mismatch");
_Static_assert(sizeof(GDExtensionMethodInfo) == 96, "GDExtensionMethodInfo size mismatch");
_Static_assert(_Alignof(GDExtensionMethodInfo) == 8, "GDExtensionMethodInfo align mismatch");
_Static_assert(sizeof(GDExtensionInitialization) == 32, "GDExtensionInitialization size mismatch");
_Static_assert(_Alignof(GDExtensionInitialization) == 8, "GDExtensionInitialization align mismatch");
_Static_assert(sizeof(GDExtensionGodotVersion2) == 56, "GDExtensionGodotVersion2 size mismatch");
_Static_assert(_Alignof(GDExtensionGodotVersion2) == 8, "GDExtensionGodotVersion2 align mismatch");

typedef struct {
    GDExtensionInterfaceGetProcAddress get_proc_address;
    GDExtensionClassLibraryPtr library;

    GDExtensionInterfaceGetGodotVersion2 get_godot_version2;
    GDExtensionInterfacePrintWarning print_warning;
    GDExtensionInterfacePrintError print_error;
    GDExtensionInterfaceMemAlloc2 mem_alloc2;
    GDExtensionInterfaceMemFree2 mem_free2;

    GDExtensionInterfaceStringNewWithUtf8CharsAndLen2 string_new_utf8;
    GDExtensionInterfaceStringToUtf8Chars string_to_utf8;
    GDExtensionInterfaceStringNameNewWithUtf8CharsAndLen string_name_new_utf8;

    GDExtensionInterfaceVariantGetPtrDestructor variant_get_ptr_destructor;
    GDExtensionInterfaceVariantNewNil variant_new_nil;
    GDExtensionInterfaceVariantNewCopy variant_new_copy;
    GDExtensionInterfaceVariantDestroy variant_destroy;
    GDExtensionInterfaceVariantGetType variant_get_type;
    GDExtensionInterfaceGetVariantFromTypeConstructor get_variant_from_type;
    GDExtensionInterfaceGetVariantToTypeConstructor get_variant_to_type;
    GDExtensionInterfaceVariantGetPtrUtilityFunction variant_get_ptr_utility_function;

    GDExtensionInterfaceClassdbConstructObject3 classdb_construct_object3;
    GDExtensionInterfaceClassdbGetMethodBind classdb_get_method_bind;
    GDExtensionInterfaceClassdbRegisterExtensionClass6 classdb_register_class6;
    GDExtensionInterfaceClassdbRegisterExtensionClassMethod classdb_register_method;
    GDExtensionInterfaceClassdbRegisterExtensionClassProperty classdb_register_property;
    GDExtensionInterfaceClassdbRegisterExtensionClassSignal classdb_register_signal;
    GDExtensionInterfaceClassdbUnregisterExtensionClass classdb_unregister_class;

    GDExtensionInterfaceObjectDestroy object_destroy;
    GDExtensionInterfaceObjectSetInstance object_set_instance;
    GDExtensionInterfaceObjectMethodBindPtrcall object_ptrcall;
    GDExtensionInterfaceObjectMethodBindCall object_call;
    GDExtensionInterfaceGlobalGetSingleton global_get_singleton;
    GDExtensionInterfaceObjectGetInstanceFromId object_get_instance_from_id;
    GDExtensionInterfaceVariantGetObjectInstanceId variant_get_object_instance_id;

    // Cached destructors and variant converters.
    GDExtensionPtrDestructor destroy_string;
    GDExtensionPtrDestructor destroy_string_name;
    GDExtensionVariantFromTypeConstructorFunc from_type[GDEXTENSION_VARIANT_TYPE_VARIANT_MAX];
    GDExtensionTypeFromVariantConstructorFunc to_type[GDEXTENSION_VARIANT_TYPE_VARIANT_MAX];

    // Cached common binds.
    GDExtensionPtrUtilityFunction utility_print;
    GDExtensionMethodBindPtr mb_object_emit_signal;

    // Blood lifecycle & dispatch callbacks.
    gdblood_init_level_fn on_init;
    gdblood_deinit_level_fn on_deinit;
    gdblood_create_instance_fn create_cb;
    gdblood_free_instance_fn free_cb;
    gdblood_set_property_fn set_cb;
    gdblood_get_property_fn get_cb;
    gdblood_property_can_revert_fn can_revert_cb;
    gdblood_property_get_revert_fn get_revert_cb;
    gdblood_get_virtual_fn get_virtual_cb;
    gdblood_notification_fn notification_cb;
    gdblood_to_string_fn to_string_cb;
    gdblood_reference_fn reference_cb;
    gdblood_unreference_fn unreference_cb;
    gdblood_method_call_fn method_call_cb;
    gdblood_method_ptrcall_fn method_ptrcall_cb;
    GDExtensionClassGetVirtualCallData2 virtual_data_cb;
    GDExtensionClassCallVirtualWithData virtual_call_cb;

    GDExtensionGodotVersion2 version;
    uint64_t epoch;
} gdblood_runtime_t;

static gdblood_runtime_t g_rt;

// Thread-local caches to eliminate lock contention and repeated StringName allocations.
typedef struct {
    uint8_t occupied;
    char class_name[GDBLOOD_MAX_NAME_BYTES];
    size_t class_len;
    char method_name[GDBLOOD_MAX_NAME_BYTES];
    size_t method_len;
    int64_t hash;
    void *method_bind;
} gdblood_mb_cache_entry_t;

typedef struct {
    uint64_t epoch;
    uint64_t count;
    uint64_t hits;
    gdblood_mb_cache_entry_t entries[GDBLOOD_METHOD_BIND_CACHE_CAP];
} gdblood_mb_cache_t;

typedef struct {
    uint8_t occupied;
    char text[GDBLOOD_MAX_NAME_BYTES];
    size_t len;
    gdblood_string_name_t sn;
} gdblood_sn_cache_entry_t;

typedef struct {
    uint64_t epoch;
    uint64_t count;
    gdblood_sn_cache_entry_t entries[GDBLOOD_STRING_NAME_CACHE_CAP];
} gdblood_sn_cache_t;

static _Thread_local gdblood_mb_cache_t g_mb_cache;
static _Thread_local gdblood_sn_cache_t g_sn_cache;

// Staging state for non-pointer-array registration, emission, and ptrcall from Blood.
typedef struct {
    char name[GDBLOOD_MAX_NAME_BYTES];
    size_t name_len;
    char class_name[GDBLOOD_MAX_NAME_BYTES];
    size_t class_len;
    char hint_string[GDBLOOD_MAX_NAME_BYTES];
    size_t hint_len;
    int32_t variant_type;
    uint32_t hint;
    uint32_t usage;
} gdblood_staged_arg_t;

typedef struct {
    char class_name[GDBLOOD_MAX_NAME_BYTES];
    size_t class_len;
    char member_name[GDBLOOD_MAX_NAME_BYTES];
    size_t member_len;
    char return_class_name[GDBLOOD_MAX_NAME_BYTES];
    size_t return_class_len;
    int64_t tag;
    uint32_t flags;
    uint8_t has_return;
    int32_t return_variant_type;
    uint32_t arg_count;
    uint32_t default_arg_count;
    uint8_t overflowed;
    gdblood_staged_arg_t args[GDBLOOD_MAX_STAGED_ARGS];
    gdblood_variant_t default_args[GDBLOOD_MAX_STAGED_ARGS];
} gdblood_spec_stage_t;

typedef struct {
    void *object_ptr;
    char signal_name[GDBLOOD_MAX_NAME_BYTES];
    size_t signal_len;
    int64_t arg_count;
    uint8_t overflowed;
    gdblood_variant_t args[GDBLOOD_MAX_STAGED_ARGS];
} gdblood_emit_stage_t;

typedef enum {
    GDBLOOD_PTARG_BOOL = 1,
    GDBLOOD_PTARG_I64 = 2,
    GDBLOOD_PTARG_F64 = 3,
    GDBLOOD_PTARG_VEC2 = 4,
    GDBLOOD_PTARG_VEC3 = 5,
    GDBLOOD_PTARG_COLOR = 6,
    GDBLOOD_PTARG_OBJ = 7,
    GDBLOOD_PTARG_STRING = 8,
    GDBLOOD_PTARG_STRING_NAME = 9,
} gdblood_ptarg_kind_t;

typedef struct {
    gdblood_ptarg_kind_t kind;
    union {
        GDExtensionBool b;
        int64_t i64;
        double f64;
        gdblood_vec2_t v2;
        gdblood_vec3_t v3;
        gdblood_color_t col;
        void *obj;
        gdblood_string_t str;
        gdblood_string_name_t sn;
    } data;
} gdblood_ptarg_t;

typedef struct {
    void *method_bind;
    void *object_ptr;
    int64_t arg_count;
    uint8_t overflowed;
    gdblood_ptarg_t args[GDBLOOD_MAX_STAGED_ARGS];
} gdblood_ptrcall_stage_t;

static _Thread_local gdblood_spec_stage_t g_method_stage;
static _Thread_local gdblood_spec_stage_t g_signal_stage;
static _Thread_local gdblood_emit_stage_t g_emit_stage;
static _Thread_local gdblood_ptrcall_stage_t g_ptrcall_stage;
static _Thread_local float g_last_f32[4];
static _Thread_local uint8_t *g_last_utf8_heap;
static _Thread_local uint8_t g_last_utf8_stack[512];
static _Thread_local size_t g_last_utf8_len;

// Details of the last failed Blood method call, reported through GDExtensionCallError.
static _Thread_local int32_t g_call_error_argument;
static _Thread_local int32_t g_call_error_expected;

// Object states this thread has checked out, innermost last, and how many of them belong to
// callbacks further out than the one being served.
static _Thread_local size_t g_held_count;
static _Thread_local size_t g_held_base;
static void gdblood_report_engine_call_in_closure(void);

// Any engine call can call back into the object that made it, so none may run while that object's
// state is out. Saying so every time finds the mistake before some scene connects the signal.
static inline void gdblood_check_state_released(void) {
    if (g_held_count > g_held_base) {
        gdblood_report_engine_call_in_closure();
    }
}

static inline void gdblood_engine_ptrcall(
    void *method_bind, void *object, const GDExtensionConstTypePtr *args, void *ret) {
    gdblood_check_state_released();
    g_rt.object_ptrcall(method_bind, object, args, ret);
}

static void gdblood_load_symbol(void **slot, const char *name) {
    *slot = (void *)g_rt.get_proc_address(name);
}

static uint64_t gdblood_hash_bytes(const uint8_t *bytes, size_t len, uint64_t seed) {
    uint64_t h = seed ^ 1469598103934665603ULL;
    for (size_t i = 0; i < len; ++i) {
        h ^= (uint64_t)bytes[i];
        h *= 1099511628211ULL;
    }
    return h;
}

static char *gdblood_dup_cstr(const uint8_t *bytes, size_t len) {
    char *buf = (char *)malloc(len + 1);
    if (!buf) {
        return NULL;
    }
    if (len > 0 && bytes != NULL) {
        memcpy(buf, bytes, len);
    }
    buf[len] = '\0';
    return buf;
}

static void gdblood_report_internal_error(const char *msg, const char *func) {
    if (g_rt.print_error) {
        g_rt.print_error(msg, func, "gdextension_dispatch.c", 0, 0);
    }
}

static void gdblood_destroy_variant_safe(gdblood_variant_t *v) {
    if (g_rt.variant_destroy && v) {
        g_rt.variant_destroy(v);
    }
    if (v) {
        memset(v, 0, sizeof(*v));
    }
}

static void gdblood_destroy_string_safe(gdblood_string_t *s) {
    if (g_rt.destroy_string && s) {
        g_rt.destroy_string(s);
    }
    if (s) {
        memset(s, 0, sizeof(*s));
    }
}

static void gdblood_destroy_string_name_safe(gdblood_string_name_t *sn) {
    if (g_rt.destroy_string_name && sn) {
        g_rt.destroy_string_name(sn);
    }
    if (sn) {
        memset(sn, 0, sizeof(*sn));
    }
}

static void gdblood_clear_spec_stage(gdblood_spec_stage_t *stage) {
    for (uint32_t i = 0; i < stage->default_arg_count; ++i) {
        gdblood_destroy_variant_safe(&stage->default_args[i]);
    }
    memset(stage, 0, sizeof(*stage));
}

static void gdblood_clear_emit_args(gdblood_emit_stage_t *stage) {
    for (int64_t i = 0; i < stage->arg_count; ++i) {
        gdblood_destroy_variant_safe(&stage->args[i]);
    }
    memset(stage, 0, sizeof(*stage));
}

static void gdblood_clear_emit_stage(void) {
    gdblood_clear_emit_args(&g_emit_stage);
}

static void gdblood_clear_ptrcall_args(gdblood_ptrcall_stage_t *stage) {
    for (int64_t i = 0; i < stage->arg_count; ++i) {
        if (stage->args[i].kind == GDBLOOD_PTARG_STRING) {
            gdblood_destroy_string_safe(&stage->args[i].data.str);
        } else if (stage->args[i].kind == GDBLOOD_PTARG_STRING_NAME) {
            gdblood_destroy_string_name_safe(&stage->args[i].data.sn);
        }
    }
    memset(stage, 0, sizeof(*stage));
}

static void gdblood_clear_ptrcall_stage(void) {
    gdblood_clear_ptrcall_args(&g_ptrcall_stage);
}

static void gdblood_sync_thread_caches(void) {
    if (g_mb_cache.epoch != g_rt.epoch) {
        memset(&g_mb_cache, 0, sizeof(g_mb_cache));
        g_mb_cache.epoch = g_rt.epoch;
    }
    if (g_sn_cache.epoch != g_rt.epoch) {
        for (size_t i = 0; i < GDBLOOD_STRING_NAME_CACHE_CAP; ++i) {
            if (g_sn_cache.entries[i].occupied) {
                gdblood_destroy_string_name_safe(&g_sn_cache.entries[i].sn);
            }
        }
        memset(&g_sn_cache, 0, sizeof(g_sn_cache));
        g_sn_cache.epoch = g_rt.epoch;
    }
}

void gdblood_sys_reset_thread_caches(void) {
    gdblood_clear_spec_stage(&g_method_stage);
    gdblood_clear_spec_stage(&g_signal_stage);
    gdblood_clear_emit_stage();
    gdblood_clear_ptrcall_stage();
    free(g_last_utf8_heap);
    g_last_utf8_heap = NULL;
    g_last_utf8_len = 0;
    memset(g_last_f32, 0, sizeof(g_last_f32));
    memset(&g_mb_cache, 0, sizeof(g_mb_cache));
    for (size_t i = 0; i < GDBLOOD_STRING_NAME_CACHE_CAP; ++i) {
        if (g_sn_cache.entries[i].occupied) {
            gdblood_destroy_string_name_safe(&g_sn_cache.entries[i].sn);
        }
    }
    memset(&g_sn_cache, 0, sizeof(g_sn_cache));
    g_mb_cache.epoch = g_rt.epoch;
    g_sn_cache.epoch = g_rt.epoch;
}

static size_t gdblood_copy_bounded(
    char *dst, size_t dst_cap, const uint8_t *src, size_t len, uint8_t *overflowed) {
    if (len >= dst_cap) {
        if (overflowed) {
            *overflowed = 1;
        }
        size_t n = dst_cap - 1;
        if (n > 0 && src != NULL) {
            memcpy(dst, src, n);
        }
        dst[n] = '\0';
        return n;
    }
    if (len > 0 && src != NULL) {
        memcpy(dst, src, len);
    }
    dst[len] = '\0';
    return len;
}

static void gdblood_trampoline_init(void *userdata, GDExtensionInitializationLevel level) {
    (void)userdata;
    if (g_rt.on_init) {
        g_rt.on_init((int32_t)level);
    }
}

static void gdblood_trampoline_deinit(void *userdata, GDExtensionInitializationLevel level) {
    (void)userdata;
    if (g_rt.on_deinit) {
        g_rt.on_deinit((int32_t)level);
    }
    if (level == GDEXTENSION_INITIALIZATION_CORE) {
        gdblood_sys_reset_thread_caches();
    }
}

static GDExtensionObjectPtr gdblood_trampoline_create(
    void *class_userdata, GDExtensionBool notify_postinitialize) {
    if (!g_rt.create_cb) {
        return NULL;
    }
    int64_t class_tag = (int64_t)(intptr_t)class_userdata;
    return (GDExtensionObjectPtr)g_rt.create_cb(class_tag, (uint8_t)notify_postinitialize);
}

static void gdblood_trampoline_free(
    void *class_userdata, GDExtensionClassInstancePtr instance) {
    if (!g_rt.free_cb) {
        return;
    }
    int64_t class_tag = (int64_t)(intptr_t)class_userdata;
    g_rt.free_cb(class_tag, (void *)instance);
}

static GDExtensionBool gdblood_trampoline_set(
    GDExtensionClassInstancePtr instance,
    GDExtensionConstStringNamePtr name,
    GDExtensionConstVariantPtr value) {
    if (!g_rt.set_cb) {
        return 0;
    }
    return (GDExtensionBool)g_rt.set_cb((void *)instance, (const void *)name, (const void *)value);
}

static GDExtensionBool gdblood_trampoline_get(
    GDExtensionClassInstancePtr instance,
    GDExtensionConstStringNamePtr name,
    GDExtensionVariantPtr ret) {
    if (!g_rt.get_cb) {
        return 0;
    }
    return (GDExtensionBool)g_rt.get_cb((void *)instance, (const void *)name, (void *)ret);
}

static GDExtensionBool gdblood_trampoline_property_can_revert(
    GDExtensionClassInstancePtr instance, GDExtensionConstStringNamePtr name) {
    if (!g_rt.can_revert_cb) {
        return 0;
    }
    return (GDExtensionBool)g_rt.can_revert_cb((void *)instance, (const void *)name);
}

static GDExtensionBool gdblood_trampoline_property_get_revert(
    GDExtensionClassInstancePtr instance,
    GDExtensionConstStringNamePtr name,
    GDExtensionVariantPtr ret) {
    if (!g_rt.get_revert_cb) {
        return 0;
    }
    return (GDExtensionBool)g_rt.get_revert_cb((void *)instance, (const void *)name, (void *)ret);
}

static void gdblood_trampoline_notification(
    GDExtensionClassInstancePtr instance, int32_t what, GDExtensionBool reversed) {
    if (!g_rt.notification_cb) {
        return;
    }
    g_rt.notification_cb((void *)instance, what, (uint8_t)reversed);
}

static void gdblood_trampoline_to_string(
    GDExtensionClassInstancePtr instance,
    GDExtensionBool *r_is_valid,
    GDExtensionStringPtr p_out) {
    if (!g_rt.to_string_cb) {
        if (r_is_valid) {
            *r_is_valid = 0;
        }
        return;
    }
    uint8_t valid = 0;
    g_rt.to_string_cb((void *)instance, &valid, (void *)p_out);
    if (r_is_valid) {
        *r_is_valid = valid ? 1 : 0;
    }
}

static void gdblood_trampoline_reference(GDExtensionClassInstancePtr instance) {
    if (g_rt.reference_cb) {
        g_rt.reference_cb((void *)instance);
    }
}

static void gdblood_trampoline_unreference(GDExtensionClassInstancePtr instance) {
    if (g_rt.unreference_cb) {
        g_rt.unreference_cb((void *)instance);
    }
}

static GDExtensionClassCallVirtual gdblood_trampoline_get_virtual(
    void *class_userdata, GDExtensionConstStringNamePtr name, uint32_t hash) {
    if (!g_rt.get_virtual_cb) {
        return NULL;
    }
    int64_t class_tag = (int64_t)(intptr_t)class_userdata;
    return (GDExtensionClassCallVirtual)g_rt.get_virtual_cb(class_tag, (const void *)name, hash);
}

static void gdblood_trampoline_method_call(
    void *method_userdata,
    GDExtensionClassInstancePtr instance,
    const GDExtensionConstVariantPtr *args,
    GDExtensionInt arg_count,
    GDExtensionVariantPtr r_return,
    GDExtensionCallError *r_error) {
    if (!g_rt.method_call_cb) {
        if (r_error) {
            r_error->error = GDEXTENSION_CALL_ERROR_INVALID_METHOD;
            r_error->argument = 0;
            r_error->expected = 0;
        }
        return;
    }
    int64_t method_tag = (int64_t)(intptr_t)method_userdata;
    int32_t err = g_rt.method_call_cb(
        method_tag, (void *)instance, (const void *const *)args, (int64_t)arg_count, (void *)r_return);
    if (r_error) {
        r_error->error = (GDExtensionCallErrorType)err;
        r_error->argument = err ? g_call_error_argument : 0;
        r_error->expected = err ? g_call_error_expected : 0;
    }
}

static void gdblood_trampoline_method_ptrcall(
    void *method_userdata,
    GDExtensionClassInstancePtr instance,
    const GDExtensionConstTypePtr *args,
    GDExtensionTypePtr r_return) {
    if (!g_rt.method_ptrcall_cb) {
        return;
    }
    int64_t method_tag = (int64_t)(intptr_t)method_userdata;
    g_rt.method_ptrcall_cb(
        method_tag, (void *)instance, (const void *const *)args, (void *)r_return);
}

uint8_t gdblood_sys_init(
    void *get_proc_address,
    void *library,
    void *r_initialization,
    int32_t min_level,
    gdblood_init_level_fn on_init,
    gdblood_deinit_level_fn on_deinit) {
    if (!get_proc_address || !r_initialization) {
        return 0;
    }

    uint64_t next_epoch = g_rt.epoch + 1;
    memset(&g_rt, 0, sizeof(g_rt));
    g_rt.epoch = next_epoch;
    g_rt.get_proc_address = (GDExtensionInterfaceGetProcAddress)get_proc_address;
    g_rt.library = (GDExtensionClassLibraryPtr)library;
    g_rt.on_init = on_init;
    g_rt.on_deinit = on_deinit;

    gdblood_load_symbol((void **)&g_rt.get_godot_version2, "get_godot_version2");
    gdblood_load_symbol((void **)&g_rt.print_warning, "print_warning");
    gdblood_load_symbol((void **)&g_rt.print_error, "print_error");
    gdblood_load_symbol((void **)&g_rt.mem_alloc2, "mem_alloc2");
    gdblood_load_symbol((void **)&g_rt.mem_free2, "mem_free2");

    gdblood_load_symbol((void **)&g_rt.string_new_utf8, "string_new_with_utf8_chars_and_len2");
    gdblood_load_symbol((void **)&g_rt.string_to_utf8, "string_to_utf8_chars");
    gdblood_load_symbol((void **)&g_rt.string_name_new_utf8, "string_name_new_with_utf8_chars_and_len");

    gdblood_load_symbol((void **)&g_rt.variant_get_ptr_destructor, "variant_get_ptr_destructor");
    gdblood_load_symbol((void **)&g_rt.variant_new_nil, "variant_new_nil");
    gdblood_load_symbol((void **)&g_rt.variant_new_copy, "variant_new_copy");
    gdblood_load_symbol((void **)&g_rt.variant_destroy, "variant_destroy");
    gdblood_load_symbol((void **)&g_rt.variant_get_type, "variant_get_type");
    gdblood_load_symbol((void **)&g_rt.get_variant_from_type, "get_variant_from_type_constructor");
    gdblood_load_symbol((void **)&g_rt.get_variant_to_type, "get_variant_to_type_constructor");
    gdblood_load_symbol((void **)&g_rt.variant_get_ptr_utility_function, "variant_get_ptr_utility_function");

    gdblood_load_symbol((void **)&g_rt.classdb_construct_object3, "classdb_construct_object3");
    gdblood_load_symbol((void **)&g_rt.classdb_get_method_bind, "classdb_get_method_bind");
    gdblood_load_symbol((void **)&g_rt.classdb_register_class6, "classdb_register_extension_class6");
    gdblood_load_symbol((void **)&g_rt.classdb_register_method, "classdb_register_extension_class_method");
    gdblood_load_symbol((void **)&g_rt.classdb_register_property, "classdb_register_extension_class_property");
    gdblood_load_symbol((void **)&g_rt.classdb_register_signal, "classdb_register_extension_class_signal");
    gdblood_load_symbol((void **)&g_rt.classdb_unregister_class, "classdb_unregister_extension_class");

    gdblood_load_symbol((void **)&g_rt.object_destroy, "object_destroy");
    gdblood_load_symbol((void **)&g_rt.object_set_instance, "object_set_instance");
    gdblood_load_symbol((void **)&g_rt.object_ptrcall, "object_method_bind_ptrcall");
    gdblood_load_symbol((void **)&g_rt.object_call, "object_method_bind_call");
    gdblood_load_symbol((void **)&g_rt.global_get_singleton, "global_get_singleton");
    gdblood_load_symbol((void **)&g_rt.object_get_instance_from_id, "object_get_instance_from_id");
    gdblood_load_symbol((void **)&g_rt.variant_get_object_instance_id, "variant_get_object_instance_id");

    if (!g_rt.get_godot_version2 || !g_rt.mem_alloc2 || !g_rt.mem_free2 ||
        !g_rt.string_new_utf8 || !g_rt.string_to_utf8 || !g_rt.string_name_new_utf8 ||
        !g_rt.variant_get_ptr_destructor || !g_rt.variant_new_nil || !g_rt.variant_new_copy ||
        !g_rt.variant_destroy || !g_rt.variant_get_type ||
        !g_rt.get_variant_from_type || !g_rt.get_variant_to_type ||
        !g_rt.classdb_construct_object3 || !g_rt.classdb_get_method_bind ||
        !g_rt.classdb_register_class6 || !g_rt.classdb_register_method ||
        !g_rt.classdb_register_property || !g_rt.classdb_register_signal ||
        !g_rt.classdb_unregister_class ||
        !g_rt.object_set_instance || !g_rt.object_ptrcall ||
        !g_rt.object_call || !g_rt.global_get_singleton) {
        return 0;
    }

    g_rt.get_godot_version2(&g_rt.version);
    g_rt.destroy_string = g_rt.variant_get_ptr_destructor(GDEXTENSION_VARIANT_TYPE_STRING);
    g_rt.destroy_string_name = g_rt.variant_get_ptr_destructor(GDEXTENSION_VARIANT_TYPE_STRING_NAME);
    if (!g_rt.destroy_string || !g_rt.destroy_string_name) {
        return 0;
    }

    for (int i = 1; i < GDEXTENSION_VARIANT_TYPE_VARIANT_MAX; ++i) {
        g_rt.from_type[i] = g_rt.get_variant_from_type((GDExtensionVariantType)i);
        g_rt.to_type[i] = g_rt.get_variant_to_type((GDExtensionVariantType)i);
    }

    if (g_rt.variant_get_ptr_utility_function) {
        gdblood_string_name_t print_sn = {{0}};
        g_rt.string_name_new_utf8(&print_sn, "print", 5);
        g_rt.utility_print = g_rt.variant_get_ptr_utility_function(&print_sn, GDBLOOD_HASH_UTILITY_PRINT);
        gdblood_destroy_string_name_safe(&print_sn);
    }

    {
        gdblood_string_name_t obj_sn = {{0}};
        gdblood_string_name_t emit_sn = {{0}};
        g_rt.string_name_new_utf8(&obj_sn, "Object", 6);
        g_rt.string_name_new_utf8(&emit_sn, "emit_signal", 11);
        g_rt.mb_object_emit_signal = g_rt.classdb_get_method_bind(
            &obj_sn, &emit_sn, GDBLOOD_HASH_OBJECT_EMIT_SIGNAL);
        gdblood_destroy_string_name_safe(&obj_sn);
        gdblood_destroy_string_name_safe(&emit_sn);
    }

    gdblood_sync_thread_caches();

    GDExtensionInitialization *init = (GDExtensionInitialization *)r_initialization;
    init->minimum_initialization_level = (GDExtensionInitializationLevel)min_level;
    init->userdata = NULL;
    init->initialize = gdblood_trampoline_init;
    init->deinitialize = gdblood_trampoline_deinit;
    return 1;
}

uint8_t gdblood_sys_is_single_precision(void) {
#ifdef REAL_T_IS_DOUBLE
    return 0;
#else
    return 1;
#endif
}

uint32_t gdblood_sys_godot_version_major(void) { return g_rt.version.major; }
uint32_t gdblood_sys_godot_version_minor(void) { return g_rt.version.minor; }
uint32_t gdblood_sys_godot_version_patch(void) { return g_rt.version.patch; }

uint64_t gdblood_sys_method_bind_cache_size(void) {
    gdblood_sync_thread_caches();
    return g_mb_cache.count;
}

uint64_t gdblood_sys_method_bind_cache_hits(void) {
    gdblood_sync_thread_caches();
    return g_mb_cache.hits;
}

void gdblood_sys_print(const uint8_t *utf8, size_t len) {
    if (!g_rt.utility_print || !g_rt.string_new_utf8 ||
        !g_rt.from_type[GDEXTENSION_VARIANT_TYPE_STRING]) {
        return;
    }
    gdblood_string_t msg = {{0}};
    gdblood_variant_t arg = {{0}};
    g_rt.string_new_utf8(&msg, (const char *)(utf8 ? utf8 : (const uint8_t *)""), (GDExtensionInt)len);
    g_rt.from_type[GDEXTENSION_VARIANT_TYPE_STRING](&arg, &msg);
    GDExtensionConstTypePtr args[1] = {&arg};
    g_rt.utility_print(NULL, args, 1);
    gdblood_destroy_variant_safe(&arg);
    gdblood_destroy_string_safe(&msg);
}

void gdblood_sys_print_warning(
    const uint8_t *desc, size_t desc_len,
    const uint8_t *func, size_t func_len,
    const uint8_t *file, size_t file_len,
    int32_t line) {
    if (!g_rt.print_warning) {
        return;
    }
    char *c_desc = gdblood_dup_cstr(desc, desc_len);
    char *c_func = gdblood_dup_cstr(func, func_len);
    char *c_file = gdblood_dup_cstr(file, file_len);
    if (c_desc && c_func && c_file) {
        g_rt.print_warning(c_desc, c_func, c_file, line, 0);
    }
    free(c_desc);
    free(c_func);
    free(c_file);
}

void gdblood_sys_print_error(
    const uint8_t *desc, size_t desc_len,
    const uint8_t *func, size_t func_len,
    const uint8_t *file, size_t file_len,
    int32_t line) {
    if (!g_rt.print_error) {
        return;
    }
    char *c_desc = gdblood_dup_cstr(desc, desc_len);
    char *c_func = gdblood_dup_cstr(func, func_len);
    char *c_file = gdblood_dup_cstr(file, file_len);
    if (c_desc && c_func && c_file) {
        g_rt.print_error(c_desc, c_func, c_file, line, 0);
    }
    free(c_desc);
    free(c_func);
    free(c_file);
}

void *gdblood_sys_mem_alloc(size_t bytes) {
    return g_rt.mem_alloc2 ? g_rt.mem_alloc2(bytes, 0) : NULL;
}

void gdblood_sys_mem_free(void *ptr) {
    if (g_rt.mem_free2 && ptr) {
        g_rt.mem_free2(ptr, 0);
    }
}

void gdblood_sys_string_new_utf8(void *out_string, const uint8_t *utf8, size_t len) {
    if (!out_string || !g_rt.string_new_utf8) {
        return;
    }
    g_rt.string_new_utf8(out_string, (const char *)(utf8 ? utf8 : (const uint8_t *)""), (GDExtensionInt)len);
}

void gdblood_sys_string_destroy(void *string_ptr) {
    if (string_ptr && g_rt.destroy_string) {
        g_rt.destroy_string(string_ptr);
    }
}

int64_t gdblood_sys_string_to_utf8_len(const void *string_ptr) {
    if (!string_ptr || !g_rt.string_to_utf8) {
        return 0;
    }
    return (int64_t)g_rt.string_to_utf8(string_ptr, NULL, 0);
}

int64_t gdblood_sys_string_to_utf8_copy(const void *string_ptr, uint8_t *out_buf, size_t max_len) {
    if (!string_ptr || !out_buf || !g_rt.string_to_utf8) {
        return 0;
    }
    return (int64_t)g_rt.string_to_utf8(string_ptr, (char *)out_buf, (GDExtensionInt)max_len);
}

void gdblood_sys_string_name_new_utf8(void *out_sn, const uint8_t *utf8, size_t len) {
    if (!out_sn || !g_rt.string_name_new_utf8) {
        return;
    }
    g_rt.string_name_new_utf8(out_sn, (const char *)(utf8 ? utf8 : (const uint8_t *)""), (GDExtensionInt)len);
}

void gdblood_sys_string_name_destroy(void *sn_ptr) {
    if (sn_ptr && g_rt.destroy_string_name) {
        g_rt.destroy_string_name(sn_ptr);
    }
}

int64_t gdblood_sys_string_name_to_utf8_len(const void *sn_ptr) {
    if (!sn_ptr || !g_rt.string_to_utf8 ||
        !g_rt.from_type[GDEXTENSION_VARIANT_TYPE_STRING_NAME] ||
        !g_rt.to_type[GDEXTENSION_VARIANT_TYPE_STRING]) {
        return 0;
    }
    gdblood_variant_t var = {{0}};
    gdblood_string_t str = {{0}};
    g_rt.from_type[GDEXTENSION_VARIANT_TYPE_STRING_NAME](&var, (GDExtensionTypePtr)sn_ptr);
    g_rt.to_type[GDEXTENSION_VARIANT_TYPE_STRING](&str, &var);
    int64_t len = (int64_t)g_rt.string_to_utf8(&str, NULL, 0);
    gdblood_destroy_string_safe(&str);
    gdblood_destroy_variant_safe(&var);
    return len;
}

int64_t gdblood_sys_string_name_to_utf8_copy(const void *sn_ptr, uint8_t *out_buf, size_t max_len) {
    if (!sn_ptr || !out_buf || !g_rt.string_to_utf8 ||
        !g_rt.from_type[GDEXTENSION_VARIANT_TYPE_STRING_NAME] ||
        !g_rt.to_type[GDEXTENSION_VARIANT_TYPE_STRING]) {
        return 0;
    }
    gdblood_variant_t var = {{0}};
    gdblood_string_t str = {{0}};
    g_rt.from_type[GDEXTENSION_VARIANT_TYPE_STRING_NAME](&var, (GDExtensionTypePtr)sn_ptr);
    g_rt.to_type[GDEXTENSION_VARIANT_TYPE_STRING](&str, &var);
    int64_t written = (int64_t)g_rt.string_to_utf8(&str, (char *)out_buf, (GDExtensionInt)max_len);
    gdblood_destroy_string_safe(&str);
    gdblood_destroy_variant_safe(&var);
    return written;
}

void gdblood_sys_variant_new_nil(void *out_var) {
    if (out_var && g_rt.variant_new_nil) {
        g_rt.variant_new_nil(out_var);
    }
}

void gdblood_sys_variant_new_copy(void *out_var, const void *src_var) {
    if (out_var && src_var && g_rt.variant_new_copy) {
        g_rt.variant_new_copy(out_var, src_var);
    }
}

void gdblood_sys_variant_destroy(void *var_ptr) {
    if (var_ptr && g_rt.variant_destroy) {
        g_rt.variant_destroy(var_ptr);
    }
}

int32_t gdblood_sys_variant_get_type(const void *var_ptr) {
    if (!var_ptr || !g_rt.variant_get_type) {
        return (int32_t)GDEXTENSION_VARIANT_TYPE_NIL;
    }
    return (int32_t)g_rt.variant_get_type(var_ptr);
}

void gdblood_sys_variant_from_bool(void *out_var, uint8_t value) {
    if (!out_var || !g_rt.from_type[GDEXTENSION_VARIANT_TYPE_BOOL]) {
        return;
    }
    GDExtensionBool v = value ? 1 : 0;
    g_rt.from_type[GDEXTENSION_VARIANT_TYPE_BOOL](out_var, &v);
}

uint8_t gdblood_sys_variant_to_bool(const void *var_ptr) {
    if (!var_ptr || !g_rt.to_type[GDEXTENSION_VARIANT_TYPE_BOOL]) {
        return 0;
    }
    GDExtensionBool v = 0;
    g_rt.to_type[GDEXTENSION_VARIANT_TYPE_BOOL](&v, (GDExtensionVariantPtr)var_ptr);
    return (uint8_t)v;
}

void gdblood_sys_variant_from_i64(void *out_var, int64_t value) {
    if (!out_var || !g_rt.from_type[GDEXTENSION_VARIANT_TYPE_INT]) {
        return;
    }
    g_rt.from_type[GDEXTENSION_VARIANT_TYPE_INT](out_var, &value);
}

int64_t gdblood_sys_variant_to_i64(const void *var_ptr) {
    if (!var_ptr || !g_rt.to_type[GDEXTENSION_VARIANT_TYPE_INT]) {
        return 0;
    }
    int64_t v = 0;
    g_rt.to_type[GDEXTENSION_VARIANT_TYPE_INT](&v, (GDExtensionVariantPtr)var_ptr);
    return v;
}

void gdblood_sys_variant_from_f64(void *out_var, double value) {
    if (!out_var || !g_rt.from_type[GDEXTENSION_VARIANT_TYPE_FLOAT]) {
        return;
    }
    g_rt.from_type[GDEXTENSION_VARIANT_TYPE_FLOAT](out_var, &value);
}

double gdblood_sys_variant_to_f64(const void *var_ptr) {
    if (!var_ptr || !g_rt.to_type[GDEXTENSION_VARIANT_TYPE_FLOAT]) {
        return 0.0;
    }
    double v = 0.0;
    g_rt.to_type[GDEXTENSION_VARIANT_TYPE_FLOAT](&v, (GDExtensionVariantPtr)var_ptr);
    return v;
}

void gdblood_sys_variant_from_string(void *out_var, const void *string_ptr) {
    if (!out_var || !string_ptr || !g_rt.from_type[GDEXTENSION_VARIANT_TYPE_STRING]) {
        return;
    }
    g_rt.from_type[GDEXTENSION_VARIANT_TYPE_STRING](out_var, (GDExtensionTypePtr)string_ptr);
}

void gdblood_sys_variant_to_string(const void *var_ptr, void *out_string) {
    if (!var_ptr || !out_string || !g_rt.to_type[GDEXTENSION_VARIANT_TYPE_STRING]) {
        return;
    }
    g_rt.to_type[GDEXTENSION_VARIANT_TYPE_STRING](out_string, (GDExtensionVariantPtr)var_ptr);
}

int64_t gdblood_sys_variant_to_utf8_len(const void *var_ptr) {
    if (!var_ptr || !g_rt.to_type[GDEXTENSION_VARIANT_TYPE_STRING] || !g_rt.string_to_utf8) {
        return 0;
    }
    gdblood_string_t str = {{0}};
    g_rt.to_type[GDEXTENSION_VARIANT_TYPE_STRING](&str, (GDExtensionVariantPtr)var_ptr);
    int64_t len = (int64_t)g_rt.string_to_utf8(&str, NULL, 0);
    gdblood_destroy_string_safe(&str);
    return len;
}

int64_t gdblood_sys_variant_to_utf8_copy(const void *var_ptr, uint8_t *out_buf, size_t max_len) {
    if (!var_ptr || !out_buf || !g_rt.to_type[GDEXTENSION_VARIANT_TYPE_STRING] || !g_rt.string_to_utf8) {
        return 0;
    }
    gdblood_string_t str = {{0}};
    g_rt.to_type[GDEXTENSION_VARIANT_TYPE_STRING](&str, (GDExtensionVariantPtr)var_ptr);
    int64_t written = (int64_t)g_rt.string_to_utf8(&str, (char *)out_buf, (GDExtensionInt)max_len);
    gdblood_destroy_string_safe(&str);
    return written;
}

void gdblood_sys_variant_from_string_name(void *out_var, const void *sn_ptr) {
    if (!out_var || !sn_ptr || !g_rt.from_type[GDEXTENSION_VARIANT_TYPE_STRING_NAME]) {
        return;
    }
    g_rt.from_type[GDEXTENSION_VARIANT_TYPE_STRING_NAME](out_var, (GDExtensionTypePtr)sn_ptr);
}

void gdblood_sys_variant_from_string_name_utf8(void *out_var, const uint8_t *utf8, size_t len) {
    if (!out_var || !g_rt.string_name_new_utf8 ||
        !g_rt.from_type[GDEXTENSION_VARIANT_TYPE_STRING_NAME]) {
        return;
    }
    gdblood_string_name_t sn = {{0}};
    g_rt.string_name_new_utf8(&sn, (const char *)(utf8 ? utf8 : (const uint8_t *)""), (GDExtensionInt)len);
    g_rt.from_type[GDEXTENSION_VARIANT_TYPE_STRING_NAME](out_var, &sn);
    gdblood_destroy_string_name_safe(&sn);
}

void gdblood_sys_variant_to_string_name(const void *var_ptr, void *out_sn) {
    if (!var_ptr || !out_sn || !g_rt.to_type[GDEXTENSION_VARIANT_TYPE_STRING_NAME]) {
        return;
    }
    g_rt.to_type[GDEXTENSION_VARIANT_TYPE_STRING_NAME](out_sn, (GDExtensionVariantPtr)var_ptr);
}

void gdblood_sys_variant_from_vector2(void *out_var, float x, float y) {
    if (!out_var || !g_rt.from_type[GDEXTENSION_VARIANT_TYPE_VECTOR2]) {
        return;
    }
    gdblood_vec2_t v = {x, y};
    g_rt.from_type[GDEXTENSION_VARIANT_TYPE_VECTOR2](out_var, &v);
}

void gdblood_sys_variant_to_vector2(const void *var_ptr, float *out_x, float *out_y) {
    gdblood_vec2_t v = {0.0f, 0.0f};
    if (var_ptr && g_rt.to_type[GDEXTENSION_VARIANT_TYPE_VECTOR2]) {
        g_rt.to_type[GDEXTENSION_VARIANT_TYPE_VECTOR2](&v, (GDExtensionVariantPtr)var_ptr);
    }
    if (out_x) { *out_x = v.x; }
    if (out_y) { *out_y = v.y; }
}

void gdblood_sys_variant_from_vector3(void *out_var, float x, float y, float z) {
    if (!out_var || !g_rt.from_type[GDEXTENSION_VARIANT_TYPE_VECTOR3]) {
        return;
    }
    gdblood_vec3_t v = {x, y, z};
    g_rt.from_type[GDEXTENSION_VARIANT_TYPE_VECTOR3](out_var, &v);
}

void gdblood_sys_variant_to_vector3(const void *var_ptr, float *out_x, float *out_y, float *out_z) {
    gdblood_vec3_t v = {0.0f, 0.0f, 0.0f};
    if (var_ptr && g_rt.to_type[GDEXTENSION_VARIANT_TYPE_VECTOR3]) {
        g_rt.to_type[GDEXTENSION_VARIANT_TYPE_VECTOR3](&v, (GDExtensionVariantPtr)var_ptr);
    }
    if (out_x) { *out_x = v.x; }
    if (out_y) { *out_y = v.y; }
    if (out_z) { *out_z = v.z; }
}

void gdblood_sys_variant_from_color(void *out_var, float r, float g, float b, float a) {
    if (!out_var || !g_rt.from_type[GDEXTENSION_VARIANT_TYPE_COLOR]) {
        return;
    }
    gdblood_color_t c = {r, g, b, a};
    g_rt.from_type[GDEXTENSION_VARIANT_TYPE_COLOR](out_var, &c);
}

void gdblood_sys_variant_to_color(
    const void *var_ptr, float *out_r, float *out_g, float *out_b, float *out_a) {
    gdblood_color_t c = {0.0f, 0.0f, 0.0f, 0.0f};
    if (var_ptr && g_rt.to_type[GDEXTENSION_VARIANT_TYPE_COLOR]) {
        g_rt.to_type[GDEXTENSION_VARIANT_TYPE_COLOR](&c, (GDExtensionVariantPtr)var_ptr);
    }
    if (out_r) { *out_r = c.r; }
    if (out_g) { *out_g = c.g; }
    if (out_b) { *out_b = c.b; }
    if (out_a) { *out_a = c.a; }
}

void gdblood_sys_variant_from_object(void *out_var, void *object_ptr) {
    if (!out_var || !g_rt.from_type[GDEXTENSION_VARIANT_TYPE_OBJECT]) {
        return;
    }
    g_rt.from_type[GDEXTENSION_VARIANT_TYPE_OBJECT](out_var, &object_ptr);
}

void *gdblood_sys_variant_to_object(const void *var_ptr) {
    if (!var_ptr || !g_rt.to_type[GDEXTENSION_VARIANT_TYPE_OBJECT]) {
        return NULL;
    }
    // A Variant keeps the address of an object that has been freed; only its id tells.
    if (g_rt.variant_get_object_instance_id && g_rt.object_get_instance_from_id) {
        return g_rt.object_get_instance_from_id(g_rt.variant_get_object_instance_id(var_ptr));
    }
    void *obj = NULL;
    g_rt.to_type[GDEXTENSION_VARIANT_TYPE_OBJECT](&obj, (GDExtensionVariantPtr)var_ptr);
    return obj;
}

void *gdblood_sys_get_singleton(const uint8_t *name, size_t name_len) {
    if (!g_rt.global_get_singleton || !g_rt.string_name_new_utf8) {
        return NULL;
    }
    gdblood_string_name_t sn = {{0}};
    g_rt.string_name_new_utf8(&sn, (const char *)(name ? name : (const uint8_t *)""), (GDExtensionInt)name_len);
    void *obj = g_rt.global_get_singleton(&sn);
    gdblood_destroy_string_name_safe(&sn);
    return obj;
}

void *gdblood_sys_get_method_bind(
    const uint8_t *class_name, size_t class_len,
    const uint8_t *method_name, size_t method_len,
    int64_t hash) {
    if (!g_rt.classdb_get_method_bind || !g_rt.string_name_new_utf8 || !class_name || !method_name) {
        return NULL;
    }
    gdblood_sync_thread_caches();

    int cacheable = (class_len < GDBLOOD_MAX_NAME_BYTES && method_len < GDBLOOD_MAX_NAME_BYTES);
    uint64_t slot = 0;
    if (cacheable) {
        uint64_t h = gdblood_hash_bytes(class_name, class_len, (uint64_t)hash);
        h = gdblood_hash_bytes(method_name, method_len, h);
        slot = h % GDBLOOD_METHOD_BIND_CACHE_CAP;
        for (size_t probe = 0; probe < GDBLOOD_METHOD_BIND_CACHE_CAP; ++probe) {
            gdblood_mb_cache_entry_t *e = &g_mb_cache.entries[(slot + probe) % GDBLOOD_METHOD_BIND_CACHE_CAP];
            if (!e->occupied) {
                slot = (slot + probe) % GDBLOOD_METHOD_BIND_CACHE_CAP;
                break;
            }
            if (e->hash == hash && e->class_len == class_len && e->method_len == method_len &&
                memcmp(e->class_name, class_name, class_len) == 0 &&
                memcmp(e->method_name, method_name, method_len) == 0) {
                g_mb_cache.hits++;
                return e->method_bind;
            }
        }
    }

    gdblood_string_name_t cls_sn = {{0}};
    gdblood_string_name_t mth_sn = {{0}};
    g_rt.string_name_new_utf8(&cls_sn, (const char *)class_name, (GDExtensionInt)class_len);
    g_rt.string_name_new_utf8(&mth_sn, (const char *)method_name, (GDExtensionInt)method_len);
    void *mb = (void *)g_rt.classdb_get_method_bind(&cls_sn, &mth_sn, (GDExtensionInt)hash);
    gdblood_destroy_string_name_safe(&cls_sn);
    gdblood_destroy_string_name_safe(&mth_sn);

    if (cacheable && mb && g_mb_cache.count < GDBLOOD_METHOD_BIND_CACHE_CAP) {
        gdblood_mb_cache_entry_t *e = &g_mb_cache.entries[slot];
        if (!e->occupied) {
            e->occupied = 1;
            e->class_len = class_len;
            e->method_len = method_len;
            memcpy(e->class_name, class_name, class_len);
            e->class_name[class_len] = '\0';
            memcpy(e->method_name, method_name, method_len);
            e->method_name[method_len] = '\0';
            e->hash = hash;
            e->method_bind = mb;
            g_mb_cache.count++;
        }
    }
    return mb;
}

void *gdblood_sys_construct_object(const uint8_t *class_name, size_t class_len) {
    if (!g_rt.classdb_construct_object3 || !g_rt.string_name_new_utf8 || !class_name) {
        return NULL;
    }
    gdblood_string_name_t cls_sn = {{0}};
    g_rt.string_name_new_utf8(&cls_sn, (const char *)class_name, (GDExtensionInt)class_len);
    void *obj = g_rt.classdb_construct_object3(&cls_sn);
    gdblood_destroy_string_name_safe(&cls_sn);
    return obj;
}

void gdblood_sys_object_destroy(void *object_ptr) {
    if (g_rt.object_destroy && object_ptr) {
        g_rt.object_destroy(object_ptr);
    }
}

void gdblood_sys_object_set_instance(
    void *object_ptr,
    const uint8_t *class_name, size_t class_len,
    void *instance) {
    if (!g_rt.object_set_instance || !g_rt.string_name_new_utf8 || !object_ptr || !class_name) {
        return;
    }
    gdblood_string_name_t cls_sn = {{0}};
    g_rt.string_name_new_utf8(&cls_sn, (const char *)class_name, (GDExtensionInt)class_len);
    g_rt.object_set_instance(object_ptr, &cls_sn, instance);
    gdblood_destroy_string_name_safe(&cls_sn);
}

void gdblood_sys_ptrcall_void_0(void *method_bind, void *object_ptr) {
    if (!g_rt.object_ptrcall || !method_bind || !object_ptr) { return; }
    gdblood_engine_ptrcall(method_bind, object_ptr, NULL, NULL);
}

void gdblood_sys_ptrcall_void_f64(void *method_bind, void *object_ptr, double value) {
    if (!g_rt.object_ptrcall || !method_bind || !object_ptr) { return; }
    GDExtensionConstTypePtr args[1] = {&value};
    gdblood_engine_ptrcall(method_bind, object_ptr, args, NULL);
}

double gdblood_sys_ptrcall_f64_0(void *method_bind, void *object_ptr) {
    if (!g_rt.object_ptrcall || !method_bind || !object_ptr) { return 0.0; }
    double ret = 0.0;
    gdblood_engine_ptrcall(method_bind, object_ptr, NULL, &ret);
    return ret;
}

void gdblood_sys_ptrcall_void_i64(void *method_bind, void *object_ptr, int64_t value) {
    if (!g_rt.object_ptrcall || !method_bind || !object_ptr) { return; }
    GDExtensionConstTypePtr args[1] = {&value};
    gdblood_engine_ptrcall(method_bind, object_ptr, args, NULL);
}

int64_t gdblood_sys_ptrcall_i64_0(void *method_bind, void *object_ptr) {
    if (!g_rt.object_ptrcall || !method_bind || !object_ptr) { return 0; }
    int64_t ret = 0;
    gdblood_engine_ptrcall(method_bind, object_ptr, NULL, &ret);
    return ret;
}

void gdblood_sys_ptrcall_void_bool(void *method_bind, void *object_ptr, uint8_t value) {
    if (!g_rt.object_ptrcall || !method_bind || !object_ptr) { return; }
    GDExtensionBool v = value ? 1 : 0;
    GDExtensionConstTypePtr args[1] = {&v};
    gdblood_engine_ptrcall(method_bind, object_ptr, args, NULL);
}

uint8_t gdblood_sys_ptrcall_bool_0(void *method_bind, void *object_ptr) {
    if (!g_rt.object_ptrcall || !method_bind || !object_ptr) { return 0; }
    GDExtensionBool ret = 0;
    gdblood_engine_ptrcall(method_bind, object_ptr, NULL, &ret);
    return (uint8_t)ret;
}

void gdblood_sys_ptrcall_void_vec2(void *method_bind, void *object_ptr, float x, float y) {
    if (!g_rt.object_ptrcall || !method_bind || !object_ptr) { return; }
    gdblood_vec2_t v = {x, y};
    GDExtensionConstTypePtr args[1] = {&v};
    gdblood_engine_ptrcall(method_bind, object_ptr, args, NULL);
}

void gdblood_sys_ptrcall_vec2_0(void *method_bind, void *object_ptr, float *out_x, float *out_y) {
    gdblood_vec2_t ret = {0.0f, 0.0f};
    if (g_rt.object_ptrcall && method_bind && object_ptr) {
        gdblood_engine_ptrcall(method_bind, object_ptr, NULL, &ret);
    }
    if (out_x) { *out_x = ret.x; }
    if (out_y) { *out_y = ret.y; }
}

void gdblood_sys_ptrcall_void_vec3(void *method_bind, void *object_ptr, float x, float y, float z) {
    if (!g_rt.object_ptrcall || !method_bind || !object_ptr) { return; }
    gdblood_vec3_t v = {x, y, z};
    GDExtensionConstTypePtr args[1] = {&v};
    gdblood_engine_ptrcall(method_bind, object_ptr, args, NULL);
}

void gdblood_sys_ptrcall_vec3_0(
    void *method_bind, void *object_ptr, float *out_x, float *out_y, float *out_z) {
    gdblood_vec3_t ret = {0.0f, 0.0f, 0.0f};
    if (g_rt.object_ptrcall && method_bind && object_ptr) {
        gdblood_engine_ptrcall(method_bind, object_ptr, NULL, &ret);
    }
    if (out_x) { *out_x = ret.x; }
    if (out_y) { *out_y = ret.y; }
    if (out_z) { *out_z = ret.z; }
}

void gdblood_sys_ptrcall_void_color(
    void *method_bind, void *object_ptr, float r, float g, float b, float a) {
    if (!g_rt.object_ptrcall || !method_bind || !object_ptr) { return; }
    gdblood_color_t c = {r, g, b, a};
    GDExtensionConstTypePtr args[1] = {&c};
    gdblood_engine_ptrcall(method_bind, object_ptr, args, NULL);
}

void gdblood_sys_ptrcall_color_0(
    void *method_bind, void *object_ptr, float *out_r, float *out_g, float *out_b, float *out_a) {
    gdblood_color_t ret = {0.0f, 0.0f, 0.0f, 0.0f};
    if (g_rt.object_ptrcall && method_bind && object_ptr) {
        gdblood_engine_ptrcall(method_bind, object_ptr, NULL, &ret);
    }
    if (out_r) { *out_r = ret.r; }
    if (out_g) { *out_g = ret.g; }
    if (out_b) { *out_b = ret.b; }
    if (out_a) { *out_a = ret.a; }
}

void gdblood_sys_ptrcall_void_string_name(void *method_bind, void *object_ptr, const void *sn_ptr) {
    if (!g_rt.object_ptrcall || !method_bind || !object_ptr || !sn_ptr) { return; }
    GDExtensionConstTypePtr args[1] = {sn_ptr};
    gdblood_engine_ptrcall(method_bind, object_ptr, args, NULL);
}

void gdblood_sys_ptrcall_string_name_0(void *method_bind, void *object_ptr, void *out_sn) {
    if (!g_rt.object_ptrcall || !method_bind || !object_ptr || !out_sn) { return; }
    gdblood_engine_ptrcall(method_bind, object_ptr, NULL, out_sn);
}

void gdblood_sys_ptrcall_string_0(void *method_bind, void *object_ptr, void *out_string) {
    if (!g_rt.object_ptrcall || !method_bind || !object_ptr || !out_string) { return; }
    gdblood_engine_ptrcall(method_bind, object_ptr, NULL, out_string);
}

void *gdblood_sys_ptrcall_obj_0(void *method_bind, void *object_ptr) {
    if (!g_rt.object_ptrcall || !method_bind || !object_ptr) { return NULL; }
    void *ret = NULL;
    gdblood_engine_ptrcall(method_bind, object_ptr, NULL, &ret);
    return ret;
}

void gdblood_sys_ptrcall_void_obj(void *method_bind, void *object_ptr, void *arg_object) {
    if (!g_rt.object_ptrcall || !method_bind || !object_ptr) { return; }
    GDExtensionConstTypePtr args[1] = {&arg_object};
    gdblood_engine_ptrcall(method_bind, object_ptr, args, NULL);
}

// Staged generic ptrcall implementation.
static void gdblood_ptrcall_build_arg_ptrs(
    gdblood_ptrcall_stage_t *stage, GDExtensionConstTypePtr out_ptrs[GDBLOOD_MAX_STAGED_ARGS]) {
    for (int64_t i = 0; i < stage->arg_count; ++i) {
        gdblood_ptarg_t *arg = &stage->args[i];
        switch (arg->kind) {
            case GDBLOOD_PTARG_BOOL: out_ptrs[i] = &arg->data.b; break;
            case GDBLOOD_PTARG_I64: out_ptrs[i] = &arg->data.i64; break;
            case GDBLOOD_PTARG_F64: out_ptrs[i] = &arg->data.f64; break;
            case GDBLOOD_PTARG_VEC2: out_ptrs[i] = &arg->data.v2; break;
            case GDBLOOD_PTARG_VEC3: out_ptrs[i] = &arg->data.v3; break;
            case GDBLOOD_PTARG_COLOR: out_ptrs[i] = &arg->data.col; break;
            case GDBLOOD_PTARG_OBJ: out_ptrs[i] = &arg->data.obj; break;
            case GDBLOOD_PTARG_STRING: out_ptrs[i] = &arg->data.str; break;
            case GDBLOOD_PTARG_STRING_NAME: out_ptrs[i] = &arg->data.sn; break;
        }
    }
}

static uint8_t gdblood_ptrcall_dispatch(void *ret_ptr) {
    // Detach the stage first: the engine call can run Blood code that stages its own call.
    gdblood_ptrcall_stage_t stage = g_ptrcall_stage;
    memset(&g_ptrcall_stage, 0, sizeof(g_ptrcall_stage));
    uint8_t ok = 0;
    if (g_rt.object_ptrcall && stage.method_bind && !stage.overflowed) {
        GDExtensionConstTypePtr arg_ptrs[GDBLOOD_MAX_STAGED_ARGS];
        if (stage.arg_count > 0) {
            gdblood_ptrcall_build_arg_ptrs(&stage, arg_ptrs);
        }
        gdblood_engine_ptrcall(stage.method_bind, stage.object_ptr, stage.arg_count > 0 ? arg_ptrs : NULL, ret_ptr);
        ok = 1;
    } else if (stage.overflowed) {
        gdblood_report_internal_error(
            "staged ptrcall exceeded GDBLOOD_MAX_STAGED_ARGS", "gdblood_ptrcall_dispatch");
    }
    gdblood_clear_ptrcall_args(&stage);
    return ok;
}

void gdblood_sys_ptrcall_begin(void *method_bind, void *object_ptr) {
    gdblood_clear_ptrcall_stage();
    g_ptrcall_stage.method_bind = method_bind;
    g_ptrcall_stage.object_ptr = object_ptr;
}

void gdblood_sys_ptrcall_push_bool(uint8_t value) {
    if (g_ptrcall_stage.arg_count >= GDBLOOD_MAX_STAGED_ARGS) {
        g_ptrcall_stage.overflowed = 1;
        return;
    }
    gdblood_ptarg_t *slot = &g_ptrcall_stage.args[g_ptrcall_stage.arg_count++];
    slot->kind = GDBLOOD_PTARG_BOOL;
    slot->data.b = value ? 1 : 0;
}

void gdblood_sys_ptrcall_push_i64(int64_t value) {
    if (g_ptrcall_stage.arg_count >= GDBLOOD_MAX_STAGED_ARGS) {
        g_ptrcall_stage.overflowed = 1;
        return;
    }
    gdblood_ptarg_t *slot = &g_ptrcall_stage.args[g_ptrcall_stage.arg_count++];
    slot->kind = GDBLOOD_PTARG_I64;
    slot->data.i64 = value;
}

void gdblood_sys_ptrcall_push_f64(double value) {
    if (g_ptrcall_stage.arg_count >= GDBLOOD_MAX_STAGED_ARGS) {
        g_ptrcall_stage.overflowed = 1;
        return;
    }
    gdblood_ptarg_t *slot = &g_ptrcall_stage.args[g_ptrcall_stage.arg_count++];
    slot->kind = GDBLOOD_PTARG_F64;
    slot->data.f64 = value;
}

void gdblood_sys_ptrcall_push_vec2(float x, float y) {
    if (g_ptrcall_stage.arg_count >= GDBLOOD_MAX_STAGED_ARGS) {
        g_ptrcall_stage.overflowed = 1;
        return;
    }
    gdblood_ptarg_t *slot = &g_ptrcall_stage.args[g_ptrcall_stage.arg_count++];
    slot->kind = GDBLOOD_PTARG_VEC2;
    slot->data.v2.x = x;
    slot->data.v2.y = y;
}

void gdblood_sys_ptrcall_push_vec3(float x, float y, float z) {
    if (g_ptrcall_stage.arg_count >= GDBLOOD_MAX_STAGED_ARGS) {
        g_ptrcall_stage.overflowed = 1;
        return;
    }
    gdblood_ptarg_t *slot = &g_ptrcall_stage.args[g_ptrcall_stage.arg_count++];
    slot->kind = GDBLOOD_PTARG_VEC3;
    slot->data.v3.x = x;
    slot->data.v3.y = y;
    slot->data.v3.z = z;
}

void gdblood_sys_ptrcall_push_color(float r, float g, float b, float a) {
    if (g_ptrcall_stage.arg_count >= GDBLOOD_MAX_STAGED_ARGS) {
        g_ptrcall_stage.overflowed = 1;
        return;
    }
    gdblood_ptarg_t *slot = &g_ptrcall_stage.args[g_ptrcall_stage.arg_count++];
    slot->kind = GDBLOOD_PTARG_COLOR;
    slot->data.col.r = r;
    slot->data.col.g = g;
    slot->data.col.b = b;
    slot->data.col.a = a;
}

void gdblood_sys_ptrcall_push_obj(void *object_ptr) {
    if (g_ptrcall_stage.arg_count >= GDBLOOD_MAX_STAGED_ARGS) {
        g_ptrcall_stage.overflowed = 1;
        return;
    }
    gdblood_ptarg_t *slot = &g_ptrcall_stage.args[g_ptrcall_stage.arg_count++];
    slot->kind = GDBLOOD_PTARG_OBJ;
    slot->data.obj = object_ptr;
}

void gdblood_sys_ptrcall_push_string_utf8(const uint8_t *utf8, size_t len) {
    if (g_ptrcall_stage.arg_count >= GDBLOOD_MAX_STAGED_ARGS) {
        g_ptrcall_stage.overflowed = 1;
        return;
    }
    gdblood_ptarg_t *slot = &g_ptrcall_stage.args[g_ptrcall_stage.arg_count++];
    slot->kind = GDBLOOD_PTARG_STRING;
    memset(&slot->data.str, 0, sizeof(slot->data.str));
    if (g_rt.string_new_utf8) {
        g_rt.string_new_utf8(&slot->data.str, (const char *)(utf8 ? utf8 : (const uint8_t *)""), (GDExtensionInt)len);
    }
}

void gdblood_sys_ptrcall_push_string_name_utf8(const uint8_t *utf8, size_t len) {
    if (g_ptrcall_stage.arg_count >= GDBLOOD_MAX_STAGED_ARGS) {
        g_ptrcall_stage.overflowed = 1;
        return;
    }
    gdblood_ptarg_t *slot = &g_ptrcall_stage.args[g_ptrcall_stage.arg_count++];
    slot->kind = GDBLOOD_PTARG_STRING_NAME;
    memset(&slot->data.sn, 0, sizeof(slot->data.sn));
    if (g_rt.string_name_new_utf8) {
        g_rt.string_name_new_utf8(&slot->data.sn, (const char *)(utf8 ? utf8 : (const uint8_t *)""), (GDExtensionInt)len);
    }
}

uint8_t gdblood_sys_ptrcall_commit_void(void) {
    return gdblood_ptrcall_dispatch(NULL);
}

double gdblood_sys_ptrcall_commit_f64(void) {
    double ret = 0.0;
    gdblood_ptrcall_dispatch(&ret);
    return ret;
}

int64_t gdblood_sys_ptrcall_commit_i64(void) {
    int64_t ret = 0;
    gdblood_ptrcall_dispatch(&ret);
    return ret;
}

uint8_t gdblood_sys_ptrcall_commit_bool(void) {
    GDExtensionBool ret = 0;
    gdblood_ptrcall_dispatch(&ret);
    return (uint8_t)ret;
}

void gdblood_sys_ptrcall_commit_vec2(float *out_x, float *out_y) {
    gdblood_vec2_t ret = {0.0f, 0.0f};
    gdblood_ptrcall_dispatch(&ret);
    if (out_x) { *out_x = ret.x; }
    if (out_y) { *out_y = ret.y; }
}

void gdblood_sys_ptrcall_commit_vec3(float *out_x, float *out_y, float *out_z) {
    gdblood_vec3_t ret = {0.0f, 0.0f, 0.0f};
    gdblood_ptrcall_dispatch(&ret);
    if (out_x) { *out_x = ret.x; }
    if (out_y) { *out_y = ret.y; }
    if (out_z) { *out_z = ret.z; }
}

void gdblood_sys_ptrcall_commit_color(float *out_r, float *out_g, float *out_b, float *out_a) {
    gdblood_color_t ret = {0.0f, 0.0f, 0.0f, 0.0f};
    gdblood_ptrcall_dispatch(&ret);
    if (out_r) { *out_r = ret.r; }
    if (out_g) { *out_g = ret.g; }
    if (out_b) { *out_b = ret.b; }
    if (out_a) { *out_a = ret.a; }
}

void *gdblood_sys_ptrcall_commit_obj(void) {
    void *ret = NULL;
    gdblood_ptrcall_dispatch(&ret);
    return ret;
}

int64_t gdblood_sys_ptrcall_commit_string_utf8(uint8_t *out_buf, size_t max_len) {
    gdblood_string_t ret = {{0}};
    if (!gdblood_ptrcall_dispatch(&ret)) {
        return 0;
    }
    int64_t len = gdblood_sys_string_to_utf8_len(&ret);
    if (out_buf && max_len > 0) {
        gdblood_sys_string_to_utf8_copy(&ret, out_buf, max_len);
    }
    gdblood_destroy_string_safe(&ret);
    return len;
}

static int64_t gdblood_capture_godot_string_utf8(const void *string_ptr) {
    free(g_last_utf8_heap);
    g_last_utf8_heap = NULL;
    g_last_utf8_len = 0;
    if (!string_ptr || !g_rt.string_to_utf8) {
        return 0;
    }
    int64_t len = (int64_t)g_rt.string_to_utf8(string_ptr, NULL, 0);
    if (len <= 0) {
        return 0;
    }
    size_t ulen = (size_t)len;
    uint8_t *dst = g_last_utf8_stack;
    if (ulen > sizeof(g_last_utf8_stack)) {
        dst = (uint8_t *)malloc(ulen);
        if (!dst) {
            return 0;
        }
        g_last_utf8_heap = dst;
    }
    g_rt.string_to_utf8(string_ptr, (char *)dst, (GDExtensionInt)ulen);
    g_last_utf8_len = ulen;
    return len;
}

float gdblood_sys_last_f32(int32_t index) {
    if (index < 0 || index >= 4) {
        return 0.0f;
    }
    return g_last_f32[index];
}

int64_t gdblood_sys_last_utf8_len(void) {
    return (int64_t)g_last_utf8_len;
}

int64_t gdblood_sys_last_utf8_copy(uint8_t *out_buf, size_t max_len) {
    if (!out_buf || max_len == 0 || g_last_utf8_len == 0) {
        return 0;
    }
    const uint8_t *src = g_last_utf8_heap ? g_last_utf8_heap : g_last_utf8_stack;
    size_t n = g_last_utf8_len < max_len ? g_last_utf8_len : max_len;
    memcpy(out_buf, src, n);
    return (int64_t)n;
}

int64_t gdblood_sys_variant_read_utf8(const void *var_ptr) {
    if (!var_ptr || !g_rt.to_type[GDEXTENSION_VARIANT_TYPE_STRING] || !g_rt.string_to_utf8) {
        free(g_last_utf8_heap);
        g_last_utf8_heap = NULL;
        g_last_utf8_len = 0;
        return 0;
    }
    gdblood_string_t str = {{0}};
    g_rt.to_type[GDEXTENSION_VARIANT_TYPE_STRING](&str, (GDExtensionVariantPtr)var_ptr);
    int64_t len = gdblood_capture_godot_string_utf8(&str);
    gdblood_destroy_string_safe(&str);
    return len;
}

void gdblood_sys_variant_read_vec2(const void *var_ptr) {
    float x = 0.0f, y = 0.0f;
    gdblood_sys_variant_to_vector2(var_ptr, &x, &y);
    g_last_f32[0] = x;
    g_last_f32[1] = y;
    g_last_f32[2] = 0.0f;
    g_last_f32[3] = 0.0f;
}

void gdblood_sys_variant_read_vec3(const void *var_ptr) {
    float x = 0.0f, y = 0.0f, z = 0.0f;
    gdblood_sys_variant_to_vector3(var_ptr, &x, &y, &z);
    g_last_f32[0] = x;
    g_last_f32[1] = y;
    g_last_f32[2] = z;
    g_last_f32[3] = 0.0f;
}

void gdblood_sys_variant_read_color(const void *var_ptr) {
    float r = 0.0f, g = 0.0f, b = 0.0f, a = 0.0f;
    gdblood_sys_variant_to_color(var_ptr, &r, &g, &b, &a);
    g_last_f32[0] = r;
    g_last_f32[1] = g;
    g_last_f32[2] = b;
    g_last_f32[3] = a;
}

void gdblood_sys_ptrcall_commit_vec2_last(void) {
    gdblood_vec2_t ret = {0.0f, 0.0f};
    gdblood_ptrcall_dispatch(&ret);
    g_last_f32[0] = ret.x;
    g_last_f32[1] = ret.y;
    g_last_f32[2] = 0.0f;
    g_last_f32[3] = 0.0f;
}

void gdblood_sys_ptrcall_commit_vec3_last(void) {
    gdblood_vec3_t ret = {0.0f, 0.0f, 0.0f};
    gdblood_ptrcall_dispatch(&ret);
    g_last_f32[0] = ret.x;
    g_last_f32[1] = ret.y;
    g_last_f32[2] = ret.z;
    g_last_f32[3] = 0.0f;
}

void gdblood_sys_ptrcall_commit_color_last(void) {
    gdblood_color_t ret = {0.0f, 0.0f, 0.0f, 0.0f};
    gdblood_ptrcall_dispatch(&ret);
    g_last_f32[0] = ret.r;
    g_last_f32[1] = ret.g;
    g_last_f32[2] = ret.b;
    g_last_f32[3] = ret.a;
}

int64_t gdblood_sys_ptrcall_commit_string_last(void) {
    gdblood_string_t ret = {{0}};
    if (!gdblood_ptrcall_dispatch(&ret)) {
        free(g_last_utf8_heap);
        g_last_utf8_heap = NULL;
        g_last_utf8_len = 0;
        return 0;
    }
    int64_t len = gdblood_capture_godot_string_utf8(&ret);
    gdblood_destroy_string_safe(&ret);
    return len;
}

int64_t gdblood_sys_ptrcall_commit_string_name_last(void) {
    gdblood_string_name_t ret = {{0}};
    if (!gdblood_ptrcall_dispatch(&ret)) {
        free(g_last_utf8_heap);
        g_last_utf8_heap = NULL;
        g_last_utf8_len = 0;
        return 0;
    }
    int64_t len = 0;
    if (g_rt.from_type[GDEXTENSION_VARIANT_TYPE_STRING_NAME] &&
        g_rt.to_type[GDEXTENSION_VARIANT_TYPE_STRING]) {
        gdblood_variant_t var = {{0}};
        gdblood_string_t str = {{0}};
        g_rt.from_type[GDEXTENSION_VARIANT_TYPE_STRING_NAME](&var, &ret);
        g_rt.to_type[GDEXTENSION_VARIANT_TYPE_STRING](&str, &var);
        len = gdblood_capture_godot_string_utf8(&str);
        gdblood_destroy_string_safe(&str);
        gdblood_destroy_variant_safe(&var);
    }
    gdblood_destroy_string_name_safe(&ret);
    return len;
}

void gdblood_sys_ptrcall_commit_string_raw(void *out_string) {
    gdblood_ptrcall_dispatch(out_string);
}

void gdblood_sys_ptrcall_commit_string_name_raw(void *out_sn) {
    gdblood_ptrcall_dispatch(out_sn);
}

int32_t gdblood_sys_object_call(
    void *method_bind,
    void *object_ptr,
    const void *const *var_args,
    int64_t arg_count,
    void *ret_var) {
    if (!g_rt.object_call || !method_bind || !object_ptr) {
        return (int32_t)GDEXTENSION_CALL_ERROR_INVALID_METHOD;
    }
    GDExtensionCallError err;
    memset(&err, 0, sizeof(err));
    g_rt.object_call(
        method_bind, object_ptr, (const GDExtensionConstVariantPtr *)var_args,
        (GDExtensionInt)arg_count, ret_var, &err);
    return (int32_t)err.error;
}

int32_t gdblood_sys_object_emit_signal(
    void *object_ptr,
    const uint8_t *signal_name, size_t signal_len,
    const void *const *var_args,
    int64_t arg_count) {
    if (!g_rt.mb_object_emit_signal || !g_rt.object_call || !object_ptr || !signal_name ||
        arg_count < 0 || !g_rt.string_name_new_utf8 ||
        !g_rt.from_type[GDEXTENSION_VARIANT_TYPE_STRING_NAME] || !g_rt.variant_new_nil) {
        return (int32_t)GDEXTENSION_CALL_ERROR_INVALID_METHOD;
    }
    gdblood_string_name_t sig_sn = {{0}};
    gdblood_variant_t sig_var = {{0}};
    gdblood_variant_t ret_var = {{0}};
    g_rt.string_name_new_utf8(&sig_sn, (const char *)signal_name, (GDExtensionInt)signal_len);
    g_rt.from_type[GDEXTENSION_VARIANT_TYPE_STRING_NAME](&sig_var, &sig_sn);
    g_rt.variant_new_nil(&ret_var);

    int64_t total = arg_count + 1;
    const void *stack_packed[GDBLOOD_MAX_STAGED_ARGS + 1];
    const void **packed = stack_packed;
    uint8_t heap_allocated = 0;
    if (total > GDBLOOD_MAX_STAGED_ARGS + 1) {
        packed = (const void **)malloc((size_t)total * sizeof(void *));
        if (!packed) {
            gdblood_destroy_variant_safe(&ret_var);
            gdblood_destroy_variant_safe(&sig_var);
            gdblood_destroy_string_name_safe(&sig_sn);
            return (int32_t)GDEXTENSION_CALL_ERROR_INVALID_ARGUMENT;
        }
        heap_allocated = 1;
    }
    packed[0] = &sig_var;
    for (int64_t i = 0; i < arg_count; ++i) {
        packed[i + 1] = var_args[i];
    }

    GDExtensionCallError err;
    memset(&err, 0, sizeof(err));
    g_rt.object_call(
        g_rt.mb_object_emit_signal, object_ptr,
        (const GDExtensionConstVariantPtr *)packed, (GDExtensionInt)total,
        &ret_var, &err);

    if (heap_allocated) {
        free(packed);
    }
    gdblood_destroy_variant_safe(&ret_var);
    gdblood_destroy_variant_safe(&sig_var);
    gdblood_destroy_string_name_safe(&sig_sn);
    return (int32_t)err.error;
}

void gdblood_sys_set_dispatch_callbacks(
    gdblood_create_instance_fn create_cb,
    gdblood_free_instance_fn free_cb,
    gdblood_set_property_fn set_cb,
    gdblood_get_property_fn get_cb,
    gdblood_get_virtual_fn get_virtual_cb,
    gdblood_notification_fn notification_cb,
    gdblood_method_call_fn method_call_cb) {
    g_rt.create_cb = create_cb;
    g_rt.free_cb = free_cb;
    g_rt.set_cb = set_cb;
    g_rt.get_cb = get_cb;
    g_rt.get_virtual_cb = get_virtual_cb;
    g_rt.notification_cb = notification_cb;
    g_rt.method_call_cb = method_call_cb;
}

void gdblood_sys_set_extended_callbacks(
    gdblood_property_can_revert_fn can_revert_cb,
    gdblood_property_get_revert_fn get_revert_cb,
    gdblood_to_string_fn to_string_cb,
    gdblood_reference_fn reference_cb,
    gdblood_unreference_fn unreference_cb,
    gdblood_method_ptrcall_fn method_ptrcall_cb) {
    g_rt.can_revert_cb = can_revert_cb;
    g_rt.get_revert_cb = get_revert_cb;
    g_rt.to_string_cb = to_string_cb;
    g_rt.reference_cb = reference_cb;
    g_rt.unreference_cb = unreference_cb;
    g_rt.method_ptrcall_cb = method_ptrcall_cb;
}

void gdblood_sys_register_class(
    const uint8_t *class_name, size_t class_len,
    const uint8_t *parent_name, size_t parent_len,
    int64_t class_tag,
    uint8_t is_virtual,
    uint8_t is_abstract,
    uint8_t is_exposed,
    uint8_t is_runtime) {
    if (!g_rt.classdb_register_class6 || !g_rt.string_name_new_utf8 || !class_name || !parent_name) {
        return;
    }
    gdblood_string_name_t cls_sn = {{0}};
    gdblood_string_name_t parent_sn = {{0}};
    g_rt.string_name_new_utf8(&cls_sn, (const char *)class_name, (GDExtensionInt)class_len);
    g_rt.string_name_new_utf8(&parent_sn, (const char *)parent_name, (GDExtensionInt)parent_len);

    GDExtensionClassCreationInfo6 info;
    memset(&info, 0, sizeof(info));
    info.is_virtual = is_virtual ? 1 : 0;
    info.is_abstract = is_abstract ? 1 : 0;
    info.is_exposed = is_exposed ? 1 : 0;
    info.is_runtime = is_runtime ? 1 : 0;
    info.set_func = g_rt.set_cb ? gdblood_trampoline_set : NULL;
    info.get_func = g_rt.get_cb ? gdblood_trampoline_get : NULL;
    info.property_can_revert_func = g_rt.can_revert_cb ? gdblood_trampoline_property_can_revert : NULL;
    info.property_get_revert_func = g_rt.get_revert_cb ? gdblood_trampoline_property_get_revert : NULL;
    info.notification_func = g_rt.notification_cb ? gdblood_trampoline_notification : NULL;
    info.to_string_func = g_rt.to_string_cb ? gdblood_trampoline_to_string : NULL;
    info.reference_func = g_rt.reference_cb ? gdblood_trampoline_reference : NULL;
    info.unreference_func = g_rt.unreference_cb ? gdblood_trampoline_unreference : NULL;
    // Godot requires create_instance_func only for concrete classes.
    info.create_instance_func = (!is_virtual && !is_abstract && g_rt.create_cb) ? gdblood_trampoline_create : NULL;
    info.free_instance_func = gdblood_trampoline_free;
    info.get_virtual_func = g_rt.get_virtual_cb ? gdblood_trampoline_get_virtual : NULL;
    info.get_virtual_call_data_func = g_rt.virtual_data_cb;
    info.call_virtual_with_data_func = g_rt.virtual_call_cb;
    info.class_userdata = (void *)(intptr_t)class_tag;

    g_rt.classdb_register_class6(g_rt.library, &cls_sn, &parent_sn, &info);
    gdblood_destroy_string_name_safe(&cls_sn);
    gdblood_destroy_string_name_safe(&parent_sn);
}

void gdblood_sys_unregister_class(const uint8_t *class_name, size_t class_len) {
    if (!g_rt.classdb_unregister_class || !g_rt.string_name_new_utf8 || !class_name) {
        return;
    }
    gdblood_string_name_t cls_sn = {{0}};
    g_rt.string_name_new_utf8(&cls_sn, (const char *)class_name, (GDExtensionInt)class_len);
    g_rt.classdb_unregister_class(g_rt.library, &cls_sn);
    gdblood_destroy_string_name_safe(&cls_sn);
}

static void gdblood_init_property_info(
    GDExtensionPropertyInfo *prop,
    gdblood_string_name_t *name_sn,
    gdblood_string_name_t *class_sn,
    gdblood_string_t *hint_str,
    int32_t variant_type,
    const uint8_t *name, size_t name_len,
    const uint8_t *cls_name, size_t cls_len,
    uint32_t hint,
    const uint8_t *hint_bytes, size_t hint_len,
    uint32_t usage) {
    g_rt.string_name_new_utf8(name_sn, (const char *)(name ? name : (const uint8_t *)""), (GDExtensionInt)name_len);
    g_rt.string_name_new_utf8(class_sn, (const char *)(cls_name ? cls_name : (const uint8_t *)""), (GDExtensionInt)cls_len);
    g_rt.string_new_utf8(hint_str, (const char *)(hint_bytes ? hint_bytes : (const uint8_t *)""), (GDExtensionInt)hint_len);
    prop->type = (GDExtensionVariantType)variant_type;
    prop->name = name_sn;
    prop->class_name = class_sn;
    prop->hint = hint;
    prop->hint_string = hint_str;
    prop->usage = usage;
}

static void gdblood_destroy_property_info(
    gdblood_string_name_t *name_sn,
    gdblood_string_name_t *class_sn,
    gdblood_string_t *hint_str) {
    gdblood_destroy_string_name_safe(name_sn);
    gdblood_destroy_string_name_safe(class_sn);
    gdblood_destroy_string_safe(hint_str);
}

void gdblood_sys_method_spec_begin(
    const uint8_t *class_name, size_t class_len,
    const uint8_t *method_name, size_t method_len,
    int64_t method_tag,
    uint32_t method_flags,
    uint8_t has_return,
    int32_t return_variant_type) {
    gdblood_clear_spec_stage(&g_method_stage);
    g_method_stage.class_len = gdblood_copy_bounded(
        g_method_stage.class_name, sizeof(g_method_stage.class_name), class_name, class_len,
        &g_method_stage.overflowed);
    g_method_stage.member_len = gdblood_copy_bounded(
        g_method_stage.member_name, sizeof(g_method_stage.member_name), method_name, method_len,
        &g_method_stage.overflowed);
    g_method_stage.tag = method_tag;
    g_method_stage.flags = method_flags;
    g_method_stage.has_return = has_return;
    g_method_stage.return_variant_type = return_variant_type;
}

void gdblood_sys_method_spec_set_return_class(const uint8_t *class_name, size_t class_len) {
    g_method_stage.return_class_len = gdblood_copy_bounded(
        g_method_stage.return_class_name, sizeof(g_method_stage.return_class_name),
        class_name, class_len, &g_method_stage.overflowed);
}

void gdblood_sys_method_spec_add_arg_ex(
    const uint8_t *arg_name, size_t arg_len,
    int32_t variant_type,
    const uint8_t *class_name, size_t class_len,
    uint32_t hint,
    const uint8_t *hint_string, size_t hint_len,
    uint32_t usage) {
    if (g_method_stage.arg_count >= GDBLOOD_MAX_STAGED_ARGS) {
        g_method_stage.overflowed = 1;
        return;
    }
    gdblood_staged_arg_t *slot = &g_method_stage.args[g_method_stage.arg_count++];
    slot->name_len = gdblood_copy_bounded(
        slot->name, sizeof(slot->name), arg_name, arg_len, &g_method_stage.overflowed);
    slot->class_len = gdblood_copy_bounded(
        slot->class_name, sizeof(slot->class_name), class_name, class_len, &g_method_stage.overflowed);
    slot->hint_len = gdblood_copy_bounded(
        slot->hint_string, sizeof(slot->hint_string), hint_string, hint_len, &g_method_stage.overflowed);
    slot->variant_type = variant_type;
    slot->hint = hint;
    slot->usage = usage;
}

void gdblood_sys_method_spec_add_arg(
    const uint8_t *arg_name, size_t arg_len,
    int32_t variant_type) {
    gdblood_sys_method_spec_add_arg_ex(
        arg_name, arg_len, variant_type, NULL, 0, 0, NULL, 0, 0);
}

void gdblood_sys_method_spec_add_default_bool(uint8_t value) {
    if (g_method_stage.default_arg_count >= GDBLOOD_MAX_STAGED_ARGS) {
        g_method_stage.overflowed = 1;
        return;
    }
    gdblood_sys_variant_from_bool(&g_method_stage.default_args[g_method_stage.default_arg_count++], value);
}

void gdblood_sys_method_spec_add_default_i64(int64_t value) {
    if (g_method_stage.default_arg_count >= GDBLOOD_MAX_STAGED_ARGS) {
        g_method_stage.overflowed = 1;
        return;
    }
    gdblood_sys_variant_from_i64(&g_method_stage.default_args[g_method_stage.default_arg_count++], value);
}

void gdblood_sys_method_spec_add_default_f64(double value) {
    if (g_method_stage.default_arg_count >= GDBLOOD_MAX_STAGED_ARGS) {
        g_method_stage.overflowed = 1;
        return;
    }
    gdblood_sys_variant_from_f64(&g_method_stage.default_args[g_method_stage.default_arg_count++], value);
}

void gdblood_sys_method_spec_add_default_utf8(const uint8_t *utf8, size_t len) {
    if (g_method_stage.default_arg_count >= GDBLOOD_MAX_STAGED_ARGS) {
        g_method_stage.overflowed = 1;
        return;
    }
    gdblood_sys_string_set_variant(&g_method_stage.default_args[g_method_stage.default_arg_count++], utf8, len);
}

int32_t gdblood_sys_method_spec_commit(void) {
    if (!g_rt.classdb_register_method || !g_rt.string_name_new_utf8) {
        gdblood_clear_spec_stage(&g_method_stage);
        return (int32_t)GDEXTENSION_CALL_ERROR_INVALID_METHOD;
    }
    if (g_method_stage.overflowed) {
        gdblood_report_internal_error(
            "method registration staging overflowed or truncated a name",
            "gdblood_sys_method_spec_commit");
        gdblood_clear_spec_stage(&g_method_stage);
        return (int32_t)GDEXTENSION_CALL_ERROR_TOO_MANY_ARGUMENTS;
    }

    gdblood_string_name_t cls_sn = {{0}};
    gdblood_string_name_t mth_sn = {{0}};
    g_rt.string_name_new_utf8(&cls_sn, g_method_stage.class_name, (GDExtensionInt)g_method_stage.class_len);
    g_rt.string_name_new_utf8(&mth_sn, g_method_stage.member_name, (GDExtensionInt)g_method_stage.member_len);

    GDExtensionPropertyInfo ret_info;
    gdblood_string_name_t ret_name_sn = {{0}};
    gdblood_string_name_t ret_cls_sn = {{0}};
    gdblood_string_t ret_hint_str = {{0}};
    memset(&ret_info, 0, sizeof(ret_info));
    if (g_method_stage.has_return) {
        gdblood_init_property_info(
            &ret_info, &ret_name_sn, &ret_cls_sn, &ret_hint_str,
            g_method_stage.return_variant_type,
            (const uint8_t *)"", 0,
            (const uint8_t *)g_method_stage.return_class_name, g_method_stage.return_class_len,
            0, (const uint8_t *)"", 0, 0);
    }

    uint32_t arg_count = g_method_stage.arg_count;
    GDExtensionPropertyInfo args_info[GDBLOOD_MAX_STAGED_ARGS];
    GDExtensionClassMethodArgumentMetadata args_meta[GDBLOOD_MAX_STAGED_ARGS];
    gdblood_string_name_t arg_name_sns[GDBLOOD_MAX_STAGED_ARGS];
    gdblood_string_name_t arg_cls_sns[GDBLOOD_MAX_STAGED_ARGS];
    gdblood_string_t arg_hint_strs[GDBLOOD_MAX_STAGED_ARGS];
    memset(args_info, 0, sizeof(args_info));

    for (uint32_t i = 0; i < arg_count; ++i) {
        gdblood_staged_arg_t *arg = &g_method_stage.args[i];
        gdblood_init_property_info(
            &args_info[i], &arg_name_sns[i], &arg_cls_sns[i], &arg_hint_strs[i],
            arg->variant_type,
            (const uint8_t *)arg->name, arg->name_len,
            (const uint8_t *)arg->class_name, arg->class_len,
            arg->hint, (const uint8_t *)arg->hint_string, arg->hint_len, arg->usage);
        args_meta[i] = GDEXTENSION_METHOD_ARGUMENT_METADATA_NONE;
    }

    uint32_t def_count = g_method_stage.default_arg_count;
    GDExtensionVariantPtr def_ptrs[GDBLOOD_MAX_STAGED_ARGS];
    for (uint32_t i = 0; i < def_count; ++i) {
        def_ptrs[i] = &g_method_stage.default_args[i];
    }

    GDExtensionClassMethodInfo info;
    memset(&info, 0, sizeof(info));
    info.name = &mth_sn;
    info.method_userdata = (void *)(intptr_t)g_method_stage.tag;
    info.call_func = gdblood_trampoline_method_call;
    info.ptrcall_func = g_rt.method_ptrcall_cb ? gdblood_trampoline_method_ptrcall : NULL;
    info.method_flags = g_method_stage.flags;
    info.has_return_value = g_method_stage.has_return ? 1 : 0;
    info.return_value_info = g_method_stage.has_return ? &ret_info : NULL;
    info.return_value_metadata = GDEXTENSION_METHOD_ARGUMENT_METADATA_NONE;
    info.argument_count = arg_count;
    info.arguments_info = arg_count > 0 ? args_info : NULL;
    info.arguments_metadata = arg_count > 0 ? args_meta : NULL;
    info.default_argument_count = def_count;
    info.default_arguments = def_count > 0 ? def_ptrs : NULL;

    g_rt.classdb_register_method(g_rt.library, &cls_sn, &info);

    for (uint32_t i = 0; i < arg_count; ++i) {
        gdblood_destroy_property_info(&arg_name_sns[i], &arg_cls_sns[i], &arg_hint_strs[i]);
    }
    if (g_method_stage.has_return) {
        gdblood_destroy_property_info(&ret_name_sn, &ret_cls_sn, &ret_hint_str);
    }
    gdblood_destroy_string_name_safe(&cls_sn);
    gdblood_destroy_string_name_safe(&mth_sn);
    gdblood_clear_spec_stage(&g_method_stage);
    return (int32_t)GDEXTENSION_CALL_OK;
}

void gdblood_sys_register_property(
    const uint8_t *class_name, size_t class_len,
    const uint8_t *prop_name, size_t prop_len,
    int32_t variant_type,
    uint32_t hint,
    const uint8_t *hint_string, size_t hint_len,
    uint32_t usage,
    const uint8_t *setter_name, size_t setter_len,
    const uint8_t *getter_name, size_t getter_len) {
    if (!g_rt.classdb_register_property || !g_rt.string_name_new_utf8 || !class_name || !prop_name) {
        return;
    }
    gdblood_string_name_t cls_sn = {{0}};
    gdblood_string_name_t setter_sn = {{0}};
    gdblood_string_name_t getter_sn = {{0}};
    gdblood_string_name_t prop_name_sn = {{0}};
    gdblood_string_name_t prop_cls_sn = {{0}};
    gdblood_string_t prop_hint_str = {{0}};
    GDExtensionPropertyInfo info;
    memset(&info, 0, sizeof(info));

    g_rt.string_name_new_utf8(&cls_sn, (const char *)class_name, (GDExtensionInt)class_len);
    g_rt.string_name_new_utf8(&setter_sn, (const char *)(setter_name ? setter_name : (const uint8_t *)""), (GDExtensionInt)setter_len);
    g_rt.string_name_new_utf8(&getter_sn, (const char *)(getter_name ? getter_name : (const uint8_t *)""), (GDExtensionInt)getter_len);
    gdblood_init_property_info(
        &info, &prop_name_sn, &prop_cls_sn, &prop_hint_str,
        variant_type, prop_name, prop_len, (const uint8_t *)"", 0, hint, hint_string, hint_len, usage);

    g_rt.classdb_register_property(g_rt.library, &cls_sn, &info, &setter_sn, &getter_sn);

    gdblood_destroy_property_info(&prop_name_sn, &prop_cls_sn, &prop_hint_str);
    gdblood_destroy_string_name_safe(&cls_sn);
    gdblood_destroy_string_name_safe(&setter_sn);
    gdblood_destroy_string_name_safe(&getter_sn);
}

void gdblood_sys_signal_spec_begin(
    const uint8_t *class_name, size_t class_len,
    const uint8_t *signal_name, size_t signal_len) {
    gdblood_clear_spec_stage(&g_signal_stage);
    g_signal_stage.class_len = gdblood_copy_bounded(
        g_signal_stage.class_name, sizeof(g_signal_stage.class_name), class_name, class_len,
        &g_signal_stage.overflowed);
    g_signal_stage.member_len = gdblood_copy_bounded(
        g_signal_stage.member_name, sizeof(g_signal_stage.member_name), signal_name, signal_len,
        &g_signal_stage.overflowed);
}

void gdblood_sys_signal_spec_add_arg(
    const uint8_t *arg_name, size_t arg_len,
    int32_t variant_type) {
    if (g_signal_stage.arg_count >= GDBLOOD_MAX_STAGED_ARGS) {
        g_signal_stage.overflowed = 1;
        return;
    }
    gdblood_staged_arg_t *slot = &g_signal_stage.args[g_signal_stage.arg_count++];
    slot->name_len = gdblood_copy_bounded(
        slot->name, sizeof(slot->name), arg_name, arg_len, &g_signal_stage.overflowed);
    slot->variant_type = variant_type;
}

int32_t gdblood_sys_signal_spec_commit(void) {
    if (!g_rt.classdb_register_signal || !g_rt.string_name_new_utf8) {
        gdblood_clear_spec_stage(&g_signal_stage);
        return (int32_t)GDEXTENSION_CALL_ERROR_INVALID_METHOD;
    }
    if (g_signal_stage.overflowed) {
        gdblood_report_internal_error(
            "signal registration staging overflowed or truncated a name",
            "gdblood_sys_signal_spec_commit");
        gdblood_clear_spec_stage(&g_signal_stage);
        return (int32_t)GDEXTENSION_CALL_ERROR_TOO_MANY_ARGUMENTS;
    }

    gdblood_string_name_t cls_sn = {{0}};
    gdblood_string_name_t sig_sn = {{0}};
    g_rt.string_name_new_utf8(&cls_sn, g_signal_stage.class_name, (GDExtensionInt)g_signal_stage.class_len);
    g_rt.string_name_new_utf8(&sig_sn, g_signal_stage.member_name, (GDExtensionInt)g_signal_stage.member_len);

    uint32_t arg_count = g_signal_stage.arg_count;
    GDExtensionPropertyInfo args_info[GDBLOOD_MAX_STAGED_ARGS];
    gdblood_string_name_t arg_name_sns[GDBLOOD_MAX_STAGED_ARGS];
    gdblood_string_name_t arg_cls_sns[GDBLOOD_MAX_STAGED_ARGS];
    gdblood_string_t arg_hint_strs[GDBLOOD_MAX_STAGED_ARGS];
    memset(args_info, 0, sizeof(args_info));

    for (uint32_t i = 0; i < arg_count; ++i) {
        gdblood_staged_arg_t *arg = &g_signal_stage.args[i];
        gdblood_init_property_info(
            &args_info[i], &arg_name_sns[i], &arg_cls_sns[i], &arg_hint_strs[i],
            arg->variant_type, (const uint8_t *)arg->name, arg->name_len,
            (const uint8_t *)"", 0, 0, (const uint8_t *)"", 0, 0);
    }

    g_rt.classdb_register_signal(
        g_rt.library, &cls_sn, &sig_sn, arg_count > 0 ? args_info : NULL, (GDExtensionInt)arg_count);

    for (uint32_t i = 0; i < arg_count; ++i) {
        gdblood_destroy_property_info(&arg_name_sns[i], &arg_cls_sns[i], &arg_hint_strs[i]);
    }
    gdblood_destroy_string_name_safe(&cls_sn);
    gdblood_destroy_string_name_safe(&sig_sn);
    gdblood_clear_spec_stage(&g_signal_stage);
    return (int32_t)GDEXTENSION_CALL_OK;
}

void gdblood_sys_emit_signal_begin(
    void *object_ptr,
    const uint8_t *signal_name, size_t signal_len) {
    gdblood_clear_emit_stage();
    g_emit_stage.object_ptr = object_ptr;
    g_emit_stage.signal_len = gdblood_copy_bounded(
        g_emit_stage.signal_name, sizeof(g_emit_stage.signal_name), signal_name, signal_len,
        &g_emit_stage.overflowed);
}

void gdblood_sys_emit_signal_push_bool(uint8_t value) {
    if (g_emit_stage.arg_count >= GDBLOOD_MAX_STAGED_ARGS) {
        g_emit_stage.overflowed = 1;
        return;
    }
    gdblood_sys_variant_from_bool(&g_emit_stage.args[g_emit_stage.arg_count++], value);
}

void gdblood_sys_emit_signal_push_i64(int64_t value) {
    if (g_emit_stage.arg_count >= GDBLOOD_MAX_STAGED_ARGS) {
        g_emit_stage.overflowed = 1;
        return;
    }
    gdblood_sys_variant_from_i64(&g_emit_stage.args[g_emit_stage.arg_count++], value);
}

void gdblood_sys_emit_signal_push_f64(double value) {
    if (g_emit_stage.arg_count >= GDBLOOD_MAX_STAGED_ARGS) {
        g_emit_stage.overflowed = 1;
        return;
    }
    gdblood_sys_variant_from_f64(&g_emit_stage.args[g_emit_stage.arg_count++], value);
}

void gdblood_sys_emit_signal_push_utf8(const uint8_t *utf8, size_t len) {
    if (g_emit_stage.arg_count >= GDBLOOD_MAX_STAGED_ARGS) {
        g_emit_stage.overflowed = 1;
        return;
    }
    gdblood_sys_string_set_variant(&g_emit_stage.args[g_emit_stage.arg_count++], utf8, len);
}

void gdblood_sys_emit_signal_push_vector2(float x, float y) {
    if (g_emit_stage.arg_count >= GDBLOOD_MAX_STAGED_ARGS) {
        g_emit_stage.overflowed = 1;
        return;
    }
    gdblood_sys_variant_from_vector2(&g_emit_stage.args[g_emit_stage.arg_count++], x, y);
}

void gdblood_sys_emit_signal_push_vector3(float x, float y, float z) {
    if (g_emit_stage.arg_count >= GDBLOOD_MAX_STAGED_ARGS) {
        g_emit_stage.overflowed = 1;
        return;
    }
    gdblood_sys_variant_from_vector3(&g_emit_stage.args[g_emit_stage.arg_count++], x, y, z);
}

void gdblood_sys_emit_signal_push_color(float r, float g, float b, float a) {
    if (g_emit_stage.arg_count >= GDBLOOD_MAX_STAGED_ARGS) {
        g_emit_stage.overflowed = 1;
        return;
    }
    gdblood_sys_variant_from_color(&g_emit_stage.args[g_emit_stage.arg_count++], r, g, b, a);
}

void gdblood_sys_emit_signal_push_object(void *object_ptr) {
    if (g_emit_stage.arg_count >= GDBLOOD_MAX_STAGED_ARGS) {
        g_emit_stage.overflowed = 1;
        return;
    }
    gdblood_sys_variant_from_object(&g_emit_stage.args[g_emit_stage.arg_count++], object_ptr);
}

static int32_t gdblood_send_signal(gdblood_emit_stage_t *stage) {
    gdblood_check_state_released();
    const void *var_ptrs[GDBLOOD_MAX_STAGED_ARGS];
    for (int64_t i = 0; i < stage->arg_count; ++i) {
        var_ptrs[i] = &stage->args[i];
    }
    int32_t rc = gdblood_sys_object_emit_signal(
        stage->object_ptr,
        (const uint8_t *)stage->signal_name, stage->signal_len,
        var_ptrs, stage->arg_count);
    gdblood_clear_emit_args(stage);
    return rc;
}

int32_t gdblood_sys_emit_signal_commit(void) {
    if (g_emit_stage.overflowed) {
        gdblood_report_internal_error(
            "emit_signal staging overflowed or truncated signal name",
            "gdblood_sys_emit_signal_commit");
        gdblood_clear_emit_stage();
        return (int32_t)GDEXTENSION_CALL_ERROR_TOO_MANY_ARGUMENTS;
    }
    // Detach the stage first: a signal handler can run Blood code that emits its own signal.
    gdblood_emit_stage_t stage = g_emit_stage;
    memset(&g_emit_stage, 0, sizeof(g_emit_stage));
    return gdblood_send_signal(&stage);
}

void gdblood_sys_string_set_variant(void *out_var, const uint8_t *utf8, size_t len) {
    if (!out_var || !g_rt.string_new_utf8 || !g_rt.from_type[GDEXTENSION_VARIANT_TYPE_STRING]) {
        return;
    }
    gdblood_string_t str = {{0}};
    g_rt.string_new_utf8(&str, (const char *)(utf8 ? utf8 : (const uint8_t *)""), (GDExtensionInt)len);
    g_rt.from_type[GDEXTENSION_VARIANT_TYPE_STRING](out_var, &str);
    gdblood_destroy_string_safe(&str);
}

static const gdblood_string_name_t *gdblood_intern_string_name(const uint8_t *utf8, size_t len) {
    if (!utf8 || len >= GDBLOOD_MAX_NAME_BYTES || !g_rt.string_name_new_utf8) {
        return NULL;
    }
    gdblood_sync_thread_caches();
    uint64_t slot = gdblood_hash_bytes(utf8, len, 0) % GDBLOOD_STRING_NAME_CACHE_CAP;
    for (size_t probe = 0; probe < GDBLOOD_STRING_NAME_CACHE_CAP; ++probe) {
        gdblood_sn_cache_entry_t *e = &g_sn_cache.entries[(slot + probe) % GDBLOOD_STRING_NAME_CACHE_CAP];
        if (!e->occupied) {
            e->occupied = 1;
            e->len = len;
            if (len > 0) {
                memcpy(e->text, utf8, len);
            }
            e->text[len] = '\0';
            g_rt.string_name_new_utf8(&e->sn, e->text, (GDExtensionInt)len);
            g_sn_cache.count++;
            return &e->sn;
        }
        if (e->len == len && (len == 0 || memcmp(e->text, utf8, len) == 0)) {
            return &e->sn;
        }
    }
    return NULL;
}

int32_t gdblood_sys_string_name_equals_utf8(const void *sn_ptr, const uint8_t *utf8, size_t len) {
    if (!sn_ptr) {
        return 0;
    }
    const gdblood_string_name_t *cached = gdblood_intern_string_name(utf8, len);
    if (cached) {
        return memcmp(sn_ptr, cached, sizeof(gdblood_string_name_t)) == 0 ? 1 : 0;
    }
    int64_t sn_len = gdblood_sys_string_name_to_utf8_len(sn_ptr);
    if (sn_len < 0 || (size_t)sn_len != len) {
        return 0;
    }
    if (len == 0) {
        return 1;
    }
    uint8_t stack_buf[256];
    uint8_t *buf = stack_buf;
    uint8_t heap = 0;
    if (len > sizeof(stack_buf)) {
        buf = (uint8_t *)malloc(len);
        if (!buf) {
            return 0;
        }
        heap = 1;
    }
    gdblood_sys_string_name_to_utf8_copy(sn_ptr, buf, len);
    int32_t eq = (memcmp(buf, utf8, len) == 0) ? 1 : 0;
    if (heap) {
        free(buf);
    }
    return eq;
}

const void *gdblood_sys_ptr_array_get(const void *const *arr, int64_t index) {
    return (arr && index >= 0) ? arr[index] : NULL;
}

double gdblood_sys_deref_f64(const void *ptr) {
    double value = 0.0;
    if (ptr) {
        memcpy(&value, ptr, sizeof(value));
    }
    return value;
}

int64_t gdblood_sys_deref_i64(const void *ptr) {
    int64_t value = 0;
    if (ptr) {
        memcpy(&value, ptr, sizeof(value));
    }
    return value;
}

uint8_t gdblood_sys_deref_u8(const void *ptr) {
    uint8_t value = 0;
    if (ptr) {
        memcpy(&value, ptr, sizeof(value));
    }
    return value;
}

void gdblood_sys_write_f64(void *ptr, double value) {
    if (ptr) {
        memcpy(ptr, &value, sizeof(value));
    }
}

void gdblood_sys_write_i64(void *ptr, int64_t value) {
    if (ptr) {
        memcpy(ptr, &value, sizeof(value));
    }
}

void gdblood_sys_write_u8(void *ptr, uint8_t value) {
    if (ptr) {
        memcpy(ptr, &value, sizeof(value));
    }
}

void *gdblood_sys_slot_read_ptr(const void *base, size_t byte_offset) {
    void *value = NULL;
    if (base) {
        memcpy(&value, (const uint8_t *)base + byte_offset, sizeof(value));
    }
    return value;
}

void gdblood_sys_slot_write_ptr(void *base, size_t byte_offset, void *value) {
    if (base) {
        memcpy((uint8_t *)base + byte_offset, &value, sizeof(value));
    }
}

double gdblood_sys_slot_read_f64(const void *base, size_t byte_offset) {
    double value = 0.0;
    if (base) {
        memcpy(&value, (const uint8_t *)base + byte_offset, sizeof(value));
    }
    return value;
}

void gdblood_sys_slot_write_f64(void *base, size_t byte_offset, double value) {
    if (base) {
        memcpy((uint8_t *)base + byte_offset, &value, sizeof(value));
    }
}

int64_t gdblood_sys_slot_read_i64(const void *base, size_t byte_offset) {
    int64_t value = 0;
    if (base) {
        memcpy(&value, (const uint8_t *)base + byte_offset, sizeof(value));
    }
    return value;
}

void gdblood_sys_slot_write_i64(void *base, size_t byte_offset, int64_t value) {
    if (base) {
        memcpy((uint8_t *)base + byte_offset, &value, sizeof(value));
    }
}

uint8_t gdblood_sys_slot_read_u8(const void *base, size_t byte_offset) {
    uint8_t value = 0;
    if (base) {
        memcpy(&value, (const uint8_t *)base + byte_offset, sizeof(value));
    }
    return value;
}

void gdblood_sys_slot_write_u8(void *base, size_t byte_offset, uint8_t value) {
    if (base) {
        memcpy((uint8_t *)base + byte_offset, &value, sizeof(value));
    }
}

// ---------------------------------------------------------------------------
// Classes written in Blood
//
// Every Godot callback arrives here and is forwarded to one Blood export,
// `gdblood_dispatch(event, class_id, member, instance)`, defined by the
// `gdblood_entry.blood` file each extension carries. Its parameters are plain
// integers; arguments, return values and the object being constructed are read
// through the current frame, so no raw Godot pointer reaches extension code.
// ---------------------------------------------------------------------------

// Weak, because packages that only test or generate code link this file without an extension.
extern int64_t gdblood_dispatch(int32_t event, int64_t class_id, int64_t member, uint64_t instance)
    __attribute__((weak));
// Blood's runtime turns a trap (failed assert, bad index, overflow) inside an export into a zero
// result plus this record, so one broken method does not take the engine down.
extern int32_t blood_cdylib_last_trap(void) __attribute__((weak));
extern const char *blood_last_trap_msg(void) __attribute__((weak));

typedef struct {
    int64_t class_id;
    uint64_t handle;  // Generation-checked handle of the Blood struct.
    uint8_t broken;   // A trap lost the struct.
} gdblood_instance_t;

typedef struct gdblood_frame {
    struct gdblood_frame *prev;
    gdblood_instance_t *instance;
    int32_t event;
    int64_t class_id;
    int64_t member;
    void *object;
    const void *const *args;
    int64_t arg_count;
    uint8_t typed;  // Arguments and result are raw typed values, not Variants.
    void *ret;
    int32_t result_type;  // Declared, until a result is written.
    const void *virtual_name;
    uint32_t virtual_hash;
    int32_t error;
    char *text;  // Why the callback is about to trap, or the name Blood was asked for.
} gdblood_frame_t;

typedef struct {
    char *name;
    size_t name_len;
    char *parent;
    size_t parent_len;
} gdblood_class_t;

typedef struct {
    uint64_t handle;
    uint8_t freed;  // Godot freed the object while its state was out.
} gdblood_held_t;

static _Thread_local gdblood_frame_t *g_frame;
static _Thread_local gdblood_held_t *g_held;
static _Thread_local size_t g_held_cap;
static gdblood_class_t g_classes[GDBLOOD_MAX_CLASSES];
static atomic_int_fast64_t g_live_instances;

// States a trap lost. Their boxes stay checked out for good, which would otherwise look like
// another thread using them.
static atomic_flag g_lost_lock = ATOMIC_FLAG_INIT;
static uint64_t *g_lost;
static size_t g_lost_count;
static size_t g_lost_cap;

static void gdblood_yield(void) {
#ifdef _WIN32
    SwitchToThread();
#else
    sched_yield();
#endif
}

static void gdblood_lost_add(uint64_t handle) {
    while (atomic_flag_test_and_set_explicit(&g_lost_lock, memory_order_acquire)) {
        gdblood_yield();
    }
    if (g_lost_count == g_lost_cap) {
        size_t cap = g_lost_cap ? g_lost_cap * 2 : 16;
        uint64_t *grown = (uint64_t *)realloc(g_lost, cap * sizeof(*grown));
        if (grown) {
            g_lost = grown;
            g_lost_cap = cap;
        }
    }
    if (g_lost_count < g_lost_cap) {
        g_lost[g_lost_count++] = handle;
    }
    atomic_flag_clear_explicit(&g_lost_lock, memory_order_release);
}

static uint8_t gdblood_lost_find(uint64_t handle, uint8_t forget) {
    uint8_t found = 0;
    while (atomic_flag_test_and_set_explicit(&g_lost_lock, memory_order_acquire)) {
        gdblood_yield();
    }
    for (size_t i = 0; i < g_lost_count && !found; ++i) {
        if (g_lost[i] == handle) {
            found = 1;
            if (forget) {
                g_lost[i] = g_lost[--g_lost_count];
            }
        }
    }
    atomic_flag_clear_explicit(&g_lost_lock, memory_order_release);
    return found;
}

// Reports `message` against "Class.member", asking Blood for the member's name.
static void gdblood_report_in_frame(const char *message, const gdblood_frame_t *frame) {
    if (!g_rt.print_error) {
        return;
    }
    const char *class_name =
        frame && frame->class_id > 0 && frame->class_id < GDBLOOD_MAX_CLASSES
        ? g_classes[frame->class_id].name : NULL;
    if (!class_name) {
        g_rt.print_error(message, "gdblood extension", "gdblood", 0, 0);
        return;
    }
    gdblood_frame_t asking = {0};
    if (frame->event == GDBLOOD_EVENT_CALL) {
        asking.prev = g_frame;
        g_frame = &asking;
        gdblood_dispatch(GDBLOOD_EVENT_DESCRIBE, frame->class_id, frame->member, 0);
        g_frame = asking.prev;
    }
    char function[2 * GDBLOOD_MAX_NAME_BYTES];
    snprintf(function, sizeof(function), asking.text ? "%s.%s" : "%s", class_name, asking.text);
    g_rt.print_error(message, function, "gdblood", 0, 0);
    free(asking.text);
}

static void gdblood_report_engine_call_in_closure(void) {
    gdblood_report_in_frame(
        "engine call inside `read` or `edit`: Godot may call this object back while its state is "
        "out, and that call would fail. Return what you need from the closure and call the engine "
        "after it.",
        g_frame);
}

// A typed GDScript variable trusts the declared type, so a call that failed half way must still
// return a value of that type: zero, or empty.
static void gdblood_return_zero(gdblood_frame_t *frame);

static int64_t gdblood_run_frame(
    gdblood_frame_t *frame, int32_t event, int64_t class_id, int64_t member) {
    uint64_t handle = frame->instance ? frame->instance->handle : 0;
    size_t outer_base = g_held_base;
    frame->event = event;
    frame->class_id = class_id;
    frame->member = member;
    frame->prev = g_frame;
    g_frame = frame;
    g_held_base = g_held_count;
    int64_t result = gdblood_dispatch(event, class_id, member, handle);
    g_frame = frame->prev;

    if (blood_cdylib_last_trap && blood_last_trap_msg && blood_cdylib_last_trap()) {
        result = 0;
        while (g_held_count > g_held_base) {
            uint64_t lost = g_held[--g_held_count].handle;
            gdblood_lost_add(lost);
            if (frame->instance && lost == handle) {
                frame->instance->broken = 1;
            }
        }
        g_held_base = outer_base;
        // Asking Blood for the member's name replaces the trap message.
        const char *trap = blood_last_trap_msg();
        char *message = frame->text ? NULL : gdblood_dup_cstr((const uint8_t *)trap, strlen(trap));
        gdblood_report_in_frame(
            frame->text ? frame->text : message ? message : "trap", frame);
        free(message);
    }
    g_held_base = outer_base;
    if (frame->result_type != GDEXTENSION_VARIANT_TYPE_NIL) {
        gdblood_return_zero(frame);
    }
    free(frame->text);
    frame->text = NULL;
    return result;
}

static void gdblood_blood_init_level(int32_t level) {
    if (level == GDEXTENSION_INITIALIZATION_SCENE) {
        gdblood_frame_t frame = {0};
        gdblood_run_frame(&frame, GDBLOOD_EVENT_LOAD, 0, 0);
    }
}

static void gdblood_blood_deinit_level(int32_t level) {
    if (level != GDEXTENSION_INITIALIZATION_SCENE) {
        return;
    }
    int64_t live = gdblood_sys_live_instances();
    if (live > 0 && g_rt.print_warning) {
        char text[96];
        snprintf(text, sizeof(text), "%lld Blood object(s) were never freed", (long long)live);
        g_rt.print_warning(text, "gdblood", "gdextension_dispatch.c", 0, 0);
    }
    gdblood_frame_t frame = {0};
    gdblood_run_frame(&frame, GDBLOOD_EVENT_UNLOAD, 0, 0);
    for (int i = 0; i < GDBLOOD_MAX_CLASSES; ++i) {
        free(g_classes[i].name);
        free(g_classes[i].parent);
    }
    memset(g_classes, 0, sizeof(g_classes));
}

static void *gdblood_blood_create(int64_t class_id, uint8_t notify_postinitialize) {
    if (class_id <= 0 || class_id >= GDBLOOD_MAX_CLASSES || !g_classes[class_id].name) {
        return NULL;
    }
    const gdblood_class_t *cls = &g_classes[class_id];
    void *object = gdblood_sys_construct_object((const uint8_t *)cls->parent, cls->parent_len);
    gdblood_instance_t *instance = (gdblood_instance_t *)gdblood_sys_mem_alloc(sizeof(*instance));
    if (!object || !instance) {
        gdblood_sys_object_destroy(object);
        gdblood_sys_mem_free(instance);
        return NULL;
    }
    gdblood_frame_t frame = {0};
    frame.object = object;
    int64_t handle = gdblood_run_frame(&frame, GDBLOOD_EVENT_CREATE, class_id, 0);
    if (handle == 0) {
        gdblood_sys_object_destroy(object);
        gdblood_sys_mem_free(instance);
        return NULL;
    }
    instance->class_id = class_id;
    instance->handle = (uint64_t)handle;
    instance->broken = 0;
    atomic_fetch_add(&g_live_instances, 1);
    gdblood_sys_object_set_instance(object, (const uint8_t *)cls->name, cls->name_len, instance);
    if (notify_postinitialize) {
        // Godot leaves this to the extension; Control and others finish their setup in it.
        void *notification = gdblood_sys_get_method_bind(
            (const uint8_t *)"Object", 6, (const uint8_t *)"notification", 12,
            GDBLOOD_HASH_OBJECT_NOTIFICATION);
        // This call cannot reach the object whose method is constructing this one.
        size_t outer_base = g_held_base;
        g_held_base = g_held_count;
        gdblood_sys_ptrcall_begin(notification, object);
        gdblood_sys_ptrcall_push_i64(0);  // Object.NOTIFICATION_POSTINITIALIZE
        gdblood_sys_ptrcall_push_bool(0);
        gdblood_sys_ptrcall_commit_void();
        g_held_base = outer_base;
    }
    return object;
}

static void gdblood_blood_free(int64_t class_id, void *instance_ptr) {
    gdblood_instance_t *instance = (gdblood_instance_t *)instance_ptr;
    if (!instance) {
        return;
    }
    gdblood_frame_t frame = {0};
    frame.instance = instance;
    gdblood_run_frame(&frame, GDBLOOD_EVENT_FREE, class_id, 0);
    gdblood_lost_find(instance->handle, 1);
    // A method can free its own object; its frame must not touch the record afterwards.
    for (gdblood_frame_t *outer = g_frame; outer; outer = outer->prev) {
        if (outer->instance == instance) {
            outer->instance = NULL;
        }
    }
    gdblood_sys_mem_free(instance);
    atomic_fetch_sub(&g_live_instances, 1);
}

static void *gdblood_blood_find_virtual(
    void *class_userdata, GDExtensionConstStringNamePtr name, uint32_t hash) {
    gdblood_frame_t frame = {0};
    frame.virtual_name = name;
    frame.virtual_hash = hash;
    int64_t member = gdblood_run_frame(
        &frame, GDBLOOD_EVENT_FIND_VIRTUAL, (int64_t)(intptr_t)class_userdata, 0);
    return (void *)(intptr_t)member;
}

static void gdblood_blood_call_virtual(
    GDExtensionClassInstancePtr instance_ptr, GDExtensionConstStringNamePtr name,
    void *member, const GDExtensionConstTypePtr *args, GDExtensionTypePtr ret) {
    (void)name;
    gdblood_instance_t *instance = (gdblood_instance_t *)instance_ptr;
    // The trap was reported when it happened; do not repeat it every frame.
    if (!instance || instance->broken) {
        return;
    }
    gdblood_frame_t frame = {0};
    frame.instance = instance;
    frame.args = (const void *const *)args;
    frame.arg_count = GDBLOOD_MAX_STAGED_ARGS;  // Godot does not say; the virtual's hash fixes it.
    frame.typed = 1;
    frame.ret = ret;
    gdblood_run_frame(&frame, GDBLOOD_EVENT_CALL, instance->class_id, (int64_t)(intptr_t)member);
}

static int32_t gdblood_blood_call(
    int64_t member, void *instance_ptr, const void *const *args, int64_t arg_count, void *ret) {
    gdblood_instance_t *instance = (gdblood_instance_t *)instance_ptr;
    if (!instance) {
        return (int32_t)GDEXTENSION_CALL_ERROR_INSTANCE_IS_NULL;
    }
    gdblood_frame_t frame = {0};
    frame.instance = instance;
    frame.args = args;
    frame.arg_count = arg_count;
    frame.ret = ret;
    gdblood_run_frame(&frame, GDBLOOD_EVENT_CALL, instance->class_id, member);
    return frame.error;
}

static void gdblood_blood_ptrcall(
    int64_t member, void *instance_ptr, const void *const *args, void *ret) {
    gdblood_instance_t *instance = (gdblood_instance_t *)instance_ptr;
    if (!instance) {
        return;
    }
    gdblood_frame_t frame = {0};
    frame.instance = instance;
    frame.args = args;
    frame.arg_count = GDBLOOD_MAX_STAGED_ARGS;  // The caller checked the count against the signature.
    frame.typed = 1;
    frame.ret = ret;
    int64_t class_id = instance->class_id;
    gdblood_run_frame(&frame, GDBLOOD_EVENT_CALL, class_id, member);
    // A typed call cannot return an error, so Godot would carry on with the zero result.
    if (frame.error != GDEXTENSION_CALL_OK && g_rt.print_error) {
        char text[96];
        snprintf(text, sizeof(text), "argument %d does not fit the method's type, so the method did not run",
            (int)g_call_error_argument + 1);
        g_rt.print_error(text, g_classes[class_id].name, "gdblood", 0, 0);
    }
}

uint8_t gdblood_sys_library_init(void *get_proc_address, void *library, void *r_initialization) {
    if (!gdblood_dispatch) {
        return 0;
    }
    if (!gdblood_sys_init(
            get_proc_address, library, r_initialization, GDEXTENSION_INITIALIZATION_SCENE,
            gdblood_blood_init_level, gdblood_blood_deinit_level)) {
        return 0;
    }
    gdblood_sys_set_dispatch_callbacks(
        gdblood_blood_create, gdblood_blood_free, NULL, NULL, NULL, NULL, gdblood_blood_call);
    gdblood_sys_set_extended_callbacks(NULL, NULL, NULL, NULL, NULL, gdblood_blood_ptrcall);
    g_rt.virtual_data_cb = gdblood_blood_find_virtual;
    g_rt.virtual_call_cb = gdblood_blood_call_virtual;
    return 1;
}

static uint8_t gdblood_class_exists(const uint8_t *class_name, size_t class_len) {
    void *class_db = gdblood_sys_get_singleton((const uint8_t *)"ClassDB", 7);
    void *class_exists = gdblood_sys_get_method_bind(
        (const uint8_t *)"ClassDB", 7, (const uint8_t *)"class_exists", 12, GDBLOOD_HASH_CLASSDB_CLASS_EXISTS);
    if (!class_db || !class_exists) {
        return 0;
    }
    gdblood_sys_ptrcall_begin(class_exists, class_db);
    gdblood_sys_ptrcall_push_string_name_utf8(class_name, class_len);
    return gdblood_sys_ptrcall_commit_bool();
}

uint8_t gdblood_sys_register_blood_class(
    int64_t class_id,
    const uint8_t *class_name, size_t class_len,
    const uint8_t *parent_name, size_t parent_len) {
    if (class_id <= 0 || class_id >= GDBLOOD_MAX_CLASSES) {
        gdblood_report_internal_error("too many classes in one extension", "gdblood_sys_register_blood_class");
        return 0;
    }
    // Godot would refuse the class but still add its methods to the one that has the name, whose
    // instances belong to a different struct.
    if (gdblood_class_exists(class_name, class_len)) {
        char text[GDBLOOD_MAX_NAME_BYTES + 96];
        snprintf(text, sizeof(text), "cannot register `%.*s`: Godot already has a class with that name",
            (int)(class_len < GDBLOOD_MAX_NAME_BYTES ? class_len : GDBLOOD_MAX_NAME_BYTES), (const char *)class_name);
        gdblood_report_internal_error(text, "gdblood_sys_register_blood_class");
        return 0;
    }
    gdblood_class_t *cls = &g_classes[class_id];
    cls->name = gdblood_dup_cstr(class_name, class_len);
    cls->name_len = class_len;
    cls->parent = gdblood_dup_cstr(parent_name, parent_len);
    cls->parent_len = parent_len;
    if (!cls->name || !cls->parent) {
        return 0;
    }
    gdblood_sys_register_class(class_name, class_len, parent_name, parent_len, class_id, 0, 0, 1, 0);
    return 1;
}

void gdblood_sys_unregister_blood_class(int64_t class_id) {
    if (class_id > 0 && class_id < GDBLOOD_MAX_CLASSES && g_classes[class_id].name) {
        gdblood_sys_unregister_class((const uint8_t *)g_classes[class_id].name, g_classes[class_id].name_len);
    }
}

int64_t gdblood_sys_live_instances(void) {
    return (int64_t)atomic_load(&g_live_instances);
}

void *gdblood_sys_frame_object(void) {
    return g_frame ? g_frame->object : NULL;
}

void gdblood_sys_frame_explain(const uint8_t *utf8, size_t len) {
    if (g_frame) {
        free(g_frame->text);
        g_frame->text = gdblood_dup_cstr(utf8, len);
    }
}

void gdblood_sys_state_hold(uint64_t handle) {
    if (g_held_count == g_held_cap) {
        size_t cap = g_held_cap ? g_held_cap * 2 : 16;
        gdblood_held_t *grown = (gdblood_held_t *)realloc(g_held, cap * sizeof(*grown));
        if (!grown) {
            abort();  // Forgetting a held state could free it while it is in use.
        }
        g_held = grown;
        g_held_cap = cap;
    }
    g_held[g_held_count++] = (gdblood_held_t){handle, 0};
}

uint8_t gdblood_sys_state_release(void) {
    return g_held_count > 0 ? g_held[--g_held_count].freed : 0;
}

int32_t gdblood_sys_state_conflict(uint64_t handle) {
    for (size_t i = g_held_count; i > 0; --i) {
        if (g_held[i - 1].handle == handle) {
            if (g_frame && g_frame->event == GDBLOOD_EVENT_FREE) {
                g_held[i - 1].freed = 1;
            }
            return GDBLOOD_STATE_HELD_HERE;
        }
    }
    if (gdblood_lost_find(handle, 0)) {
        if (g_frame && g_frame->instance && g_frame->instance->handle == handle) {
            g_frame->instance->broken = 1;
        }
        return GDBLOOD_STATE_LOST;
    }
    gdblood_yield();
    return GDBLOOD_STATE_HELD_ELSEWHERE;
}

const void *gdblood_sys_frame_virtual_name(void) {
    return g_frame ? g_frame->virtual_name : NULL;
}

uint32_t gdblood_sys_frame_virtual_hash(void) {
    return g_frame ? g_frame->virtual_hash : 0;
}

void gdblood_sys_frame_fail(int32_t error, int32_t argument, int32_t expected) {
    if (g_frame) {
        g_frame->error = error;
        g_call_error_argument = argument;
        g_call_error_expected = expected;
    }
}

uint8_t gdblood_sys_frame_begin_call(int64_t count, int32_t result_type) {
    if (!g_frame) {
        return 0;
    }
    g_frame->result_type = result_type;
    if (g_frame->typed || g_frame->arg_count == count) {
        return 1;
    }
    gdblood_sys_frame_fail(
        g_frame->arg_count < count
            ? GDEXTENSION_CALL_ERROR_TOO_FEW_ARGUMENTS : GDEXTENSION_CALL_ERROR_TOO_MANY_ARGUMENTS,
        (int32_t)count, (int32_t)count);
    return 0;
}

static uint8_t gdblood_is_number(int32_t type) {
    return type == GDEXTENSION_VARIANT_TYPE_BOOL || type == GDEXTENSION_VARIANT_TYPE_INT ||
        type == GDEXTENSION_VARIANT_TYPE_FLOAT;
}

static uint8_t gdblood_is_text(int32_t type) {
    return type == GDEXTENSION_VARIANT_TYPE_STRING || type == GDEXTENSION_VARIANT_TYPE_STRING_NAME ||
        type == GDEXTENSION_VARIANT_TYPE_NODE_PATH;
}

uint8_t gdblood_sys_frame_arg_is(int64_t index, int32_t wanted) {
    if (!g_frame || !g_frame->args || index < 0 || index >= g_frame->arg_count) {
        return 0;
    }
    if (g_frame->typed) {
        return 1;
    }
    int32_t got = gdblood_sys_variant_get_type(g_frame->args[index]);
    uint8_t ok = got == wanted ||
        (gdblood_is_number(got) && gdblood_is_number(wanted)) ||
        (gdblood_is_text(got) && wanted == GDEXTENSION_VARIANT_TYPE_STRING) ||
        (got == GDEXTENSION_VARIANT_TYPE_NIL && wanted == GDEXTENSION_VARIANT_TYPE_OBJECT);
    if (!ok) {
        gdblood_sys_frame_fail(GDEXTENSION_CALL_ERROR_INVALID_ARGUMENT, (int32_t)index, wanted);
    }
    return ok;
}

// The readers below follow a successful gdblood_sys_frame_arg_is.
uint8_t gdblood_sys_frame_arg_bool(int64_t index) {
    const void *arg = g_frame->args[index];
    return g_frame->typed ? gdblood_sys_deref_u8(arg) : gdblood_sys_variant_to_bool(arg);
}

int64_t gdblood_sys_frame_arg_i64(int64_t index) {
    const void *arg = g_frame->args[index];
    return g_frame->typed ? gdblood_sys_deref_i64(arg) : gdblood_sys_variant_to_i64(arg);
}

double gdblood_sys_frame_arg_f64(int64_t index) {
    const void *arg = g_frame->args[index];
    return g_frame->typed ? gdblood_sys_deref_f64(arg) : gdblood_sys_variant_to_f64(arg);
}

void *gdblood_sys_frame_arg_object(int64_t index) {
    const void *arg = g_frame->args[index];
    if (g_frame->typed) {
        return gdblood_sys_slot_read_ptr(arg, 0);
    }
    return gdblood_sys_variant_get_type(arg) == GDEXTENSION_VARIANT_TYPE_OBJECT
        ? gdblood_sys_variant_to_object(arg) : NULL;
}

int64_t gdblood_sys_frame_arg_utf8(int64_t index) {
    const void *arg = g_frame->args[index];
    return g_frame->typed ? gdblood_capture_godot_string_utf8(arg) : gdblood_sys_variant_read_utf8(arg);
}

void gdblood_sys_frame_arg_floats(int64_t index, int32_t type) {
    const void *arg = g_frame->args[index];
    size_t count = type == GDEXTENSION_VARIANT_TYPE_VECTOR2 ? 2 : type == GDEXTENSION_VARIANT_TYPE_VECTOR3 ? 3 : 4;
    if (g_frame->typed) {
        memset(g_last_f32, 0, sizeof(g_last_f32));
        memcpy(g_last_f32, arg, count * sizeof(float));
    } else if (count == 2) {
        gdblood_sys_variant_read_vec2(arg);
    } else if (count == 3) {
        gdblood_sys_variant_read_vec3(arg);
    } else {
        gdblood_sys_variant_read_color(arg);
    }
}

// The result slot, marked as filled in.
static void *gdblood_frame_result(void) {
    if (!g_frame) {
        return NULL;
    }
    g_frame->result_type = GDEXTENSION_VARIANT_TYPE_NIL;
    return g_frame->ret;
}

void gdblood_sys_frame_return_bool(uint8_t value) {
    void *ret = gdblood_frame_result();
    if (ret) {
        g_frame->typed ? gdblood_sys_write_u8(ret, value) : gdblood_sys_variant_from_bool(ret, value);
    }
}

void gdblood_sys_frame_return_i64(int64_t value) {
    void *ret = gdblood_frame_result();
    if (ret) {
        g_frame->typed ? gdblood_sys_write_i64(ret, value) : gdblood_sys_variant_from_i64(ret, value);
    }
}

void gdblood_sys_frame_return_f64(double value) {
    void *ret = gdblood_frame_result();
    if (ret) {
        g_frame->typed ? gdblood_sys_write_f64(ret, value) : gdblood_sys_variant_from_f64(ret, value);
    }
}

void gdblood_sys_frame_return_object(void *object) {
    void *ret = gdblood_frame_result();
    if (ret) {
        g_frame->typed ? gdblood_sys_slot_write_ptr(ret, 0, object)
                       : gdblood_sys_variant_from_object(ret, object);
    }
}

void gdblood_sys_frame_return_utf8(const uint8_t *utf8, size_t len) {
    void *ret = gdblood_frame_result();
    if (!ret) {
        return;
    }
    if (g_frame->typed) {
        // Godot passes a constructed String to assign over.
        g_rt.destroy_string(ret);
        gdblood_sys_string_new_utf8(ret, utf8, len);
    } else {
        gdblood_sys_string_set_variant(ret, utf8, len);
    }
}

void gdblood_sys_frame_return_floats(int32_t type, float a, float b, float c, float d) {
    void *ret = gdblood_frame_result();
    if (!ret) {
        return;
    }
    const float values[4] = {a, b, c, d};
    if (type == GDEXTENSION_VARIANT_TYPE_VECTOR2) {
        g_frame->typed ? (void)memcpy(ret, values, 2 * sizeof(float))
                       : gdblood_sys_variant_from_vector2(ret, a, b);
    } else if (type == GDEXTENSION_VARIANT_TYPE_VECTOR3) {
        g_frame->typed ? (void)memcpy(ret, values, 3 * sizeof(float))
                       : gdblood_sys_variant_from_vector3(ret, a, b, c);
    } else {
        g_frame->typed ? (void)memcpy(ret, values, 4 * sizeof(float))
                       : gdblood_sys_variant_from_color(ret, a, b, c, d);
    }
}

static void gdblood_return_zero(gdblood_frame_t *frame) {
    int32_t type = frame->result_type;
    gdblood_frame_t *outer = g_frame;
    g_frame = frame;
    switch (type) {
        case GDEXTENSION_VARIANT_TYPE_BOOL: gdblood_sys_frame_return_bool(0); break;
        case GDEXTENSION_VARIANT_TYPE_INT: gdblood_sys_frame_return_i64(0); break;
        case GDEXTENSION_VARIANT_TYPE_FLOAT: gdblood_sys_frame_return_f64(0.0); break;
        case GDEXTENSION_VARIANT_TYPE_STRING: gdblood_sys_frame_return_utf8((const uint8_t *)"", 0); break;
        case GDEXTENSION_VARIANT_TYPE_OBJECT: gdblood_sys_frame_return_object(NULL); break;
        case GDEXTENSION_VARIANT_TYPE_VECTOR2:
        case GDEXTENSION_VARIANT_TYPE_VECTOR3:
        case GDEXTENSION_VARIANT_TYPE_COLOR: gdblood_sys_frame_return_floats(type, 0, 0, 0, 0); break;
        default: break;
    }
    g_frame = outer;
}
