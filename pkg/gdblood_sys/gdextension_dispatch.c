// Copyright 2026 gdblood authors.
// Minimal C11 dispatch layer over Godot's gdextension_interface.h (4.7+).

#ifdef __linux__
#define _GNU_SOURCE
#endif
// For GetCurrentThreadStackLimits, which MinGW's headers hide from a program for Windows 7.
#if defined(_WIN32) && !defined(_WIN32_WINNT)
#define _WIN32_WINNT 0x0A00
#endif

#include "author_lines.h"
#include "crash_log.h"
#include "gdextension_dispatch.h"
#include "gdextension_interface.h"
#include "thread_priority.h"

#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#ifdef _WIN32
#include <windows.h>
#else
#include <pthread.h>
#include <sched.h>
#include <time.h>
#endif

// Method hash constants from third_party/godot/4.7-stable/extension_api.json.
#define GDBLOOD_HASH_UTILITY_PRINT 2648703342LL
#define GDBLOOD_HASH_OBJECT_EMIT_SIGNAL 4047867050LL
#define GDBLOOD_HASH_REFCOUNTED_UNREFERENCE 2240911060LL
#define GDBLOOD_HASH_OBJECT_NOTIFICATION 4023243586LL
#define GDBLOOD_HASH_OBJECT_IS_CLASS 2619796661LL
#define GDBLOOD_HASH_NODE_GET_NAME 2002593661LL
#define GDBLOOD_HASH_CLASSDB_CLASS_EXISTS 2619796661LL
#define GDBLOOD_HASH_CLASSDB_CLASS_GET_API_TYPE 2475317043LL
#define GDBLOOD_HASH_PROJECT_SETTINGS_GET_GLOBAL_CLASS_LIST 2915620761LL
#define GDBLOOD_HASH_FILE_ACCESS_FILE_EXISTS 2323990056LL
#define GDBLOOD_HASH_CLASSDB_IS_PARENT_CLASS 471820014LL
#define GDBLOOD_HASH_OBJECT_IS_CLASS 2619796661LL
#define GDBLOOD_HASH_ENGINE_IS_EDITOR_HINT 36873697LL
#define GDBLOOD_HASH_NODE_IS_NODE_READY 36873697LL
#define GDBLOOD_PROPERTY_USAGE_NIL_IS_VARIANT (1u << 17)
#define GDBLOOD_PROPERTY_USAGE_STORAGE (1u << 1)
#define GDBLOOD_PROPERTY_USAGE_EDITOR (1u << 2)

// The generated bindings number their methods; there are 14,864 in Godot 4.7. A number past the end works too, by name.
#define GDBLOOD_METHOD_SLOTS 16384
#define GDBLOOD_SINGLETON_SLOTS 64
#define GDBLOOD_NAME_PROBES 16

#define GDBLOOD_LIKELY(x) __builtin_expect(!!(x), 1)
#define GDBLOOD_UNLIKELY(x) __builtin_expect(!!(x), 0)
#define GDBLOOD_HOT static inline __attribute__((always_inline))
#define GDBLOOD_COLD static __attribute__((cold, noinline))
// Tagged on virtual member userdata returned by FindVirtual for pure plain-state _process/_physics_process.
#define GDBLOOD_VIRTUAL_FAST_F64_BIT ((uintptr_t)1 << 30)

// The steps of a call on the running object, and those of another thread that frees it and gives its record to a new
// one. The mock tests stop both threads here, to run the steps in every order.
#ifdef GDBLOOD_MOCK_TEST
extern void (*g_test_race)(int step);
#define GDBLOOD_TEST_RACE(step) do { if (g_test_race) { g_test_race(step); } } while (0)
#else
#define GDBLOOD_TEST_RACE(step) ((void)0)
#endif

#define GDBLOOD_MAX_STAGED_ARGS 16
#define GDBLOOD_MAX_NAME_BYTES 128
#define GDBLOOD_STRING_NAME_CACHE_CAP 256
// Blocks of objects; see gdblood_block_t. Blood keeps at most 65,535 boxes in one library, and some are for
// the texts of errors.
#define GDBLOOD_MAX_BLOCKS 64000
#define GDBLOOD_CELL_INDEX_BITS 16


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
    GDExtensionInterfaceVariantGetPtrBuiltinMethod variant_get_ptr_builtin_method;
    GDExtensionInterfaceVariantGetPtrOperatorEvaluator variant_get_ptr_operator_evaluator;
    GDExtensionInterfaceVariantGetPtrConstructor variant_get_ptr_constructor;
    GDExtensionInterfaceVariantConstruct variant_construct;
    GDExtensionInterfaceVariantCall variant_call;
    GDExtensionInterfaceVariantEvaluate variant_evaluate;
    GDExtensionInterfaceVariantGet variant_get;
    GDExtensionInterfaceVariantHashCompare variant_hash_compare;
    GDExtensionInterfaceVariantSet variant_set;
    GDExtensionInterfaceVariantGetIndexed variant_get_indexed;
    GDExtensionInterfaceGetVariantGetInternalPtrFunc variant_get_ptr_internal_getter;
    GDExtensionInterfacePackedByteArrayOperatorIndex packed_byte_array_index;
    GDExtensionInterfacePackedByteArrayOperatorIndexConst packed_byte_array_index_const;
    GDExtensionInterfaceRefSetObject ref_set_object;

    GDExtensionInterfaceClassdbConstructObject3 classdb_construct_object3;
    GDExtensionInterfaceClassdbGetMethodBind classdb_get_method_bind;
    GDExtensionInterfaceClassdbRegisterExtensionClass6 classdb_register_class6;
    GDExtensionInterfaceClassdbRegisterExtensionClassMethod classdb_register_method;
    GDExtensionInterfaceClassdbRegisterExtensionClassProperty classdb_register_property;
    GDExtensionInterfaceClassdbRegisterExtensionClassIntegerConstant classdb_register_integer_constant;
    GDExtensionInterfaceClassdbRegisterExtensionClassPropertyGroup classdb_register_property_group;
    GDExtensionInterfaceClassdbRegisterExtensionClassPropertySubgroup classdb_register_property_subgroup;
    GDExtensionInterfaceClassdbRegisterExtensionClassSignal classdb_register_signal;
    GDExtensionInterfaceClassdbUnregisterExtensionClass classdb_unregister_class;

    GDExtensionInterfaceObjectDestroy object_destroy;
    GDExtensionInterfaceObjectSetInstance object_set_instance;
    GDExtensionInterfaceObjectSetInstanceBinding object_set_instance_binding;
    GDExtensionInterfaceObjectGetInstanceBinding object_get_instance_binding;
    GDExtensionInterfaceObjectMethodBindPtrcall object_ptrcall;
    GDExtensionInterfaceObjectMethodBindCall object_call;
    GDExtensionInterfaceGlobalGetSingleton global_get_singleton;
    GDExtensionInterfaceObjectGetInstanceFromId object_get_instance_from_id;
    GDExtensionInterfaceObjectGetInstanceId object_get_instance_id;
    GDExtensionInterfaceObjectGetClassName object_get_class_name;
    GDExtensionInterfaceVariantGetObjectInstanceId variant_get_object_instance_id;
    GDExtensionInterfaceVariantCanConvertStrict variant_can_convert_strict;
    GDExtensionInterfaceRegisterMainLoopCallbacks register_main_loop_callbacks;

    // Cached destructors and variant converters.
    GDExtensionPtrDestructor destroy_string;
    GDExtensionPtrDestructor destroy_string_name;
    GDExtensionVariantFromTypeConstructorFunc from_type[GDEXTENSION_VARIANT_TYPE_VARIANT_MAX];
    GDExtensionTypeFromVariantConstructorFunc to_type[GDEXTENSION_VARIANT_TYPE_VARIANT_MAX];
    GDExtensionPtrConstructor construct_type[GDEXTENSION_VARIANT_TYPE_VARIANT_MAX];
    GDExtensionPtrDestructor destroy_type[GDEXTENSION_VARIANT_TYPE_VARIANT_MAX];
    GDExtensionVariantGetInternalPtrFunc packed_bytes_in_variant;
    // For Array and each packed array type, to reach its elements without a copy. All or none are there.
    struct {
        GDExtensionVariantGetInternalPtrFunc in_variant;
        GDExtensionPtrBuiltInMethod size;
        GDExtensionPtrBuiltInMethod resize;
        GDExtensionInterfacePackedByteArrayOperatorIndex at;  // They differ only in what they return a pointer to.
        GDExtensionInterfacePackedByteArrayOperatorIndexConst at_const;
        size_t element_bytes;
    } packed[GDEXTENSION_VARIANT_TYPE_VARIANT_MAX];
    // `Dictionary.keys` and `Dictionary.values`.
    GDExtensionPtrBuiltInMethod dictionary_list[2];

    // Cached common binds.
    GDExtensionPtrUtilityFunction utility_print;
    GDExtensionMethodBindPtr mb_object_emit_signal;
    GDExtensionMethodBindPtr mb_refcounted_unreference;

    // Blood lifecycle & dispatch callbacks.
    gdblood_init_level_fn on_init;
    gdblood_deinit_level_fn on_deinit;
    gdblood_create_instance_fn create_cb;
    gdblood_free_instance_fn free_cb;
    GDExtensionClassRecreateInstance recreate_cb;
    gdblood_set_property_fn set_cb;
    gdblood_get_property_fn get_cb;
    GDExtensionClassGetPropertyList property_list_cb;
    GDExtensionClassFreePropertyList2 free_property_list_cb;
    GDExtensionClassValidateProperty validate_property_cb;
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

// A method Godot was asked for. Never changed or freed once it is in the table.
typedef struct {
    uint64_t name_hash;
    int64_t hash;
    void *method_bind;  // NULL if Godot has no such method.
    size_t class_len;
    size_t method_len;
    char names[];  // The class's name, then the method's.
} gdblood_method_t;

// Every method and utility function the extension has used, by name. All threads share it, so that a new thread
// does not ask Godot again. Looking up takes no lock: a full table is replaced by one of twice the
// size and stays for whoever is reading it, which keeps less than the new one takes.
typedef struct gdblood_methods {
    struct gdblood_methods *replaced;
    size_t count;     // Changed under the lock only.
    size_t capacity;  // A power of two, and never full.
    _Atomic(gdblood_method_t *) slots[];
} gdblood_methods_t;

static _Atomic(gdblood_methods_t *) g_methods;
static atomic_flag g_methods_lock = ATOMIC_FLAG_INIT;
// How often the table was emptied. An answer from before that is not put into the new one.
static _Atomic uint64_t g_methods_age;
static _Thread_local uint64_t g_method_hits;
// The methods the generated bindings have used, by their number, for all threads. Godot never frees a method of
// its own, so what is read here stays good; a method that Godot lacks is not here but in g_methods.
static _Atomic(void *) g_method_slots[GDBLOOD_METHOD_SLOTS];
static _Atomic uint64_t g_singleton_slots[GDBLOOD_SINGLETON_SLOTS];

// Thread-local, to avoid lock contention and repeated StringName allocations.
typedef struct {
    uint8_t occupied;
    uint64_t hash;
    char text[GDBLOOD_MAX_NAME_BYTES];
    size_t len;
    gdblood_string_name_t sn;
} gdblood_sn_cache_entry_t;

typedef struct {
    uint64_t epoch;
    uint64_t count;
    gdblood_sn_cache_entry_t entries[GDBLOOD_STRING_NAME_CACHE_CAP];
} gdblood_sn_cache_t;

static _Thread_local gdblood_sn_cache_t g_sn_cache;

// 1-slot per-thread scratch buffers for high-frequency PackedByteArray / PackedFloat32Array ptrcalls
// (e.g. MultiMesh.set_buffer, Image.set_data_floats) to avoid per-frame large mmap/munmap + page faults.
// Moved out before each call so reentrant calls stay safe; Godot's CoW detaches if the engine kept a ref.
#define GDBLOOD_PACKED_SCRATCH_MAX_BYTES (8u * 1024u * 1024u)

typedef struct {
    uint64_t epoch;
    uint8_t has_bytes;
    uint8_t has_f32;
    uint64_t bytes_arr[2];
    uint64_t f32_arr[2];
    int64_t bytes_len;
    int64_t f32_len;
} gdblood_packed_scratch_t;

static _Thread_local gdblood_packed_scratch_t g_packed_scratch;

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
    char return_hint_string[GDBLOOD_MAX_NAME_BYTES];
    size_t return_hint_len;
    uint32_t return_hint;
    uint32_t return_usage;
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
    uint64_t object_id;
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
    GDBLOOD_PTARG_POD = 10,
    GDBLOOD_PTARG_BUILTIN = 11,
    GDBLOOD_PTARG_VARIANT = 12,
    GDBLOOD_PTARG_KNOWN_NAME = 13,
    GDBLOOD_PTARG_BORROWED_BUILTIN = 14,
} gdblood_ptarg_kind_t;

// Scratch space for one plain value type, up to Projection (64 bytes).
typedef union {
    float f32[16];
    int32_t i32[16];
    uint64_t align;
} gdblood_pod_t;

typedef struct {
    gdblood_ptarg_kind_t kind;
    int32_t builtin_type;
    union {
        GDExtensionBool b;
        int64_t i64;
        double f64;
        gdblood_vec2_t v2;
        gdblood_vec3_t v3;
        gdblood_color_t col;
        struct {
            uint64_t id;
            void *found;
        } obj;
        gdblood_string_t str;
        gdblood_string_name_t sn;
        const void *known_name;  // Kept by g_sn_cache.
        const void *borrowed_builtin;  // Owned by caller (e.g. gdblood_float_buffer_t); never destroyed by ptrcall.
        gdblood_pod_t pod;
        uint64_t builtin[2];
        gdblood_variant_t var;
    } data;
} gdblood_ptarg_t;

// What a staged call calls. All but the first have no object.
typedef enum {
    GDBLOOD_CALL_METHOD = 0,
    GDBLOOD_CALL_STATIC_METHOD,
    GDBLOOD_CALL_UTILITY,
    // Of a value such as a Vector2, which is the first argument.
    GDBLOOD_CALL_VALUE_METHOD,
    GDBLOOD_CALL_STATIC_VALUE_METHOD,
    GDBLOOD_CALL_VALUE_CONSTRUCTOR,
    GDBLOOD_CALL_VALUE_OPERATOR
} gdblood_call_kind_t;

typedef struct {
    void *method_bind;
    uint64_t object_id;
    int64_t arg_count;
    uint8_t overflowed;
    uint8_t kind;
    gdblood_ptarg_t args[GDBLOOD_MAX_STAGED_ARGS];
} gdblood_ptrcall_stage_t;

// Variants pushed by Blood and not yet consumed by an array, a dictionary or a call.
typedef struct {
    gdblood_variant_t *items;
    int64_t count;
    int64_t capacity;
} gdblood_value_stack_t;

static _Thread_local gdblood_spec_stage_t g_method_stage;
static _Thread_local gdblood_spec_stage_t g_signal_stage;
static _Thread_local gdblood_emit_stage_t g_emit_stage;
static _Thread_local gdblood_ptrcall_stage_t g_ptrcall_stage;
static _Thread_local gdblood_value_stack_t g_values;
// What is wrong with a value on the stack, for the next call to refuse it, or NULL.
static _Thread_local const char *g_bad_value;
static const char GDBLOOD_FREED_VALUE[] = "holds a freed object";
static const char GDBLOOD_LOST_VALUE[] = "is a lambda or a `GodotValue` that no field keeps any more";
static const char GDBLOOD_DEEP_VALUE[] = "is nested over 100 deep";
static const char GDBLOOD_OBJECT_IN_JOB[] = "holds an object";
// Set while this thread makes a value for Godot in a job. The scene may free any object meanwhile, so none is looked up.
static _Thread_local uint8_t g_makes_job_value;
static _Thread_local gdblood_pod_t g_staged_pod;
static _Thread_local gdblood_pod_t g_last_pod;
static _Atomic int64_t g_live_variant_boxes;
static _Atomic int64_t g_live_float_buffers;

typedef struct gdblood_frame gdblood_frame_t;

// Owns a live Godot PackedFloat32Array so Blood can mutate and upload GPU buffers
// (MultiMesh.set_buffer, Image) with zero intermediate Vec<f32> copy.
typedef struct gdblood_float_buffer {
    uint64_t array[2];
    uint64_t epoch;
    int64_t len;
    float *ptr;
    uint8_t shared;
    gdblood_frame_t *owner_frame;
    struct gdblood_float_buffer *frame_prev;
    struct gdblood_float_buffer *frame_next;
} gdblood_float_buffer_t;
static _Thread_local uint8_t *g_last_utf8_heap;
static _Thread_local uint8_t g_last_utf8_stack[512];
static _Thread_local size_t g_last_utf8_len;

// Details of the last failed Blood method call, reported through GDExtensionCallError.
static _Thread_local int32_t g_call_error_argument;
static _Thread_local int32_t g_call_error_expected;

typedef struct {
    uint64_t handle;
    uint64_t object_id;
    uint8_t in_place;
} gdblood_held_t;

// Objects this thread is editing, innermost last, and how many of them belong to callbacks further
// out than the one being served.
static _Thread_local gdblood_held_t *g_held;
static _Thread_local size_t g_held_cap;
static _Thread_local size_t g_held_count;
static _Thread_local size_t g_held_base;
GDBLOOD_COLD void gdblood_report_engine_call_in_closure(void);

// Methods looked for by name and StringNames made from text. The tests check that a call made again needs neither.
static _Atomic uint64_t g_name_lookups;
static void gdblood_count_name_lookup(void) {
    atomic_fetch_add_explicit(&g_name_lookups, 1, memory_order_relaxed);
}

static void gdblood_report_in_caller(const char *message);
static void gdblood_print_with_place(
    GDExtensionInterfacePrintError print, const char *message, const char *function, const gdblood_stack_t *stack);
static gdblood_variant_t gdblood_value_pop(void);
static const gdblood_string_name_t *gdblood_intern_string_name(const uint8_t *utf8, size_t len);
static const gdblood_string_name_t *gdblood_intern_string_name_hashed(const uint8_t *utf8, size_t len, uint64_t pre_hash);

// Objects kept alive. A Variant holds one reference to a RefCounted object, and none to a Node.
typedef struct {
    uint64_t object_id;
    gdblood_variant_t holder;
} gdblood_reference_t;

typedef struct {
    gdblood_reference_t *items;
    size_t count;
    size_t capacity;
} gdblood_references_t;

// The run of an object's `@steps` function. It belongs to the object and not to its metadata, which Godot copies with
// `duplicate` and saves in scenes: nothing is connected to the copy.
typedef struct gdblood_steps {
    struct gdblood_steps *next;
    int64_t run;
    char name[];
} gdblood_steps_t;

typedef struct gdblood_plain_cell gdblood_plain_cell_t;

typedef struct gdblood_instance {
    int64_t class_id;
    uint64_t handle;  // Of the box with the Blood struct.
    // Where it is: the number of a gdblood_block_t, and in the lower 16 bits the place in its box.
    uint64_t cell;
    uint64_t object_id;
    gdblood_plain_cell_t *plain_slot;  // Cached direct pointer into g_plain_blocks for O(1) plain ticks.
    // The resources the struct holds. Blood 0.0.27 has no destructors, so the references live here,
    // where a trap cannot lose them.
    gdblood_references_t kept;
    _Atomic uint8_t gone;  // Another build took the object over.
    _Atomic uint8_t waiting;  // The struct is new, and what the last build saved is not in it yet.
    gdblood_steps_t *steps;
    struct gdblood_instance *next;  // In the list of waiting ones, or of free records.
    struct gdblood_instance *previous;  // In the list of waiting ones.
    // The object and its id while this build serves it, for calls it makes on itself. The id is 0 from the moment
    // Godot frees the struct, which is before it frees the object. See gdblood_find_callee.
    _Atomic uint64_t live_id;
    _Atomic(void *) object;
    // See "Showing what changed".
    uint8_t shows;  // A GDBLOOD_SHOWS_*. Only the main thread changes it after the object was made.
    _Atomic uint8_t is_listed;  // In the list of changed objects, or to be shown in the next frame.
    _Atomic uint8_t is_listed_elsewhere;  // In the list of those that other threads changed.
    _Atomic uint64_t changes;  // How often the struct changed. The values it began with are a change.
    // What follows is only for the main thread.
    uint64_t shown;         // `changes` when `changed` last began.
    uint64_t shown_round;   // The number of the round it was in.
    uint64_t shown_frame;   // The number of the frame,
    uint32_t frame_shows;   // and how often it was shown in that one.
    uint64_t limit_frame;   // The last frame in which that was as often as it may be,
    uint32_t limits_running;  // and in how many running.
    uint8_t is_reported;    // An error said that it changes again and again, and no frame has passed without it since.
    uint64_t changer_object;  // The call that changed it first since it was shown. The class is 0 if there was none.
    int64_t changer_class;
    int64_t changer_member;
} gdblood_instance_t;

// Whether an object's class has a `changed`, which shows its state, and whether that can run yet.
enum {
    GDBLOOD_SHOWS_NOTHING = 0,
    GDBLOOD_SHOWS_STATE = 1,
    GDBLOOD_SHOWS_WHEN_READY = 2,  // A node whose `_ready` has not run, so its children may be missing.
};

typedef struct gdblood_frame {
    struct gdblood_frame *prev;
    gdblood_instance_t *instance;
    int32_t event;
    int64_t class_id;
    int64_t member;
    uint64_t object_id;  // Taken at the start: the record may be another object's before the callback returns.
    const void *const *args;
    int64_t arg_count;
    uint8_t typed;  // Arguments and result are raw typed values, not Variants.
    void *ret;
    int32_t result_type;  // Declared, until a result is written.
    const void *virtual_name;
    uint32_t virtual_hash;
    int32_t error;
    gdblood_references_t held;  // Given up by Blood, alive until the callback returns.
    gdblood_float_buffer_t *float_buffers;  // Freed automatically if the callback traps before release().
    char *text;  // Why the callback is about to trap, or the name Blood was asked for.
    const void **filled_args;  // In place of the caller's, when some were left out.
    uint64_t traps_before;  // `gdblood_trap_count` as it began.
} gdblood_frame_t;

static _Thread_local gdblood_frame_t *g_frame;
static _Thread_local uint8_t g_is_main_thread;

// Any engine call can call back into the object that made it, so none may run while that object is
// being edited. Saying so every time finds the mistake before some scene connects the signal.
GDBLOOD_HOT void gdblood_check_state_released(void) {
    if (g_held_count > g_held_base) {
        gdblood_report_engine_call_in_closure();
    }
}

GDBLOOD_HOT void gdblood_engine_ptrcall(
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

// Destroying a value can free an object of a Blood class, which then stages calls of its own. So what is left is
// taken out of the stage first, here and below.
static void gdblood_clear_emit_stage(void) {
    gdblood_emit_stage_t left = g_emit_stage;
    memset(&g_emit_stage, 0, sizeof(g_emit_stage));
    gdblood_clear_emit_args(&left);
}

static void gdblood_free_at_thread_end(void);

static void gdblood_destroy_packed_scratch(void) {
    if (g_packed_scratch.has_bytes && g_rt.destroy_type[GDEXTENSION_VARIANT_TYPE_PACKED_BYTE_ARRAY]) {
        g_rt.destroy_type[GDEXTENSION_VARIANT_TYPE_PACKED_BYTE_ARRAY](g_packed_scratch.bytes_arr);
    }
    if (g_packed_scratch.has_f32 && g_rt.destroy_type[GDEXTENSION_VARIANT_TYPE_PACKED_FLOAT32_ARRAY]) {
        g_rt.destroy_type[GDEXTENSION_VARIANT_TYPE_PACKED_FLOAT32_ARRAY](g_packed_scratch.f32_arr);
    }
    memset(&g_packed_scratch, 0, sizeof(g_packed_scratch));
}

static uint8_t gdblood_take_packed_scratch(int32_t variant_type, void *array, int64_t *out_len) {
    if (g_packed_scratch.epoch != g_rt.epoch) {
        gdblood_destroy_packed_scratch();
        g_packed_scratch.epoch = g_rt.epoch;
    }
    if (variant_type == GDEXTENSION_VARIANT_TYPE_PACKED_BYTE_ARRAY && g_packed_scratch.has_bytes) {
        memcpy(array, g_packed_scratch.bytes_arr, sizeof(g_packed_scratch.bytes_arr));
        *out_len = g_packed_scratch.bytes_len;
        g_packed_scratch.has_bytes = 0;
        g_packed_scratch.bytes_len = 0;
        return 1;
    }
    if (variant_type == GDEXTENSION_VARIANT_TYPE_PACKED_FLOAT32_ARRAY && g_packed_scratch.has_f32) {
        memcpy(array, g_packed_scratch.f32_arr, sizeof(g_packed_scratch.f32_arr));
        *out_len = g_packed_scratch.f32_len;
        g_packed_scratch.has_f32 = 0;
        g_packed_scratch.f32_len = 0;
        return 1;
    }
    return 0;
}

static uint8_t gdblood_park_packed_scratch(int32_t variant_type, const void *array) {
    if ((variant_type != GDEXTENSION_VARIANT_TYPE_PACKED_BYTE_ARRAY &&
         variant_type != GDEXTENSION_VARIANT_TYPE_PACKED_FLOAT32_ARRAY) ||
        !g_rt.packed[variant_type].element_bytes || !g_rt.packed[variant_type].size) {
        return 0;
    }
    if (g_packed_scratch.epoch != g_rt.epoch) {
        gdblood_destroy_packed_scratch();
        g_packed_scratch.epoch = g_rt.epoch;
    }
    uint8_t *has = variant_type == GDEXTENSION_VARIANT_TYPE_PACKED_BYTE_ARRAY
        ? &g_packed_scratch.has_bytes : &g_packed_scratch.has_f32;
    if (*has) {
        return 0;
    }
    int64_t count = 0;
    g_rt.packed[variant_type].size((GDExtensionTypePtr)(uintptr_t)array, NULL, &count, 0);
    if (count <= 0 || (uint64_t)count * g_rt.packed[variant_type].element_bytes > GDBLOOD_PACKED_SCRATCH_MAX_BYTES) {
        return 0;
    }
    gdblood_free_at_thread_end();
    if (variant_type == GDEXTENSION_VARIANT_TYPE_PACKED_BYTE_ARRAY) {
        memcpy(g_packed_scratch.bytes_arr, array, sizeof(g_packed_scratch.bytes_arr));
        g_packed_scratch.bytes_len = count;
        g_packed_scratch.has_bytes = 1;
    } else {
        memcpy(g_packed_scratch.f32_arr, array, sizeof(g_packed_scratch.f32_arr));
        g_packed_scratch.f32_len = count;
        g_packed_scratch.has_f32 = 1;
    }
    return 1;
}

static void gdblood_destroy_ptrcall_args(gdblood_ptrcall_stage_t *stage) {
    for (int64_t i = 0; i < stage->arg_count; ++i) {
        gdblood_ptarg_t *arg = &stage->args[i];
        if (arg->kind == GDBLOOD_PTARG_STRING) {
            gdblood_destroy_string_safe(&arg->data.str);
        } else if (arg->kind == GDBLOOD_PTARG_STRING_NAME) {
            gdblood_destroy_string_name_safe(&arg->data.sn);
        } else if (arg->kind == GDBLOOD_PTARG_VARIANT) {
            gdblood_destroy_variant_safe(&arg->data.var);
        } else if (arg->kind == GDBLOOD_PTARG_BUILTIN && g_rt.destroy_type[arg->builtin_type]) {
            if (!gdblood_park_packed_scratch(arg->builtin_type, arg->data.builtin)) {
                g_rt.destroy_type[arg->builtin_type](arg->data.builtin);
            }
        }
    }
    stage->arg_count = 0;
}

static void gdblood_reset_ptrcall_stage(void) {
    g_ptrcall_stage.method_bind = NULL;
    g_ptrcall_stage.object_id = 0;
    g_ptrcall_stage.arg_count = 0;
    g_ptrcall_stage.overflowed = 0;
    g_ptrcall_stage.kind = GDBLOOD_CALL_METHOD;
}

static void gdblood_clear_ptrcall_stage(void) {
    if (g_ptrcall_stage.arg_count > 0) {
        gdblood_ptrcall_stage_t left;
        memcpy(&left, &g_ptrcall_stage,
            offsetof(gdblood_ptrcall_stage_t, args) + (size_t)g_ptrcall_stage.arg_count * sizeof(gdblood_ptarg_t));
        g_ptrcall_stage.arg_count = 0;
        gdblood_destroy_ptrcall_args(&left);
    }
    gdblood_reset_ptrcall_stage();
}

static void gdblood_clear_value_stack(void) {
    gdblood_value_stack_t left = g_values;
    memset(&g_values, 0, sizeof(g_values));
    for (int64_t i = 0; i < left.count; ++i) {
        gdblood_destroy_variant_safe(&left.items[i]);
    }
    free(left.items);
}

static void gdblood_yield(void) {
#ifdef _WIN32
    SwitchToThread();
#else
    sched_yield();
#endif
}

static void gdblood_lock(atomic_flag *lock) {
    while (atomic_flag_test_and_set_explicit(lock, memory_order_acquire)) {
        gdblood_yield();
    }
}

static void gdblood_unlock(atomic_flag *lock) {
    atomic_flag_clear_explicit(lock, memory_order_release);
}

// The slot of the method with these names, or the empty one where it belongs.
static _Atomic(gdblood_method_t *) *gdblood_method_slot(
    gdblood_methods_t *methods, uint64_t name_hash, int64_t hash,
    const void *class_name, size_t class_len, const void *method_name, size_t method_len) {
    for (size_t i = (size_t)name_hash;; ++i) {
        _Atomic(gdblood_method_t *) *slot = &methods->slots[i & (methods->capacity - 1)];
        const gdblood_method_t *method = atomic_load_explicit(slot, memory_order_acquire);
        if (!method || (method->name_hash == name_hash && method->hash == hash &&
                method->class_len == class_len && method->method_len == method_len &&
                memcmp(method->names, class_name, class_len) == 0 &&
                memcmp(method->names + class_len, method_name, method_len) == 0)) {
            return slot;
        }
    }
}

static const gdblood_method_t *gdblood_known_method(
    uint64_t name_hash, int64_t hash,
    const void *class_name, size_t class_len, const void *method_name, size_t method_len) {
    gdblood_methods_t *methods = atomic_load_explicit(&g_methods, memory_order_acquire);
    return methods
        ? atomic_load_explicit(gdblood_method_slot(
            methods, name_hash, hash, class_name, class_len, method_name, method_len), memory_order_acquire)
        : NULL;
}

// An empty table to put in place of `old`.
static gdblood_methods_t *gdblood_new_methods(gdblood_methods_t *old, size_t capacity) {
    gdblood_methods_t *methods =
        (gdblood_methods_t *)calloc(1, sizeof(*methods) + capacity * sizeof(methods->slots[0]));
    if (!methods) {
        return NULL;
    }
    methods->replaced = old;
    methods->capacity = capacity;
    return methods;
}

static void gdblood_remember_method(
    uint64_t name_hash, int64_t hash, const void *class_name, size_t class_len,
    const void *method_name, size_t method_len, void *method_bind, uint64_t age) {
    gdblood_method_t *method = (gdblood_method_t *)malloc(sizeof(*method) + class_len + method_len);
    if (!method) {
        return;
    }
    method->name_hash = name_hash;
    method->hash = hash;
    method->method_bind = method_bind;
    method->class_len = class_len;
    method->method_len = method_len;
    memcpy(method->names, class_name, class_len);
    memcpy(method->names + class_len, method_name, method_len);

    gdblood_lock(&g_methods_lock);
    if (age != atomic_load_explicit(&g_methods_age, memory_order_relaxed)) {
        gdblood_unlock(&g_methods_lock);
        free(method);
        return;
    }
    gdblood_methods_t *methods = atomic_load_explicit(&g_methods, memory_order_relaxed);
    if (!methods || methods->count >= methods->capacity / 2) {
        gdblood_methods_t *old = methods;
        methods = gdblood_new_methods(old, old ? old->capacity * 2 : 256);
        for (size_t i = 0; methods && old && i < old->capacity; ++i) {
            gdblood_method_t *moved = atomic_load_explicit(&old->slots[i], memory_order_relaxed);
            if (moved) {
                atomic_store_explicit(gdblood_method_slot(methods, moved->name_hash, moved->hash, moved->names,
                    moved->class_len, moved->names + moved->class_len, moved->method_len), moved, memory_order_relaxed);
                methods->count++;
            }
        }
        if (methods) {
            atomic_store_explicit(&g_methods, methods, memory_order_release);
        }
    }
    _Atomic(gdblood_method_t *) *slot = methods
        ? gdblood_method_slot(methods, name_hash, hash, class_name, class_len, method_name, method_len) : NULL;
    // Another thread may have been first.
    if (slot && !atomic_load_explicit(slot, memory_order_relaxed)) {
        atomic_store_explicit(slot, method, memory_order_release);
        methods->count++;
        method = NULL;
    }
    gdblood_unlock(&g_methods_lock);
    free(method);
}

// Godot has more classes at each level of its start, and may have other methods after a reload.
static void gdblood_forget_methods(void) {
    gdblood_lock(&g_methods_lock);
    atomic_fetch_add_explicit(&g_methods_age, 1, memory_order_release);
    gdblood_methods_t *old = atomic_load_explicit(&g_methods, memory_order_relaxed);
    if (old && old->count > 0) {
        atomic_store_explicit(&g_methods, gdblood_new_methods(old, old->capacity), memory_order_release);
        for (size_t i = 0; i < GDBLOOD_METHOD_SLOTS; ++i) {
            atomic_store_explicit(&g_method_slots[i], NULL, memory_order_relaxed);
        }
    }
    for (size_t i = 0; i < GDBLOOD_SINGLETON_SLOTS; ++i) {
        atomic_store_explicit(&g_singleton_slots[i], 0, memory_order_relaxed);
    }
    gdblood_unlock(&g_methods_lock);
}

static void gdblood_destroy_cached_names(void) {
    for (size_t i = 0; i < GDBLOOD_STRING_NAME_CACHE_CAP; ++i) {
        if (g_sn_cache.entries[i].occupied) {
            gdblood_destroy_string_name_safe(&g_sn_cache.entries[i].sn);
        }
    }
    memset(&g_sn_cache, 0, sizeof(g_sn_cache));
    gdblood_destroy_packed_scratch();
}

static void gdblood_sync_thread_caches(void) {
    if (g_sn_cache.epoch != g_rt.epoch) {
        gdblood_destroy_cached_names();
        g_sn_cache.epoch = g_rt.epoch;
    }
}

void gdblood_sys_reset_thread_caches(void) {
    gdblood_clear_spec_stage(&g_method_stage);
    gdblood_clear_spec_stage(&g_signal_stage);
    gdblood_clear_emit_stage();
    gdblood_clear_ptrcall_stage();
    gdblood_clear_value_stack();
    free(g_last_utf8_heap);
    g_last_utf8_heap = NULL;
    g_last_utf8_len = 0;
    memset(&g_last_pod, 0, sizeof(g_last_pod));
    gdblood_destroy_cached_names();
    g_sn_cache.epoch = g_rt.epoch;
}

// Set from when Godot starts this build until it stops it. The lock is held while a thread that ends gives
// its StringNames back, so that Godot cannot shut down in between.
static atomic_flag g_running_lock = ATOMIC_FLAG_INIT;
static _Atomic uint8_t g_is_running;
// 0 until the system knows that this thread has something to give back.
static _Thread_local unsigned g_thread_end_set;

// Runs on each thread as it ends, while its thread-local variables are still there.
static void gdblood_forget_thread(void *unused) {
    (void)unused;
    // Another library's destructor may still call in after this one, which then runs again.
    g_thread_end_set = 0;
    free(g_held);
    g_held = NULL;
    g_held_cap = 0;
    g_held_count = 0;
    g_held_base = 0;
    free(g_last_utf8_heap);
    g_last_utf8_heap = NULL;
    g_last_utf8_len = 0;
    // Values are left here only by a trap between two calls. They leak: freeing one can free an
    // object, which runs any code, and this thread has already lost part of what such code needs.
    free(g_values.items);
    memset(&g_values, 0, sizeof(g_values));
    // Godot's table of names may be gone once the build has stopped. This looks before it takes the lock, because Windows also
    // comes here for the main thread as the process ends, after it has stopped all others wherever they were. One of them may
    // have the lock for good.
    if (!atomic_load(&g_is_running)) {
        return;
    }
    gdblood_lock(&g_running_lock);
    if (atomic_load(&g_is_running)) {
        gdblood_destroy_cached_names();
    }
    gdblood_unlock(&g_running_lock);
}

// gdblood_free_at_thread_end is called wherever a thread starts to keep memory. If the system refuses, the memory leaks, as it
// is small.
#if defined(_WIN32)
// Windows has at most one build in a process, as there is no reload, so the slot stays for good. Giving it back would
// also call gdblood_forget_thread at once for every thread, on the one that stops the build and has the lock.
static DWORD g_thread_end_slot = FLS_OUT_OF_INDEXES;

static void gdblood_free_at_thread_end(void) {
    if (g_thread_end_set) {
        return;
    }
    gdblood_lock(&g_running_lock);
    if (atomic_load(&g_is_running) && g_thread_end_slot == FLS_OUT_OF_INDEXES) {
        g_thread_end_slot = FlsAlloc(gdblood_forget_thread);
    }
    // The value only has to be other than NULL.
    g_thread_end_set = g_thread_end_slot != FLS_OUT_OF_INDEXES && FlsSetValue(g_thread_end_slot, &g_rt);
    gdblood_unlock(&g_running_lock);
}

static void gdblood_drop_thread_end(void) {}
#elif defined(__APPLE__)
// macOS keeps the thread-local variables of a library behind a key too. It makes that key when it loads the library, and
// cleans up in the order of the keys, so a key of ours would find the variables gone. This is what C++ calls for a
// `thread_local` with a destructor, and it runs before all keys.
extern void _tlv_atexit(void (*function)(void *), void *argument);

// Not for the main thread: `exit` would run it, when Godot may be half gone.
static void gdblood_free_at_thread_end(void) {
    if (!g_thread_end_set && !pthread_main_np()) {
        g_thread_end_set = 1;
        _tlv_atexit(gdblood_forget_thread, NULL);
    }
}

static void gdblood_drop_thread_end(void) {}
#else
// A process has 1,024 of these keys, and every reload in the editor leaves a stopped build behind. So a
// build has a key only while it runs. A thread that outlives the build loses what it kept in it.
static pthread_key_t g_thread_end_key;
static uint8_t g_has_thread_end_key;
static atomic_uint g_thread_end_keys;  // How many there have been. g_thread_end_set says which of them this thread has set.

static void gdblood_free_at_thread_end(void) {
    if (g_thread_end_set && g_thread_end_set == atomic_load(&g_thread_end_keys)) {
        return;
    }
    gdblood_lock(&g_running_lock);
    if (atomic_load(&g_is_running) && !g_has_thread_end_key && pthread_key_create(&g_thread_end_key, gdblood_forget_thread) == 0) {
        g_has_thread_end_key = 1;
        atomic_fetch_add(&g_thread_end_keys, 1);
    }
    // The value only has to be other than NULL.
    if (g_has_thread_end_key && pthread_setspecific(g_thread_end_key, &g_rt) == 0) {
        g_thread_end_set = atomic_load(&g_thread_end_keys);
    }
    gdblood_unlock(&g_running_lock);
}

static void gdblood_drop_thread_end(void) {
    if (g_has_thread_end_key) {
        pthread_key_delete(g_thread_end_key);
        g_has_thread_end_key = 0;
    }
}
#endif

static void gdblood_set_running(uint8_t is_running) {
    gdblood_lock(&g_running_lock);
    atomic_store(&g_is_running, is_running);
    if (!is_running) {
        gdblood_drop_thread_end();
    }
    gdblood_unlock(&g_running_lock);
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
    gdblood_set_running(1);
    gdblood_forget_methods();
    if (g_rt.on_init) {
        g_rt.on_init((int32_t)level);
    }
}

static void gdblood_trampoline_deinit(void *userdata, GDExtensionInitializationLevel level) {
    (void)userdata;
    if (g_rt.on_deinit) {
        g_rt.on_deinit((int32_t)level);
    }
    gdblood_set_running(0);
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

#define GDBLOOD_HASH_PACKED_SIZE 3173160232LL
#define GDBLOOD_HASH_PACKED_RESIZE 848867239LL
#define GDBLOOD_HASH_DICTIONARY_LIST 4144163970LL

static void gdblood_load_packed_arrays(void) {
    static const struct {
        GDExtensionVariantType type;
        size_t element_bytes;
        const char *at;
    } arrays[] = {
        {GDEXTENSION_VARIANT_TYPE_PACKED_BYTE_ARRAY, 1, "packed_byte_array_operator_index"},
        {GDEXTENSION_VARIANT_TYPE_PACKED_INT32_ARRAY, 4, "packed_int32_array_operator_index"},
        {GDEXTENSION_VARIANT_TYPE_PACKED_INT64_ARRAY, 8, "packed_int64_array_operator_index"},
        {GDEXTENSION_VARIANT_TYPE_PACKED_FLOAT32_ARRAY, 4, "packed_float32_array_operator_index"},
        {GDEXTENSION_VARIANT_TYPE_PACKED_FLOAT64_ARRAY, 8, "packed_float64_array_operator_index"},
        {GDEXTENSION_VARIANT_TYPE_PACKED_VECTOR2_ARRAY, 8, "packed_vector2_array_operator_index"},
        {GDEXTENSION_VARIANT_TYPE_PACKED_VECTOR3_ARRAY, 12, "packed_vector3_array_operator_index"},
        {GDEXTENSION_VARIANT_TYPE_PACKED_COLOR_ARRAY, 16, "packed_color_array_operator_index"},
        {GDEXTENSION_VARIANT_TYPE_PACKED_VECTOR4_ARRAY, 16, "packed_vector4_array_operator_index"},
        {GDEXTENSION_VARIANT_TYPE_PACKED_STRING_ARRAY, sizeof(gdblood_string_t), "packed_string_array_operator_index"},
        // Its items are Variants, which can be moved as bytes: Godot does so itself when an Array grows.
        {GDEXTENSION_VARIANT_TYPE_ARRAY, sizeof(gdblood_variant_t), "array_operator_index"},
    };
    GDExtensionInterfaceVariantGetPtrBuiltinMethod method = NULL;
    gdblood_load_symbol((void **)&method, "variant_get_ptr_builtin_method");
    gdblood_string_name_t size_sn = {{0}};
    gdblood_string_name_t resize_sn = {{0}};
    g_rt.string_name_new_utf8(&size_sn, "size", 4);
    g_rt.string_name_new_utf8(&resize_sn, "resize", 6);
    for (size_t i = 0; method && i < sizeof(arrays) / sizeof(arrays[0]); ++i) {
        const GDExtensionVariantType type = arrays[i].type;
        g_rt.packed[type].in_variant = g_rt.variant_get_ptr_internal_getter(type);
        g_rt.packed[type].size = method(type, &size_sn, GDBLOOD_HASH_PACKED_SIZE);
        g_rt.packed[type].resize = method(type, &resize_sn, GDBLOOD_HASH_PACKED_RESIZE);
        gdblood_load_symbol((void **)&g_rt.packed[type].at, arrays[i].at);
        char at_const[64];
        snprintf(at_const, sizeof(at_const), "%s_const", arrays[i].at);
        gdblood_load_symbol((void **)&g_rt.packed[type].at_const, at_const);
        if (g_rt.packed[type].at_const && g_rt.packed[type].in_variant && g_rt.packed[type].size && g_rt.packed[type].resize && g_rt.packed[type].at) {
            g_rt.packed[type].element_bytes = arrays[i].element_bytes;
        }
    }
    gdblood_destroy_string_name_safe(&size_sn);
    gdblood_destroy_string_name_safe(&resize_sn);
    static const char *const lists[2] = {"keys", "values"};
    for (int i = 0; method && i < 2; ++i) {
        gdblood_string_name_t list_sn = {{0}};
        g_rt.string_name_new_utf8(&list_sn, lists[i], (GDExtensionInt)strlen(lists[i]));
        g_rt.dictionary_list[i] = method(GDEXTENSION_VARIANT_TYPE_DICTIONARY, &list_sn, GDBLOOD_HASH_DICTIONARY_LIST);
        gdblood_destroy_string_name_safe(&list_sn);
    }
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
    gdblood_load_symbol((void **)&g_rt.variant_get_ptr_builtin_method, "variant_get_ptr_builtin_method");
    gdblood_load_symbol((void **)&g_rt.variant_get_ptr_operator_evaluator, "variant_get_ptr_operator_evaluator");
    gdblood_load_symbol((void **)&g_rt.variant_get_ptr_constructor, "variant_get_ptr_constructor");
    gdblood_load_symbol((void **)&g_rt.variant_construct, "variant_construct");
    gdblood_load_symbol((void **)&g_rt.variant_call, "variant_call");
    gdblood_load_symbol((void **)&g_rt.variant_evaluate, "variant_evaluate");
    gdblood_load_symbol((void **)&g_rt.variant_hash_compare, "variant_hash_compare");
    gdblood_load_symbol((void **)&g_rt.variant_get, "variant_get");
    gdblood_load_symbol((void **)&g_rt.variant_set, "variant_set");
    gdblood_load_symbol((void **)&g_rt.variant_get_indexed, "variant_get_indexed");
    gdblood_load_symbol((void **)&g_rt.variant_get_ptr_internal_getter, "variant_get_ptr_internal_getter");
    gdblood_load_symbol((void **)&g_rt.packed_byte_array_index, "packed_byte_array_operator_index");
    gdblood_load_symbol((void **)&g_rt.packed_byte_array_index_const, "packed_byte_array_operator_index_const");
    gdblood_load_symbol((void **)&g_rt.ref_set_object, "ref_set_object");

    gdblood_load_symbol((void **)&g_rt.classdb_construct_object3, "classdb_construct_object3");
    gdblood_load_symbol((void **)&g_rt.classdb_get_method_bind, "classdb_get_method_bind");
    gdblood_load_symbol((void **)&g_rt.classdb_register_class6, "classdb_register_extension_class6");
    gdblood_load_symbol((void **)&g_rt.classdb_register_method, "classdb_register_extension_class_method");
    gdblood_load_symbol((void **)&g_rt.classdb_register_property, "classdb_register_extension_class_property");
    gdblood_load_symbol((void **)&g_rt.classdb_register_integer_constant, "classdb_register_extension_class_integer_constant");
    gdblood_load_symbol((void **)&g_rt.classdb_register_property_group, "classdb_register_extension_class_property_group");
    gdblood_load_symbol((void **)&g_rt.classdb_register_property_subgroup, "classdb_register_extension_class_property_subgroup");
    gdblood_load_symbol((void **)&g_rt.classdb_register_signal, "classdb_register_extension_class_signal");
    gdblood_load_symbol((void **)&g_rt.classdb_unregister_class, "classdb_unregister_extension_class");

    gdblood_load_symbol((void **)&g_rt.variant_can_convert_strict, "variant_can_convert_strict");
    gdblood_load_symbol((void **)&g_rt.register_main_loop_callbacks, "register_main_loop_callbacks");
    gdblood_load_symbol((void **)&g_rt.object_destroy, "object_destroy");
    gdblood_load_symbol((void **)&g_rt.object_set_instance, "object_set_instance");
    gdblood_load_symbol((void **)&g_rt.object_set_instance_binding, "object_set_instance_binding");
    gdblood_load_symbol((void **)&g_rt.object_get_instance_binding, "object_get_instance_binding");
    gdblood_load_symbol((void **)&g_rt.object_ptrcall, "object_method_bind_ptrcall");
    gdblood_load_symbol((void **)&g_rt.object_call, "object_method_bind_call");
    gdblood_load_symbol((void **)&g_rt.global_get_singleton, "global_get_singleton");
    gdblood_load_symbol((void **)&g_rt.object_get_instance_from_id, "object_get_instance_from_id");
    gdblood_load_symbol((void **)&g_rt.object_get_instance_id, "object_get_instance_id");
    gdblood_load_symbol((void **)&g_rt.object_get_class_name, "object_get_class_name");
    gdblood_load_symbol((void **)&g_rt.variant_get_object_instance_id, "variant_get_object_instance_id");

    if (!g_rt.get_godot_version2 || !g_rt.mem_alloc2 || !g_rt.mem_free2 ||
        !g_rt.string_new_utf8 || !g_rt.string_to_utf8 || !g_rt.string_name_new_utf8 ||
        !g_rt.variant_get_ptr_destructor || !g_rt.variant_new_nil || !g_rt.variant_new_copy ||
        !g_rt.variant_destroy || !g_rt.variant_get_type ||
        !g_rt.get_variant_from_type || !g_rt.get_variant_to_type ||
        !g_rt.variant_get_ptr_constructor || !g_rt.variant_construct || !g_rt.variant_call || !g_rt.variant_evaluate ||
        !g_rt.variant_can_convert_strict || !g_rt.register_main_loop_callbacks || !g_rt.variant_get || !g_rt.variant_set || !g_rt.variant_get_indexed ||
        !g_rt.variant_get_ptr_internal_getter || !g_rt.packed_byte_array_index ||
        !g_rt.packed_byte_array_index_const || !g_rt.ref_set_object ||
        !g_rt.classdb_construct_object3 || !g_rt.classdb_get_method_bind ||
        !g_rt.classdb_register_class6 || !g_rt.classdb_register_method ||
        !g_rt.classdb_register_property || !g_rt.classdb_register_signal ||
        !g_rt.classdb_unregister_class ||
        !g_rt.object_set_instance || !g_rt.object_set_instance_binding ||
        !g_rt.object_get_instance_binding || !g_rt.object_ptrcall ||
        !g_rt.object_call || !g_rt.global_get_singleton || !g_rt.object_get_instance_from_id ||
        !g_rt.object_get_instance_id || !g_rt.variant_get_object_instance_id) {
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
        g_rt.construct_type[i] = g_rt.variant_get_ptr_constructor((GDExtensionVariantType)i, 0);
        g_rt.destroy_type[i] = g_rt.variant_get_ptr_destructor((GDExtensionVariantType)i);
    }
    g_rt.packed_bytes_in_variant =
        g_rt.variant_get_ptr_internal_getter(GDEXTENSION_VARIANT_TYPE_PACKED_BYTE_ARRAY);

    gdblood_load_packed_arrays();
    // The items of an Array and of a Dictionary are read with these and nothing else.
    if (!g_rt.packed[GDEXTENSION_VARIANT_TYPE_ARRAY].element_bytes || !g_rt.dictionary_list[0] || !g_rt.dictionary_list[1]) {
        return 0;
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
        g_rt.string_name_new_utf8(&obj_sn, "RefCounted", 10);
        g_rt.string_name_new_utf8(&emit_sn, "unreference", 11);
        g_rt.mb_refcounted_unreference = g_rt.classdb_get_method_bind(
            &obj_sn, &emit_sn, GDBLOOD_HASH_REFCOUNTED_UNREFERENCE);
        gdblood_destroy_string_name_safe(&obj_sn);
        gdblood_destroy_string_name_safe(&emit_sn);
    }

    gdblood_sync_thread_caches();
    gdblood_forget_methods();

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
    gdblood_lock(&g_methods_lock);
    gdblood_methods_t *methods = atomic_load_explicit(&g_methods, memory_order_relaxed);
    uint64_t count = methods ? methods->count : 0;
    gdblood_unlock(&g_methods_lock);
    return count;
}

uint64_t gdblood_sys_name_lookups(void) {
    return atomic_load_explicit(&g_name_lookups, memory_order_relaxed);
}

uint64_t gdblood_sys_method_bind_cache_hits(void) {
    return g_method_hits;
}

void gdblood_sys_print(const uint8_t *utf8, size_t len) {
    if (!g_rt.utility_print || !g_rt.string_new_utf8 ||
        !g_rt.from_type[GDEXTENSION_VARIANT_TYPE_STRING]) {
        return;
    }
    // A script's `Logger` gets what is printed.
    gdblood_check_state_released();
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
        if (line == 0 && strcmp(c_file, "gdblood") == 0) {
            gdblood_print_with_place(g_rt.print_warning, c_desc, c_func, NULL);
        } else {
            g_rt.print_warning(c_desc, c_func, c_file, line, 0);
        }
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
        if (line == 0 && strcmp(c_file, "gdblood") == 0) {
            gdblood_print_with_place(g_rt.print_error, c_desc, c_func, NULL);
        } else {
            g_rt.print_error(c_desc, c_func, c_file, line, 0);
        }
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
    gdblood_count_name_lookup();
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

// Every object crosses into Blood as its instance id, which Godot never uses twice, so a handle
// kept past the object's end finds nothing instead of memory that now holds something else.
static inline void *gdblood_find_object(uint64_t object_id) {
    return object_id ? g_rt.object_get_instance_from_id(object_id) : NULL;
}

static inline uint64_t gdblood_id_of(const void *object) {
    return object ? g_rt.object_get_instance_id(object) : 0;
}

// The object to put on the value stack, which the next call refuses to pass on if it was freed.
static void *gdblood_find_value_object(uint64_t object_id) {
    if (g_makes_job_value) {
        g_bad_value = object_id ? GDBLOOD_OBJECT_IN_JOB : g_bad_value;
        return NULL;
    }
    void *object = gdblood_find_object(object_id);
    if (object_id && !object) {
        g_bad_value = GDBLOOD_FREED_VALUE;
    }
    return object;
}

// What is wrong with the values pushed since the last call, or NULL. The part at fault is null there.
static const char *gdblood_take_bad_value(void) {
    const char *bad = g_bad_value;
    g_bad_value = NULL;
    return bad;
}

static void gdblood_variant_from_object(void *out_var, void *object) {
    g_rt.from_type[GDEXTENSION_VARIANT_TYPE_OBJECT](out_var, &object);
}

void gdblood_sys_variant_from_object(void *out_var, uint64_t object_id) {
    if (out_var) {
        gdblood_variant_from_object(out_var, gdblood_find_object(object_id));
    }
}

uint64_t gdblood_sys_variant_to_object(const void *var_ptr) {
    // A Variant remembers an object that has been freed. GDScript shows it as null; so do handles.
    uint64_t object_id = var_ptr ? g_rt.variant_get_object_instance_id(var_ptr) : 0;
    return gdblood_find_object(object_id) ? object_id : 0;
}

static void *gdblood_find_singleton(const uint8_t *name, size_t name_len) {
    if (!g_rt.global_get_singleton || !g_rt.string_name_new_utf8) {
        return NULL;
    }
    gdblood_string_name_t sn = {{0}};
    g_rt.string_name_new_utf8(&sn, (const char *)(name ? name : (const uint8_t *)""), (GDExtensionInt)name_len);
    void *obj = g_rt.global_get_singleton(&sn);
    gdblood_destroy_string_name_safe(&sn);
    return obj;
}

uint64_t gdblood_sys_get_singleton(const uint8_t *name, size_t name_len) {
    return gdblood_id_of(gdblood_find_singleton(name, name_len));
}

void *gdblood_sys_get_method_bind(
    const uint8_t *class_name, size_t class_len,
    const uint8_t *method_name, size_t method_len,
    int64_t hash) {
    if (!g_rt.classdb_get_method_bind || !g_rt.string_name_new_utf8 || !class_name || !method_name) {
        return NULL;
    }
    gdblood_count_name_lookup();
    uint64_t name_hash = gdblood_hash_bytes(class_name, class_len, (uint64_t)hash);
    name_hash = gdblood_hash_bytes(method_name, method_len, name_hash);
    const gdblood_method_t *known =
        gdblood_known_method(name_hash, hash, class_name, class_len, method_name, method_len);
    if (known) {
        g_method_hits++;
        return known->method_bind;
    }

    const uint64_t age = atomic_load_explicit(&g_methods_age, memory_order_acquire);
    gdblood_string_name_t cls_sn = {{0}};
    gdblood_string_name_t mth_sn = {{0}};
    g_rt.string_name_new_utf8(&cls_sn, (const char *)class_name, (GDExtensionInt)class_len);
    g_rt.string_name_new_utf8(&mth_sn, (const char *)method_name, (GDExtensionInt)method_len);
    void *mb = (void *)g_rt.classdb_get_method_bind(&cls_sn, &mth_sn, (GDExtensionInt)hash);
    gdblood_destroy_string_name_safe(&cls_sn);
    gdblood_destroy_string_name_safe(&mth_sn);

    gdblood_remember_method(name_hash, hash, class_name, class_len, method_name, method_len, mb, age);
    return mb;
}

// A utility function, such as `sin` or `print`, is kept beside the methods, under a class with no name.
void *gdblood_sys_get_utility_function(const uint8_t *name, size_t name_len, int64_t hash) {
    if (!g_rt.variant_get_ptr_utility_function || !g_rt.string_name_new_utf8 || !name) {
        return NULL;
    }
    uint64_t name_hash = gdblood_hash_bytes(name, name_len, (uint64_t)hash);
    const gdblood_method_t *known = gdblood_known_method(name_hash, hash, "", 0, name, name_len);
    if (known) {
        return known->method_bind;
    }
    const uint64_t age = atomic_load_explicit(&g_methods_age, memory_order_acquire);
    gdblood_string_name_t name_sn = {{0}};
    g_rt.string_name_new_utf8(&name_sn, (const char *)name, (GDExtensionInt)name_len);
    void *function = (void *)g_rt.variant_get_ptr_utility_function(&name_sn, (GDExtensionInt)hash);
    gdblood_destroy_string_name_safe(&name_sn);
    gdblood_remember_method(name_hash, hash, "", 0, name, name_len, function, age);
    return function;
}

// A method of a value type, such as `Vector2.rotated`, is kept beside the methods of classes.
void *gdblood_sys_get_value_method(
    int32_t variant_type, const uint8_t *type_name, size_t type_len, const uint8_t *name, size_t name_len, int64_t hash) {
    if (!g_rt.variant_get_ptr_builtin_method || !g_rt.string_name_new_utf8 || !type_name || !name) {
        return NULL;
    }
    uint64_t name_hash = gdblood_hash_bytes(name, name_len, gdblood_hash_bytes(type_name, type_len, (uint64_t)hash));
    const gdblood_method_t *known = gdblood_known_method(name_hash, hash, type_name, type_len, name, name_len);
    if (known) {
        return known->method_bind;
    }
    const uint64_t age = atomic_load_explicit(&g_methods_age, memory_order_acquire);
    gdblood_string_name_t name_sn = {{0}};
    g_rt.string_name_new_utf8(&name_sn, (const char *)name, (GDExtensionInt)name_len);
    void *method = (void *)g_rt.variant_get_ptr_builtin_method(
        (GDExtensionVariantType)variant_type, &name_sn, (GDExtensionInt)hash);
    gdblood_destroy_string_name_safe(&name_sn);
    gdblood_remember_method(name_hash, hash, type_name, type_len, name, name_len, method, age);
    return method;
}

// Godot has the next two in tables, so there is nothing to remember.
void *gdblood_sys_get_value_constructor(int32_t variant_type, int32_t index) {
    return g_rt.variant_get_ptr_constructor
        ? (void *)g_rt.variant_get_ptr_constructor((GDExtensionVariantType)variant_type, index) : NULL;
}

void *gdblood_sys_get_value_operator(int32_t op, int32_t left_type, int32_t right_type) {
    return g_rt.variant_get_ptr_operator_evaluator
        ? (void *)g_rt.variant_get_ptr_operator_evaluator((GDExtensionVariantOperator)op,
              (GDExtensionVariantType)left_type, (GDExtensionVariantType)right_type) : NULL;
}

static void *gdblood_construct_object(const uint8_t *class_name, size_t class_len) {
    if (!g_rt.classdb_construct_object3 || !g_rt.string_name_new_utf8 || !class_name) {
        return NULL;
    }
    gdblood_string_name_t cls_sn = {{0}};
    g_rt.string_name_new_utf8(&cls_sn, (const char *)class_name, (GDExtensionInt)class_len);
    void *obj = g_rt.classdb_construct_object3(&cls_sn);
    gdblood_destroy_string_name_safe(&cls_sn);
    return obj;
}

uint64_t gdblood_sys_construct_object(const uint8_t *class_name, size_t class_len) {
    return gdblood_id_of(gdblood_construct_object(class_name, class_len));
}

void gdblood_sys_object_destroy(uint64_t object_id) {
    void *object = gdblood_find_object(object_id);
    if (object) {
        g_rt.object_destroy(object);
    } else {
        gdblood_report_in_caller(object_id ? "`free` called on a freed object" : "`free` called on a null object");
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

uint8_t gdblood_sys_object_is_alive(uint64_t object_id) {
    return gdblood_find_object(object_id) != NULL;
}

// The method or utility function at that address, or NULL.
static const gdblood_method_t *gdblood_method_at(const void *method_bind) {
    gdblood_methods_t *methods = atomic_load_explicit(&g_methods, memory_order_acquire);
    for (size_t i = 0; method_bind && methods && i < methods->capacity; ++i) {
        const gdblood_method_t *method = atomic_load_explicit(&methods->slots[i], memory_order_acquire);
        if (method && method->method_bind == method_bind) {
            return method;
        }
    }
    return NULL;
}

// `problem` completes a sentence that starts with "`Class.method`" or "`function`". The report
// names the Blood method that made the call as its source.
GDBLOOD_COLD void gdblood_report_refused_call(const void *method_bind, const char *problem) {
    char text[2 * GDBLOOD_MAX_NAME_BYTES + 96];
    const gdblood_method_t *found = gdblood_method_at(method_bind);
    if (found) {
        snprintf(text, sizeof(text), "`%.*s%s%.*s` %s", (int)found->class_len, found->names,
            found->class_len > 0 ? "." : "", (int)found->method_len, found->names + found->class_len, problem);
    } else {
        snprintf(text, sizeof(text), "method %s", problem);
    }
    gdblood_report_in_caller(text);
}

// A lost value may be the lambda that is called, and not an argument.
static const char *gdblood_bad_value_owner(const char *bad_value) {
    return bad_value == GDBLOOD_LOST_VALUE ? "the Callable" : "an argument";
}

static void gdblood_report_refused_argument(const void *method_bind, const char *bad_value) {
    char problem[96];
    snprintf(problem, sizeof(problem), "not called: %s %s", gdblood_bad_value_owner(bad_value), bad_value);
    gdblood_report_refused_call(method_bind, problem);
}

GDBLOOD_COLD void gdblood_report_freed_argument(const void *method_bind, int64_t position) {
    char problem[64];
    snprintf(problem, sizeof(problem), "not called: argument %d is a freed object", (int)position);
    gdblood_report_refused_call(method_bind, problem);
}

// The object to call, or NULL after reporting why there is none, so that a typo or a missing
// object does not pass for a result.
static void *gdblood_callee(const void *method_bind, uint64_t object_id) {
    void *object = method_bind ? gdblood_find_object(object_id) : NULL;
    if (!object) {
        gdblood_report_refused_call(method_bind,
            !method_bind ? "not found in the running Godot version"
                : object_id ? "called on a freed object" : "called on a null object");
    }
    return object;
}

void gdblood_sys_ptrcall_void_f64(void *method_bind, uint64_t object_id, double value) {
    void *object = gdblood_callee(method_bind, object_id);
    if (!object) { return; }
    GDExtensionConstTypePtr args[1] = {&value};
    gdblood_engine_ptrcall(method_bind, object, args, NULL);
}

void gdblood_sys_ptrcall_vec2_0(void *method_bind, uint64_t object_id, float *out_x, float *out_y) {
    gdblood_vec2_t ret = {0.0f, 0.0f};
    void *object = gdblood_callee(method_bind, object_id);
    if (object) {
        gdblood_engine_ptrcall(method_bind, object, NULL, &ret);
    }
    if (out_x) { *out_x = ret.x; }
    if (out_y) { *out_y = ret.y; }
}

void gdblood_sys_ptrcall_vec3_0(
    void *method_bind, uint64_t object_id, float *out_x, float *out_y, float *out_z) {
    gdblood_vec3_t ret = {0.0f, 0.0f, 0.0f};
    void *object = gdblood_callee(method_bind, object_id);
    if (object) {
        gdblood_engine_ptrcall(method_bind, object, NULL, &ret);
    }
    if (out_x) { *out_x = ret.x; }
    if (out_y) { *out_y = ret.y; }
    if (out_z) { *out_z = ret.z; }
}

void gdblood_sys_ptrcall_color_0(
    void *method_bind, uint64_t object_id, float *out_r, float *out_g, float *out_b, float *out_a) {
    gdblood_color_t ret = {0.0f, 0.0f, 0.0f, 0.0f};
    void *object = gdblood_callee(method_bind, object_id);
    if (object) {
        gdblood_engine_ptrcall(method_bind, object, NULL, &ret);
    }
    if (out_r) { *out_r = ret.r; }
    if (out_g) { *out_g = ret.g; }
    if (out_b) { *out_b = ret.b; }
    if (out_a) { *out_a = ret.a; }
}

void gdblood_sys_ptrcall_void_string_name(void *method_bind, uint64_t object_id, const void *sn_ptr) {
    void *object = gdblood_callee(method_bind, object_id);
    if (!object || !sn_ptr) { return; }
    GDExtensionConstTypePtr args[1] = {sn_ptr};
    gdblood_engine_ptrcall(method_bind, object, args, NULL);
}

void gdblood_sys_ptrcall_string_name_0(void *method_bind, uint64_t object_id, void *out_sn) {
    void *object = gdblood_callee(method_bind, object_id);
    if (!object || !out_sn) { return; }
    gdblood_engine_ptrcall(method_bind, object, NULL, out_sn);
}

void gdblood_sys_ptrcall_string_0(void *method_bind, uint64_t object_id, void *out_string) {
    void *object = gdblood_callee(method_bind, object_id);
    if (!object || !out_string) { return; }
    gdblood_engine_ptrcall(method_bind, object, NULL, out_string);
}

uint64_t gdblood_sys_ptrcall_obj_0(void *method_bind, uint64_t object_id) {
    void *object = gdblood_callee(method_bind, object_id);
    if (!object) { return 0; }
    void *ret = NULL;
    gdblood_engine_ptrcall(method_bind, object, NULL, &ret);
    return gdblood_id_of(ret);
}

void gdblood_sys_ptrcall_void_obj(void *method_bind, uint64_t object_id, uint64_t argument_id) {
    void *object = gdblood_callee(method_bind, object_id);
    if (!object) { return; }
    void *argument = gdblood_find_object(argument_id);
    if (!argument && argument_id) {
        gdblood_report_freed_argument(method_bind, 1);
        return;
    }
    GDExtensionConstTypePtr args[1] = {&argument};
    gdblood_engine_ptrcall(method_bind, object, args, NULL);
}

// ---------------------------------------------------------------------------
// Numbered calls
//
// What the generated bindings use for a method whose arguments and result are plain values. One C call does
// everything: the method comes from its number, the object is checked, and the arguments are locals of the C
// function, so that a call back into Blood cannot touch them. `method` is "Class.method", read only when the
// number has no method yet or something goes wrong.
// ---------------------------------------------------------------------------

#define GDBLOOD_METHOD_ARGS number, method, method_len, hash

GDBLOOD_COLD void *gdblood_find_numbered_method(GDBLOOD_METHOD) {
    const uint8_t *dot = method ? (const uint8_t *)memchr(method, '.', method_len) : NULL;
    if (!dot) {
        return NULL;
    }
    const uint64_t age = atomic_load_explicit(&g_methods_age, memory_order_acquire);
    const size_t class_len = (size_t)(dot - method);
    void *found = gdblood_sys_get_method_bind(method, class_len, dot + 1, method_len - class_len - 1, hash);
    if (found && number < GDBLOOD_METHOD_SLOTS) {
        atomic_store_explicit(&g_method_slots[number], found, memory_order_release);
        // The table was emptied meanwhile, so this may be a method of the time before.
        if (age != atomic_load(&g_methods_age)) {
            atomic_store_explicit(&g_method_slots[number], NULL, memory_order_relaxed);
        }
    }
    return found;
}

GDBLOOD_HOT void *gdblood_numbered_method(GDBLOOD_METHOD) {
    void *found = GDBLOOD_LIKELY(number < GDBLOOD_METHOD_SLOTS)
        ? atomic_load_explicit(&g_method_slots[number], memory_order_acquire) : NULL;
    return GDBLOOD_LIKELY(found) ? found : gdblood_find_numbered_method(GDBLOOD_METHOD_ARGS);
}

// Finds an object as gdblood_find_object does, but without asking Godot when it is the one whose callback is
// running, as in `node.set_rotation(..)` in its own `_process`. Godot tells this build when it frees that one.
GDBLOOD_HOT void *gdblood_find_callee(uint64_t object_id) {
    const gdblood_frame_t *frame = g_frame;
    const gdblood_instance_t *own = frame ? frame->instance : NULL;
    // Another thread may free the object right now, and the record may go to a new one, whose id its `init` can hand
    // out before the record has it. So the id is read on both sides of the address:
    // - The first read finds the id, which is stored after its address. So the address is that one or a later one.
    // - A later one is stored after the id became 0, and Godot never uses an id twice. So the second read would not
    //   find the id again.
    if (own && object_id) {
        GDBLOOD_TEST_RACE(GDBLOOD_RACE_READ_ID);
        if (atomic_load_explicit(&own->live_id, memory_order_acquire) == object_id) {
            GDBLOOD_TEST_RACE(GDBLOOD_RACE_READ_ADDRESS);
            void *object = atomic_load_explicit(&own->object, memory_order_acquire);
            GDBLOOD_TEST_RACE(GDBLOOD_RACE_READ_ID_AGAIN);
            if (atomic_load_explicit(&own->live_id, memory_order_acquire) == object_id) {
                return object;
            }
        }
    }
    return gdblood_find_object(object_id);
}

GDBLOOD_COLD void gdblood_report_refused_number(const void *found, const uint8_t *method, size_t method_len, uint64_t object_id) {
    char text[2 * GDBLOOD_MAX_NAME_BYTES + 96];
    snprintf(text, sizeof(text), "`%.*s` %s", (int)(method_len < 2 * GDBLOOD_MAX_NAME_BYTES ? method_len : 2 * GDBLOOD_MAX_NAME_BYTES),
        (const char *)method, !found ? "not found in the running Godot version"
            : object_id ? "called on a freed object" : "called on a null object");
    gdblood_report_in_caller(text);
}

// Calls the method, or reports why it cannot and leaves `ret` as it is.
GDBLOOD_HOT uint8_t gdblood_call_number(
    GDBLOOD_METHOD, uint64_t object_id, const GDExtensionConstTypePtr *args, void *ret) {
    void *found = gdblood_numbered_method(GDBLOOD_METHOD_ARGS);
    void *object = found ? gdblood_find_callee(object_id) : NULL;
    if (!GDBLOOD_LIKELY(object)) {
        gdblood_report_refused_number(found, method, method_len, object_id);
        return 0;
    }
    gdblood_engine_ptrcall(found, object, args, ret);
    return 1;
}

void *gdblood_sys_numbered_method(GDBLOOD_METHOD) { return gdblood_numbered_method(GDBLOOD_METHOD_ARGS); }

void gdblood_sys_begin_numbered(GDBLOOD_METHOD, uint64_t object_id) {
    gdblood_sys_ptrcall_begin(gdblood_numbered_method(GDBLOOD_METHOD_ARGS), object_id);
}

#define GDBLOOD_CALL_ONE(suffix, type) \
    void gdblood_sys_call_void_##suffix(GDBLOOD_METHOD, uint64_t object_id, type value) { \
        const GDExtensionConstTypePtr args[1] = {&value}; \
        gdblood_call_number(GDBLOOD_METHOD_ARGS, object_id, args, NULL); \
    }

GDBLOOD_CALL_ONE(f64, double)
GDBLOOD_CALL_ONE(i64, int64_t)
GDBLOOD_CALL_ONE(vec2, gdblood_vec2_t)
GDBLOOD_CALL_ONE(vec3, gdblood_vec3_t)
GDBLOOD_CALL_ONE(vec4, gdblood_color_t)

// Larger structs come by address, from Blood memory that a nested call may change, so they are copied.
#define GDBLOOD_CALL_ONE_POD(bytes) \
    void gdblood_sys_call_void_pod##bytes(GDBLOOD_METHOD, uint64_t object_id, const void *value) { \
        _Alignas(8) uint8_t copy[bytes]; \
        memcpy(copy, value, sizeof(copy)); \
        const GDExtensionConstTypePtr args[1] = {copy}; \
        gdblood_call_number(GDBLOOD_METHOD_ARGS, object_id, args, NULL); \
    }

GDBLOOD_CALL_ONE_POD(24)
GDBLOOD_CALL_ONE_POD(36)
GDBLOOD_CALL_ONE_POD(48)
GDBLOOD_CALL_ONE_POD(64)

// Up to eight cells of eight bytes hold the arguments, each from a cell of its own on. `layout` has two bits for each
// cell: 1 where a value begins, 2 where an object's id is, and 0 where a value goes on or nothing is. A `bool` or
// `float` of fewer bytes is at the start of its cell, as on every platform Godot has: they are all little-endian.
GDBLOOD_HOT uint8_t gdblood_call_cells(
    GDBLOOD_METHOD, uint64_t object_id, uint32_t layout, uint64_t *cells, uint32_t cell_count, void *ret) {
    void *found = gdblood_numbered_method(GDBLOOD_METHOD_ARGS);
    void *object = found ? gdblood_find_callee(object_id) : NULL;
    if (!GDBLOOD_LIKELY(object)) {
        gdblood_report_refused_number(found, method, method_len, object_id);
        return 0;
    }
    GDExtensionConstTypePtr args[8];
    uint32_t count = 0;
    for (uint32_t i = 0; layout && i < cell_count; ++i, layout >>= 2) {
        if ((layout & 3) == 0) {
            continue;
        }
        if (layout & 2) {
            const uint64_t id = cells[i];
            void *argument = gdblood_find_callee(id);
            if (id && !argument) {
                gdblood_report_freed_argument(found, (int64_t)count + 1);
                return 0;
            }
            memcpy(&cells[i], &argument, sizeof(argument));
        }
        args[count++] = &cells[i];
    }
    gdblood_engine_ptrcall(found, object, args, ret);
    return 1;
}

// One result type gives three functions: no arguments, up to four cells and up to eight.
#define GDBLOOD_CALL_RESULT(suffix, type) \
    type gdblood_sys_call0_##suffix(GDBLOOD_METHOD, uint64_t object_id) { \
        type ret; \
        memset(&ret, 0, sizeof(ret)); \
        gdblood_call_number(GDBLOOD_METHOD_ARGS, object_id, NULL, &ret); \
        return ret; \
    } \
    type gdblood_sys_call4_##suffix(GDBLOOD_METHOD, uint64_t object_id, uint32_t layout, \
        uint64_t a, uint64_t b, uint64_t c, uint64_t d) { \
        uint64_t cells[4] = {a, b, c, d}; \
        type ret; \
        memset(&ret, 0, sizeof(ret)); \
        gdblood_call_cells(GDBLOOD_METHOD_ARGS, object_id, layout, cells, 4, &ret); \
        return ret; \
    } \
    type gdblood_sys_call8_##suffix(GDBLOOD_METHOD, uint64_t object_id, uint32_t layout, \
        uint64_t a, uint64_t b, uint64_t c, uint64_t d, uint64_t e, uint64_t f, uint64_t g, uint64_t h) { \
        uint64_t cells[8] = {a, b, c, d, e, f, g, h}; \
        type ret; \
        memset(&ret, 0, sizeof(ret)); \
        gdblood_call_cells(GDBLOOD_METHOD_ARGS, object_id, layout, cells, 8, &ret); \
        return ret; \
    }


GDBLOOD_CALL_RESULT(i64, int64_t)  // `bool`, enums and `RID` too: Godot writes one byte or eight.
GDBLOOD_CALL_RESULT(f64, double)
GDBLOOD_CALL_RESULT(vec2, gdblood_vec2_t)
GDBLOOD_CALL_RESULT(vec3, gdblood_vec3_t)
GDBLOOD_CALL_RESULT(vec4, gdblood_color_t)
GDBLOOD_CALL_RESULT(vec2i, gdblood_vec2i_t)
GDBLOOD_CALL_RESULT(vec3i, gdblood_vec3i_t)
GDBLOOD_CALL_RESULT(vec4i, gdblood_vec4i_t)
GDBLOOD_CALL_RESULT(f32x6, gdblood_f32x6_t)
GDBLOOD_CALL_RESULT(f32x9, gdblood_f32x9_t)
GDBLOOD_CALL_RESULT(f32x12, gdblood_f32x12_t)
GDBLOOD_CALL_RESULT(f32x16, gdblood_f32x16_t)

void gdblood_sys_call0_void(GDBLOOD_METHOD, uint64_t object_id) {
    gdblood_call_number(GDBLOOD_METHOD_ARGS, object_id, NULL, NULL);
}

void gdblood_sys_call4_void(GDBLOOD_METHOD, uint64_t object_id, uint32_t layout, uint64_t a, uint64_t b, uint64_t c, uint64_t d) {
    uint64_t cells[4] = {a, b, c, d};
    gdblood_call_cells(GDBLOOD_METHOD_ARGS, object_id, layout, cells, 4, NULL);
}

void gdblood_sys_call8_void(GDBLOOD_METHOD, uint64_t object_id, uint32_t layout, uint64_t a, uint64_t b, uint64_t c, uint64_t d,
    uint64_t e, uint64_t f, uint64_t g, uint64_t h) {
    uint64_t cells[8] = {a, b, c, d, e, f, g, h};
    gdblood_call_cells(GDBLOOD_METHOD_ARGS, object_id, layout, cells, 8, NULL);
}

uint64_t gdblood_sys_call0_object(GDBLOOD_METHOD, uint64_t object_id) {
    void *ret = NULL;
    gdblood_call_number(GDBLOOD_METHOD_ARGS, object_id, NULL, &ret);
    return gdblood_id_of(ret);
}

uint64_t gdblood_sys_call4_object(GDBLOOD_METHOD, uint64_t object_id, uint32_t layout, uint64_t a, uint64_t b, uint64_t c, uint64_t d) {
    uint64_t cells[4] = {a, b, c, d};
    void *ret = NULL;
    gdblood_call_cells(GDBLOOD_METHOD_ARGS, object_id, layout, cells, 4, &ret);
    return gdblood_id_of(ret);
}

uint64_t gdblood_sys_call8_object(GDBLOOD_METHOD, uint64_t object_id, uint32_t layout, uint64_t a, uint64_t b, uint64_t c, uint64_t d,
    uint64_t e, uint64_t f, uint64_t g, uint64_t h) {
    uint64_t cells[8] = {a, b, c, d, e, f, g, h};
    void *ret = NULL;
    gdblood_call_cells(GDBLOOD_METHOD_ARGS, object_id, layout, cells, 8, &ret);
    return gdblood_id_of(ret);
}

// The id of a singleton of Godot's, which it has asked for once. A call checks the id like any other.
uint64_t gdblood_sys_numbered_singleton(uint32_t number, const uint8_t *name, size_t name_len) {
    const uint64_t known = number < GDBLOOD_SINGLETON_SLOTS
        ? atomic_load_explicit(&g_singleton_slots[number], memory_order_relaxed) : 0;
    if (known && gdblood_find_object(known)) {
        return known;
    }
    const uint64_t found = gdblood_sys_get_singleton(name, name_len);
    if (number < GDBLOOD_SINGLETON_SLOTS) {
        atomic_store_explicit(&g_singleton_slots[number], found, memory_order_relaxed);
    }
    return found;
}

// Plain values go into the staged call from the caller's own struct.
void gdblood_sys_push_pod(const void *value, size_t byte_size) {
    if (g_ptrcall_stage.arg_count >= GDBLOOD_MAX_STAGED_ARGS || byte_size > sizeof(gdblood_pod_t)) {
        g_ptrcall_stage.overflowed = 1;
        return;
    }
    gdblood_ptarg_t *slot = &g_ptrcall_stage.args[g_ptrcall_stage.arg_count++];
    slot->kind = GDBLOOD_PTARG_POD;
    memcpy(&slot->data.pod, value, byte_size);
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
            case GDBLOOD_PTARG_OBJ: out_ptrs[i] = &arg->data.obj.found; break;
            case GDBLOOD_PTARG_STRING: out_ptrs[i] = &arg->data.str; break;
            case GDBLOOD_PTARG_STRING_NAME: out_ptrs[i] = &arg->data.sn; break;
            case GDBLOOD_PTARG_KNOWN_NAME: out_ptrs[i] = arg->data.known_name; break;
            case GDBLOOD_PTARG_POD: out_ptrs[i] = &arg->data.pod; break;
            case GDBLOOD_PTARG_BUILTIN: out_ptrs[i] = arg->data.builtin; break;
            case GDBLOOD_PTARG_BORROWED_BUILTIN: out_ptrs[i] = arg->data.borrowed_builtin; break;
            case GDBLOOD_PTARG_VARIANT: out_ptrs[i] = &arg->data.var; break;
        }
    }
}

// Finds the objects to pass, or reports the first one that is gone.
static uint8_t gdblood_find_staged_objects(gdblood_ptrcall_stage_t *stage) {
    for (int64_t i = 0; i < stage->arg_count; ++i) {
        gdblood_ptarg_t *arg = &stage->args[i];
        if (arg->kind != GDBLOOD_PTARG_OBJ) {
            continue;
        }
        arg->data.obj.found = gdblood_find_object(arg->data.obj.id);
        if (!arg->data.obj.found && arg->data.obj.id) {
            gdblood_report_freed_argument(stage->method_bind, i + 1);
            return 0;
        }
    }
    return 1;
}

// Whether printing or converting the value can run a script, such as an object's `_to_string`.
static uint8_t gdblood_may_run_script(const gdblood_variant_t *value) {
    GDExtensionVariantType type = g_rt.variant_get_type(value);
    return type == GDEXTENSION_VARIANT_TYPE_OBJECT || type == GDEXTENSION_VARIANT_TYPE_ARRAY ||
        type == GDEXTENSION_VARIANT_TYPE_DICTIONARY;
}

// Whether a utility function can run a script whatever it is given. What Godot prints goes to every `Logger` too,
// and the others make objects.
static uint8_t gdblood_always_may_run_script(const void *utility) {
    static const char *const names[] = {"print", "push_", "str_to_var", "bytes_to_var_with_objects"};
    const gdblood_method_t *function = gdblood_method_at(utility);
    for (size_t i = 0; function && i < sizeof(names) / sizeof(names[0]); ++i) {
        size_t len = strlen(names[i]);
        // The first two stand for all functions that begin with them.
        if ((i < 2 ? function->method_len >= len : function->method_len == len) &&
            memcmp(function->names, names[i], len) == 0) {
            return 1;
        }
    }
    return 0;
}

// Unlike a method, a utility function may be called inside `edit`, unless a script can run in it.
static void gdblood_call_utility(
    void *utility, const GDExtensionConstTypePtr *args, int64_t arg_count, uint8_t may_run_script, void *ret) {
    if (g_held_count > g_held_base && (may_run_script || gdblood_always_may_run_script(utility))) {
        gdblood_report_engine_call_in_closure();
    }
    ((GDExtensionPtrUtilityFunction)utility)(ret, args, (int)arg_count);
}

// Plain values cannot run a script, so unlike a method of an object these may be called inside `edit`.
static void gdblood_call_on_value(const gdblood_ptrcall_stage_t *call, const GDExtensionConstTypePtr *args, void *ret) {
    const int count = (int)call->arg_count;
    if (call->kind == GDBLOOD_CALL_VALUE_CONSTRUCTOR) {
        ((GDExtensionPtrConstructor)call->method_bind)(ret, args);
    } else if (call->kind == GDBLOOD_CALL_STATIC_VALUE_METHOD) {
        ((GDExtensionPtrBuiltInMethod)call->method_bind)(NULL, args, ret, count);
    } else if (call->kind == GDBLOOD_CALL_VALUE_METHOD && count >= 1) {
        // Godot declares the value as one it may change, which none of the bound methods does.
        ((GDExtensionPtrBuiltInMethod)call->method_bind)((GDExtensionTypePtr)args[0], args + 1, ret, count - 1);
    } else if (call->kind == GDBLOOD_CALL_VALUE_OPERATOR && count == 2) {
        ((GDExtensionPtrOperatorEvaluator)call->method_bind)(args[0], args[1], ret);
    }
}

static uint8_t gdblood_ptrcall_dispatch(void *ret_ptr) {
    // The engine can call back into Blood while this call runs (add_child runs
    // _ready), and that callback stages its own calls. Detach the arguments from
    // the thread-local stage first, or the nested call destroys them mid-use.
    gdblood_ptrcall_stage_t call;
    memcpy(&call, &g_ptrcall_stage,
        offsetof(gdblood_ptrcall_stage_t, args) +
            (size_t)g_ptrcall_stage.arg_count * sizeof(gdblood_ptarg_t));
    gdblood_reset_ptrcall_stage();
    const char *bad_value = gdblood_take_bad_value();

    uint8_t called = 0;
    void *object = NULL;
    if (call.overflowed) {
        gdblood_report_internal_error(
            "staged ptrcall arguments do not fit (GDBLOOD_MAX_STAGED_ARGS)", "gdblood_ptrcall");
    } else if (call.kind != GDBLOOD_CALL_METHOD && !call.method_bind) {
        gdblood_report_refused_call(NULL, "not found in the running Godot version");
    } else if (call.kind == GDBLOOD_CALL_METHOD && !(object = gdblood_callee(call.method_bind, call.object_id))) {
        // Reported.
    } else if (bad_value) {
        gdblood_report_refused_argument(call.method_bind, bad_value);
    } else if (gdblood_find_staged_objects(&call)) {
        GDExtensionConstTypePtr arg_ptrs[GDBLOOD_MAX_STAGED_ARGS];
        gdblood_ptrcall_build_arg_ptrs(&call, arg_ptrs);
        if (call.kind >= GDBLOOD_CALL_VALUE_METHOD) {
            gdblood_call_on_value(&call, arg_ptrs, ret_ptr);
        } else if (call.kind == GDBLOOD_CALL_UTILITY) {
            uint8_t may_run_script = 0;
            for (int64_t i = 0; i < call.arg_count; ++i) {
                may_run_script |= call.args[i].kind == GDBLOOD_PTARG_VARIANT &&
                    gdblood_may_run_script(&call.args[i].data.var);
            }
            gdblood_call_utility(call.method_bind, arg_ptrs, call.arg_count, may_run_script, ret_ptr);
        } else {
            gdblood_engine_ptrcall(
                call.method_bind, object, call.arg_count > 0 ? arg_ptrs : NULL, ret_ptr);
        }
        called = 1;
    }
    gdblood_destroy_ptrcall_args(&call);
    return called;
}

void gdblood_sys_ptrcall_begin(void *method_bind, uint64_t object_id) {
    gdblood_clear_ptrcall_stage();
    g_ptrcall_stage.method_bind = method_bind;
    g_ptrcall_stage.object_id = object_id;
}

void gdblood_sys_ptrcall_begin_static(void *method_bind) {
    gdblood_clear_ptrcall_stage();
    g_ptrcall_stage.method_bind = method_bind;
    g_ptrcall_stage.kind = GDBLOOD_CALL_STATIC_METHOD;
}

void gdblood_sys_ptrcall_begin_utility(void *utility) {
    gdblood_clear_ptrcall_stage();
    g_ptrcall_stage.method_bind = utility;
    g_ptrcall_stage.kind = GDBLOOD_CALL_UTILITY;
}

static void gdblood_begin_value_call(void *function, gdblood_call_kind_t kind) {
    gdblood_clear_ptrcall_stage();
    g_ptrcall_stage.method_bind = function;
    g_ptrcall_stage.kind = (uint8_t)kind;
}

void gdblood_sys_ptrcall_begin_value_method(void *method) {
    gdblood_begin_value_call(method, GDBLOOD_CALL_VALUE_METHOD);
}

void gdblood_sys_ptrcall_begin_static_value_method(void *method) {
    gdblood_begin_value_call(method, GDBLOOD_CALL_STATIC_VALUE_METHOD);
}

void gdblood_sys_ptrcall_begin_value_constructor(void *constructor) {
    gdblood_begin_value_call(constructor, GDBLOOD_CALL_VALUE_CONSTRUCTOR);
}

void gdblood_sys_ptrcall_begin_value_operator(void *evaluator) {
    gdblood_begin_value_call(evaluator, GDBLOOD_CALL_VALUE_OPERATOR);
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

void gdblood_sys_ptrcall_push_obj(uint64_t object_id) {
    if (g_ptrcall_stage.arg_count >= GDBLOOD_MAX_STAGED_ARGS) {
        g_ptrcall_stage.overflowed = 1;
        return;
    }
    gdblood_ptarg_t *slot = &g_ptrcall_stage.args[g_ptrcall_stage.arg_count++];
    slot->kind = GDBLOOD_PTARG_OBJ;
    slot->data.obj.id = object_id;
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
    // The cache drops no name before its thread or this build ends, so the call can use the name in place.
    const gdblood_string_name_t *known = gdblood_intern_string_name(utf8, len);
    if (known) {
        slot->kind = GDBLOOD_PTARG_KNOWN_NAME;
        slot->data.known_name = known;
        return;
    }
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

uint64_t gdblood_sys_ptrcall_commit_obj(void) {
    void *ret = NULL;
    gdblood_ptrcall_dispatch(&ret);
    return gdblood_id_of(ret);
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
        gdblood_free_at_thread_end();
    }
    g_rt.string_to_utf8(string_ptr, (char *)dst, (GDExtensionInt)ulen);
    g_last_utf8_len = ulen;
    return len;
}

float gdblood_sys_last_f32(int32_t index) {
    if (index < 0 || index >= 16) {
        return 0.0f;
    }
    return g_last_pod.f32[index];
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
    g_last_pod.f32[0] = x;
    g_last_pod.f32[1] = y;
    g_last_pod.f32[2] = 0.0f;
    g_last_pod.f32[3] = 0.0f;
}

void gdblood_sys_variant_read_vec3(const void *var_ptr) {
    float x = 0.0f, y = 0.0f, z = 0.0f;
    gdblood_sys_variant_to_vector3(var_ptr, &x, &y, &z);
    g_last_pod.f32[0] = x;
    g_last_pod.f32[1] = y;
    g_last_pod.f32[2] = z;
    g_last_pod.f32[3] = 0.0f;
}

void gdblood_sys_variant_read_color(const void *var_ptr) {
    float r = 0.0f, g = 0.0f, b = 0.0f, a = 0.0f;
    gdblood_sys_variant_to_color(var_ptr, &r, &g, &b, &a);
    g_last_pod.f32[0] = r;
    g_last_pod.f32[1] = g;
    g_last_pod.f32[2] = b;
    g_last_pod.f32[3] = a;
}

void gdblood_sys_ptrcall_commit_vec2_last(void) {
    gdblood_vec2_t ret = {0.0f, 0.0f};
    gdblood_ptrcall_dispatch(&ret);
    g_last_pod.f32[0] = ret.x;
    g_last_pod.f32[1] = ret.y;
    g_last_pod.f32[2] = 0.0f;
    g_last_pod.f32[3] = 0.0f;
}

void gdblood_sys_ptrcall_commit_vec3_last(void) {
    gdblood_vec3_t ret = {0.0f, 0.0f, 0.0f};
    gdblood_ptrcall_dispatch(&ret);
    g_last_pod.f32[0] = ret.x;
    g_last_pod.f32[1] = ret.y;
    g_last_pod.f32[2] = ret.z;
    g_last_pod.f32[3] = 0.0f;
}

void gdblood_sys_ptrcall_commit_color_last(void) {
    gdblood_color_t ret = {0.0f, 0.0f, 0.0f, 0.0f};
    gdblood_ptrcall_dispatch(&ret);
    g_last_pod.f32[0] = ret.r;
    g_last_pod.f32[1] = ret.g;
    g_last_pod.f32[2] = ret.b;
    g_last_pod.f32[3] = ret.a;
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
    gdblood_check_state_released();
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
    const gdblood_string_name_t *known_sn = gdblood_intern_string_name_hashed(signal_name, signal_len, 0);
    if (!known_sn) {
        g_rt.string_name_new_utf8(&sig_sn, (const char *)signal_name, (GDExtensionInt)signal_len);
    }
    g_rt.from_type[GDEXTENSION_VARIANT_TYPE_STRING_NAME](&sig_var, known_sn ? (void *)(uintptr_t)known_sn : (void *)&sig_sn);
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
            if (!known_sn) {
                gdblood_destroy_string_name_safe(&sig_sn);
            }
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
    if (!known_sn) {
        gdblood_destroy_string_name_safe(&sig_sn);
    }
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

static uint8_t gdblood_is_editor(void);

static uint8_t gdblood_file_exists(const gdblood_string_t *path) {
    void *file_exists = gdblood_sys_get_method_bind(
        (const uint8_t *)"FileAccess", 10, (const uint8_t *)"file_exists", 11, GDBLOOD_HASH_FILE_ACCESS_FILE_EXISTS);
    GDExtensionConstTypePtr args[1] = {path};
    GDExtensionBool exists = 0;
    if (file_exists) {
        g_rt.object_ptrcall(file_exists, NULL, args, &exists);
    }
    return exists;
}

// Makes `out` the path of `icons/Class.svg` in the project, if there is such a file. Only the editor shows it.
static uint8_t gdblood_find_icon(const uint8_t *class_name, size_t class_len, gdblood_string_t *out) {
    if (!gdblood_is_editor()) {
        return 0;
    }
    char path[GDBLOOD_MAX_NAME_BYTES + 32];
    const int length = snprintf(path, sizeof(path), "res://icons/%.*s.svg", (int)class_len, (const char *)class_name);
    if (length >= (int)sizeof(path)) {
        return 0;
    }
    gdblood_sys_string_new_utf8(out, (const uint8_t *)path, (size_t)length);
    return gdblood_file_exists(out);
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
    info.get_property_list_func = g_rt.property_list_cb;
    info.free_property_list_func = g_rt.free_property_list_cb;
    info.validate_property_func = g_rt.validate_property_cb;
    info.notification_func = g_rt.notification_cb ? gdblood_trampoline_notification : NULL;
    info.to_string_func = g_rt.to_string_cb ? gdblood_trampoline_to_string : NULL;
    info.reference_func = g_rt.reference_cb ? gdblood_trampoline_reference : NULL;
    info.unreference_func = g_rt.unreference_cb ? gdblood_trampoline_unreference : NULL;
    // Godot requires create_instance_func only for concrete classes.
    info.create_instance_func = (!is_virtual && !is_abstract && g_rt.create_cb) ? gdblood_trampoline_create : NULL;
    info.free_instance_func = gdblood_trampoline_free;
    // Without it Godot refuses to reload the extension.
    info.recreate_instance_func = g_rt.recreate_cb;
    info.get_virtual_func = g_rt.get_virtual_cb ? gdblood_trampoline_get_virtual : NULL;
    info.get_virtual_call_data_func = g_rt.virtual_data_cb;
    info.call_virtual_with_data_func = g_rt.virtual_call_cb;
    info.class_userdata = (void *)(intptr_t)class_tag;
    gdblood_string_t icon = {{0}};
    if (gdblood_find_icon(class_name, class_len, &icon)) {
        info.icon_path = &icon;
    }

    g_rt.classdb_register_class6(g_rt.library, &cls_sn, &parent_sn, &info);
    gdblood_destroy_string_safe(&icon);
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
    // Type nil declares a value that can be any Variant.
    prop->usage = variant_type == GDEXTENSION_VARIANT_TYPE_NIL
        ? usage | GDBLOOD_PROPERTY_USAGE_NIL_IS_VARIANT : usage;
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

void gdblood_sys_method_spec_set_return_class(
    const uint8_t *class_name, size_t class_len,
    uint32_t hint,
    const uint8_t *hint_string, size_t hint_len,
    uint32_t usage) {
    g_method_stage.return_class_len = gdblood_copy_bounded(
        g_method_stage.return_class_name, sizeof(g_method_stage.return_class_name),
        class_name, class_len, &g_method_stage.overflowed);
    g_method_stage.return_hint_len = gdblood_copy_bounded(
        g_method_stage.return_hint_string, sizeof(g_method_stage.return_hint_string),
        hint_string, hint_len, &g_method_stage.overflowed);
    g_method_stage.return_hint = hint;
    g_method_stage.return_usage = usage;
}

static void gdblood_stage_arg(
    gdblood_spec_stage_t *stage,
    const uint8_t *arg_name, size_t arg_len,
    int32_t variant_type,
    const uint8_t *class_name, size_t class_len,
    uint32_t hint,
    const uint8_t *hint_string, size_t hint_len,
    uint32_t usage) {
    if (stage->arg_count >= GDBLOOD_MAX_STAGED_ARGS) {
        stage->overflowed = 1;
        return;
    }
    gdblood_staged_arg_t *slot = &stage->args[stage->arg_count++];
    slot->name_len = gdblood_copy_bounded(
        slot->name, sizeof(slot->name), arg_name, arg_len, &stage->overflowed);
    slot->class_len = gdblood_copy_bounded(
        slot->class_name, sizeof(slot->class_name), class_name, class_len, &stage->overflowed);
    slot->hint_len = gdblood_copy_bounded(
        slot->hint_string, sizeof(slot->hint_string), hint_string, hint_len, &stage->overflowed);
    slot->variant_type = variant_type;
    slot->hint = hint;
    slot->usage = usage;
}

void gdblood_sys_method_spec_add_arg_ex(
    const uint8_t *arg_name, size_t arg_len,
    int32_t variant_type,
    const uint8_t *class_name, size_t class_len,
    uint32_t hint,
    const uint8_t *hint_string, size_t hint_len,
    uint32_t usage) {
    gdblood_stage_arg(
        &g_method_stage, arg_name, arg_len, variant_type, class_name, class_len, hint, hint_string, hint_len, usage);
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

static uint8_t gdblood_can_inspect(void);
static uint8_t gdblood_is_script_class(const uint8_t *name, size_t len);

// What a class says to `gdblood play` alone, such as `_play_load_save`. An exported game must not have a way to call it.
static uint8_t gdblood_is_for_play(const gdblood_spec_stage_t *stage) {
    return stage->member_len > 6 && memcmp(stage->member_name, "_play_", 6) == 0;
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
    if (gdblood_is_script_class((const uint8_t *)g_method_stage.class_name, g_method_stage.class_len)) {
        gdblood_clear_spec_stage(&g_method_stage);
        return (int32_t)GDEXTENSION_CALL_OK;
    }
    if (gdblood_is_for_play(&g_method_stage) && !gdblood_can_inspect()) {
        gdblood_clear_spec_stage(&g_method_stage);
        return (int32_t)GDEXTENSION_CALL_OK;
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
            g_method_stage.return_hint,
            (const uint8_t *)g_method_stage.return_hint_string, g_method_stage.return_hint_len,
            g_method_stage.return_usage);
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

static void gdblood_note_property(
    const uint8_t *class_name, size_t class_len, const gdblood_string_name_t *property);

void gdblood_sys_register_property(
    const uint8_t *class_name, size_t class_len,
    const uint8_t *prop_name, size_t prop_len,
    int32_t variant_type,
    const uint8_t *object_class, size_t object_class_len,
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
        variant_type, prop_name, prop_len, object_class, object_class_len, hint, hint_string, hint_len, usage);

    if (!gdblood_is_script_class(class_name, class_len)) {
        g_rt.classdb_register_property(g_rt.library, &cls_sn, &info, &setter_sn, &getter_sn);
    }
    gdblood_note_property(class_name, class_len, &prop_name_sn);

    gdblood_destroy_property_info(&prop_name_sn, &prop_cls_sn, &prop_hint_str);
    gdblood_destroy_string_name_safe(&cls_sn);
    gdblood_destroy_string_name_safe(&setter_sn);
    gdblood_destroy_string_name_safe(&getter_sn);
}

// A whole number that belongs to the class, or to `enum_name` in it.
void gdblood_sys_register_constant(
    const uint8_t *class_name, size_t class_len,
    const uint8_t *enum_name, size_t enum_len,
    const uint8_t *name, size_t name_len,
    int64_t value) {
    if (!g_rt.classdb_register_integer_constant || gdblood_is_script_class(class_name, class_len)) {
        return;
    }
    gdblood_string_name_t cls_sn = {{0}};
    gdblood_string_name_t enum_sn = {{0}};
    gdblood_string_name_t name_sn = {{0}};
    g_rt.string_name_new_utf8(&cls_sn, (const char *)class_name, (GDExtensionInt)class_len);
    g_rt.string_name_new_utf8(&enum_sn, (const char *)enum_name, (GDExtensionInt)enum_len);
    g_rt.string_name_new_utf8(&name_sn, (const char *)name, (GDExtensionInt)name_len);
    g_rt.classdb_register_integer_constant(g_rt.library, &cls_sn, &enum_sn, &name_sn, value, 0);
    gdblood_destroy_string_name_safe(&name_sn);
    gdblood_destroy_string_name_safe(&enum_sn);
    gdblood_destroy_string_name_safe(&cls_sn);
}

void gdblood_sys_register_property_group(
    const uint8_t *class_name, size_t class_len,
    const uint8_t *title, size_t title_len,
    uint8_t is_subgroup) {
    if (!g_rt.classdb_register_property_group || !g_rt.classdb_register_property_subgroup ||
        gdblood_is_script_class(class_name, class_len)) {
        return;
    }
    gdblood_string_name_t cls_sn = {{0}};
    gdblood_string_t title_str = {{0}};
    gdblood_string_t prefix = {{0}};
    g_rt.string_name_new_utf8(&cls_sn, (const char *)class_name, (GDExtensionInt)class_len);
    g_rt.string_new_utf8(&title_str, (const char *)title, (GDExtensionInt)title_len);
    g_rt.string_new_utf8(&prefix, "", 0);
    if (is_subgroup) {
        g_rt.classdb_register_property_subgroup(g_rt.library, &cls_sn, &title_str, &prefix);
    } else {
        g_rt.classdb_register_property_group(g_rt.library, &cls_sn, &title_str, &prefix);
    }
    gdblood_destroy_string_safe(&prefix);
    gdblood_destroy_string_safe(&title_str);
    gdblood_destroy_string_name_safe(&cls_sn);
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
    int32_t variant_type,
    const uint8_t *class_name, size_t class_len,
    uint32_t hint,
    const uint8_t *hint_string, size_t hint_len,
    uint32_t usage) {
    gdblood_stage_arg(
        &g_signal_stage, arg_name, arg_len, variant_type, class_name, class_len, hint, hint_string, hint_len, usage);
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
    if (gdblood_is_script_class((const uint8_t *)g_signal_stage.class_name, g_signal_stage.class_len)) {
        gdblood_clear_spec_stage(&g_signal_stage);
        return (int32_t)GDEXTENSION_CALL_OK;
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
            (const uint8_t *)arg->class_name, arg->class_len, arg->hint,
            (const uint8_t *)arg->hint_string, arg->hint_len, arg->usage);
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
    uint64_t object_id,
    const uint8_t *signal_name, size_t signal_len) {
    gdblood_clear_emit_stage();
    g_emit_stage.object_id = object_id;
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

static const char *gdblood_bad_value_in_signal(const char *bad_value) {
    return bad_value == GDBLOOD_FREED_VALUE ? "carries a freed object, which arrives as null"
        : bad_value == GDBLOOD_LOST_VALUE ? "carries a lambda or a `GodotValue` that no field keeps any more, which arrives empty"
        : "carries a value nested over 100 deep, and what is deeper arrives as null";
}

void gdblood_sys_emit_signal_push_object(uint64_t object_id) {
    if (g_emit_stage.arg_count >= GDBLOOD_MAX_STAGED_ARGS) {
        g_emit_stage.overflowed = 1;
        return;
    }
    gdblood_variant_from_object(
        &g_emit_stage.args[g_emit_stage.arg_count++], gdblood_find_value_object(object_id));
}

static int32_t gdblood_send_signal(gdblood_emit_stage_t *stage) {
    gdblood_check_state_released();
    // Taken before anything can refuse the signal, or the next call would answer for it.
    const char *bad_value = gdblood_take_bad_value();
    char problem[GDBLOOD_MAX_NAME_BYTES + 128];
    void *object = gdblood_find_object(stage->object_id);
    if (!object) {
        snprintf(problem, sizeof(problem), "signal `%s` emitted on a %s object", stage->signal_name,
            stage->object_id ? "freed" : "null");
        gdblood_report_in_caller(problem);
        gdblood_clear_emit_args(stage);
        return (int32_t)GDEXTENSION_CALL_ERROR_INSTANCE_IS_NULL;
    }
    if (bad_value) {
        snprintf(problem, sizeof(problem), "signal `%s` %s", stage->signal_name, gdblood_bad_value_in_signal(bad_value));
        gdblood_report_in_caller(problem);
    }
    const void *var_ptrs[GDBLOOD_MAX_STAGED_ARGS];
    for (int64_t i = 0; i < stage->arg_count; ++i) {
        var_ptrs[i] = &stage->args[i];
    }
    int32_t rc = gdblood_sys_object_emit_signal(
        object,
        (const uint8_t *)stage->signal_name, stage->signal_len,
        var_ptrs, stage->arg_count);
    gdblood_clear_emit_args(stage);
    return rc;
}

GDBLOOD_COLD void gdblood_report_signal(const char *format, const uint8_t *name, size_t name_len, const char *what) {
    char problem[GDBLOOD_MAX_NAME_BYTES + 128];
    snprintf(problem, sizeof(problem), format, (int)(name_len < GDBLOOD_MAX_NAME_BYTES ? name_len : GDBLOOD_MAX_NAME_BYTES),
        (const char *)name, what);
    gdblood_report_in_caller(problem);
}

static int32_t gdblood_emit_variant_args(
    uint64_t object_id, const uint8_t *name, size_t name_len, uint64_t name_hash,
    const char *bad_value, gdblood_variant_t *args, int64_t count) {
    void *object = gdblood_find_object(object_id);
    if (!object) {
        gdblood_report_signal("signal `%.*s` emitted on a %s object", name, name_len, object_id ? "freed" : "null");
        return (int32_t)GDEXTENSION_CALL_ERROR_INSTANCE_IS_NULL;
    }
    if (bad_value) {
        gdblood_report_signal("signal `%.*s` %s", name, name_len, gdblood_bad_value_in_signal(bad_value));
        object = gdblood_find_object(object_id);  // Reporting ran a logger's script.
        if (!object) {
            return (int32_t)GDEXTENSION_CALL_OK;
        }
    }
    gdblood_string_name_t own_name = {{0}};
    gdblood_variant_t name_var = {{0}};
    const gdblood_string_name_t *known = gdblood_intern_string_name_hashed(name, name_len, name_hash);
    if (!known) {
        g_rt.string_name_new_utf8(&own_name, (const char *)name, (GDExtensionInt)name_len);
    }
    g_rt.from_type[GDEXTENSION_VARIANT_TYPE_STRING_NAME](&name_var, known ? (void *)(uintptr_t)known : (void *)&own_name);
    const void *pointers[GDBLOOD_MAX_STAGED_ARGS + 1];
    pointers[0] = &name_var;
    for (int64_t i = 0; i < count; ++i) {
        pointers[i + 1] = &args[i];
    }
    gdblood_variant_t result;
    memset(&result, 0, sizeof(result));
    g_rt.variant_new_nil(&result);
    GDExtensionCallError call_error;
    memset(&call_error, 0, sizeof(call_error));
    g_rt.object_call(g_rt.mb_object_emit_signal, object, (const GDExtensionConstVariantPtr *)pointers,
        (GDExtensionInt)count + 1, &result, &call_error);
    g_rt.variant_destroy(&result);
    g_rt.variant_destroy(&name_var);
    if (!known) {
        gdblood_destroy_string_name_safe(&own_name);
    }
    return (int32_t)call_error.error;
}

// Emits a signal with the top `count` values as its arguments. They leave the value stack before any handler runs.
int32_t gdblood_sys_emit_values_hashed(
    uint64_t object_id, const uint8_t *name, size_t name_len, uint64_t name_hash, int64_t count) {
    if (count < 0 || count > GDBLOOD_MAX_STAGED_ARGS || count > g_values.count) {
        gdblood_report_internal_error("a signal has too many arguments", "gdblood_sys_emit_values");
        gdblood_clear_value_stack();
        return (int32_t)GDEXTENSION_CALL_ERROR_TOO_MANY_ARGUMENTS;
    }
    gdblood_check_state_released();
    gdblood_variant_t values[GDBLOOD_MAX_STAGED_ARGS];
    g_values.count -= count;
    if (count > 0) {
        memcpy(values, &g_values.items[g_values.count], (size_t)count * sizeof(values[0]));
    }
    const char *bad_value = gdblood_take_bad_value();
    int32_t error = gdblood_emit_variant_args(object_id, name, name_len, name_hash, bad_value, values, count);
    for (int64_t i = 0; i < count; ++i) {
        g_rt.variant_destroy(&values[i]);
    }
    return error;
}

int32_t gdblood_sys_emit_values(uint64_t object_id, const uint8_t *name, size_t name_len, int64_t count) {
    return gdblood_sys_emit_values_hashed(object_id, name, name_len, 0, count);
}

enum {
    GDBLOOD_FAST_ARG_BOOL = 1,
    GDBLOOD_FAST_ARG_INT = 2,
    GDBLOOD_FAST_ARG_FLOAT = 3,
    GDBLOOD_FAST_ARG_OBJECT = 4,
    GDBLOOD_FAST_ARG_VEC2 = 5,
    GDBLOOD_FAST_ARG_VEC2I = 6,
    GDBLOOD_FAST_ARG_NIL = 7,
};

// Zero-allocation fast emit path for 0..4 scalar, handle, or Vector2/Vector2i signal arguments.
int32_t gdblood_sys_emit_fast(
    uint64_t object_id, const uint8_t *name, size_t name_len, uint64_t name_hash,
    uint32_t count_and_tags, uint64_t a0, uint64_t a1, uint64_t a2, uint64_t a3) {
    const int64_t count = (int64_t)(count_and_tags & 7u);
    if (count > 4) {
        gdblood_report_internal_error("a fast signal has too many arguments", "gdblood_sys_emit_fast");
        return (int32_t)GDEXTENSION_CALL_ERROR_TOO_MANY_ARGUMENTS;
    }
    gdblood_check_state_released();
    gdblood_variant_t args[4];
    const uint64_t raw[4] = {a0, a1, a2, a3};
    for (int64_t i = 0; i < count; ++i) {
        const uint32_t tag = (count_and_tags >> (4u + (uint32_t)i * 4u)) & 0xFu;
        switch (tag) {
            case GDBLOOD_FAST_ARG_BOOL: {
                GDExtensionBool b = raw[i] ? 1 : 0;
                g_rt.from_type[GDEXTENSION_VARIANT_TYPE_BOOL](&args[i], &b);
                break;
            }
            case GDBLOOD_FAST_ARG_INT: {
                int64_t v = (int64_t)raw[i];
                g_rt.from_type[GDEXTENSION_VARIANT_TYPE_INT](&args[i], &v);
                break;
            }
            case GDBLOOD_FAST_ARG_FLOAT: {
                double d = 0.0;
                memcpy(&d, &raw[i], sizeof(d));
                g_rt.from_type[GDEXTENSION_VARIANT_TYPE_FLOAT](&args[i], &d);
                break;
            }
            case GDBLOOD_FAST_ARG_OBJECT: {
                gdblood_variant_from_object(&args[i], gdblood_find_value_object(raw[i]));
                break;
            }
            case GDBLOOD_FAST_ARG_VEC2: {
                uint32_t lo = (uint32_t)(raw[i] & 0xFFFFFFFFULL);
                uint32_t hi = (uint32_t)(raw[i] >> 32);
                gdblood_vec2_t v2;
                memcpy(&v2.x, &lo, sizeof(v2.x));
                memcpy(&v2.y, &hi, sizeof(v2.y));
                g_rt.from_type[GDEXTENSION_VARIANT_TYPE_VECTOR2](&args[i], &v2);
                break;
            }
            case GDBLOOD_FAST_ARG_VEC2I: {
                if (g_rt.from_type[GDEXTENSION_VARIANT_TYPE_VECTOR2I]) {
                    uint32_t lo = (uint32_t)(raw[i] & 0xFFFFFFFFULL);
                    uint32_t hi = (uint32_t)(raw[i] >> 32);
                    gdblood_vec2i_t v2i;
                    memcpy(&v2i.v[0], &lo, sizeof(v2i.v[0]));
                    memcpy(&v2i.v[1], &hi, sizeof(v2i.v[1]));
                    g_rt.from_type[GDEXTENSION_VARIANT_TYPE_VECTOR2I](&args[i], &v2i);
                } else {
                    g_rt.variant_new_nil(&args[i]);
                }
                break;
            }
            default:
                g_rt.variant_new_nil(&args[i]);
                break;
        }
    }
    const char *bad_value = gdblood_take_bad_value();
    int32_t error = gdblood_emit_variant_args(object_id, name, name_len, name_hash, bad_value, args, count);
    for (int64_t i = 0; i < count; ++i) {
        g_rt.variant_destroy(&args[i]);
    }
    return error;
}

// Moves the value on top of the value stack into the signal's arguments.
int32_t gdblood_sys_emit_signal_commit(void) {
    if (g_emit_stage.overflowed) {
        gdblood_report_internal_error(
            "emit_signal staging overflowed or truncated signal name",
            "gdblood_sys_emit_signal_commit");
        gdblood_take_bad_value();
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

static const gdblood_string_name_t *gdblood_intern_string_name_hashed(
    const uint8_t *utf8, size_t len, uint64_t pre_hash) {
    if (!utf8 || len >= GDBLOOD_MAX_NAME_BYTES || !g_rt.string_name_new_utf8) {
        return NULL;
    }
    gdblood_sync_thread_caches();
    const uint64_t hash = pre_hash ? pre_hash : gdblood_hash_bytes(utf8, len, 0);
    const size_t mask = GDBLOOD_STRING_NAME_CACHE_CAP - 1;
    const size_t slot = (size_t)hash & mask;
    for (size_t probe = 0; probe < GDBLOOD_NAME_PROBES; ++probe) {
        gdblood_sn_cache_entry_t *e = &g_sn_cache.entries[(slot + probe) & mask];
        if (!e->occupied) {
            gdblood_free_at_thread_end();
            e->occupied = 1;
            e->hash = hash;
            e->len = len;
            if (len > 0) {
                memcpy(e->text, utf8, len);
            }
            e->text[len] = '\0';
            gdblood_count_name_lookup();
            g_rt.string_name_new_utf8(&e->sn, e->text, (GDExtensionInt)len);
            g_sn_cache.count++;
            return &e->sn;
        }
        if (e->hash == hash && e->len == len && (len == 0 || memcmp(e->text, utf8, len) == 0)) {
            return &e->sn;
        }
    }
    return NULL;
}

static const gdblood_string_name_t *gdblood_intern_string_name(const uint8_t *utf8, size_t len) {
    return gdblood_intern_string_name_hashed(utf8, len, 0);
}

int32_t gdblood_sys_string_name_equals_utf8(const void *sn_ptr, const uint8_t *utf8, size_t len) {
    if (!sn_ptr) {
        return 0;
    }
    // Asked only while Godot looks up which virtual methods a class has. Equal names are one name to Godot.
    gdblood_string_name_t name = {{0}};
    g_rt.string_name_new_utf8(&name, (const char *)(utf8 ? utf8 : (const uint8_t *)""), (GDExtensionInt)len);
    const int32_t equal = memcmp(sn_ptr, &name, sizeof(name)) == 0;
    gdblood_destroy_string_name_safe(&name);
    return equal;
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

// Plain value types (Rect2, Transform2D, Vector2i, ...) cross four components at a time.
void gdblood_sys_stage_f32x4(int32_t first_index, float a, float b, float c, float d) {
    if (first_index < 0 || first_index > 12) {
        return;
    }
    g_staged_pod.f32[first_index] = a;
    g_staged_pod.f32[first_index + 1] = b;
    g_staged_pod.f32[first_index + 2] = c;
    g_staged_pod.f32[first_index + 3] = d;
}

void gdblood_sys_stage_i32x4(int32_t first_index, int32_t a, int32_t b, int32_t c, int32_t d) {
    if (first_index < 0 || first_index > 12) {
        return;
    }
    g_staged_pod.i32[first_index] = a;
    g_staged_pod.i32[first_index + 1] = b;
    g_staged_pod.i32[first_index + 2] = c;
    g_staged_pod.i32[first_index + 3] = d;
}

int32_t gdblood_sys_last_i32(int32_t index) {
    return (index < 0 || index >= 16) ? 0 : g_last_pod.i32[index];
}

static size_t gdblood_pod_bytes(int32_t byte_size) {
    return (byte_size < 0 || (size_t)byte_size > sizeof(gdblood_pod_t)) ? 0 : (size_t)byte_size;
}

void gdblood_sys_load_pod(const void *src, int32_t byte_size) {
    memset(&g_last_pod, 0, sizeof(g_last_pod));
    if (src) {
        memcpy(&g_last_pod, src, gdblood_pod_bytes(byte_size));
    }
}

void gdblood_sys_store_staged_pod(void *dst, int32_t byte_size) {
    if (dst) {
        memcpy(dst, &g_staged_pod, gdblood_pod_bytes(byte_size));
    }
}

void gdblood_sys_ptrcall_commit_pod_last(void) {
    gdblood_pod_t ret;
    memset(&ret, 0, sizeof(ret));
    gdblood_ptrcall_dispatch(&ret);
    g_last_pod = ret;
}

// Value stack: Blood describes a Variant bottom-up (elements first, then the
// container) and the finished value is moved into a call, a return slot or an array.
static gdblood_variant_t *gdblood_value_slot(void) {
    if (g_values.count == g_values.capacity) {
        int64_t capacity = g_values.capacity ? g_values.capacity * 2 : 16;
        gdblood_variant_t *grown =
            (gdblood_variant_t *)realloc(g_values.items, (size_t)capacity * sizeof(*grown));
        if (!grown) {
            abort();
        }
        g_values.items = grown;
        g_values.capacity = capacity;
        gdblood_free_at_thread_end();
    }
    gdblood_variant_t *slot = &g_values.items[g_values.count++];
    memset(slot, 0, sizeof(*slot));
    return slot;
}

static gdblood_variant_t gdblood_value_pop(void) {
    gdblood_variant_t value = {{0}};
    if (g_values.count > 0) {
        value = g_values.items[--g_values.count];
    } else {
        gdblood_report_internal_error("value stack is empty", "gdblood_value_pop");
        g_rt.variant_new_nil(&value);
    }
    return value;
}

// Moves the top `count` values, oldest first, into a new heap array.
static gdblood_variant_t *gdblood_values_detach(int64_t count) {
    if (count < 0 || count > g_values.count) {
        gdblood_report_internal_error("value stack holds fewer values than requested", "gdblood_values_detach");
        return NULL;
    }
    gdblood_variant_t *values =
        (gdblood_variant_t *)malloc((size_t)(count > 0 ? count : 1) * sizeof(*values));
    if (!values) {
        abort();
    }
    g_values.count -= count;
    if (count > 0) {
        memcpy(values, &g_values.items[g_values.count], (size_t)count * sizeof(*values));
    }
    return values;
}

static void gdblood_values_free(gdblood_variant_t *values, int64_t count) {
    for (int64_t i = 0; values && i < count; ++i) {
        gdblood_destroy_variant_safe(&values[i]);
    }
    free(values);
}

static uint64_t gdblood_keep_callable(const gdblood_variant_t *callable);
static gdblood_variant_t *gdblood_box_new_nil(void);
static const void **gdblood_values_pointers(const gdblood_variant_t *values, int64_t count) {
    const void **pointers = (const void **)malloc((size_t)(count > 0 ? count : 1) * sizeof(void *));
    if (!pointers) {
        abort();
    }
    for (int64_t i = 0; i < count; ++i) {
        pointers[i] = &values[i];
    }
    return pointers;
}

static void gdblood_variant_construct(
    int32_t variant_type, gdblood_variant_t *out, const gdblood_variant_t *args, int32_t arg_count) {
    GDExtensionConstVariantPtr arg_ptrs[4] = {NULL, NULL, NULL, NULL};
    for (int32_t i = 0; i < arg_count && i < 4; ++i) {
        arg_ptrs[i] = &args[i];
    }
    GDExtensionCallError err;
    memset(&err, 0, sizeof(err));
    g_rt.variant_construct((GDExtensionVariantType)variant_type, out, arg_ptrs, arg_count, &err);
    if (err.error != GDEXTENSION_CALL_OK) {
        gdblood_report_internal_error("could not construct a builtin value", "gdblood_variant_construct");
    }
}

// Calls a builtin method such as Array.size by name; `out` receives an owned Variant.
static void gdblood_variant_call(
    void *self, const char *method, const void *arg, gdblood_variant_t *out) {
    gdblood_string_name_t method_sn = {{0}};
    g_rt.string_name_new_utf8(&method_sn, method, (GDExtensionInt)strlen(method));
    GDExtensionConstVariantPtr args[1] = {arg};
    GDExtensionCallError err;
    memset(&err, 0, sizeof(err));
    g_rt.variant_call(self, &method_sn, args, arg ? 1 : 0, out, &err);
    gdblood_destroy_string_name_safe(&method_sn);
    if (err.error != GDEXTENSION_CALL_OK) {
        gdblood_report_internal_error("builtin method call failed", method);
    }
}

void gdblood_sys_value_push_too_deep(void) {
    gdblood_sys_value_push_nil();
    g_bad_value = GDBLOOD_DEEP_VALUE;
}
void gdblood_sys_value_push_nil(void) { g_rt.variant_new_nil(gdblood_value_slot()); }
void gdblood_sys_value_push_bool(uint8_t value) { gdblood_sys_variant_from_bool(gdblood_value_slot(), value); }
void gdblood_sys_value_push_i64(int64_t value) { gdblood_sys_variant_from_i64(gdblood_value_slot(), value); }
void gdblood_sys_value_push_f64(double value) { gdblood_sys_variant_from_f64(gdblood_value_slot(), value); }
void gdblood_sys_value_push_object(uint64_t object_id) {
    gdblood_variant_from_object(gdblood_value_slot(), gdblood_find_value_object(object_id));
}
void gdblood_sys_value_push_rid(int64_t id) {
    g_rt.from_type[GDEXTENSION_VARIANT_TYPE_RID](gdblood_value_slot(), &id);
}

// `variant_type` is String, StringName or NodePath.
void gdblood_sys_value_push_text(int32_t variant_type, const uint8_t *utf8, size_t len) {
    if (variant_type == GDEXTENSION_VARIANT_TYPE_STRING_NAME) {
        gdblood_sys_variant_from_string_name_utf8(gdblood_value_slot(), utf8, len);
        return;
    }
    if (variant_type == GDEXTENSION_VARIANT_TYPE_STRING) {
        gdblood_sys_string_set_variant(gdblood_value_slot(), utf8, len);
        return;
    }
    gdblood_variant_t text = {{0}};
    gdblood_sys_string_set_variant(&text, utf8, len);
    gdblood_variant_construct(variant_type, gdblood_value_slot(), &text, 1);
    gdblood_destroy_variant_safe(&text);
}

void gdblood_sys_value_push_staged_pod(int32_t variant_type) {
    g_rt.from_type[variant_type](gdblood_value_slot(), &g_staged_pod);
}

static inline float *gdblood_packed_f32_at(void *array, GDExtensionInt index) {
    GDExtensionInterfacePackedFloat32ArrayOperatorIndex fn =
        (GDExtensionInterfacePackedFloat32ArrayOperatorIndex)(void (*)(void))
            g_rt.packed[GDEXTENSION_VARIANT_TYPE_PACKED_FLOAT32_ARRAY].at;
    return fn ? fn(array, index) : NULL;
}

static inline const float *gdblood_packed_f32_at_const(const void *array, GDExtensionInt index) {
    GDExtensionInterfacePackedFloat32ArrayOperatorIndexConst fn =
        (GDExtensionInterfacePackedFloat32ArrayOperatorIndexConst)(void (*)(void))
            g_rt.packed[GDEXTENSION_VARIANT_TYPE_PACKED_FLOAT32_ARRAY].at_const;
    return fn ? fn(array, index) : NULL;
}

static inline void *gdblood_packed_index_mut(int32_t variant_type, void *array, GDExtensionInt index) {
    if (variant_type == GDEXTENSION_VARIANT_TYPE_PACKED_FLOAT32_ARRAY) {
        return (void *)gdblood_packed_f32_at(array, index);
    }
    return g_rt.packed[variant_type].at ? (void *)g_rt.packed[variant_type].at(array, index) : NULL;
}

// Makes the array of `count` elements in `array`, which the caller destroys. If it returns 0, the array is empty.
static uint8_t gdblood_new_packed(int32_t variant_type, void *array, const void *data, int64_t count) {
    int64_t current_len = 0;
    if (count > 0 && gdblood_take_packed_scratch(variant_type, array, &current_len)) {
        int64_t error = 0;
        if (current_len != count) {
            const GDExtensionConstTypePtr args[1] = {&count};
            g_rt.packed[variant_type].resize(array, args, &error, 1);
        }
        void *first = error == 0 ? gdblood_packed_index_mut(variant_type, array, 0) : NULL;
        if (!first) {
            if (g_rt.destroy_type[variant_type]) {
                g_rt.destroy_type[variant_type](array);
            }
            g_rt.construct_type[variant_type](array, NULL);
            return 0;
        }
        memcpy(first, data, (size_t)count * g_rt.packed[variant_type].element_bytes);
        return 1;
    }
    g_rt.construct_type[variant_type](array, NULL);
    if (count <= 0) {
        return 0;
    }
    const GDExtensionConstTypePtr args[1] = {&count};
    int64_t error = 0;
    g_rt.packed[variant_type].resize(array, args, &error, 1);
    void *first = error == 0 ? gdblood_packed_index_mut(variant_type, array, 0) : NULL;
    if (!first) {
        return 0;
    }
    memcpy(first, data, (size_t)count * g_rt.packed[variant_type].element_bytes);
    return 1;
}

void gdblood_sys_value_push_array(int64_t count) {
    if (count > 0 && count <= g_values.count) {
        uint64_t moved[2] = {0, 0};
        const uint8_t is_moved = gdblood_new_packed(
            GDEXTENSION_VARIANT_TYPE_ARRAY, moved, &g_values.items[g_values.count - count], count);
        if (is_moved) {
            // The new Array has taken over the values, and its own slot is the first of theirs.
            g_values.count -= count;
            g_rt.from_type[GDEXTENSION_VARIANT_TYPE_ARRAY](gdblood_value_slot(), moved);
        }
        g_rt.destroy_type[GDEXTENSION_VARIANT_TYPE_ARRAY](moved);
        if (is_moved) {
            return;
        }
    }
    gdblood_variant_t *items = gdblood_values_detach(count);
    gdblood_variant_t array = {{0}};
    gdblood_variant_construct(GDEXTENSION_VARIANT_TYPE_ARRAY, &array, NULL, 0);
    for (int64_t i = 0; items && i < count; ++i) {
        gdblood_variant_t ignored = {{0}};
        gdblood_variant_call(&array, "push_back", &items[i], &ignored);
        gdblood_destroy_variant_safe(&ignored);
    }
    gdblood_values_free(items, count);
    *gdblood_value_slot() = array;
}

// Array(base, type, class_name, script) is the only way to make a typed one from a Variant.
void gdblood_sys_value_restrict_array(int32_t item_type, const uint8_t *class_name, size_t class_len) {
    gdblood_variant_t args[4] = {{{0}}};
    args[0] = gdblood_value_pop();
    gdblood_sys_variant_from_i64(&args[1], item_type);
    gdblood_sys_variant_from_string_name_utf8(&args[2], class_name, class_len);
    g_rt.variant_new_nil(&args[3]);
    gdblood_variant_t typed = {{0}};
    gdblood_variant_construct(GDEXTENSION_VARIANT_TYPE_ARRAY, &typed, args, 4);
    for (int i = 0; i < 4; ++i) {
        gdblood_destroy_variant_safe(&args[i]);
    }
    *gdblood_value_slot() = typed;
}

// Consumes `pair_count` entries pushed as key, value, key, value.
void gdblood_sys_value_push_dictionary(int64_t pair_count) {
    gdblood_variant_t *items = gdblood_values_detach(pair_count * 2);
    gdblood_variant_t dictionary = {{0}};
    gdblood_variant_construct(GDEXTENSION_VARIANT_TYPE_DICTIONARY, &dictionary, NULL, 0);
    for (int64_t i = 0; items && i < pair_count; ++i) {
        GDExtensionBool valid = 0;
        g_rt.variant_set(&dictionary, &items[i * 2], &items[i * 2 + 1], &valid);
    }
    gdblood_values_free(items, pair_count * 2);
    *gdblood_value_slot() = dictionary;
}

// `variant_type` is Callable or Signal; both are built from an object and a member name.
void gdblood_sys_value_push_member(
    int32_t variant_type, uint64_t object_id, const uint8_t *name, size_t name_len) {
    gdblood_variant_t member = {{0}};
    void *object = gdblood_find_value_object(object_id);
    if (!object) {
        gdblood_variant_construct(variant_type, &member, NULL, 0);
    } else {
        gdblood_variant_t args[2];
        memset(args, 0, sizeof(args));
        gdblood_variant_from_object(&args[0], object);
        gdblood_sys_variant_from_string_name_utf8(&args[1], name, name_len);
        gdblood_variant_construct(variant_type, &member, args, 2);
        gdblood_destroy_variant_safe(&args[0]);
        gdblood_destroy_variant_safe(&args[1]);
    }
    *gdblood_value_slot() = member;
}

// Replaces [callable, argument array] on top of the stack with callable.bindv(arguments).
void gdblood_sys_value_bind_callable(void) {
    gdblood_variant_t arguments = gdblood_value_pop();
    gdblood_variant_t callable = gdblood_value_pop();
    gdblood_variant_t bound = {{0}};
    gdblood_variant_call(&callable, "bindv", &arguments, &bound);
    gdblood_destroy_variant_safe(&arguments);
    gdblood_destroy_variant_safe(&callable);
    *gdblood_value_slot() = bound;
}

// The metadata of the object that keeps a Callable for Blood.
#define GDBLOOD_KEPT_META "gdblood_kept"

static int32_t gdblood_call_is_true(void *self, const char *method) {
    gdblood_variant_t answer = {{0}};
    gdblood_variant_call(self, method, NULL, &answer);
    const uint8_t is_true = gdblood_sys_variant_to_bool(&answer);
    gdblood_destroy_variant_safe(&answer);
    return is_true;
}

// Whether `callable` is more than the named method on top of the stack: a lambda, a static function, or a
// method with `unbind`. Then a new RefCounted object keeps it until the callback returns, by when the state or
// Godot has a reference of its own. Returns the object's id, or 0. Takes the named method from the stack.
uint64_t gdblood_sys_value_keep_callable(const void *callable) {
    gdblood_variant_t named = gdblood_value_pop();
    gdblood_variant_t self = {{0}};
    g_rt.variant_new_copy(&self, callable);
    uint64_t keeper_id = 0;
    if (!gdblood_call_is_true(&self, "is_standard") && !gdblood_call_is_true(&self, "is_null")) {
        gdblood_variant_t is_same = {{0}};
        GDExtensionBool valid = 0;
        g_rt.variant_evaluate(GDEXTENSION_VARIANT_OP_EQUAL, &named, &self, &is_same, &valid);
        if (!valid || !gdblood_sys_variant_to_bool(&is_same)) {
            keeper_id = gdblood_keep_callable(&self);
        }
        gdblood_destroy_variant_safe(&is_same);
    }
    gdblood_destroy_variant_safe(&self);
    gdblood_destroy_variant_safe(&named);
    return keeper_id;
}

// Pushes the Callable that `keeper_id` keeps.
void gdblood_sys_value_push_kept_callable(uint64_t keeper_id) {
    gdblood_variant_t callable = {{0}};
    gdblood_variant_t self = {{0}};
    void *keeper = g_makes_job_value ? NULL : gdblood_find_object(keeper_id);
    if (keeper) {
        gdblood_variant_from_object(&self, keeper);
    }
    // Null if another thread is just letting go of the last reference.
    if (keeper && gdblood_sys_variant_to_object(&self) == keeper_id) {
        gdblood_variant_t name = {{0}};
        gdblood_sys_variant_from_string_name_utf8(
            &name, (const uint8_t *)GDBLOOD_KEPT_META, strlen(GDBLOOD_KEPT_META));
        gdblood_variant_call(&self, "get_meta", &name, &callable);
        gdblood_destroy_variant_safe(&name);
    } else {
        g_bad_value = g_makes_job_value ? GDBLOOD_OBJECT_IN_JOB : GDBLOOD_LOST_VALUE;
        gdblood_variant_construct(GDEXTENSION_VARIANT_TYPE_CALLABLE, &callable, NULL, 0);
    }
    gdblood_destroy_variant_safe(&self);
    *gdblood_value_slot() = callable;
}

// The top of the stack in a box.
void *gdblood_sys_value_pop_box(void) {
    gdblood_variant_t *box = gdblood_box_new_nil();
    gdblood_destroy_variant_safe(box);
    *box = gdblood_value_pop();
    return box;
}

static const char *gdblood_packed_conversion(int32_t variant_type) {
    switch (variant_type) {
        case GDEXTENSION_VARIANT_TYPE_PACKED_INT32_ARRAY: return "to_int32_array";
        case GDEXTENSION_VARIANT_TYPE_PACKED_INT64_ARRAY: return "to_int64_array";
        case GDEXTENSION_VARIANT_TYPE_PACKED_FLOAT32_ARRAY: return "to_float32_array";
        case GDEXTENSION_VARIANT_TYPE_PACKED_FLOAT64_ARRAY: return "to_float64_array";
        case GDEXTENSION_VARIANT_TYPE_PACKED_VECTOR2_ARRAY: return "to_vector2_array";
        case GDEXTENSION_VARIANT_TYPE_PACKED_VECTOR3_ARRAY: return "to_vector3_array";
        case GDEXTENSION_VARIANT_TYPE_PACKED_COLOR_ARRAY: return "to_color_array";
        case GDEXTENSION_VARIANT_TYPE_PACKED_VECTOR4_ARRAY: return "to_vector4_array";
        default: return NULL;
    }
}

static void gdblood_value_push_packed(int32_t variant_type, const void *data, size_t byte_len) {
    if (!data || byte_len == 0) {
        gdblood_variant_construct(variant_type, gdblood_value_slot(), NULL, 0);
        return;
    }
    if (g_rt.packed[variant_type].element_bytes) {
        uint64_t array[2] = {0, 0};
        gdblood_new_packed(variant_type, array, data, (int64_t)(byte_len / g_rt.packed[variant_type].element_bytes));
        g_rt.from_type[variant_type](gdblood_value_slot(), array);
        g_rt.destroy_type[variant_type](array);
        return;
    }
    gdblood_variant_t bytes = {{0}};
    gdblood_variant_t size = {{0}};
    gdblood_variant_t ignored = {{0}};
    gdblood_variant_construct(GDEXTENSION_VARIANT_TYPE_PACKED_BYTE_ARRAY, &bytes, NULL, 0);
    gdblood_sys_variant_from_i64(&size, (int64_t)byte_len);
    gdblood_variant_call(&bytes, "resize", &size, &ignored);
    gdblood_destroy_variant_safe(&ignored);
    gdblood_destroy_variant_safe(&size);
    uint8_t *dst = g_rt.packed_byte_array_index(g_rt.packed_bytes_in_variant(&bytes), 0);
    if (dst) {
        memcpy(dst, data, byte_len);
    }
    const char *conversion = gdblood_packed_conversion(variant_type);
    if (conversion) {
        gdblood_variant_t converted = {{0}};
        gdblood_variant_call(&bytes, conversion, NULL, &converted);
        gdblood_destroy_variant_safe(&bytes);
        bytes = converted;
    }
    *gdblood_value_slot() = bytes;
}

void gdblood_sys_value_push_packed_u8(const uint8_t *data, size_t len) {
    gdblood_value_push_packed(GDEXTENSION_VARIANT_TYPE_PACKED_BYTE_ARRAY, data, len);
}
void gdblood_sys_value_push_packed_i32(const int32_t *data, size_t len) {
    gdblood_value_push_packed(GDEXTENSION_VARIANT_TYPE_PACKED_INT32_ARRAY, data, len * sizeof(*data));
}
void gdblood_sys_value_push_packed_i64(const int64_t *data, size_t len) {
    gdblood_value_push_packed(GDEXTENSION_VARIANT_TYPE_PACKED_INT64_ARRAY, data, len * sizeof(*data));
}
void gdblood_sys_value_push_packed_f64(const double *data, size_t len) {
    gdblood_value_push_packed(GDEXTENSION_VARIANT_TYPE_PACKED_FLOAT64_ARRAY, data, len * sizeof(*data));
}
// Also Vector2, Vector3, Vector4 and Color arrays, flattened to their components.
void gdblood_sys_value_push_packed_f32(int32_t variant_type, const float *data, size_t len) {
    gdblood_value_push_packed(variant_type, data, len * sizeof(*data));
}

#define GDBLOOD_PACKED_STRUCT(name, type) \
    void gdblood_sys_push_packed_##name(int32_t variant_type, const type *data, size_t len) { \
        gdblood_value_push_packed(variant_type, data, len * sizeof(*data)); \
    } \
    uint8_t gdblood_sys_packed_copy_##name(const void *var_ptr, type *out, size_t len) { \
        return gdblood_packed_copy(var_ptr, out, len, sizeof(*out)); \
    }

// The number of elements of the packed array in a Variant, or -1 if it holds another type.
int64_t gdblood_sys_packed_len(const void *var_ptr, int32_t variant_type) {
    if (gdblood_sys_variant_get_type(var_ptr) != variant_type || !g_rt.packed[variant_type].element_bytes) {
        return -1;
    }
    int64_t count = 0;
    g_rt.packed[variant_type].size(g_rt.packed[variant_type].in_variant((GDExtensionVariantPtr)(uintptr_t)var_ptr), NULL, &count, 0);
    return count;
}

// Copies all elements out, or none if there are not `len` of `element_bytes`.
static uint8_t gdblood_packed_copy(const void *var_ptr, void *out, size_t len, size_t element_bytes) {
    const int32_t type = gdblood_sys_variant_get_type(var_ptr);
    // Strings are pointers, which nobody may copy as bytes.
    if (type == GDEXTENSION_VARIANT_TYPE_PACKED_STRING_ARRAY || g_rt.packed[type].element_bytes != element_bytes || gdblood_sys_packed_len(var_ptr, type) != (int64_t)len || len == 0) {
        return 0;
    }
    // The accessor that may write would first copy an array that is shared.
    const void *first = g_rt.packed[type].at_const(g_rt.packed[type].in_variant((GDExtensionVariantPtr)(uintptr_t)var_ptr), 0);
    if (!first) {
        return 0;
    }
    memcpy(out, first, len * element_bytes);
    return 1;
}

GDBLOOD_PACKED_STRUCT(u8, uint8_t)
GDBLOOD_PACKED_STRUCT(i32, int32_t)
GDBLOOD_PACKED_STRUCT(i64, int64_t)
GDBLOOD_PACKED_STRUCT(f32, float)
GDBLOOD_PACKED_STRUCT(f64, double)
GDBLOOD_PACKED_STRUCT(vector2, gdblood_vec2_t)
GDBLOOD_PACKED_STRUCT(vector3, gdblood_vec3_t)
GDBLOOD_PACKED_STRUCT(vector4, gdblood_color_t)

// Keeps text `index` of a PackedStringArray for gdblood_sys_last_utf8_copy, and returns its length.
int64_t gdblood_sys_packed_string_utf8(const void *var_ptr, int64_t index) {
    if (index < 0 || index >= gdblood_sys_packed_len(var_ptr, GDEXTENSION_VARIANT_TYPE_PACKED_STRING_ARRAY)) {
        return 0;
    }
    void *array = g_rt.packed[GDEXTENSION_VARIANT_TYPE_PACKED_STRING_ARRAY].in_variant((GDExtensionVariantPtr)(uintptr_t)var_ptr);
    return gdblood_capture_godot_string_utf8(g_rt.packed[GDEXTENSION_VARIANT_TYPE_PACKED_STRING_ARRAY].at_const(array, index));
}

// Turns the top `count` values, all Strings, into one PackedStringArray.
void gdblood_sys_value_push_strings(int64_t count) {
    uint64_t strings[2] = {0, 0};
    g_rt.construct_type[GDEXTENSION_VARIANT_TYPE_PACKED_STRING_ARRAY](strings, NULL);
    gdblood_string_t *first = NULL;
    if (count > 0 && count <= g_values.count) {
        const GDExtensionConstTypePtr args[1] = {&count};
        int64_t error = 0;
        g_rt.packed[GDEXTENSION_VARIANT_TYPE_PACKED_STRING_ARRAY].resize(strings, args, &error, 1);
        if (error == 0) {
            first = (gdblood_string_t *)(void *)g_rt.packed[GDEXTENSION_VARIANT_TYPE_PACKED_STRING_ARRAY].at(strings, 0);
        }
        g_values.count -= count;
        for (int64_t i = 0; i < count; ++i) {
            gdblood_variant_t *value = &g_values.items[g_values.count + i];
            if (first) {
                // The new elements are empty Strings, which own nothing, so a new one can be made over them.
                g_rt.to_type[GDEXTENSION_VARIANT_TYPE_STRING](&first[i], value);
            }
            gdblood_destroy_variant_safe(value);
        }
    }
    g_rt.from_type[GDEXTENSION_VARIANT_TYPE_PACKED_STRING_ARRAY](gdblood_value_slot(), strings);
    g_rt.destroy_type[GDEXTENSION_VARIANT_TYPE_PACKED_STRING_ARRAY](strings);
}

static uint8_t gdblood_is_builtin_type(int32_t variant_type) {
    return variant_type > 0 && variant_type < GDEXTENSION_VARIANT_TYPE_VARIANT_MAX &&
        g_rt.construct_type[variant_type] && g_rt.to_type[variant_type] && g_rt.from_type[variant_type];
}

// Moves the top value into the staged call, as a Variant (`variant_type` 0) or unwrapped.
void gdblood_sys_ptrcall_push_value(int32_t variant_type) {
    gdblood_variant_t value = gdblood_value_pop();
    if (g_ptrcall_stage.arg_count >= GDBLOOD_MAX_STAGED_ARGS ||
        (variant_type != 0 && !gdblood_is_builtin_type(variant_type))) {
        g_ptrcall_stage.overflowed = 1;
        gdblood_destroy_variant_safe(&value);
        return;
    }
    gdblood_ptarg_t *slot = &g_ptrcall_stage.args[g_ptrcall_stage.arg_count++];
    if (variant_type == 0) {
        slot->kind = GDBLOOD_PTARG_VARIANT;
        slot->data.var = value;
        return;
    }
    slot->kind = GDBLOOD_PTARG_BUILTIN;
    slot->builtin_type = variant_type;
    memset(slot->data.builtin, 0, sizeof(slot->data.builtin));
    g_rt.to_type[variant_type](slot->data.builtin, &value);
    gdblood_destroy_variant_safe(&value);
}

// Constructs a Packed*Array directly in the ptrcall stage, skipping the Variant wrapper round-trip.
static void gdblood_ptrcall_push_packed(int32_t variant_type, const void *data, size_t byte_len) {
    if (g_ptrcall_stage.arg_count >= GDBLOOD_MAX_STAGED_ARGS ||
        !gdblood_is_builtin_type(variant_type)) {
        g_ptrcall_stage.overflowed = 1;
        return;
    }
    if (g_rt.packed[variant_type].element_bytes) {
        gdblood_ptarg_t *slot = &g_ptrcall_stage.args[g_ptrcall_stage.arg_count++];
        slot->kind = GDBLOOD_PTARG_BUILTIN;
        slot->builtin_type = variant_type;
        memset(slot->data.builtin, 0, sizeof(slot->data.builtin));
        const int64_t count = (data && byte_len > 0)
            ? (int64_t)(byte_len / g_rt.packed[variant_type].element_bytes) : 0;
        gdblood_new_packed(variant_type, slot->data.builtin, data, count);
        return;
    }
    gdblood_value_push_packed(variant_type, data, byte_len);
    gdblood_sys_ptrcall_push_value(variant_type);
}

void gdblood_sys_ptrcall_push_packed_f32(int32_t variant_type, const float *data, size_t len) {
    if (len > SIZE_MAX / sizeof(*data)) {
        g_ptrcall_stage.overflowed = 1;
        return;
    }
    gdblood_ptrcall_push_packed(variant_type, data, len * sizeof(*data));
}

// ---------------------------------------------------------------------------
// Zero-copy FloatBuffer (direct PackedFloat32Array handle)
// ---------------------------------------------------------------------------

static void gdblood_float_buffer_unlink(gdblood_float_buffer_t *buf) {
    if (!buf->owner_frame) {
        return;
    }
    if (buf->frame_prev) {
        buf->frame_prev->frame_next = buf->frame_next;
    } else if (buf->owner_frame->float_buffers == buf) {
        buf->owner_frame->float_buffers = buf->frame_next;
    }
    if (buf->frame_next) {
        buf->frame_next->frame_prev = buf->frame_prev;
    }
    buf->owner_frame = NULL;
    buf->frame_prev = NULL;
    buf->frame_next = NULL;
}

static void gdblood_float_buffer_destroy_and_free(gdblood_float_buffer_t *buf) {
    if (!buf) {
        return;
    }
    gdblood_float_buffer_unlink(buf);
    if (buf->epoch == g_rt.epoch && g_rt.destroy_type[GDEXTENSION_VARIANT_TYPE_PACKED_FLOAT32_ARRAY]) {
        if (!gdblood_park_packed_scratch(GDEXTENSION_VARIANT_TYPE_PACKED_FLOAT32_ARRAY, buf->array)) {
            g_rt.destroy_type[GDEXTENSION_VARIANT_TYPE_PACKED_FLOAT32_ARRAY](buf->array);
        }
    }
    free(buf);
    atomic_fetch_sub_explicit(&g_live_float_buffers, 1, memory_order_relaxed);
}

static float *gdblood_float_buffer_ptrw(gdblood_float_buffer_t *buf) {
    if (!buf || buf->epoch != g_rt.epoch || buf->len <= 0) {
        return NULL;
    }
    if (buf->shared || !buf->ptr) {
        buf->ptr = gdblood_packed_f32_at(buf->array, 0);
        buf->shared = 0;
    }
    return buf->ptr;
}

static const float *gdblood_float_buffer_ptr(const gdblood_float_buffer_t *buf) {
    if (!buf || buf->epoch != g_rt.epoch || buf->len <= 0) {
        return NULL;
    }
    if (buf->ptr) {
        return buf->ptr;
    }
    return gdblood_packed_f32_at_const(buf->array, 0);
}

void *gdblood_sys_float_buffer_new(uint64_t len) {
    gdblood_float_buffer_t *buf = (gdblood_float_buffer_t *)calloc(1, sizeof(*buf));
    if (!buf) {
        abort();
    }
    buf->epoch = g_rt.epoch;
    int64_t current_len = 0;
    const uint8_t reused = gdblood_take_packed_scratch(
        GDEXTENSION_VARIANT_TYPE_PACKED_FLOAT32_ARRAY, buf->array, &current_len);
    if (!reused && g_rt.construct_type[GDEXTENSION_VARIANT_TYPE_PACKED_FLOAT32_ARRAY]) {
        g_rt.construct_type[GDEXTENSION_VARIANT_TYPE_PACKED_FLOAT32_ARRAY](buf->array, NULL);
    }
    if (len > 0 && len <= (uint64_t)INT64_MAX && len <= SIZE_MAX / sizeof(float) &&
        g_rt.packed[GDEXTENSION_VARIANT_TYPE_PACKED_FLOAT32_ARRAY].resize &&
        g_rt.packed[GDEXTENSION_VARIANT_TYPE_PACKED_FLOAT32_ARRAY].at) {
        const int64_t count = (int64_t)len;
        int64_t error = 0;
        if (!reused || current_len != count) {
            const GDExtensionConstTypePtr args[1] = {&count};
            g_rt.packed[GDEXTENSION_VARIANT_TYPE_PACKED_FLOAT32_ARRAY].resize(buf->array, args, &error, 1);
        }
        float *first = error == 0 ? gdblood_packed_f32_at(buf->array, 0) : NULL;
        if (first) {
            memset(first, 0, (size_t)len * sizeof(float));
            buf->len = count;
            buf->ptr = first;
        } else if (reused) {
            if (g_rt.destroy_type[GDEXTENSION_VARIANT_TYPE_PACKED_FLOAT32_ARRAY]) {
                g_rt.destroy_type[GDEXTENSION_VARIANT_TYPE_PACKED_FLOAT32_ARRAY](buf->array);
            }
            if (g_rt.construct_type[GDEXTENSION_VARIANT_TYPE_PACKED_FLOAT32_ARRAY]) {
                g_rt.construct_type[GDEXTENSION_VARIANT_TYPE_PACKED_FLOAT32_ARRAY](buf->array, NULL);
            }
        }
    } else if (reused) {
        if (g_rt.destroy_type[GDEXTENSION_VARIANT_TYPE_PACKED_FLOAT32_ARRAY]) {
            g_rt.destroy_type[GDEXTENSION_VARIANT_TYPE_PACKED_FLOAT32_ARRAY](buf->array);
        }
        if (g_rt.construct_type[GDEXTENSION_VARIANT_TYPE_PACKED_FLOAT32_ARRAY]) {
            g_rt.construct_type[GDEXTENSION_VARIANT_TYPE_PACKED_FLOAT32_ARRAY](buf->array, NULL);
        }
    }
    if (g_frame) {
        buf->owner_frame = g_frame;
        buf->frame_next = g_frame->float_buffers;
        if (g_frame->float_buffers) {
            g_frame->float_buffers->frame_prev = buf;
        }
        g_frame->float_buffers = buf;
    }
    atomic_fetch_add_explicit(&g_live_float_buffers, 1, memory_order_relaxed);
    return buf;
}

void *gdblood_sys_float_buffer_filled(uint64_t len, float value) {
    gdblood_float_buffer_t *buf = (gdblood_float_buffer_t *)gdblood_sys_float_buffer_new(len);
    if (value != 0.0f && buf && buf->ptr && buf->len > 0) {
        float *dst = buf->ptr;
        const int64_t n = buf->len;
        for (int64_t i = 0; i < n; ++i) {
            dst[i] = value;
        }
    }
    return buf;
}

void gdblood_sys_float_buffer_free(void *handle) {
    gdblood_float_buffer_destroy_and_free((gdblood_float_buffer_t *)handle);
}

uint64_t gdblood_sys_float_buffer_len(void *handle) {
    const gdblood_float_buffer_t *buf = (const gdblood_float_buffer_t *)handle;
    if (!buf || buf->epoch != g_rt.epoch || buf->len < 0) {
        return 0;
    }
    return (uint64_t)buf->len;
}

uint8_t gdblood_sys_float_buffer_resize(void *handle, uint64_t new_len) {
    gdblood_float_buffer_t *buf = (gdblood_float_buffer_t *)handle;
    if (!buf || buf->epoch != g_rt.epoch || new_len > (uint64_t)INT64_MAX || new_len > SIZE_MAX / sizeof(float) ||
        !g_rt.packed[GDEXTENSION_VARIANT_TYPE_PACKED_FLOAT32_ARRAY].resize) {
        return 0;
    }
    const int64_t old_len = buf->len;
    const int64_t count = (int64_t)new_len;
    if (count == old_len) {
        return 1;
    }
    const GDExtensionConstTypePtr args[1] = {&count};
    int64_t error = 0;
    g_rt.packed[GDEXTENSION_VARIANT_TYPE_PACKED_FLOAT32_ARRAY].resize(buf->array, args, &error, 1);
    if (error != 0) {
        return 0;
    }
    buf->len = count;
    buf->shared = 0;
    if (count > 0 && g_rt.packed[GDEXTENSION_VARIANT_TYPE_PACKED_FLOAT32_ARRAY].at) {
        buf->ptr = gdblood_packed_f32_at(buf->array, 0);
        if (buf->ptr && count > old_len) {
            memset(buf->ptr + old_len, 0, (size_t)(count - old_len) * sizeof(float));
        }
    } else {
        buf->ptr = NULL;
    }
    return 1;
}

void gdblood_sys_float_buffer_fill(void *handle, float value) {
    gdblood_float_buffer_t *buf = (gdblood_float_buffer_t *)handle;
    float *dst = gdblood_float_buffer_ptrw(buf);
    if (!dst) {
        return;
    }
    if (value == 0.0f) {
        memset(dst, 0, (size_t)buf->len * sizeof(float));
        return;
    }
    const int64_t n = buf->len;
    for (int64_t i = 0; i < n; ++i) {
        dst[i] = value;
    }
}

float gdblood_sys_float_buffer_get(void *handle, uint64_t index) {
    const gdblood_float_buffer_t *buf = (const gdblood_float_buffer_t *)handle;
    const float *src = gdblood_float_buffer_ptr(buf);
    if (!src || index >= (uint64_t)buf->len) {
        return 0.0f;
    }
    return src[index];
}

void gdblood_sys_float_buffer_set(void *handle, uint64_t index, float value) {
    gdblood_float_buffer_t *buf = (gdblood_float_buffer_t *)handle;
    float *dst = gdblood_float_buffer_ptrw(buf);
    if (!dst || index >= (uint64_t)buf->len) {
        return;
    }
    dst[index] = value;
}

void gdblood_sys_float_buffer_set_slice(void *handle, uint64_t offset, const float *data, size_t len) {
    gdblood_float_buffer_t *buf = (gdblood_float_buffer_t *)handle;
    if (!data || len == 0) {
        return;
    }
    float *dst = gdblood_float_buffer_ptrw(buf);
    if (!dst || offset > (uint64_t)buf->len || len > (uint64_t)buf->len - offset) {
        return;
    }
    memcpy(dst + offset, data, len * sizeof(float));
}

uint8_t gdblood_sys_float_buffer_copy_into(void *handle, uint64_t offset, float *out, size_t len) {
    const gdblood_float_buffer_t *buf = (const gdblood_float_buffer_t *)handle;
    if (len == 0) {
        return 1;
    }
    const float *src = gdblood_float_buffer_ptr(buf);
    if (!src || !out || offset > (uint64_t)buf->len || len > (uint64_t)buf->len - offset) {
        return 0;
    }
    memcpy(out, src + offset, len * sizeof(float));
    return 1;
}

void gdblood_sys_float_buffer_set_identity_transforms3d(void *handle, uint64_t count) {
    gdblood_float_buffer_t *buf = (gdblood_float_buffer_t *)handle;
    float *dst = gdblood_float_buffer_ptrw(buf);
    if (!dst || count > (uint64_t)buf->len / 12) {
        return;
    }
    memset(dst, 0, (size_t)(count * 12) * sizeof(float));
    for (uint64_t i = 0; i < count; ++i) {
        float *row = dst + i * 12;
        row[0] = 1.0f;
        row[5] = 1.0f;
        row[10] = 1.0f;
    }
}

void gdblood_sys_float_buffer_set_transform3d(void *handle, uint64_t instance, const void *transform3d) {
    gdblood_float_buffer_t *buf = (gdblood_float_buffer_t *)handle;
    float *dst = gdblood_float_buffer_ptrw(buf);
    if (!dst || !transform3d || instance >= (uint64_t)buf->len / 12) {
        return;
    }
    const float *src = (const float *)transform3d;
    float *row = dst + instance * 12;
    // Transform3D in Blood: basis (row_x[0..2], row_y[3..5], row_z[6..8]), origin[9..11].
    row[0] = src[0]; row[1] = src[1]; row[2] = src[2]; row[3] = src[9];
    row[4] = src[3]; row[5] = src[4]; row[6] = src[5]; row[7] = src[10];
    row[8] = src[6]; row[9] = src[7]; row[10] = src[8]; row[11] = src[11];
}

void gdblood_sys_float_buffer_set_transform2d(void *handle, uint64_t instance, const void *transform2d) {
    gdblood_float_buffer_t *buf = (gdblood_float_buffer_t *)handle;
    float *dst = gdblood_float_buffer_ptrw(buf);
    if (!dst || !transform2d || instance >= (uint64_t)buf->len / 8) {
        return;
    }
    const float *src = (const float *)transform2d;
    float *row = dst + instance * 8;
    // Transform2D in Blood: x[0..1], y[2..3], origin[4..5].
    row[0] = src[0]; row[1] = src[2]; row[2] = 0.0f; row[3] = src[4];
    row[4] = src[1]; row[5] = src[3]; row[6] = 0.0f; row[7] = src[5];
}

void gdblood_sys_float_buffer_set_translations3d(
    void *handle, uint64_t start_instance, const void *positions, size_t count) {
    gdblood_float_buffer_t *buf = (gdblood_float_buffer_t *)handle;
    if (!positions || count == 0) {
        return;
    }
    float *dst = gdblood_float_buffer_ptrw(buf);
    const uint64_t max_instances = dst ? (uint64_t)buf->len / 12 : 0;
    if (!dst || start_instance > max_instances || count > max_instances - start_instance) {
        return;
    }
    const gdblood_vec3_t *pos = (const gdblood_vec3_t *)positions;
    float *row = dst + start_instance * 12;
    for (size_t i = 0; i < count; ++i) {
        row[3] = pos[i].x;
        row[7] = pos[i].y;
        row[11] = pos[i].z;
        row += 12;
    }
}

void gdblood_sys_ptrcall_push_float_buffer(void *handle) {
    if (g_ptrcall_stage.arg_count >= GDBLOOD_MAX_STAGED_ARGS) {
        g_ptrcall_stage.overflowed = 1;
        return;
    }
    gdblood_float_buffer_t *buf = (gdblood_float_buffer_t *)handle;
    if (buf && buf->epoch == g_rt.epoch && g_rt.packed[GDEXTENSION_VARIANT_TYPE_PACKED_FLOAT32_ARRAY].element_bytes) {
        buf->shared = 1;
        gdblood_ptarg_t *slot = &g_ptrcall_stage.args[g_ptrcall_stage.arg_count++];
        slot->kind = GDBLOOD_PTARG_BORROWED_BUILTIN;
        slot->builtin_type = GDEXTENSION_VARIANT_TYPE_PACKED_FLOAT32_ARRAY;
        slot->data.borrowed_builtin = buf->array;
        return;
    }
    gdblood_ptrcall_push_packed(GDEXTENSION_VARIANT_TYPE_PACKED_FLOAT32_ARRAY, NULL, 0);
}

void gdblood_sys_ptrcall_push_float_buffer_bytes(void *handle) {
    const gdblood_float_buffer_t *buf = (const gdblood_float_buffer_t *)handle;
    const float *src = gdblood_float_buffer_ptr(buf);
    if (!src || !buf || buf->len <= 0 || (uint64_t)buf->len > SIZE_MAX / sizeof(float)) {
        gdblood_ptrcall_push_packed(GDEXTENSION_VARIANT_TYPE_PACKED_BYTE_ARRAY, NULL, 0);
        return;
    }
    gdblood_ptrcall_push_packed(
        GDEXTENSION_VARIANT_TYPE_PACKED_BYTE_ARRAY, src, (size_t)buf->len * sizeof(float));
}

int64_t gdblood_sys_live_float_buffers(void) {
    return atomic_load_explicit(&g_live_float_buffers, memory_order_relaxed);
}

// Moves the top value into a slot Godot already initialized, such as a virtual method's
// return value. `variant_type` 0 means the slot is itself a Variant.
void gdblood_sys_value_pop_into(void *slot, int32_t variant_type) {
    // A result may hold a freed object; the caller sees null.
    const char *bad = gdblood_take_bad_value();
    if (bad == GDBLOOD_DEEP_VALUE) {
        gdblood_report_in_caller("a result is nested over 100 deep, and what is deeper arrives as null");
    } else if (bad == GDBLOOD_LOST_VALUE) {
        gdblood_report_in_caller("a result is a lambda or a `GodotValue` that no field keeps any more, and arrives empty. "
            "Something that this method called made the field let go of it, or freed the object");
    }
    gdblood_variant_t value = gdblood_value_pop();
    if (slot && variant_type == 0) {
        g_rt.variant_destroy(slot);
        memcpy(slot, &value, sizeof(value));
        return;
    }
    if (slot && gdblood_is_builtin_type(variant_type)) {
        if (g_rt.destroy_type[variant_type]) {
            g_rt.destroy_type[variant_type](slot);
        }
        g_rt.to_type[variant_type](slot, &value);
    }
    gdblood_destroy_variant_safe(&value);
}

// Boxes: heap Variants owned by Blood until gdblood_sys_variant_box_free.
static gdblood_variant_t *gdblood_box_new(void) {
    gdblood_variant_t *box = (gdblood_variant_t *)calloc(1, sizeof(*box));
    if (!box) {
        abort();
    }
    g_live_variant_boxes++;
    return box;
}

static gdblood_variant_t *gdblood_box_new_nil(void) {
    gdblood_variant_t *box = gdblood_box_new();
    g_rt.variant_new_nil(box);
    return box;
}

void gdblood_sys_variant_box_free(void *box) {
    if (box) {
        gdblood_destroy_variant_safe((gdblood_variant_t *)box);
        free(box);
        g_live_variant_boxes--;
    }
}

int64_t gdblood_sys_live_variant_boxes(void) { return g_live_variant_boxes; }

void *gdblood_sys_ptrcall_commit_value(int32_t variant_type) {
    if (!gdblood_is_builtin_type(variant_type)) {
        gdblood_variant_t *box = gdblood_box_new_nil();
        gdblood_ptrcall_dispatch(box);
        return box;
    }
    uint64_t ret[2] = {0, 0};
    g_rt.construct_type[variant_type](ret, NULL);
    gdblood_ptrcall_dispatch(ret);
    gdblood_variant_t *box = gdblood_box_new();
    g_rt.from_type[variant_type](box, ret);
    if (g_rt.destroy_type[variant_type]) {
        g_rt.destroy_type[variant_type](ret);
    }
    return box;
}

// Calls a vararg method with the top `arg_count` values and returns its boxed result.
void *gdblood_sys_object_call_values(void *method_bind, uint64_t object_id, int64_t arg_count) {
    gdblood_variant_t *args = gdblood_values_detach(arg_count);
    const char *bad_value = gdblood_take_bad_value();
    void *object = gdblood_callee(method_bind, object_id);
    if (object && bad_value) {
        gdblood_report_refused_argument(method_bind, bad_value);
    }
    if (!args || !object || bad_value) {
        gdblood_values_free(args, arg_count);
        return gdblood_box_new_nil();
    }
    const void **arg_ptrs = gdblood_values_pointers(args, arg_count);
    gdblood_variant_t *box = gdblood_box_new();
    if (gdblood_sys_object_call(method_bind, object, arg_ptrs, arg_count, box) !=
        (int32_t)GDEXTENSION_CALL_OK) {
        gdblood_report_internal_error("vararg method call failed", "gdblood_sys_object_call_values");
    }
    free(arg_ptrs);
    gdblood_values_free(args, arg_count);
    return box;
}

// Calls a utility function with the top `arg_count` values. `return_type` is String, or 0 for a function
// that returns a Variant or nothing. The boxed result is nil after a call that was refused.
void *gdblood_sys_utility_call_values(void *utility, int64_t arg_count, int32_t return_type) {
    gdblood_variant_t *args = gdblood_values_detach(arg_count);
    const char *bad_value = gdblood_take_bad_value();
    if (!utility) {
        gdblood_report_refused_call(NULL, "not found in the running Godot version");
    } else if (bad_value) {
        gdblood_report_refused_argument(utility, bad_value);
    }
    if (!args || !utility || bad_value) {
        gdblood_values_free(args, arg_count);
        return gdblood_box_new_nil();
    }
    uint8_t may_run_script = 0;
    for (int64_t i = 0; i < arg_count; ++i) {
        may_run_script |= gdblood_may_run_script(&args[i]);
    }
    const void **arg_ptrs = gdblood_values_pointers(args, arg_count);
    gdblood_variant_t *box = NULL;
    if (return_type == GDEXTENSION_VARIANT_TYPE_STRING) {
        gdblood_string_t text = {{0}};
        gdblood_call_utility(utility, arg_ptrs, arg_count, may_run_script, &text);
        box = gdblood_box_new();
        g_rt.from_type[return_type](box, &text);
        gdblood_destroy_string_safe(&text);
    } else {
        box = gdblood_box_new_nil();
        gdblood_call_utility(utility, arg_ptrs, arg_count, may_run_script, box);
    }
    free(arg_ptrs);
    gdblood_values_free(args, arg_count);
    return box;
}

// Why `method` cannot be called on `box`, or NULL. Godot ends the program when `Array.get` or `Array.set` gets
// an index that the array does not have.
static const char *gdblood_box_call_problem(
    const void *box, const char *method, const gdblood_variant_t *args, int64_t arg_count) {
    GDExtensionVariantType type = g_rt.variant_get_type(box);
    if (type == GDEXTENSION_VARIANT_TYPE_DICTIONARY || type == GDEXTENSION_VARIANT_TYPE_CALLABLE) {
        return NULL;
    }
    if (type != GDEXTENSION_VARIANT_TYPE_ARRAY) {
        return "it is no Array or Dictionary";
    }
    if (arg_count > 0 && (strcmp(method, "set") == 0 || strcmp(method, "get") == 0)) {
        if (g_rt.variant_get_type(&args[0]) != GDEXTENSION_VARIANT_TYPE_INT) {
            return "the index of an Array is a whole number";
        }
        gdblood_variant_t *size = (gdblood_variant_t *)gdblood_sys_variant_call_box(box, (const uint8_t *)"size", 4);
        int64_t count = gdblood_sys_variant_to_i64(size);
        gdblood_sys_variant_box_free(size);
        int64_t index = gdblood_sys_variant_to_i64(&args[0]);
        if (index < 0 || index >= count) {
            return "the Array has no item with this index";
        }
    }
    return NULL;
}

// Calls a method of the Callable, Array or Dictionary in `box`, which shares it with everybody who has it, with the top
// `arg_count` values. The boxed result is nil after a call that was refused.
void *gdblood_sys_variant_box_call(void *box, const uint8_t *method, size_t method_len, int64_t arg_count) {
    char name[GDBLOOD_MAX_NAME_BYTES];
    gdblood_copy_bounded(name, sizeof(name), method, method_len, NULL);
    // The method can call back into Blood, through a Callable or an object that it frees.
    gdblood_check_state_released();
    gdblood_variant_t *args = gdblood_values_detach(arg_count);
    const char *bad_value = gdblood_take_bad_value();
    gdblood_variant_t *result = gdblood_box_new_nil();
    if (!args) {
        return result;
    }
    char bad_argument[96];
    snprintf(bad_argument, sizeof(bad_argument), "%s %s", gdblood_bad_value_owner(bad_value), bad_value ? bad_value : "");
    const char *problem = bad_value ? bad_argument : gdblood_box_call_problem(box, name, args, arg_count);
    if (!problem) {
        const void **arg_ptrs = gdblood_values_pointers(args, arg_count);
        gdblood_string_name_t method_sn = {{0}};
        g_rt.string_name_new_utf8(&method_sn, name, (GDExtensionInt)strlen(name));
        gdblood_variant_t answer = {{0}};
        GDExtensionCallError err;
        memset(&err, 0, sizeof(err));
        g_rt.variant_call(box, &method_sn, arg_ptrs, arg_count, &answer, &err);
        if (err.error == GDEXTENSION_CALL_OK) {
            gdblood_destroy_variant_safe(result);
            *result = answer;
        } else {
            gdblood_destroy_variant_safe(&answer);
            problem = g_rt.variant_get_type(box) == GDEXTENSION_VARIANT_TYPE_CALLABLE
                ? "its object is gone, or has no such method for these arguments"
                : "it has no such method, or not for these arguments";
        }
        gdblood_destroy_string_name_safe(&method_sn);
        free(arg_ptrs);
    }
    if (problem) {
        char text[GDBLOOD_MAX_NAME_BYTES + 96];
        snprintf(text, sizeof(text), "`%s` on a %s did nothing: %s", name,
                 g_rt.variant_get_type(box) == GDEXTENSION_VARIANT_TYPE_CALLABLE ? "callable" : "held value", problem);
        gdblood_report_in_caller(text);
    }
    gdblood_values_free(args, arg_count);
    return result;
}

void *gdblood_call_box(void *box, const char *method, int64_t arg_count) {
    gdblood_variant_t *args = gdblood_values_detach(arg_count);
    gdblood_variant_t *result = gdblood_box_new_nil();
    if (!args) {
        return result;
    }
    const void **arg_ptrs = gdblood_values_pointers(args, arg_count);
    gdblood_string_name_t method_sn = {{0}};
    g_rt.string_name_new_utf8(&method_sn, method, (GDExtensionInt)strlen(method));
    gdblood_variant_t answer = {{0}};
    GDExtensionCallError err;
    memset(&err, 0, sizeof(err));
    g_rt.variant_call(box, &method_sn, arg_ptrs, arg_count, &answer, &err);
    gdblood_destroy_variant_safe(result);
    *result = answer;
    gdblood_destroy_string_name_safe(&method_sn);
    free(arg_ptrs);
    gdblood_values_free(args, arg_count);
    return result;
}

void *gdblood_value_take_box(void) {
    gdblood_variant_t *box = gdblood_box_new();
    *box = gdblood_value_pop();
    return box;
}

int64_t gdblood_read_string(const void *string_ptr, char *out, size_t capacity) {
    const int64_t len = g_rt.string_to_utf8(string_ptr, out, (GDExtensionInt)capacity - 1);
    out[len < (int64_t)capacity ? len : (int64_t)capacity - 1] = 0;
    return len;
}

static GDExtensionClassCallVirtual gdblood_find_own_method(
    void *class_userdata, GDExtensionConstStringNamePtr name, uint32_t hash) {
    (void)hash;
    const gdblood_own_method_t *method = (const gdblood_own_method_t *)class_userdata;
    while (method->name && !gdblood_sys_string_name_equals_utf8(name, (const uint8_t *)method->name, strlen(method->name))) {
        ++method;
    }
    return method->body;
}

static void gdblood_free_own_object(void *class_userdata, GDExtensionClassInstancePtr instance) {
    (void)class_userdata, (void)instance;
}

void *gdblood_make_own_object(const char *class_name, const char *parent, const gdblood_own_method_t *methods) {
    gdblood_string_name_t name = {{0}};
    gdblood_string_name_t parent_name = {{0}};
    g_rt.string_name_new_utf8(&name, class_name, (GDExtensionInt)strlen(class_name));
    g_rt.string_name_new_utf8(&parent_name, parent, (GDExtensionInt)strlen(parent));
    GDExtensionClassCreationInfo6 info;
    memset(&info, 0, sizeof(info));
    info.class_userdata = (void *)methods;
    info.get_virtual_func = gdblood_find_own_method;
    info.free_instance_func = gdblood_free_own_object;
    g_rt.classdb_register_class6(g_rt.library, &name, &parent_name, &info);
    void *object = gdblood_construct_object((const uint8_t *)parent, strlen(parent));
    gdblood_destroy_string_name_safe(&parent_name);
    gdblood_destroy_string_name_safe(&name);
    gdblood_variant_t *box = gdblood_box_new_nil();
    if (object) {
        gdblood_sys_object_set_instance(object, (const uint8_t *)class_name, strlen(class_name), (void *)methods);
        gdblood_variant_from_object(box, object);
        // A new RefCounted comes with one reference. The box has its own, so this is not the last.
        GDExtensionBool last = 0;
        g_rt.object_ptrcall(g_rt.mb_refcounted_unreference, object, NULL, &last);
    }
    return box;
}

uint8_t gdblood_is_in_callback(void) { return g_frame != NULL; }

uint8_t gdblood_boxes_equal(const void *a, const void *b) {
    return gdblood_sys_variant_get_type(a) == gdblood_sys_variant_get_type(b) && g_rt.variant_hash_compare(a, b);
}

void gdblood_value_push_copy(const void *var_ptr) { g_rt.variant_new_copy(gdblood_value_slot(), var_ptr); }

void gdblood_sys_variant_load_pod(const void *var_ptr, int32_t variant_type) {
    memset(&g_last_pod, 0, sizeof(g_last_pod));
    if (var_ptr) {
        g_rt.to_type[variant_type](&g_last_pod, (GDExtensionVariantPtr)var_ptr);
    }
}

int64_t gdblood_sys_variant_to_rid(const void *var_ptr) {
    int64_t id = 0;
    if (var_ptr) {
        g_rt.to_type[GDEXTENSION_VARIANT_TYPE_RID](&id, (GDExtensionVariantPtr)var_ptr);
    }
    return id;
}

// Calls a no-argument builtin method (size, keys, get_object, to_byte_array, ...).
void *gdblood_sys_variant_call_box(const void *var_ptr, const uint8_t *method, size_t method_len) {
    char name[GDBLOOD_MAX_NAME_BYTES];
    gdblood_copy_bounded(name, sizeof(name), method, method_len, NULL);
    gdblood_variant_t *box = gdblood_box_new();
    // variant_call takes a mutable self, so work on a copy of the caller's Variant.
    gdblood_variant_t self = {{0}};
    g_rt.variant_new_copy(&self, var_ptr);
    gdblood_variant_call(&self, name, NULL, box);
    gdblood_destroy_variant_safe(&self);
    return box;
}

// The item of an Array, which stays Godot's. The index has to be below gdblood_sys_packed_len.
const void *gdblood_sys_array_item(const void *var_ptr, int64_t index) {
    void *array = g_rt.packed[GDEXTENSION_VARIANT_TYPE_ARRAY].in_variant((GDExtensionVariantPtr)(uintptr_t)var_ptr);
    return g_rt.packed[GDEXTENSION_VARIANT_TYPE_ARRAY].at_const(array, index);
}

// An Array of the keys of a Dictionary, or of its values, in the same order. All of them at once are far
// cheaper than a search for each.
void *gdblood_sys_dictionary_list_box(const void *var_ptr, uint8_t values) {
    if (gdblood_sys_variant_get_type(var_ptr) != GDEXTENSION_VARIANT_TYPE_DICTIONARY) {
        return gdblood_box_new_nil();
    }
    uint64_t dictionary[2] = {0, 0};
    g_rt.to_type[GDEXTENSION_VARIANT_TYPE_DICTIONARY](dictionary, (GDExtensionVariantPtr)(uintptr_t)var_ptr);
    uint64_t list[2] = {0, 0};
    g_rt.construct_type[GDEXTENSION_VARIANT_TYPE_ARRAY](list, NULL);
    g_rt.dictionary_list[values ? 1 : 0](dictionary, NULL, list, 0);
    gdblood_variant_t *box = gdblood_box_new();
    g_rt.from_type[GDEXTENSION_VARIANT_TYPE_ARRAY](box, list);
    g_rt.destroy_type[GDEXTENSION_VARIANT_TYPE_ARRAY](list);
    g_rt.destroy_type[GDEXTENSION_VARIANT_TYPE_DICTIONARY](dictionary);
    return box;
}

void *gdblood_sys_variant_index_box(const void *var_ptr, int64_t index) {
    gdblood_variant_t *box = gdblood_box_new();
    GDExtensionBool valid = 0;
    GDExtensionBool out_of_bounds = 0;
    g_rt.variant_get_indexed(var_ptr, index, box, &valid, &out_of_bounds);
    return box;
}

// To a Dictionary a StringName is the same key as the String with that text.
void *gdblood_sys_dictionary_named_box(const void *var_ptr, const uint8_t *name, size_t name_len) {
    gdblood_string_name_t own_name = {{0}};
    const gdblood_string_name_t *known = gdblood_intern_string_name(name, name_len);
    if (!known) {
        g_rt.string_name_new_utf8(&own_name, (const char *)name, (GDExtensionInt)name_len);
    }
    gdblood_variant_t key;
    g_rt.from_type[GDEXTENSION_VARIANT_TYPE_STRING_NAME](&key, known ? (void *)(uintptr_t)known : (void *)&own_name);
    gdblood_variant_t *box = gdblood_box_new();
    GDExtensionBool is_there = 0;
    g_rt.variant_get(var_ptr, &key, box, &is_there);
    gdblood_destroy_variant_safe(&key);
    if (!known) {
        gdblood_destroy_string_name_safe(&own_name);
    }
    if (is_there) {
        return box;
    }
    gdblood_sys_variant_box_free(box);
    return NULL;
}

void *gdblood_sys_variant_key_box(const void *var_ptr, const void *key_ptr) {
    gdblood_variant_t *box = gdblood_box_new();
    GDExtensionBool valid = 0;
    g_rt.variant_get(var_ptr, key_ptr, box, &valid);
    return box;
}

// Reinterprets the bytes of a boxed PackedByteArray; `out` was sized from its size().
static void gdblood_variant_copy_bytes(const void *var_ptr, void *out, size_t byte_len) {
    if (!var_ptr || !out || byte_len == 0 ||
        gdblood_sys_variant_get_type(var_ptr) != GDEXTENSION_VARIANT_TYPE_PACKED_BYTE_ARRAY) {
        return;
    }
    const uint8_t *src = g_rt.packed_byte_array_index_const(
        g_rt.packed_bytes_in_variant((GDExtensionVariantPtr)var_ptr), 0);
    if (src) {
        memcpy(out, src, byte_len);
    }
}

void gdblood_sys_variant_copy_bytes_i32(const void *var_ptr, int32_t *out, size_t len) {
    gdblood_variant_copy_bytes(var_ptr, out, len * sizeof(*out));
}
// Return slot of a virtual method that returns a RefCounted class: Godot takes its own reference.
void gdblood_sys_ref_set_object(void *ref_ptr, void *object_ptr) {
    if (ref_ptr) {
        g_rt.ref_set_object(ref_ptr, object_ptr);
    }
}

// ---------------------------------------------------------------------------
// Classes written in Blood
//
// Every Godot callback arrives here and is forwarded to one Blood export,
// `gdblood_dispatch(event, class_id, member, instance, object, cell)`, which the
// `gdblood` command writes into each game. Its parameters are plain
// integers; arguments, return values and the object it is for are read
// through the current frame, so no raw Godot pointer reaches extension code.
// ---------------------------------------------------------------------------

// Weak, because packages that only test or generate code link this file without an extension.
extern int64_t gdblood_dispatch(int32_t event, int64_t class_id, int64_t member, uint64_t instance, uint64_t object, uint64_t cell)
    __attribute__((weak));
extern int64_t gdblood_dispatch_tick(
    int64_t class_id, int64_t member, uint64_t instance, uint64_t object, uint64_t cell, double delta,
    uint64_t *words, size_t word_count)
    __attribute__((weak));
extern uint64_t gdblood_background(int32_t request, uint64_t function, uint64_t job, uint64_t box)
    __attribute__((weak));
// Blood's runtime turns a trap (failed assert, bad index, overflow) inside an export into a zero
// result plus this record, so one broken method does not take the engine down.
extern int32_t blood_cdylib_last_trap(void) __attribute__((weak));
extern const char *blood_last_trap_msg(void) __attribute__((weak));

// Where the structs of some objects of one class are: a box in Blood, which has only so many of those. The
// first objects of a game get one each; see gdblood_next_block_size.
typedef struct gdblood_block {
    uint64_t handle;  // Of the box. 0 until the first object is in it.
    int64_t class_id;
    uint32_t number;  // Its index in `g_blocks`.
    uint32_t size;
    uint32_t live;
    uint32_t first_free;  // Index + 1 of a free cell, or 0.
    struct gdblood_block *previous;  // Among the blocks of the class that have room.
    struct gdblood_block *next;
    // For each struct in the box the record of its object, or the next free cell the way `first_free` has it.
    union {
        gdblood_instance_t *record;
        uintptr_t next_free;
    } cells[];
} gdblood_block_t;

// The default values of a method's last arguments. Written while the class is registered, and only read
// afterwards, from any thread.
typedef struct gdblood_defaults {
    struct gdblood_defaults *next;
    int64_t member;
    int64_t count;
    gdblood_variant_t values[GDBLOOD_MAX_STAGED_ARGS];
} gdblood_defaults_t;

typedef struct {
    char *name;
    size_t name_len;
    char *parent;
    size_t parent_len;
    int64_t notification_member;  // 0 unless the class listens to `_notification`.
    // Its blocks with a free cell. New objects take turns through them.
    gdblood_block_t *with_room;
    gdblood_block_t *last_with_room;
    uint32_t with_room_count;
    gdblood_block_t *empty;  // The one block without objects that is kept for the next one.
    uint64_t live;  // Cells with an object.
    uint64_t free;  // Cells without one.
    char *scene_places;           // NULL unless a field holds a node of the scene.
    int64_t hook_members[GDBLOOD_HOOK_COUNT];  // 0 for those the class does not have.
    // The properties the class declares, which `_get` and `_set` are not asked for.
    gdblood_string_name_t *properties;
    size_t property_count;
    // Copies `edit` made of large states since `copies_since`, for a warning that comes once.
    uint64_t copies_since;
    uint64_t copies_ns;
    uint32_t copies;
    uint8_t copies_reported;
    uint8_t registered;
    uint8_t is_tool;
    uint8_t is_dormant;  // Runs in the game only, and this is the editor.
    uint8_t is_script;   // Behaviour of a `.blood` script. Not in ClassDB: the script host asks for it.
    // Property -> default value, of those that open objects may still have a value for. NULL if there are none.
    gdblood_variant_t *dropped;
    int64_t changed_member;  // 0 unless the class has a `changed`.
    uint8_t is_node;         // Only known if it has.
    gdblood_defaults_t *defaults;
} gdblood_class_t;

static gdblood_class_t g_classes[GDBLOOD_MAX_CLASSES];  // Memory that no class uses is never touched.
static int64_t g_class_count;
static atomic_int_fast64_t g_live_instances;

// Every block, by its number. `g_blocks_lock` also guards the lists of blocks and of free cells. It is
// held for a few instructions when an object is made or freed, and never while other code runs.
static atomic_flag g_blocks_lock = ATOMIC_FLAG_INIT;
static gdblood_block_t *g_blocks[GDBLOOD_MAX_BLOCKS];
static uint32_t g_block_count;  // Numbers handed out so far.
static uint16_t g_free_block_numbers[GDBLOOD_MAX_BLOCKS];
static uint32_t g_free_block_number_count;

// ---------------------------------------------------------------------------
// Per-cell C plain-state slab (<= 16 u64 words)
//
// Plain-state classes (numbers, handles, value math) carry no heap pointers or
// drop glue, so storing their packed words in a never-unmapped per-cell slab
// guarded by a C11 seqlock avoids Blood's std.hot keyed-handle crypto on every
// tick, read, and edit while preserving full trap isolation, thread safety,
// and live-reload serialization.
// ---------------------------------------------------------------------------
#define GDBLOOD_PLAIN_HANDLE_BIT (1ULL << 63)
#define GDBLOOD_PLAIN_MAX_WORDS 16u
#define GDBLOOD_PLAIN_CHANGES_FIELD (1ULL << 63)
#define GDBLOOD_PLAIN_LOCK_BIT (1ULL << 62)
#define GDBLOOD_PLAIN_SIZE_CLASSES 5u

struct gdblood_plain_cell {
    _Atomic uint64_t seq;        // seqlock: odd while words/metadata are mutating
    _Atomic uint64_t editor;     // 0 = free, tid = editing, GDBLOOD_PLAIN_LOCK_BIT = short C op
    _Atomic uint64_t owner;      // Godot object_id, or 0 when unoccupied
    _Atomic uint64_t version;    // monotonic state change counter
    _Atomic uint8_t has_plain;   // 1 when words[] holds valid state
    _Atomic uint8_t word_count;  // 1..16
    uint8_t has_last;            // 1 when last_words holds last shown state (under last_lock)
    atomic_flag last_lock;       // guards has_last and last_words independently of editor
    uint8_t pad[4];
    uint64_t lost_by;            // tid that lost state to a trap (under editor lock)
    uint64_t *last_words;        // lazily allocated 16-word buffer for `changed(me, s, was)`
    _Atomic uint64_t words[GDBLOOD_PLAIN_MAX_WORDS];
};

typedef struct gdblood_plain_block {
    gdblood_plain_cell_t *cells;
    uint32_t size;
    uint32_t next_free;  // 1-based next free block id, or 0
} gdblood_plain_block_t;

static atomic_flag g_plain_registry_lock = ATOMIC_FLAG_INIT;
static gdblood_plain_block_t g_plain_blocks[GDBLOOD_MAX_BLOCKS];
static _Atomic uint32_t g_plain_block_count;  // 1-based ids: 1..GDBLOOD_MAX_BLOCKS-1
static uint32_t g_plain_free_heads[GDBLOOD_PLAIN_SIZE_CLASSES];

static _Atomic uint64_t g_plain_next_tid = 1;
static _Thread_local uint64_t g_plain_tid = 0;

static inline uint64_t gdblood_plain_tid(void) {
    uint64_t t = g_plain_tid;
    if (GDBLOOD_UNLIKELY(t == 0)) {
        t = atomic_fetch_add_explicit(&g_plain_next_tid, 1u, memory_order_relaxed);
        t &= ~(GDBLOOD_PLAIN_CHANGES_FIELD | GDBLOOD_PLAIN_LOCK_BIT);
        if (t == 0) {
            t = 1u;
        }
        g_plain_tid = t;
    }
    return t;
}

static inline void gdblood_plain_release_short(gdblood_plain_cell_t *slot) {
    atomic_store_explicit(&slot->editor, 0u, memory_order_release);
}

static inline int gdblood_plain_size_class(uint32_t size) {
    switch (size) {
        case 1: return 0;
        case 8: return 1;
        case 64: return 2;
        case 512: return 3;
        case 4096: return 4;
        default: return -1;
    }
}

static inline gdblood_plain_cell_t *gdblood_plain_lookup(uint64_t handle, uint64_t cell) {
    if (GDBLOOD_UNLIKELY((handle & GDBLOOD_PLAIN_HANDLE_BIT) == 0)) {
        return NULL;
    }
    const uint32_t bid = (uint32_t)(handle & 0xFFFFFFFFu);
    const uint32_t count = atomic_load_explicit(&g_plain_block_count, memory_order_acquire);
    if (GDBLOOD_UNLIKELY(bid == 0 || bid > count)) {
        return NULL;
    }
    const gdblood_plain_block_t *blk = &g_plain_blocks[bid];
    const uint32_t idx = (uint32_t)(cell & ((1u << GDBLOOD_CELL_INDEX_BITS) - 1u));
    if (GDBLOOD_UNLIKELY(idx >= blk->size)) {
        return NULL;
    }
    return &blk->cells[idx];
}

static inline void gdblood_plain_reset_cell(gdblood_plain_cell_t *slot, uint8_t word_count, uint8_t release_last) {
    for (;;) {
        uint64_t cur = atomic_load_explicit(&slot->editor, memory_order_relaxed);
        if (cur == GDBLOOD_PLAIN_LOCK_BIT) {
            gdblood_yield();
            continue;
        }
        if (atomic_compare_exchange_weak_explicit(
                &slot->editor, &cur, GDBLOOD_PLAIN_LOCK_BIT,
                memory_order_acquire, memory_order_relaxed)) {
            break;
        }
    }
    const uint64_t s = atomic_load_explicit(&slot->seq, memory_order_relaxed);
    atomic_store_explicit(&slot->seq, s + 1u, memory_order_relaxed);
    atomic_thread_fence(memory_order_release);
    atomic_store_explicit(&slot->owner, 0u, memory_order_relaxed);
    atomic_store_explicit(&slot->version, 0u, memory_order_relaxed);
    atomic_store_explicit(&slot->has_plain, 0u, memory_order_relaxed);
    atomic_store_explicit(&slot->word_count, word_count, memory_order_relaxed);
    slot->lost_by = 0;
    gdblood_lock(&slot->last_lock);
    slot->has_last = 0;
    if (release_last && slot->last_words) {
        free(slot->last_words);
        slot->last_words = NULL;
    }
    gdblood_unlock(&slot->last_lock);
    atomic_store_explicit(&slot->seq, s + 2u, memory_order_release);
    gdblood_plain_release_short(slot);
}

uint64_t gdblood_sys_plain_block_new(uint64_t count, uint64_t word_count) {
    if (count == 0 || count > (1u << GDBLOOD_CELL_INDEX_BITS) || word_count == 0 || word_count > GDBLOOD_PLAIN_MAX_WORDS) {
        return 0;
    }
    const uint32_t size = (uint32_t)count;
    const uint8_t wc = (uint8_t)word_count;
    const int sc = gdblood_plain_size_class(size);

    gdblood_lock(&g_plain_registry_lock);
    if (sc >= 0 && g_plain_free_heads[sc] != 0) {
        const uint32_t bid = g_plain_free_heads[sc];
        g_plain_free_heads[sc] = g_plain_blocks[bid].next_free;
        g_plain_blocks[bid].next_free = 0;
        gdblood_unlock(&g_plain_registry_lock);
        gdblood_plain_cell_t *cells = g_plain_blocks[bid].cells;
        for (uint32_t i = 0; i < size; ++i) {
            gdblood_plain_reset_cell(&cells[i], wc, 0u);
        }
        return GDBLOOD_PLAIN_HANDLE_BIT | (uint64_t)bid;
    }
    const uint32_t cur = atomic_load_explicit(&g_plain_block_count, memory_order_relaxed);
    if (cur + 1u >= GDBLOOD_MAX_BLOCKS) {
        gdblood_unlock(&g_plain_registry_lock);
        return 0;
    }
    gdblood_plain_cell_t *cells = (gdblood_plain_cell_t *)calloc(size, sizeof(gdblood_plain_cell_t));
    if (!cells) {
        gdblood_unlock(&g_plain_registry_lock);
        return 0;
    }
    for (uint32_t i = 0; i < size; ++i) {
        atomic_init(&cells[i].seq, 0u);
        atomic_init(&cells[i].editor, 0u);
        atomic_init(&cells[i].owner, 0u);
        atomic_init(&cells[i].version, 0u);
        atomic_init(&cells[i].has_plain, 0u);
        atomic_init(&cells[i].word_count, wc);
        atomic_flag_clear(&cells[i].last_lock);
        for (uint32_t w = 0; w < GDBLOOD_PLAIN_MAX_WORDS; ++w) {
            atomic_init(&cells[i].words[w], 0u);
        }
    }
    const uint32_t bid = cur + 1u;
    g_plain_blocks[bid].cells = cells;
    g_plain_blocks[bid].size = size;
    g_plain_blocks[bid].next_free = 0;
    atomic_store_explicit(&g_plain_block_count, bid, memory_order_release);
    gdblood_unlock(&g_plain_registry_lock);
    return GDBLOOD_PLAIN_HANDLE_BIT | (uint64_t)bid;
}

void gdblood_sys_plain_block_free(uint64_t handle) {
    if ((handle & GDBLOOD_PLAIN_HANDLE_BIT) == 0) {
        return;
    }
    const uint32_t bid = (uint32_t)(handle & 0xFFFFFFFFu);
    const uint32_t count = atomic_load_explicit(&g_plain_block_count, memory_order_acquire);
    if (bid == 0 || bid > count) {
        return;
    }
    gdblood_plain_block_t *blk = &g_plain_blocks[bid];
    for (uint32_t i = 0; i < blk->size; ++i) {
        gdblood_plain_reset_cell(&blk->cells[i], 0u, 1u);
    }
    const int sc = gdblood_plain_size_class(blk->size);
    if (sc >= 0) {
        gdblood_lock(&g_plain_registry_lock);
        blk->next_free = g_plain_free_heads[sc];
        g_plain_free_heads[sc] = bid;
        gdblood_unlock(&g_plain_registry_lock);
    }
}

void gdblood_sys_plain_cell_init(
    uint64_t handle, uint64_t cell, uint64_t object_id, const uint64_t *words, size_t word_count) {
    gdblood_plain_cell_t *slot = gdblood_plain_lookup(handle, cell);
    if (!slot || object_id == 0 || !words || word_count == 0 || word_count > GDBLOOD_PLAIN_MAX_WORDS) {
        return;
    }
    for (;;) {
        uint64_t cur = atomic_load_explicit(&slot->editor, memory_order_relaxed);
        if (cur != 0u && cur != GDBLOOD_PLAIN_CHANGES_FIELD) {
            gdblood_yield();
            continue;
        }
        if (atomic_compare_exchange_weak_explicit(
                &slot->editor, &cur, GDBLOOD_PLAIN_LOCK_BIT,
                memory_order_acquire, memory_order_relaxed)) {
            break;
        }
    }
    const uint64_t s = atomic_load_explicit(&slot->seq, memory_order_relaxed);
    atomic_store_explicit(&slot->seq, s + 1u, memory_order_relaxed);
    atomic_thread_fence(memory_order_release);
    for (size_t i = 0; i < word_count; ++i) {
        atomic_store_explicit(&slot->words[i], words[i], memory_order_relaxed);
    }
    atomic_store_explicit(&slot->word_count, (uint8_t)word_count, memory_order_relaxed);
    atomic_store_explicit(&slot->owner, object_id, memory_order_relaxed);
    atomic_store_explicit(&slot->version, 0u, memory_order_relaxed);
    atomic_store_explicit(&slot->has_plain, 1u, memory_order_relaxed);
    slot->lost_by = 0;
    gdblood_lock(&slot->last_lock);
    slot->has_last = 0;
    gdblood_unlock(&slot->last_lock);
    atomic_store_explicit(&slot->seq, s + 2u, memory_order_release);
    gdblood_plain_release_short(slot);
}

int64_t gdblood_sys_plain_read(
    uint64_t handle, uint64_t cell, uint64_t object_id, uint64_t *out_words, size_t word_count) {
    gdblood_plain_cell_t *slot = gdblood_plain_lookup(handle, cell);
    if (GDBLOOD_UNLIKELY(!slot || object_id == 0 || !out_words || word_count == 0 || word_count > GDBLOOD_PLAIN_MAX_WORDS)) {
        return 0;
    }
    const uint64_t tid = gdblood_plain_tid();
    for (;;) {
        const uint64_t s1 = atomic_load_explicit(&slot->seq, memory_order_acquire);
        if (GDBLOOD_UNLIKELY((s1 & 1u) != 0)) {
            gdblood_yield();
            continue;
        }
        const uint64_t owner = atomic_load_explicit(&slot->owner, memory_order_relaxed);
        const uint64_t editor = atomic_load_explicit(&slot->editor, memory_order_relaxed);
        const uint8_t has_plain = atomic_load_explicit(&slot->has_plain, memory_order_relaxed);
        if (GDBLOOD_UNLIKELY(owner != object_id)) {
            atomic_thread_fence(memory_order_acquire);
            if (atomic_load_explicit(&slot->seq, memory_order_relaxed) != s1) {
                continue;
            }
            return 0;
        }
        if (GDBLOOD_UNLIKELY((editor & ~GDBLOOD_PLAIN_CHANGES_FIELD) == tid)) {
            atomic_thread_fence(memory_order_acquire);
            if (atomic_load_explicit(&slot->seq, memory_order_relaxed) != s1) {
                continue;
            }
            return -1;
        }
        if (GDBLOOD_UNLIKELY(!has_plain)) {
            atomic_thread_fence(memory_order_acquire);
            if (atomic_load_explicit(&slot->seq, memory_order_relaxed) != s1) {
                continue;
            }
            return (editor == 0 || editor == GDBLOOD_PLAIN_CHANGES_FIELD) ? -3 : -2;
        }
        for (size_t i = 0; i < word_count; ++i) {
            out_words[i] = atomic_load_explicit(&slot->words[i], memory_order_relaxed);
        }
        atomic_thread_fence(memory_order_acquire);
        if (GDBLOOD_LIKELY(atomic_load_explicit(&slot->seq, memory_order_relaxed) == s1)) {
            return 1;
        }
    }
}

int64_t gdblood_sys_plain_begin_edit(
    uint64_t handle, uint64_t cell, uint64_t object_id, uint8_t in_place, uint64_t *out_words, size_t word_count) {
    gdblood_plain_cell_t *slot = gdblood_plain_lookup(handle, cell);
    if (GDBLOOD_UNLIKELY(!slot || object_id == 0 || !out_words || word_count == 0 || word_count > GDBLOOD_PLAIN_MAX_WORDS)) {
        return 0;
    }
    const uint64_t tid = gdblood_plain_tid();
    for (;;) {
        uint64_t expected = 0u;
        if (GDBLOOD_LIKELY(atomic_compare_exchange_strong_explicit(
                &slot->editor, &expected, GDBLOOD_PLAIN_LOCK_BIT,
                memory_order_acquire, memory_order_relaxed))) {
            const uint64_t owner = atomic_load_explicit(&slot->owner, memory_order_relaxed);
            const uint8_t has_plain = atomic_load_explicit(&slot->has_plain, memory_order_relaxed);
            if (GDBLOOD_UNLIKELY(owner != object_id || !has_plain)) {
                atomic_store_explicit(&slot->editor, 0u, memory_order_release);
                return owner != object_id ? 0 : -3;
            }
            for (size_t i = 0; i < word_count; ++i) {
                out_words[i] = atomic_load_explicit(&slot->words[i], memory_order_relaxed);
            }
            if (GDBLOOD_UNLIKELY(in_place != 0)) {
                const uint64_t s = atomic_load_explicit(&slot->seq, memory_order_relaxed);
                atomic_store_explicit(&slot->seq, s + 1u, memory_order_relaxed);
                atomic_thread_fence(memory_order_release);
                atomic_store_explicit(&slot->has_plain, 0u, memory_order_relaxed);
                atomic_store_explicit(&slot->seq, s + 2u, memory_order_release);
            }
            atomic_store_explicit(&slot->editor, tid, memory_order_release);
            if (GDBLOOD_LIKELY(g_held_count < g_held_cap)) {
                g_held[g_held_count++] = (gdblood_held_t){handle, object_id, in_place};
            } else {
                gdblood_sys_state_hold(handle, object_id, in_place);
            }
            return 1;
        }
        if (expected == GDBLOOD_PLAIN_LOCK_BIT) {
            gdblood_yield();
            continue;
        }
        if (atomic_load_explicit(&slot->owner, memory_order_acquire) != object_id) {
            return 0;
        }
        if (expected == GDBLOOD_PLAIN_CHANGES_FIELD) {
            return -3;
        }
        if ((expected & ~GDBLOOD_PLAIN_CHANGES_FIELD) == tid) {
            return -1;
        }
        return -2;
    }
}

void gdblood_sys_plain_end_edit(
    uint64_t handle, uint64_t cell, uint64_t object_id, const uint64_t *in_words, size_t word_count) {
    gdblood_plain_cell_t *slot = gdblood_plain_lookup(handle, cell);
    if (GDBLOOD_LIKELY(slot != NULL && object_id != 0 && in_words != NULL && word_count > 0 && word_count <= GDBLOOD_PLAIN_MAX_WORDS)) {
        const uint64_t tid = gdblood_plain_tid();
        for (;;) {
            uint64_t expected = tid;
            if (GDBLOOD_LIKELY(atomic_compare_exchange_strong_explicit(
                    &slot->editor, &expected, GDBLOOD_PLAIN_LOCK_BIT,
                    memory_order_acquire, memory_order_relaxed))) {
                const uint64_t cur_owner = atomic_load_explicit(&slot->owner, memory_order_relaxed);
                if (GDBLOOD_LIKELY(cur_owner == object_id)) {
                    const uint64_t s = atomic_load_explicit(&slot->seq, memory_order_relaxed);
                    atomic_store_explicit(&slot->seq, s + 1u, memory_order_relaxed);
                    atomic_thread_fence(memory_order_release);
                    for (size_t i = 0; i < word_count; ++i) {
                        atomic_store_explicit(&slot->words[i], in_words[i], memory_order_relaxed);
                    }
                    atomic_store_explicit(&slot->has_plain, 1u, memory_order_relaxed);
                    const uint64_t ver = atomic_load_explicit(&slot->version, memory_order_relaxed);
                    atomic_store_explicit(&slot->version, ver + 1u, memory_order_relaxed);
                    atomic_store_explicit(&slot->seq, s + 2u, memory_order_release);
                    atomic_store_explicit(&slot->editor, 0u, memory_order_release);
                } else if (cur_owner == 0u) {
                    atomic_store_explicit(&slot->editor, 0u, memory_order_release);
                } else {
                    atomic_store_explicit(&slot->editor, tid, memory_order_release);
                }
                break;
            }
            if (expected == GDBLOOD_PLAIN_LOCK_BIT) {
                gdblood_yield();
                continue;
            }
            break;
        }
    }
    if (GDBLOOD_LIKELY(g_held_count > 0)) {
        --g_held_count;
    }
}

int64_t gdblood_sys_plain_read_for_compare(
    uint64_t handle, uint64_t cell, uint64_t object_id, uint64_t *out_words, size_t word_count) {
    gdblood_plain_cell_t *slot = gdblood_plain_lookup(handle, cell);
    if (!slot || object_id == 0 || !out_words || word_count == 0 || word_count > GDBLOOD_PLAIN_MAX_WORDS) {
        return 0;
    }
    for (;;) {
        const uint64_t s1 = atomic_load_explicit(&slot->seq, memory_order_acquire);
        if (GDBLOOD_UNLIKELY((s1 & 1u) != 0)) {
            gdblood_yield();
            continue;
        }
        const uint64_t owner = atomic_load_explicit(&slot->owner, memory_order_relaxed);
        const uint8_t has_plain = atomic_load_explicit(&slot->has_plain, memory_order_relaxed);
        if (GDBLOOD_UNLIKELY(owner != object_id)) {
            atomic_thread_fence(memory_order_acquire);
            if (atomic_load_explicit(&slot->seq, memory_order_relaxed) != s1) {
                continue;
            }
            return 0;
        }
        if (GDBLOOD_UNLIKELY(!has_plain)) {
            atomic_thread_fence(memory_order_acquire);
            if (atomic_load_explicit(&slot->seq, memory_order_relaxed) != s1) {
                continue;
            }
            return -1;
        }
        for (size_t i = 0; i < word_count; ++i) {
            out_words[i] = atomic_load_explicit(&slot->words[i], memory_order_relaxed);
        }
        atomic_thread_fence(memory_order_acquire);
        if (GDBLOOD_LIKELY(atomic_load_explicit(&slot->seq, memory_order_relaxed) == s1)) {
            return 1;
        }
    }
}

uint8_t gdblood_sys_plain_restore(
    uint64_t handle, uint64_t cell, uint64_t object_id, const uint64_t *defaults, size_t word_count) {
    gdblood_plain_cell_t *slot = gdblood_plain_lookup(handle, cell);
    if (!slot || object_id == 0 || !defaults || word_count == 0 || word_count > GDBLOOD_PLAIN_MAX_WORDS) {
        return 0;
    }
    uint8_t restored = 0;
    uint64_t prev_editor = 0u;
    for (;;) {
        uint64_t cur = atomic_load_explicit(&slot->editor, memory_order_relaxed);
        if (cur == GDBLOOD_PLAIN_LOCK_BIT) {
            gdblood_yield();
            continue;
        }
        if (cur != 0u && cur != GDBLOOD_PLAIN_CHANGES_FIELD) {
            return 0;
        }
        if (atomic_compare_exchange_weak_explicit(
                &slot->editor, &cur, GDBLOOD_PLAIN_LOCK_BIT,
                memory_order_acquire, memory_order_relaxed)) {
            prev_editor = cur;
            break;
        }
    }
    if (atomic_load_explicit(&slot->owner, memory_order_relaxed) == object_id) {
        const uint8_t has_plain = atomic_load_explicit(&slot->has_plain, memory_order_relaxed);
        if (!has_plain || prev_editor == GDBLOOD_PLAIN_CHANGES_FIELD) {
            const uint64_t s = atomic_load_explicit(&slot->seq, memory_order_relaxed);
            atomic_store_explicit(&slot->seq, s + 1u, memory_order_relaxed);
            atomic_thread_fence(memory_order_release);
            if (!has_plain) {
                for (size_t i = 0; i < word_count; ++i) {
                    atomic_store_explicit(&slot->words[i], defaults[i], memory_order_relaxed);
                }
                atomic_store_explicit(&slot->has_plain, 1u, memory_order_relaxed);
                slot->lost_by = prev_editor & ~GDBLOOD_PLAIN_CHANGES_FIELD;
                const uint64_t ver = atomic_load_explicit(&slot->version, memory_order_relaxed);
                atomic_store_explicit(&slot->version, ver + 1u, memory_order_relaxed);
                restored = 1;
            }
            atomic_store_explicit(&slot->seq, s + 2u, memory_order_release);
        }
    }
    gdblood_plain_release_short(slot);
    if (restored) {
        gdblood_sys_state_changed(cell);
    }
    return restored;
}

uint8_t gdblood_sys_plain_recover(uint64_t handle, uint64_t cell, uint64_t object_id) {
    gdblood_plain_cell_t *slot = gdblood_plain_lookup(handle, cell);
    if (!slot || object_id == 0) {
        return 0;
    }
    const uint64_t tid = gdblood_plain_tid();
    uint8_t is_lost = 0;
    for (;;) {
        uint64_t expected = tid;
        if (atomic_compare_exchange_strong_explicit(
                &slot->editor, &expected, GDBLOOD_PLAIN_LOCK_BIT,
                memory_order_acquire, memory_order_relaxed)) {
            const uint64_t cur_owner = atomic_load_explicit(&slot->owner, memory_order_relaxed);
            if (cur_owner == object_id) {
                is_lost = atomic_load_explicit(&slot->has_plain, memory_order_relaxed) == 0 ? 1u : 0u;
                atomic_store_explicit(&slot->editor, 0u, memory_order_release);
            } else if (cur_owner == 0u) {
                atomic_store_explicit(&slot->editor, 0u, memory_order_release);
            } else {
                atomic_store_explicit(&slot->editor, tid, memory_order_release);
            }
            break;
        }
        if (expected == GDBLOOD_PLAIN_LOCK_BIT) {
            gdblood_yield();
            continue;
        }
        break;
    }
    return is_lost;
}

int64_t gdblood_sys_plain_version(uint64_t handle, uint64_t cell, uint64_t object_id) {
    gdblood_plain_cell_t *slot = gdblood_plain_lookup(handle, cell);
    if (!slot || object_id == 0) {
        return -1;
    }
    for (;;) {
        const uint64_t s1 = atomic_load_explicit(&slot->seq, memory_order_acquire);
        if ((s1 & 1u) != 0) {
            gdblood_yield();
            continue;
        }
        const uint64_t owner = atomic_load_explicit(&slot->owner, memory_order_relaxed);
        const uint64_t ver = atomic_load_explicit(&slot->version, memory_order_relaxed);
        atomic_thread_fence(memory_order_acquire);
        if (atomic_load_explicit(&slot->seq, memory_order_relaxed) == s1) {
            return owner == object_id ? (int64_t)ver : -1;
        }
    }
}

int64_t gdblood_sys_plain_free(
    uint64_t handle, uint64_t cell, uint64_t object_id, uint8_t saves, uint8_t is_read, uint8_t force_take,
    uint64_t *out_words, size_t word_count) {
    gdblood_plain_cell_t *slot = gdblood_plain_lookup(handle, cell);
    if (!slot || object_id == 0 || word_count == 0 || word_count > GDBLOOD_PLAIN_MAX_WORDS) {
        return 0;
    }
    if (is_read) {
        const int64_t rc = gdblood_sys_plain_read(handle, cell, object_id, out_words, word_count);
        if (rc != 1) {
            return rc;
        }
        return saves ? 1 : 0;
    }
    const uint64_t tid = gdblood_plain_tid();
    uint64_t prev_editor = 0u;
    for (;;) {
        uint64_t cur = atomic_load_explicit(&slot->editor, memory_order_acquire);
        if (cur == GDBLOOD_PLAIN_LOCK_BIT) {
            gdblood_yield();
            continue;
        }
        const uint64_t owner = atomic_load_explicit(&slot->owner, memory_order_relaxed);
        if (owner != object_id) {
            return 0;
        }
        const uint8_t is_own = (cur & ~GDBLOOD_PLAIN_CHANGES_FIELD) == tid;
        const uint8_t has_plain = atomic_load_explicit(&slot->has_plain, memory_order_relaxed);
        const uint8_t is_left = (cur == 0u && !has_plain) || cur == GDBLOOD_PLAIN_CHANGES_FIELD;
        if (saves && !is_own && !is_left && !force_take && cur != 0u) {
            return -2;
        }
        if (atomic_compare_exchange_weak_explicit(
                &slot->editor, &cur, GDBLOOD_PLAIN_LOCK_BIT,
                memory_order_acquire, memory_order_relaxed)) {
            prev_editor = cur;
            break;
        }
    }
    if (atomic_load_explicit(&slot->owner, memory_order_relaxed) != object_id) {
        atomic_store_explicit(&slot->editor, prev_editor, memory_order_release);
        return 0;
    }
    const uint8_t has_plain = atomic_load_explicit(&slot->has_plain, memory_order_relaxed);
    const uint8_t is_own = (prev_editor & ~GDBLOOD_PLAIN_CHANGES_FIELD) == tid;
    const uint8_t is_left = (prev_editor == 0u && !has_plain) || prev_editor == GDBLOOD_PLAIN_CHANGES_FIELD;
    if (saves && !is_own && !is_left && !force_take && prev_editor != 0u) {
        atomic_store_explicit(&slot->editor, prev_editor, memory_order_release);
        return -2;
    }
    int64_t rc = 0;
    if (saves && has_plain && out_words) {
        for (size_t i = 0; i < word_count; ++i) {
            out_words[i] = atomic_load_explicit(&slot->words[i], memory_order_relaxed);
        }
        rc = prev_editor != 0u ? 2 : 1;
    } else if (saves && prev_editor != 0u) {
        rc = 3;
    }
    const uint64_t s = atomic_load_explicit(&slot->seq, memory_order_relaxed);
    atomic_store_explicit(&slot->seq, s + 1u, memory_order_relaxed);
    atomic_thread_fence(memory_order_release);
    atomic_store_explicit(&slot->owner, 0u, memory_order_relaxed);
    atomic_store_explicit(&slot->has_plain, 0u, memory_order_relaxed);
    slot->lost_by = 0;
    gdblood_lock(&slot->last_lock);
    slot->has_last = 0;
    gdblood_unlock(&slot->last_lock);
    atomic_store_explicit(&slot->seq, s + 2u, memory_order_release);
    gdblood_plain_release_short(slot);
    return rc;
}

uint8_t gdblood_sys_plain_take_last(
    uint64_t handle, uint64_t cell, uint64_t object_id, uint64_t *out_words, size_t word_count) {
    gdblood_plain_cell_t *slot = gdblood_plain_lookup(handle, cell);
    if (!slot || object_id == 0 || !out_words || word_count == 0 || word_count > GDBLOOD_PLAIN_MAX_WORDS) {
        return 0;
    }
    uint8_t found = 0;
    gdblood_lock(&slot->last_lock);
    if (atomic_load_explicit(&slot->owner, memory_order_acquire) == object_id && slot->has_last && slot->last_words) {
        for (size_t i = 0; i < word_count; ++i) {
            out_words[i] = slot->last_words[i];
        }
        found = 1;
    }
    gdblood_unlock(&slot->last_lock);
    return found;
}

void gdblood_sys_plain_set_last(
    uint64_t handle, uint64_t cell, uint64_t object_id, const uint64_t *in_words, size_t word_count) {
    gdblood_plain_cell_t *slot = gdblood_plain_lookup(handle, cell);
    if (!slot || object_id == 0 || !in_words || word_count == 0 || word_count > GDBLOOD_PLAIN_MAX_WORDS) {
        return;
    }
    gdblood_lock(&slot->last_lock);
    if (atomic_load_explicit(&slot->owner, memory_order_acquire) == object_id) {
        if (!slot->last_words) {
            slot->last_words = (uint64_t *)calloc(GDBLOOD_PLAIN_MAX_WORDS, sizeof(uint64_t));
        }
        if (slot->last_words) {
            for (size_t i = 0; i < word_count; ++i) {
                slot->last_words[i] = in_words[i];
            }
            slot->has_last = 1;
        }
    }
    gdblood_unlock(&slot->last_lock);
}

int64_t gdblood_sys_plain_find_lost(uint64_t handle) {
    if ((handle & GDBLOOD_PLAIN_HANDLE_BIT) == 0) {
        return 0;
    }
    const uint32_t bid = (uint32_t)(handle & 0xFFFFFFFFu);
    const uint32_t count = atomic_load_explicit(&g_plain_block_count, memory_order_acquire);
    if (bid == 0 || bid > count) {
        return 0;
    }
    const uint64_t tid = gdblood_plain_tid();
    gdblood_plain_block_t *blk = &g_plain_blocks[bid];
    uint64_t lost = 0;
    for (uint32_t i = 0; i < blk->size; ++i) {
        gdblood_plain_cell_t *slot = &blk->cells[i];
        uint64_t expected = GDBLOOD_PLAIN_CHANGES_FIELD | tid;
        if (atomic_compare_exchange_strong_explicit(
                &slot->editor, &expected, GDBLOOD_PLAIN_CHANGES_FIELD,
                memory_order_acq_rel, memory_order_relaxed)) {
            if (!atomic_load_explicit(&slot->has_plain, memory_order_relaxed)) {
                lost = atomic_load_explicit(&slot->owner, memory_order_relaxed);
            }
        }
    }
    return (int64_t)lost;
}
// References on their way to an object, and then those it let go of, until its struct is back in the box and
// they may be freed.
static _Thread_local gdblood_references_t g_exchanged;
// How many references at the beginning and at the end of the object's list stay as they are. `g_exchanged` has only what
// comes between them, but room for all: a state may hold hundreds of handles, of which a change replaces one.
static _Thread_local size_t g_kept_before;
static _Thread_local size_t g_kept_after;

static void gdblood_references_reserve(gdblood_references_t *list, size_t capacity) {
    if (capacity > list->capacity) {
        gdblood_reference_t *grown = (gdblood_reference_t *)realloc(list->items, capacity * sizeof(*grown));
        if (!grown) {
            abort();
        }
        list->items = grown;
        list->capacity = capacity;
    }
}

static void gdblood_references_add(gdblood_references_t *list, gdblood_reference_t reference) {
    if (list->count == list->capacity) {
        gdblood_references_reserve(list, list->capacity ? list->capacity * 2 : 4);
    }
    list->items[list->count++] = reference;
}

// ---------------------------------------------------------------------------
// Frozen values
//
// A value in a box of Blood's that many can read (frozen_value.blood). A state lists the number of each one it has among its
// resources, and a reference to it counts here. Its last one goes in the middle of something else, and local
// variables of a running callback may still name the value. So it is dropped after a frame, when no callback runs.
// ---------------------------------------------------------------------------

typedef struct gdblood_frozen {
    struct gdblood_frozen *next;       // In the same slot of the table.
    struct gdblood_frozen *next_idle;  // In `g_frozen_idle`.
    uint64_t box;
    int64_t references;   // Of fields, jobs and running callbacks.
    uint64_t errors;      // `g_errors` when no error had left a reference to it behind.
    int32_t jobs;         // How many of the references are of jobs.
    uint8_t is_idle;  // Is in that list, perhaps with a new reference by now.
} gdblood_frozen_t;

static atomic_flag g_frozen_lock = ATOMIC_FLAG_INIT;
// By box. As many slots as values or more, and always a power of two, or none.
static gdblood_frozen_t **g_frozen;
static size_t g_frozen_slots;
static size_t g_frozen_values;
static gdblood_frozen_t *g_frozen_idle;    // Those that lost their last reference.
static _Atomic uint8_t g_frozen_may_go;  // There is one in that list.
// Errors that ended a callback or a job. One that was reading a value never gave its reference back.
static _Atomic uint64_t g_errors;
// Callbacks that Godot runs on other threads than the main one, whose local variables may name a value too.
static _Atomic int64_t g_callbacks_elsewhere;

// Godot marks the ids of RefCounted objects, the others in these lists, with the highest bit. frozen_value.blood leaves
// it out of the number of a box.
static uint8_t gdblood_is_frozen(uint64_t id) { return id != 0 && id >> 63 == 0; }

// The link that leads to the value in `box`, or to the end of its slot. Needs a table, and the lock.
static gdblood_frozen_t **gdblood_frozen_link(uint64_t box) {
    // The low bits of a box say where it is, and those above how often that place was used.
    gdblood_frozen_t **link = &g_frozen[(box * 0x9E3779B97F4A7C15u >> 32) & (g_frozen_slots - 1)];
    while (*link && (*link)->box != box) {
        link = &(*link)->next;
    }
    return link;
}

static void gdblood_frozen_grow(void) {
    gdblood_frozen_t **old = g_frozen;
    const size_t old_slots = g_frozen_slots;
    g_frozen_slots = old_slots ? old_slots * 2 : 64;
    g_frozen = (gdblood_frozen_t **)calloc(g_frozen_slots, sizeof(*g_frozen));
    if (!g_frozen) {
        abort();
    }
    for (size_t i = 0; i < old_slots; ++i) {
        while (old[i]) {
            gdblood_frozen_t *frozen = old[i];
            old[i] = frozen->next;
            gdblood_frozen_t **link = gdblood_frozen_link(frozen->box);
            frozen->next = *link;
            *link = frozen;
        }
    }
    free(old);
}

// The first reference may be the first that is heard of the box: a state that was loaded after a reload has new ones.
// Returns how many values there are.
static size_t gdblood_frozen_count(uint64_t box, int change, uint8_t is_of_job) {
    gdblood_lock(&g_frozen_lock);
    if (change < 0 && !g_frozen_slots) {
        gdblood_unlock(&g_frozen_lock);
        return 0;
    }
    if (g_frozen_values == g_frozen_slots) {
        gdblood_frozen_grow();
    }
    gdblood_frozen_t **link = gdblood_frozen_link(box);
    if (!*link && change > 0) {
        *link = (gdblood_frozen_t *)calloc(1, sizeof(**link));
        if (!*link) {
            abort();
        }
        (*link)->box = box;
        (*link)->errors = atomic_load(&g_errors);
        ++g_frozen_values;
    }
    gdblood_frozen_t *frozen = *link;
    if (frozen) {
        frozen->references += change;
        frozen->jobs += is_of_job ? change : 0;
        if (frozen->references == 0 && !frozen->is_idle) {
            frozen->is_idle = 1;
            frozen->next_idle = g_frozen_idle;
            g_frozen_idle = frozen;
            atomic_store(&g_frozen_may_go, 1);
        }
    }
    const size_t values = g_frozen_values;
    gdblood_unlock(&g_frozen_lock);
    return values;
}

static gdblood_reference_t gdblood_reference_to(uint64_t object_id) {
    gdblood_reference_t reference = {object_id, {{0}}};
    if (gdblood_is_frozen(object_id)) {
        gdblood_frozen_count(object_id, 1, 0);
        return reference;
    }
    gdblood_variant_from_object(&reference.holder, gdblood_find_object(object_id));
    return reference;
}

// Freeing an object can run any code, even this function, so `list` is emptied first.
static void gdblood_references_release(gdblood_references_t *list) {
    gdblood_references_t released = *list;
    memset(list, 0, sizeof(*list));
    for (size_t i = 0; i < released.count; ++i) {
        gdblood_destroy_variant_safe(&released.items[i].holder);
        if (gdblood_is_frozen(released.items[i].object_id)) {
            gdblood_frozen_count(released.items[i].object_id, -1, 0);
        }
    }
    free(released.items);
}

// Whose struct is in `cell`. Only for the thread that has its box open, so that the object cannot go.
static gdblood_instance_t *gdblood_record_in(uint64_t cell) {
    const size_t block_index = (size_t)(cell >> GDBLOOD_CELL_INDEX_BITS);
    if (block_index >= GDBLOOD_MAX_BLOCKS) {
        return NULL;
    }
    gdblood_block_t *block = g_blocks[block_index];
    const size_t item = (size_t)(cell & ((1u << GDBLOOD_CELL_INDEX_BITS) - 1u));
    if (!block || item >= block->size) {
        return NULL;
    }
    return block->cells[item].record;
}

// The next three make the object in `cell` keep exactly the RefCounted objects in `object_ids`. What takes
// long happens in `prepare`, with the box closed; the object is marked as being changed meanwhile.
uint8_t gdblood_sys_state_keeps(uint64_t cell, const uint64_t *object_ids, size_t count) {
    const gdblood_references_t *kept = &gdblood_record_in(cell)->kept;
    const size_t shorter = count < kept->count ? count : kept->count;
    size_t before = 0;
    while (before < shorter && kept->items[before].object_id == object_ids[before]) {
        ++before;
    }
    size_t after = 0;
    while (after < shorter - before && kept->items[kept->count - 1 - after].object_id == object_ids[count - 1 - after]) {
        ++after;
    }
    if (before == count && before == kept->count) {
        return 1;
    }
    g_kept_before = before;
    g_kept_after = after;
    return 0;
}

void gdblood_sys_state_prepare(const uint64_t *object_ids, size_t count) {
    const size_t before = g_kept_before, after = g_kept_after;
    // Nothing is left of another change, or `exchange` would write past the end. Letting go can free an object, whose last
    // words may change others.
    gdblood_references_release(&g_exchanged);
    g_kept_before = before;
    g_kept_after = after;
    gdblood_references_reserve(&g_exchanged, count);
    for (size_t i = before; i < count - after; ++i) {
        gdblood_references_add(&g_exchanged, gdblood_reference_to(object_ids[i]));
    }
}

void gdblood_sys_state_exchange(uint64_t cell) {
    gdblood_references_t *kept = &gdblood_record_in(cell)->kept;
    const gdblood_references_t old = *kept;
    const size_t before = g_kept_before, after = g_kept_after;
    const size_t added = g_exchanged.count, removed = old.count - before - after;
    *kept = g_exchanged;
    kept->count = before + added + after;
    g_exchanged = old;
    g_exchanged.count = removed;
    g_kept_before = g_kept_after = 0;
    if (before + after > 0) {
        memmove(kept->items + before, kept->items, added * sizeof(*kept->items));
        memcpy(kept->items, old.items, before * sizeof(*old.items));
        memcpy(kept->items + before + added, old.items + before + removed, after * sizeof(*old.items));
        memmove(old.items, old.items + before, removed * sizeof(*old.items));
    }
}

// The callback has the first reference, or the main thread could drop the box before a field of another thread's has it.
// Blood has 65,535 boxes for all of them, the blocks of objects and the jobs.
#define GDBLOOD_MANY_FROZEN 10000
void gdblood_sys_frozen_new(uint64_t box) {
    if (!g_frame) {
        return;
    }
    const size_t values = gdblood_frozen_count(box, 1, 0);
    gdblood_references_add(&g_frame->held, (gdblood_reference_t){box, {{0}}});
    static _Atomic uint8_t has_warned;
    if (values >= GDBLOOD_MANY_FROZEN && !atomic_exchange(&has_warned, 1)) {
        g_rt.print_warning("there are 10,000 different `Frozen` values, and there is room for about 65,000 in the whole game. "
            "Does a history grow without an end? Remove its oldest entries, or freeze larger values, and fewer of them.", "Frozen", "gdblood", 0, 0);
    }
}

// Blood counts who has a value right in front of it, as far away as its alignment asks for. frozen_value.blood tries out
// whether it does before it has anything written there. The box is open meanwhile, so nobody new gets the value. But a callback
// or a job that began just before may have it, and then nothing is written. Only the main thread asks: nobody else could tell
// whether that one is reading the value.
//
// For the state of an object it is the same. Its box is open too, and a callback of another thread's that began before may have it.
#define GDBLOOD_MENDS_STATES UINT64_MAX
static uint64_t g_mended_box;  // 0 if no field has the value any more, so that nobody new gets it.
uint64_t gdblood_sys_counter(uint64_t place, uint64_t align, uint64_t value) {
    if (place == 0) {
        return 0;
    }
    const uint64_t distance = align > sizeof(uint64_t) ? align : sizeof(uint64_t);
    _Atomic uint64_t *counter = (_Atomic uint64_t *)(uintptr_t)(place - distance);
    if (value == 0) {
        return atomic_load(counter);
    }
    if (!g_is_main_thread) {
        return 0;
    }
    if (g_mended_box != 0) {
        if (atomic_load(&g_callbacks_elsewhere) > 0) {
            return 0;
        }
    }
    if (g_mended_box != 0 && g_mended_box != GDBLOOD_MENDS_STATES) {
        gdblood_lock(&g_frozen_lock);
        const gdblood_frozen_t *frozen = g_frozen_slots ? *gdblood_frozen_link(g_mended_box) : NULL;
        const uint8_t has_job = frozen && frozen->jobs > 0;
        gdblood_unlock(&g_frozen_lock);
        if (has_job) {
            return 0;
        }
    }
    return atomic_exchange(counter, value);
}

uint64_t gdblood_sys_place_of(const uint64_t *mark, size_t mark_len) {
    return mark_len > 0 ? (uint64_t)(uintptr_t)mark : 0;
}

// Whether `gdblood_keep_value` made it, which gave it the metadata. An author's object dies when the field lets go of it, and
// a class that extends `RefCounted` in GDScript has that class name too.
static uint8_t gdblood_is_keeper(const gdblood_reference_t *reference) {
    const uint64_t object_id = reference->object_id;
    void *object = gdblood_is_frozen(object_id) ? NULL : gdblood_find_object(object_id);
    gdblood_string_name_t name = {{0}}, plain = {{0}};
    if (!object || !g_rt.object_get_class_name || !g_rt.object_get_class_name(object, g_rt.library, &name)) {
        return 0;
    }
    g_rt.string_name_new_utf8(&plain, "RefCounted", 10);
    // Godot has one string for a name, however many have it.
    uint8_t is_keeper = memcmp(&name, &plain, sizeof(name)) == 0;
    gdblood_destroy_string_name_safe(&plain);
    gdblood_destroy_string_name_safe(&name);
    if (is_keeper) {
        gdblood_variant_t self = {{0}}, key = {{0}}, answer = {{0}};
        gdblood_variant_from_object(&self, object);
        gdblood_sys_variant_from_string_name_utf8(&key, (const uint8_t *)GDBLOOD_KEPT_META, strlen(GDBLOOD_KEPT_META));
        gdblood_variant_call(&self, "has_meta", &key, &answer);
        is_keeper = gdblood_sys_variant_to_bool(&answer) != 0;
        gdblood_destroy_variant_safe(&answer);
        gdblood_destroy_variant_safe(&key);
        gdblood_destroy_variant_safe(&self);
    }
    return is_keeper;
}

// The running callback may still name the keepers that a field lets go of, as a method does that empties the field and
// returns what was in it. So they live until it returns.
static void gdblood_hold_keepers(gdblood_references_t *dropped) {
    for (size_t i = 0; g_frame && i < dropped->count; ++i) {
        if (gdblood_is_keeper(&dropped->items[i])) {
            gdblood_references_add(&g_frame->held, dropped->items[i]);
            memset(&dropped->items[i], 0, sizeof(dropped->items[i]));
        }
    }
}

// For `me.take_icons()`, whose caller gets what the object no longer keeps.
void gdblood_sys_state_hold_dropped(void) {
    if (!g_frame) {
        return;
    }
    for (size_t i = 0; i < g_exchanged.count; ++i) {
        gdblood_references_add(&g_frame->held, g_exchanged.items[i]);
    }
    g_exchanged.count = 0;
}

void gdblood_sys_state_release_dropped(void) {
    // If the object was freed meanwhile, or an error came before the exchange.
    g_kept_before = g_kept_after = 0;
    gdblood_hold_keepers(&g_exchanged);
    gdblood_references_release(&g_exchanged);
}

// The stack that belongs to the error being printed, if it is not the one of the caller.
static _Thread_local const gdblood_stack_t *g_printed_stack;

// Reads `shop/till.blood:14` in "trap: assertion_failed in f at shop/till.blood:14: ..", as Blood writes it.
// A place in gdblood itself tells the author nothing.
static int gdblood_place_in(const char *message, char *file, size_t size) {
    const char *start = strstr(message, " at ");
    const char *end = start ? strstr(start, ".blood:") : NULL;
    const char *function = strstr(message, " in ");
    // Further lines are about something else.
    const char *line_end = strchr(message, '\n');
    if (!end || (line_end && line_end < end) || !function || strncmp(message, "trap: ", 6) != 0) {
        return 0;
    }
    if (strncmp(function, " in gdblood:", 12) == 0 || strncmp(function, " in gdblood_sys:", 16) == 0) {
        return 0;
    }
    snprintf(file, size, "%.*s", (int)(end + 6 - (start + 4)), start + 4);
    return strchr(file, ' ') || strstr(file, "gdblood_generated/") ? 0 : atoi(end + 7);
}

// Prints `message` against "Class.member" and the author's line: from the message, from `stack`, or
// where the member is declared. Without a stack it takes the caller's.
// Maps project-relative paths such as `godot/blood/spinner.blood` to `res://blood/spinner.blood` so Godot opens them on click.
static void gdblood_name_for_godot(char *file, size_t size) {
    for (const char *rest = file; rest; rest = strchr(rest, '/') ? strchr(rest, '/') + 1 : NULL) {
        char path[1024];
        snprintf(path, sizeof(path), "res://%s", rest);
        gdblood_string_t text = {{0}};
        gdblood_sys_string_new_utf8(&text, (const uint8_t *)path, strlen(path));
        const uint8_t is_there = gdblood_file_exists(&text);
        gdblood_destroy_string_safe(&text);
        if (is_there) {
            snprintf(file, size, "%s", path);
            return;
        }
    }
}

static void gdblood_print_with_place(
    GDExtensionInterfacePrintError print, const char *message, const char *function, const gdblood_stack_t *stack) {
    gdblood_stack_t taken = {.count = 0};
    if (!stack) {
        gdblood_stack_take(&taken);
        stack = &taken;
    }
    char file[1024] = "gdblood";
    int line = gdblood_place_in(message, file, sizeof(file));
    gdblood_author_line_t first;
    if (gdblood_author_lines(stack, &first, 1) > 0) {
        if (line > 0 && first.is_unknown) {
            // The message knows better.
        } else if (line > 0 && (line != first.line || strcmp(file, first.file) != 0)) {
            // The stack is not the one of this trap, so it is worse than none.
            taken.count = 0;
            stack = &taken;
        } else {
            line = first.line;
            snprintf(file, sizeof(file), "%s", first.file);
            function = first.is_unknown ? first.function : function;
        }
    } else if (line == 0 && gdblood_author_declaration(function, &first)) {
        line = first.line;
        snprintf(file, sizeof(file), "%s", first.file);
    }
    if (line > 0) {
        gdblood_name_for_godot(file, sizeof(file));
    }
    const gdblood_stack_t *outer = g_printed_stack;
    g_printed_stack = stack;
    print(message, function, line > 0 ? file : "gdblood", line, 0);
    g_printed_stack = outer;
}

// What Blood calls a member, to be freed by the caller. NULL if it has no name for it.
static char *gdblood_member_text(int64_t class_id, int64_t member) {
    gdblood_frame_t asking = {0};
    asking.prev = g_frame;
    g_frame = &asking;
    gdblood_dispatch(GDBLOOD_EVENT_DESCRIBE, class_id, member, 0, 0, 0);
    g_frame = asking.prev;
    return asking.text;
}

// Reports `message` against "Class.member".
static void gdblood_print_in_frame(
    GDExtensionInterfacePrintError print, const char *message, const gdblood_frame_t *frame,
    const gdblood_stack_t *stack) {
    if (!print) {
        return;
    }
    const char *class_name =
        frame && frame->class_id > 0 && frame->class_id < GDBLOOD_MAX_CLASSES
        ? g_classes[frame->class_id].name : NULL;
    if (!class_name) {
        gdblood_print_with_place(print, message, "gdblood extension", stack);
        return;
    }
    char *member = frame->event == GDBLOOD_EVENT_CALL ? gdblood_member_text(frame->class_id, frame->member) : NULL;
    char function[2 * GDBLOOD_MAX_NAME_BYTES];
    snprintf(function, sizeof(function), member ? "%s.%s" : "%s", class_name, member);
    gdblood_print_with_place(print, message, function, stack);
    free(member);
}

static void gdblood_report_in_frame(const char *message, const gdblood_frame_t *frame) {
    gdblood_print_in_frame(g_rt.print_error, message, frame, NULL);
}

// The same, against the Blood method that is running.
static void gdblood_report_in_caller(const char *message) {
    gdblood_report_in_frame(message, g_frame);
}

GDBLOOD_COLD void gdblood_report_engine_call_in_closure(void) {
    gdblood_report_in_caller(
        "engine call inside `edit`: Godot may call this object back before the edit is done, and "
        "that call would fail. Return what you need from the closure and call the engine after it.");
}

// A typed GDScript variable trusts the declared type, so a call that failed half way must still
// return a value of that type: zero, or empty.
static void gdblood_return_zero(gdblood_frame_t *frame);

// Why there was a trap, for the first line of `line`. One that gdblood caused on purpose in a pure function, which
// cannot call C, is a wrong index into an empty list: the index is the handle of a box with the text.
// Blood does not always name the function, so every such index is tried. One that an author got wrong
// is no box of that kind. This returns the text, or NULL.
static char *gdblood_trap_reason(const gdblood_frame_t *frame, const char *line, uint8_t stays) {
    const char *index = strstr(line, ": index ");
    const char *end = strchr(line, '\n');
    const char *bounds = strstr(line, " out of bounds for len 0");
    if (!index || !bounds || (end && (index > end || bounds > end))) {
        return NULL;
    }
    gdblood_frame_t asking = {0};
    asking.prev = g_frame;
    g_frame = &asking;
    gdblood_dispatch(GDBLOOD_EVENT_EXPLAIN, frame->class_id, stays, strtoull(index + 8, NULL, 10), 0, 0);
    g_frame = asking.prev;
    return asking.text;
}

// Several errors, one in each line. Which one is of whom is not known, so their boxes stay for a job that may ask for its own.
static char *gdblood_with_reasons(const gdblood_frame_t *frame, char *message) {
    for (size_t at = 0; message[at];) {
        const size_t length = strcspn(message + at, "\n");
        char *reason = gdblood_trap_reason(frame, message + at, 1);
        size_t taken = length;
        if (reason) {
            const size_t indent = strspn(message + at, " ");
            const size_t rest = strlen(message + at + length);
            char *longer = (char *)malloc(at + indent + strlen(reason) + rest + 1);
            if (longer) {
                memcpy(longer, message, at + indent);
                taken = indent + strlen(reason);
                memcpy(longer + at + indent, reason, strlen(reason));
                memcpy(longer + at + taken, message + at + length, rest + 1);
                free(message);
                message = longer;
            }
            free(reason);
        }
        at += taken + (message[at + taken] == '\n');
    }
    return message;
}

// What a trap says in Godot's log. `stack` is where it was, and changes if that was on another thread.
static char *gdblood_trap_message(const gdblood_frame_t *frame, gdblood_stack_t *stack) {
    const char *text = frame->text ? frame->text : blood_last_trap_msg();
    char *message = gdblood_dup_cstr((const uint8_t *)text, strlen(text));
    gdblood_stack_t there = *stack;
    char *elsewhere = gdblood_trap_elsewhere(blood_last_trap_msg(), frame->traps_before, &there);
    if (frame->text) {
        free(elsewhere);
        return message;
    }
    if (elsewhere) {
        free(message);
        message = elsewhere;
        *stack = there;
    }
    if (message && strchr(message, '\n')) {
        return gdblood_with_reasons(frame, message);
    }
    char *reason = message ? gdblood_trap_reason(frame, message, 0) : NULL;
    if (reason) {
        free(message);
        message = reason;
    }
    return message;
}

// Where this build is in a reload; see "Reloading in the Godot editor".
enum {
    GDBLOOD_BUILD_RUNS = 0,
    GDBLOOD_BUILD_WAITS = 1,    // Some objects do not have their saved state yet.
    GDBLOOD_BUILD_LEAVES = 2,   // Unloading, or replaced by another build.
};
static atomic_int g_build_phase;

static _Thread_local uint8_t g_is_main_thread;

// "Enemy#1234", and the node's name after it if there is one. Only the main thread asks for that, because
// it may be renaming the node.
static void gdblood_object_label(uint64_t object_id, int64_t class_id, char *label, size_t size) {
    const char *class_name = g_classes[class_id].name;
    int used = snprintf(label, size, "%s#%lld", class_name ? class_name : "", (long long)object_id);
    void *object = gdblood_find_object(object_id);
    void *get_name = g_is_main_thread && gdblood_sys_object_is_class(object_id, (const uint8_t *)"Node", 4)
        ? gdblood_sys_get_method_bind(
            (const uint8_t *)"Node", 4, (const uint8_t *)"get_name", 8, GDBLOOD_HASH_NODE_GET_NAME) : NULL;
    if (!object || !get_name || used < 0 || (size_t)used >= size) {
        return;
    }
    gdblood_string_name_t name = {{0}};
    g_rt.object_ptrcall(get_name, object, NULL, &name);
    char text[128];
    const int64_t length = gdblood_sys_string_name_to_utf8_len(&name);
    if (length > 0 && length < (int64_t)sizeof(text)) {
        gdblood_sys_string_name_to_utf8_copy(&name, (uint8_t *)text, (size_t)length);
        snprintf(label + used, size - (size_t)used, " (\"%.*s\")", (int)length, text);
    }
    gdblood_destroy_string_name_safe(&name);
}

// Adds a line about an object to the message of a trap. Without memory for both, the line is logged alone.
static char *gdblood_add_outcome(char *message, const char *outcome, uint64_t object_id, int64_t class_id) {
    char label[256], line[512];
    gdblood_object_label(object_id, class_id, label, sizeof(label));
    snprintf(line, sizeof(line), "%s%s", outcome, label);
    const char *before = message ? message : "trap";
    const size_t size = strlen(before) + strlen(line) + 2;
    char *longer = (char *)malloc(size);
    if (!longer) {
        gdblood_report_in_frame(line, g_frame);
        return message;
    }
    snprintf(longer, size, "%s\n%s", before, line);
    free(message);
    return longer;
}

// Dispatches an event for a box and not for one object, without looking for a trap: one is being reported.
static int64_t gdblood_ask_box(int32_t event, int64_t class_id, uint64_t handle) {
    gdblood_frame_t frame = {0};
    frame.event = event;
    frame.class_id = class_id;
    frame.prev = g_frame;
    g_frame = &frame;
    const int64_t answer = gdblood_dispatch(event, class_id, 0, handle, 0, 0);
    g_frame = frame.prev;
    return answer;
}

// Ends the edit that a trap cut off, so that the object can be used again, and adds to `message`
// what became of its values. Nothing is left to do for an object that was freed meanwhile.
static gdblood_instance_t *gdblood_script_instance_of(void *object);
static char *gdblood_recover_edit(gdblood_held_t held, char *message) {
    // Once another build has the object, its record belongs to that build.
    void *object = atomic_load(&g_build_phase) == GDBLOOD_BUILD_LEAVES ? NULL : gdblood_find_object(held.object_id);
    gdblood_instance_t *instance = object
        ? (gdblood_instance_t *)g_rt.object_get_instance_binding(object, g_rt.library, NULL) : NULL;
    if (object && (!instance || instance->handle != held.handle)) {
        gdblood_instance_t *script_inst = gdblood_script_instance_of(object);
        if (script_inst && script_inst->handle == held.handle) {
            instance = script_inst;
        }
    }
    if (!instance || instance->object_id != held.object_id) {
        return message;
    }
    gdblood_frame_t frame = {0};
    frame.instance = instance;
    frame.object_id = held.object_id;
    frame.prev = g_frame;
    g_frame = &frame;
    gdblood_dispatch(GDBLOOD_EVENT_RECOVER, instance->class_id, 0, held.handle, held.object_id, instance->cell);
    g_frame = frame.prev;
    const char *outcome = held.in_place
        ? "The trap ended an `edit_in_place`, so all values of this object are back to their defaults: "
        : "The trap ended an `edit`, so this object keeps the values from before it: ";
    return gdblood_add_outcome(message, outcome, held.object_id, instance->class_id);
}

// The methods for single fields cannot tell C what they work on. So after one ran out of memory, this asks each
// box whether the trap cost an object in it its values.
static char *gdblood_name_lost_object(char *message) {
    for (uint32_t i = 0; i < GDBLOOD_MAX_BLOCKS; ++i) {
        gdblood_lock(&g_blocks_lock);
        const uint8_t is_last = i >= g_block_count;
        const gdblood_block_t *block = is_last ? NULL : g_blocks[i];
        const uint64_t handle = block ? block->handle : 0;
        const int64_t class_id = block ? block->class_id : 0;
        gdblood_unlock(&g_blocks_lock);
        if (is_last) {
            break;
        }
        const uint64_t lost = handle ? (uint64_t)gdblood_ask_box(GDBLOOD_EVENT_FIND_LOST, class_id, handle) : 0;
        if (lost) {
            return gdblood_add_outcome(message,
                "There was no memory for a change of a field, so all values of this object are back to their defaults: ",
                lost, class_id);
        }
    }
    return message;
}

// Reports the trap that ended the callback, after the edits it cut off were ended.
GDBLOOD_COLD void gdblood_end_after_trap(gdblood_frame_t *frame, size_t outer_base, int64_t outer_values) {
    g_bad_value = NULL;
    // Before Blood runs again, which replaces the message.
    const uint8_t had_no_memory = strstr(blood_last_trap_msg(), "out_of_memory") != NULL;
    gdblood_stack_t stack;
    gdblood_stack_take_trap(&stack, frame);
    char *message = gdblood_trap_message(frame, &stack);
    if (had_no_memory) {
        message = gdblood_name_lost_object(message);
    }
    while (g_held_count > g_held_base) {
        message = gdblood_recover_edit(g_held[--g_held_count], message);
    }
    // A method for a single field may have taken references for its change. The next change would take them for its own.
    gdblood_sys_state_release_dropped();
    // What the trap left of a call that never happened. Only now, because letting go of a value can
    // free an object of a Blood class. The values below are for a call further out. A stage may be
    // too, and the next call clears it anyway, so only the outermost frame does it here.
    while (g_values.count > outer_values) {
        gdblood_variant_t left = gdblood_value_pop();
        gdblood_destroy_variant_safe(&left);
    }
    if (!g_frame) {
        gdblood_clear_ptrcall_stage();
        gdblood_clear_emit_stage();
    }
    g_held_base = outer_base;
    gdblood_print_in_frame(g_rt.print_error, message ? message : "trap", frame, &stack);
    free(message);
}

// The lowest address that a call into Blood may begin at on this thread; 1 where it is not known.
static _Thread_local uintptr_t g_stack_floor;

static uintptr_t gdblood_find_stack_floor(void) {
    uintptr_t bottom = 0;
    size_t size = 0;
#if defined(_WIN32)
    ULONG_PTR low = 0;
    ULONG_PTR high = 0;
    GetCurrentThreadStackLimits(&low, &high);
    bottom = (uintptr_t)low;
    size = (size_t)(high - low);
#elif defined(__APPLE__)
    // Gives the end that the stack begins at.
    size = pthread_get_stacksize_np(pthread_self());
    bottom = (uintptr_t)pthread_get_stackaddr_np(pthread_self()) - size;
#elif defined(__linux__)
    pthread_attr_t attributes;
    if (pthread_getattr_np(pthread_self(), &attributes) == 0) {
        void *address = NULL;
        if (pthread_attr_getstack(&attributes, &address, &size) == 0) {
            bottom = (uintptr_t)address;
        }
        pthread_attr_destroy(&attributes);
    }
#endif
    // What Godot and one more function need, to report the error and to come back.
    size_t reserve = size / 4 < 512 * 1024 ? size / 4 : 512 * 1024;
    return bottom ? bottom + reserve : 1;
}

GDBLOOD_COLD uintptr_t gdblood_begin_stack(void) {
    g_stack_floor = gdblood_find_stack_floor();
    gdblood_crash_log_add_thread(&g_frame);
    return g_stack_floor;
}

// Whether Godot and Blood have called each other until the stack is nearly full, as a `_set` does that sets its own
// property by name. Without this the process would end. GDScript stops at a number of calls instead.
GDBLOOD_HOT uint8_t gdblood_is_stack_full(uintptr_t floor) {
    return (uintptr_t)__builtin_frame_address(0) < (floor ? floor : gdblood_begin_stack());
}

#ifndef __OPTIMIZE__
static uint8_t g_allows_inspection;

// Which members Godot has called, for `gdblood check`; see "Looking at a running game". A table with open addressing,
// for the main thread alone. Once it is full nobody can say any more what was not called.
#define GDBLOOD_CALLED_SLOTS 4096
static struct {
    int64_t class_id;  // 0 in an empty slot.
    int64_t member;
} g_called[GDBLOOD_CALLED_SLOTS];
static size_t g_called_count;

static void gdblood_note_called(int64_t class_id, int64_t member) {
    if (!g_allows_inspection || !g_is_main_thread || class_id <= 0 || g_called_count + 1 >= GDBLOOD_CALLED_SLOTS) {
        return;
    }
    size_t slot = ((size_t)class_id * 31u + (size_t)member) % GDBLOOD_CALLED_SLOTS;
    while (g_called[slot].class_id != 0) {
        if (g_called[slot].class_id == class_id && g_called[slot].member == member) {
            return;
        }
        slot = (slot + 1) % GDBLOOD_CALLED_SLOTS;
    }
    g_called[slot].class_id = class_id;
    g_called[slot].member = member;
    g_called_count += 1;
}
#endif

// An error in a `read` leaves a reference to the state behind. Without this, the next change would copy the state, and the old one
// would never go. Any object may be the one, but only while no callback runs is each reference to a state known.
static _Atomic uint8_t g_states_need_mending;
GDBLOOD_COLD void gdblood_mend_states(void) {
    if (!g_is_main_thread || g_frame || atomic_load(&g_callbacks_elsewhere) > 0 || atomic_load(&g_build_phase) != GDBLOOD_BUILD_RUNS) {
        return;
    }
    atomic_store(&g_states_need_mending, 0);
    for (uint32_t i = 0; i < GDBLOOD_MAX_BLOCKS; ++i) {
        gdblood_lock(&g_blocks_lock);
        const uint8_t is_last = i >= g_block_count;
        const gdblood_block_t *block = is_last ? NULL : g_blocks[i];
        const uint64_t handle = block ? block->handle : 0;
        const int64_t class_id = block ? block->class_id : 0;
        gdblood_unlock(&g_blocks_lock);
        if (is_last) {
            break;
        }
        if (handle) {
            g_mended_box = GDBLOOD_MENDS_STATES;
            gdblood_ask_box(GDBLOOD_EVENT_MEND_STATES, class_id, handle);
        }
    }
    if (atomic_load(&g_callbacks_elsewhere) > 0) {
        atomic_store(&g_states_need_mending, 1);
    }
}

// Runs for every callback, so what is rare is in functions of its own.
static int64_t gdblood_run_frame(
    gdblood_frame_t *frame, int32_t event, int64_t class_id, int64_t member) {
    // Read before anything else: every other thread-local variable here is found from this one.
    const uintptr_t stack_floor = g_stack_floor;
    // Creating, freeing and moving objects has to go on.
    if (event == GDBLOOD_EVENT_CALL && gdblood_is_stack_full(stack_floor)) {
        frame->event = event;
        frame->class_id = class_id;
        frame->member = member;
        gdblood_report_in_frame(
            "Stack overflow. Check for infinite recursion: this function comes back to itself through Godot",
            g_frame ? g_frame : frame);
        if (frame->result_type != GDEXTENSION_VARIANT_TYPE_NIL) {
            gdblood_return_zero(frame);
        }
        return 0;
    }
#ifndef __OPTIMIZE__
    if (event == GDBLOOD_EVENT_CALL) {
        gdblood_note_called(class_id, member);
    }
#endif
    uint64_t handle = frame->instance ? frame->instance->handle : 0;
    uint64_t cell = frame->instance ? frame->instance->cell : 0;
    frame->object_id = frame->instance ? frame->instance->object_id : 0;
    size_t outer_base = g_held_base;
    const int64_t outer_values = g_values.count;
    frame->event = event;
    frame->class_id = class_id;
    frame->member = member;
    frame->prev = g_frame;
    g_frame = frame;
    g_held_base = g_held_count;
    const uint8_t is_elsewhere = !frame->prev && !g_is_main_thread;
    if (is_elsewhere) {
        atomic_fetch_add(&g_callbacks_elsewhere, 1);
    }
    gdblood_stack_forget_trap();
    frame->traps_before = gdblood_trap_count();
    int64_t result = gdblood_dispatch(event, class_id, member, handle, frame->object_id, cell);
    g_frame = frame->prev;
    const uint8_t has_trapped = blood_cdylib_last_trap && blood_last_trap_msg && blood_cdylib_last_trap();
    if (has_trapped) {
        // Before the main thread may take this callback for one that gave everything back.
        atomic_fetch_add(&g_errors, 1);
    }
    if (is_elsewhere) {
        atomic_fetch_sub(&g_callbacks_elsewhere, 1);
    }

    if (has_trapped) {
        result = 0;
        gdblood_end_after_trap(frame, outer_base, outer_values);
        if (g_frame) {
            // Its log has them. An error of the callback further out is another one.
            g_frame->traps_before = gdblood_trap_count();
        }
        atomic_store(&g_states_need_mending, 1);
        // Not only after the frame: what runs next may change the object.
        gdblood_mend_states();
    }
    g_held_base = outer_base;
    if (frame->result_type != GDEXTENSION_VARIANT_TYPE_NIL) {
        gdblood_return_zero(frame);
    }
    if (frame->text) {
        free(frame->text);
        frame->text = NULL;
    }
    if (frame->filled_args) {
        free(frame->filled_args);
        frame->filled_args = NULL;
    }
    if (frame->held.count > 0) {
        gdblood_references_release(&frame->held);
    }
    while (frame->float_buffers) {
        gdblood_float_buffer_destroy_and_free(frame->float_buffers);
    }
    return result;
}

// ---------------------------------------------------------------------------
// Reloading in the Godot editor
//
// Godot frees the struct of every open object, closes the library, opens the new build and asks it
// for new structs (`recreate_instance_func`). The objects themselves stay, with their children,
// connections and engine properties. In between, the old build leaves what the structs held with
// the engine: a dictionary in the metadata of the `Engine` singleton, which is in no scene.
//
// The old build stays mapped (library_builds.c), so a call that another thread makes meanwhile
// lands in code that exists. It is refused, because the struct it is for is gone.
// ---------------------------------------------------------------------------

typedef struct {
    char *text;
    int64_t count;
} gdblood_note_t;

// Object id -> [class name, fields, resources, class it extends]. Filled by the old build and read by the new one.
static gdblood_variant_t g_saved;
static uint8_t g_has_saved;
// The key in `g_saved` of the last build's classes. No object has the id 0. See gdblood_save_classes.
#define GDBLOOD_SAVED_CLASSES 0
static gdblood_references_t g_unloaded_references;
static gdblood_instance_t *g_waiting;
static gdblood_instance_t *g_last_waiting;
static uint8_t g_restoring;
static uint8_t g_only_names_classes;
static int64_t g_tried_id;  // The object whose saved state is being tried on this build, or 0.
static int64_t g_refusals;
static int64_t g_moved_count;
static gdblood_note_t *g_notes;
static size_t g_note_count;

static void gdblood_note(const char *text) {
    for (size_t i = 0; i < g_note_count; ++i) {
        if (strcmp(g_notes[i].text, text) == 0) {
            g_notes[i].count++;
            return;
        }
    }
    gdblood_note_t *grown = (gdblood_note_t *)realloc(g_notes, (g_note_count + 1) * sizeof(*grown));
    char *copy = gdblood_dup_cstr((const uint8_t *)text, strlen(text));
    if (!grown || !copy) {
        abort();
    }
    g_notes = grown;
    g_notes[g_note_count++] = (gdblood_note_t){copy, 1};
}

void gdblood_sys_reload_note(const uint8_t *utf8, size_t len) {
    char *text = gdblood_dup_cstr(utf8, len);
    if (text) {
        gdblood_note(text);
        free(text);
    }
}

// One message for each thing that happened, however often it did. The editor also shows an error in a
// corner of its window.
static void gdblood_print_notes(uint8_t is_error) {
    for (size_t i = 0; i < g_note_count; ++i) {
        char text[1024];
        snprintf(text, sizeof(text), g_notes[i].count > 1 ? "Reload: %s (%lld times)" : "Reload: %s",
            g_notes[i].text, (long long)g_notes[i].count);
        if (is_error && g_rt.print_error) {
            g_rt.print_error(text, "gdblood", "gdblood", 0, 1);
        } else if (g_rt.print_warning) {
            g_rt.print_warning(text, "gdblood", "gdblood", 0, 0);
        }
        free(g_notes[i].text);
    }
    free(g_notes);
    g_notes = NULL;
    g_note_count = 0;
}

static void gdblood_forget_saved(void) {
    if (g_has_saved) {
        g_has_saved = 0;
        gdblood_destroy_variant_safe(&g_saved);
    }
}

static void gdblood_call_engine_meta(const char *name, const char *method, const gdblood_variant_t *value, gdblood_variant_t *out) {
    gdblood_variant_t engine;
    gdblood_variant_t key;
    gdblood_variant_from_object(&engine, gdblood_find_singleton((const uint8_t *)"Engine", 6));
    gdblood_sys_variant_from_string_name_utf8(&key, (const uint8_t *)name, strlen(name));
    gdblood_string_name_t method_sn = {{0}};
    g_rt.string_name_new_utf8(&method_sn, method, (GDExtensionInt)strlen(method));
    GDExtensionConstVariantPtr args[2] = {&key, value};
    GDExtensionCallError err;
    memset(&err, 0, sizeof(err));
    g_rt.variant_call(&engine, &method_sn, args, value ? 2 : 1, out, &err);
    gdblood_destroy_string_name_safe(&method_sn);
    gdblood_destroy_variant_safe(&key);
    gdblood_destroy_variant_safe(&engine);
}

// Calls a metadata method of the `Engine` singleton with this extension's own name. Godot keeps the
// extension's object through a reload, so its address tells extensions apart.
static void gdblood_engine_meta(const char *method, const gdblood_variant_t *value, gdblood_variant_t *out) {
    char name[64];
    snprintf(name, sizeof(name), "gdblood_reload_%llx", (unsigned long long)(uintptr_t)g_rt.library);
    gdblood_call_engine_meta(name, method, value, out);
}

static void gdblood_leave_saved_with_engine(void) {
    gdblood_variant_t ignored = {{0}};
    gdblood_engine_meta("set_meta", &g_saved, &ignored);
    gdblood_destroy_variant_safe(&ignored);
    gdblood_forget_saved();
}

static uint8_t gdblood_text_equals(const void *variant, const char *text) {
    const int64_t len = gdblood_sys_variant_to_utf8_len(variant);
    char buffer[GDBLOOD_MAX_NAME_BYTES];
    return len == (int64_t)strlen(text) && len < (int64_t)sizeof(buffer) &&
        gdblood_sys_variant_to_utf8_copy(variant, (uint8_t *)buffer, (size_t)len) == len &&
        memcmp(buffer, text, (size_t)len) == 0;
}

// The class of this build that a saved object had: one with the same name that extends the same class.
static gdblood_class_t *gdblood_class_of_saved(const void *entry) {
    void *name = gdblood_sys_variant_index_box(entry, 0);
    void *parent = gdblood_sys_variant_index_box(entry, 3);
    gdblood_class_t *found = NULL;
    for (int64_t i = 1; i <= g_class_count && !found; ++i) {
        if (g_classes[i].name && gdblood_text_equals(name, g_classes[i].name) &&
            gdblood_text_equals(parent, g_classes[i].parent)) {
            found = &g_classes[i];
        }
    }
    gdblood_sys_variant_box_free(parent);
    gdblood_sys_variant_box_free(name);
    return found;
}

static int64_t gdblood_size_of(gdblood_variant_t *list) {
    void *size = gdblood_sys_variant_call_box(list, (const uint8_t *)"size", 4);
    const int64_t count = gdblood_sys_variant_to_i64(size);
    gdblood_sys_variant_box_free(size);
    return count;
}

static uint8_t gdblood_copy_saved_from_engine(void) {
    gdblood_variant_t has = {{0}};
    gdblood_engine_meta("has_meta", NULL, &has);
    const uint8_t found = gdblood_sys_variant_to_bool(&has);
    gdblood_destroy_variant_safe(&has);
    if (found) {
        gdblood_forget_saved();
        gdblood_engine_meta("get_meta", NULL, &g_saved);
        g_has_saved = 1;
    }
    return found;
}

// Leaves the name of every class in `g_classes`. The list of classes is code, so it takes a run of it.
static void gdblood_name_classes(void) {
    g_only_names_classes = 1;
    gdblood_frame_t frame = {0};
    gdblood_run_frame(&frame, GDBLOOD_EVENT_LOAD, 0, 0);
    g_only_names_classes = 0;
}


// Calls a method with `arg_count` arguments and returns its result in a box.
static gdblood_variant_t *gdblood_call_with(
    gdblood_variant_t *object, const char *name, const gdblood_variant_t *arguments, int arg_count) {
    GDExtensionConstVariantPtr args[4] = {0};
    for (int i = 0; i < arg_count && i < 4; ++i) {
        args[i] = &arguments[i];
    }
    gdblood_string_name_t method = {{0}};
    g_rt.string_name_new_utf8(&method, name, (GDExtensionInt)strlen(name));
    gdblood_variant_t *result = gdblood_box_new();
    GDExtensionCallError err;
    memset(&err, 0, sizeof(err));
    g_rt.variant_call(object, &method, args, arg_count, result, &err);
    gdblood_destroy_string_name_safe(&method);
    return result;
}

static void gdblood_keep_saved(int64_t id, const gdblood_variant_t *entry);
static void gdblood_notify_created(void *object);

static uint8_t gdblood_class_exists(const uint8_t *class_name, size_t class_len) {
    uint64_t class_db = gdblood_sys_get_singleton((const uint8_t *)"ClassDB", 7);
    void *class_exists = gdblood_sys_get_method_bind(
        (const uint8_t *)"ClassDB", 7, (const uint8_t *)"class_exists", 12, GDBLOOD_HASH_CLASSDB_CLASS_EXISTS);
    if (!class_db || !class_exists) {
        return 0;
    }
    gdblood_sys_ptrcall_begin(class_exists, class_db);
    gdblood_sys_ptrcall_push_string_name_utf8(class_name, class_len);
    return gdblood_sys_ptrcall_commit_bool();
}

// What stands in for a class that an earlier build had and this one lacks. Without the class, Godot would make plain
// engine objects of its objects, and saving a scene would lose their values. With a class of that name Godot
// gives them back what it kept, also to an object that only Undo holds. A stand-in runs nothing. It has the
// properties and signals of the class, since a saved scene has the values and connections of those.
typedef struct gdblood_stand_in {
    char *name;
    char *parent;
    gdblood_variant_t saved;     // What the build that had the class left about it, for the next one.
    gdblood_variant_t defaults;  // Property -> default value.
    struct gdblood_stand_in *next;
} gdblood_stand_in_t;

// An object of such a class that runs in the editor. For the others Godot makes placeholders.
typedef struct {
    gdblood_stand_in_t *cls;
    uint64_t object_id;
    gdblood_variant_t values;  // Property -> value, of those that were set.
    gdblood_variant_t entry;   // Its state as its own build saved it, in case the class comes back; or null.
} gdblood_kept_values_t;

static gdblood_stand_in_t *g_stand_ins;

// Places in what is saved about a class. The first and the fourth are as in the entry of an object.
enum {
    GDBLOOD_SAVED_NAME = 0,
    GDBLOOD_SAVED_PROPERTIES = 1,  // As `ClassDB.class_get_property_list` gives them, and each with its `default`.
    GDBLOOD_SAVED_SIGNALS = 2,
    GDBLOOD_SAVED_PARENT = 3,
    GDBLOOD_SAVED_FLAGS = 4,
    GDBLOOD_SAVED_CLASS_SIZE,
};
#define GDBLOOD_SAVED_IS_TOOL 1
#define GDBLOOD_SAVED_LISTS_PROPERTIES 2  // It names properties while it runs.
#define GDBLOOD_SAVED_IS_GONE 4           // The last build lacked it too, and has said so.

static char *gdblood_text_at(const void *list, int64_t index) {
    void *text = gdblood_sys_variant_index_box(list, index);
    const int64_t len = gdblood_sys_variant_to_utf8_len(text);
    char *copy = (char *)calloc((size_t)(len > 0 ? len : 0) + 1, 1);
    if (!copy) {
        abort();
    }
    if (len > 0) {
        gdblood_sys_variant_to_utf8_copy(text, (uint8_t *)copy, (size_t)len);
    }
    gdblood_sys_variant_box_free(text);
    return copy;
}

static int64_t gdblood_number_at(const void *list, int64_t index) {
    void *box = gdblood_sys_variant_index_box(list, index);
    const int64_t number = gdblood_sys_variant_to_i64(box);
    gdblood_sys_variant_box_free(box);
    return number;
}

static gdblood_variant_t *gdblood_field_of(gdblood_variant_t *dictionary, const char *name) {
    gdblood_variant_t key;
    gdblood_sys_string_set_variant(&key, (const uint8_t *)name, strlen(name));
    gdblood_variant_t *value = (gdblood_variant_t *)gdblood_sys_variant_key_box(dictionary, &key);
    gdblood_destroy_variant_safe(&key);
    return value;
}

static int64_t gdblood_number_of(gdblood_variant_t *dictionary, const char *name) {
    gdblood_variant_t *value = gdblood_field_of(dictionary, name);
    const int64_t number = gdblood_sys_variant_to_i64(value);
    gdblood_sys_variant_box_free(value);
    return number;
}

static char *gdblood_text_of(gdblood_variant_t *dictionary, const char *name) {
    gdblood_variant_t *value = gdblood_field_of(dictionary, name);
    const int64_t len = gdblood_sys_variant_to_utf8_len(value);
    char *copy = (char *)calloc((size_t)(len > 0 ? len : 0) + 1, 1);
    if (!copy) {
        abort();
    }
    if (len > 0) {
        gdblood_sys_variant_to_utf8_copy(value, (uint8_t *)copy, (size_t)len);
    }
    gdblood_sys_variant_box_free(value);
    return copy;
}

static gdblood_variant_t gdblood_new_dictionary(void) {
    gdblood_sys_value_push_dictionary(0);
    return gdblood_value_pop();
}

static gdblood_kept_values_t *gdblood_new_kept_values(gdblood_stand_in_t *cls, void *object) {
    gdblood_kept_values_t *kept = (gdblood_kept_values_t *)calloc(1, sizeof(*kept));
    if (!kept) {
        abort();
    }
    kept->cls = cls;
    kept->object_id = gdblood_id_of(object);
    kept->values = gdblood_new_dictionary();
    g_rt.variant_new_nil(&kept->entry);
    return kept;
}

static GDExtensionObjectPtr gdblood_stand_in_create(void *class_userdata, GDExtensionBool notify_postinitialize) {
    gdblood_stand_in_t *cls = (gdblood_stand_in_t *)class_userdata;
    void *object = gdblood_construct_object((const uint8_t *)cls->parent, strlen(cls->parent));
    if (object) {
        gdblood_sys_object_set_instance(
            object, (const uint8_t *)cls->name, strlen(cls->name), gdblood_new_kept_values(cls, object));
        if (notify_postinitialize) {
            gdblood_notify_created(object);
        }
    }
    return object;
}

static GDExtensionClassInstancePtr gdblood_stand_in_recreate(void *class_userdata, GDExtensionObjectPtr object) {
    gdblood_kept_values_t *kept = gdblood_new_kept_values((gdblood_stand_in_t *)class_userdata, object);
    if (g_has_saved) {
        gdblood_variant_t key;
        gdblood_sys_variant_from_i64(&key, (int64_t)kept->object_id);
        gdblood_variant_t *entry = (gdblood_variant_t *)gdblood_sys_variant_key_box(&g_saved, &key);
        gdblood_destroy_variant_safe(&kept->entry);
        g_rt.variant_new_copy(&kept->entry, entry);
        gdblood_sys_variant_box_free(entry);
        gdblood_destroy_variant_safe(&key);
    }
    return kept;
}

static uint8_t gdblood_has_key(gdblood_variant_t *dictionary, const gdblood_variant_t *key) {
    gdblood_variant_t *has = gdblood_call_with(dictionary, "has", key, 1);
    const uint8_t found = gdblood_sys_variant_to_bool(has) != 0;
    gdblood_sys_variant_box_free(has);
    return found;
}

static void gdblood_stand_in_free(void *class_userdata, GDExtensionClassInstancePtr instance) {
    (void)class_userdata;
    gdblood_kept_values_t *kept = (gdblood_kept_values_t *)instance;
    if (atomic_load(&g_build_phase) == GDBLOOD_BUILD_LEAVES && g_is_main_thread &&
        gdblood_sys_variant_get_type(&kept->entry) == GDEXTENSION_VARIANT_TYPE_ARRAY) {
        // The next build has to see the properties as the author last left them, to say which it has no place for. One
        // that nobody set gets the default that it has now.
        gdblood_variant_t *fields = (gdblood_variant_t *)gdblood_sys_variant_index_box(&kept->entry, 1);
        gdblood_variant_t *names = gdblood_call_with(&kept->cls->defaults, "keys", NULL, 0);
        const int64_t count = gdblood_size_of(names);
        for (int64_t i = 0; i < count; ++i) {
            gdblood_variant_t *name = (gdblood_variant_t *)gdblood_sys_variant_index_box(names, i);
            gdblood_sys_variant_box_free(gdblood_call_with(fields, "erase", name, 1));
            if (gdblood_has_key(&kept->values, name)) {
                gdblood_variant_t *now = (gdblood_variant_t *)gdblood_sys_variant_key_box(&kept->values, name);
                GDExtensionBool valid = 0;
                g_rt.variant_set(fields, name, now, &valid);
                gdblood_sys_variant_box_free(now);
            }
            gdblood_sys_variant_box_free(name);
        }
        gdblood_sys_variant_box_free(names);
        gdblood_sys_variant_box_free(fields);
        gdblood_keep_saved((int64_t)kept->object_id, &kept->entry);
    }
    gdblood_destroy_variant_safe(&kept->entry);
    gdblood_destroy_variant_safe(&kept->values);
    free(kept);
}

static GDExtensionBool gdblood_stand_in_set(
    GDExtensionClassInstancePtr instance, GDExtensionConstStringNamePtr name, GDExtensionConstVariantPtr value) {
    gdblood_kept_values_t *kept = (gdblood_kept_values_t *)instance;
    gdblood_variant_t key = {{0}};
    gdblood_sys_variant_from_string_name(&key, name);
    GDExtensionBool is_known = gdblood_has_key(&kept->cls->defaults, &key);
    if (is_known) {
        g_rt.variant_set(&kept->values, &key, value, &is_known);
    }
    gdblood_destroy_variant_safe(&key);
    return is_known;
}

static GDExtensionBool gdblood_stand_in_get(
    GDExtensionClassInstancePtr instance, GDExtensionConstStringNamePtr name, GDExtensionVariantPtr ret) {
    gdblood_kept_values_t *kept = (gdblood_kept_values_t *)instance;
    gdblood_variant_t key = {{0}};
    gdblood_sys_variant_from_string_name(&key, name);
    const uint8_t is_known = gdblood_has_key(&kept->cls->defaults, &key);
    if (is_known) {
        gdblood_variant_t *from = gdblood_has_key(&kept->values, &key) ? &kept->values : &kept->cls->defaults;
        gdblood_variant_t *value = (gdblood_variant_t *)gdblood_sys_variant_key_box(from, &key);
        gdblood_destroy_variant_safe((gdblood_variant_t *)ret);
        g_rt.variant_new_copy(ret, value);
        gdblood_sys_variant_box_free(value);
    }
    gdblood_destroy_variant_safe(&key);
    return is_known;
}

// Registers a property that this build has no code for, and adds its default value to `defaults`.
static void gdblood_add_saved_property(
    const char *class_name, gdblood_variant_t *defaults, gdblood_variant_t *property, uint32_t usage) {
    char *name = gdblood_text_of(property, "name");
    char *object_class = gdblood_text_of(property, "class_name");
    char *hint_string = gdblood_text_of(property, "hint_string");
    gdblood_sys_register_property(
        (const uint8_t *)class_name, strlen(class_name), (const uint8_t *)name, strlen(name),
        (int32_t)gdblood_number_of(property, "type"), (const uint8_t *)object_class, strlen(object_class),
        (uint32_t)gdblood_number_of(property, "hint"), (const uint8_t *)hint_string, strlen(hint_string),
        usage, NULL, 0, NULL, 0);
    gdblood_variant_t key = {{0}};
    gdblood_sys_variant_from_string_name_utf8(&key, (const uint8_t *)name, strlen(name));
    gdblood_variant_t *value = gdblood_field_of(property, "default");
    GDExtensionBool valid = 0;
    g_rt.variant_set(defaults, &key, value, &valid);
    gdblood_sys_variant_box_free(value);
    gdblood_destroy_variant_safe(&key);
    free(name);
    free(object_class);
    free(hint_string);
}

static void gdblood_add_stand_in_property(gdblood_stand_in_t *cls, gdblood_variant_t *property) {
    gdblood_add_saved_property(cls->name, &cls->defaults, property, (uint32_t)gdblood_number_of(property, "usage"));
}

static void gdblood_add_stand_in_signal(gdblood_stand_in_t *cls, gdblood_variant_t *signal) {
    char *name = gdblood_text_of(signal, "name");
    gdblood_sys_signal_spec_begin(
        (const uint8_t *)cls->name, strlen(cls->name), (const uint8_t *)name, strlen(name));
    gdblood_variant_t *arguments = gdblood_field_of(signal, "args");
    const int64_t count = gdblood_size_of(arguments);
    for (int64_t i = 0; i < count; ++i) {
        gdblood_variant_t *argument = (gdblood_variant_t *)gdblood_sys_variant_index_box(arguments, i);
        char *argument_name = gdblood_text_of(argument, "name");
        char *object_class = gdblood_text_of(argument, "class_name");
        char *hint_string = gdblood_text_of(argument, "hint_string");
        gdblood_sys_signal_spec_add_arg(
            (const uint8_t *)argument_name, strlen(argument_name), (int32_t)gdblood_number_of(argument, "type"),
            (const uint8_t *)object_class, strlen(object_class), (uint32_t)gdblood_number_of(argument, "hint"),
            (const uint8_t *)hint_string, strlen(hint_string), (uint32_t)gdblood_number_of(argument, "usage"));
        free(argument_name);
        free(object_class);
        free(hint_string);
        gdblood_sys_variant_box_free(argument);
    }
    gdblood_sys_signal_spec_commit();
    gdblood_sys_variant_box_free(arguments);
    free(name);
}

static void gdblood_add_stand_in(const gdblood_variant_t *saved) {
    gdblood_stand_in_t *cls = (gdblood_stand_in_t *)calloc(1, sizeof(*cls));
    if (!cls) {
        abort();
    }
    cls->name = gdblood_text_at(saved, GDBLOOD_SAVED_NAME);
    cls->parent = gdblood_text_at(saved, GDBLOOD_SAVED_PARENT);
    cls->defaults = gdblood_new_dictionary();
    g_rt.variant_new_copy(&cls->saved, saved);
    cls->next = g_stand_ins;
    g_stand_ins = cls;

    GDExtensionClassCreationInfo6 info;
    memset(&info, 0, sizeof(info));
    info.is_exposed = 1;  // Godot makes no objects of a class that is not.
    info.is_runtime = !(gdblood_number_at(saved, GDBLOOD_SAVED_FLAGS) & GDBLOOD_SAVED_IS_TOOL);
    info.class_userdata = cls;
    info.create_instance_func = gdblood_stand_in_create;
    info.recreate_instance_func = gdblood_stand_in_recreate;
    info.free_instance_func = gdblood_stand_in_free;
    info.set_func = gdblood_stand_in_set;
    info.get_func = gdblood_stand_in_get;
    gdblood_string_name_t name = {{0}};
    gdblood_string_name_t parent = {{0}};
    g_rt.string_name_new_utf8(&name, cls->name, (GDExtensionInt)strlen(cls->name));
    g_rt.string_name_new_utf8(&parent, cls->parent, (GDExtensionInt)strlen(cls->parent));
    g_rt.classdb_register_class6(g_rt.library, &name, &parent, &info);
    gdblood_destroy_string_name_safe(&name);
    gdblood_destroy_string_name_safe(&parent);

    void (*const add[2])(gdblood_stand_in_t *, gdblood_variant_t *) = {
        gdblood_add_stand_in_property, gdblood_add_stand_in_signal};
    for (int i = 0; i < 2; ++i) {
        gdblood_variant_t *list = (gdblood_variant_t *)gdblood_sys_variant_index_box(
            saved, i == 0 ? GDBLOOD_SAVED_PROPERTIES : GDBLOOD_SAVED_SIGNALS);
        const int64_t count = gdblood_size_of(list);
        for (int64_t k = 0; k < count; ++k) {
            gdblood_variant_t *item = (gdblood_variant_t *)gdblood_sys_variant_index_box(list, k);
            add[i](cls, item);
            gdblood_sys_variant_box_free(item);
        }
        gdblood_sys_variant_box_free(list);
    }
}

// Godot has freed the objects by then.
static void gdblood_end_stand_ins(void) {
    while (g_stand_ins) {
        gdblood_stand_in_t *cls = g_stand_ins;
        g_stand_ins = cls->next;
        gdblood_sys_unregister_class((const uint8_t *)cls->name, strlen(cls->name));
        gdblood_destroy_variant_safe(&cls->defaults);
        gdblood_destroy_variant_safe(&cls->saved);
        free(cls->name);
        free(cls->parent);
        free(cls);
    }
}

// What the last build saved about its classes, in a box; nil if it saved nothing.
static gdblood_variant_t *gdblood_saved_classes(void) {
    gdblood_variant_t key;
    gdblood_sys_variant_from_i64(&key, GDBLOOD_SAVED_CLASSES);
    gdblood_variant_t *classes = (gdblood_variant_t *)gdblood_sys_variant_key_box(&g_saved, &key);
    gdblood_destroy_variant_safe(&key);
    return classes;
}

static int64_t gdblood_saved_class_count(gdblood_variant_t *classes) {
    return gdblood_sys_variant_get_type(classes) == GDEXTENSION_VARIANT_TYPE_ARRAY ? gdblood_size_of(classes) : 0;
}

static gdblood_variant_t *gdblood_ask_class_db(const char *method, const gdblood_class_t *cls, const gdblood_variant_t *second);

// Keeps the properties that a class has lost since the last build, for its open objects. In the editor those of a class
// without `@tool` are Godot's placeholders. Only Godot can list them, and it gives them back just the values that the
// class has a property for, without a word about the others. So the property stays, out of the inspector's sight.
static void gdblood_keep_dropped_properties(gdblood_class_t *cls, const gdblood_variant_t *saved) {
    gdblood_variant_t only_own;
    gdblood_sys_variant_from_bool(&only_own, 1);
    gdblood_variant_t *now = gdblood_ask_class_db("class_get_property_list", cls, &only_own);
    gdblood_destroy_variant_safe(&only_own);
    const int64_t now_count = gdblood_size_of(now);
    gdblood_variant_t *list = (gdblood_variant_t *)gdblood_sys_variant_index_box(saved, GDBLOOD_SAVED_PROPERTIES);
    const int64_t count = gdblood_size_of(list);
    for (int64_t i = 0; i < count; ++i) {
        gdblood_variant_t *property = (gdblood_variant_t *)gdblood_sys_variant_index_box(list, i);
        char *name = gdblood_text_of(property, "name");
        uint8_t is_here = 0;
        uint8_t has_same_type = 0;
        for (int64_t k = 0; k < now_count && !is_here; ++k) {
            gdblood_variant_t *other = (gdblood_variant_t *)gdblood_sys_variant_index_box(now, k);
            char *other_name = gdblood_text_of(other, "name");
            is_here = strcmp(name, other_name) == 0 && (gdblood_number_of(other, "usage") & GDBLOOD_PROPERTY_USAGE_STORAGE);
            has_same_type = gdblood_number_of(property, "type") == gdblood_number_of(other, "type");
            free(other_name);
            gdblood_sys_variant_box_free(other);
        }
        char text[3 * GDBLOOD_MAX_NAME_BYTES + 256];
        if (!is_here) {
            if (!cls->dropped) {
                cls->dropped = gdblood_box_new();
                *cls->dropped = gdblood_new_dictionary();
            }
            gdblood_add_saved_property(cls->name, cls->dropped, property, GDBLOOD_PROPERTY_USAGE_STORAGE);
            // One that the inspector did not show was gone in the last build too, which has said so.
            if (gdblood_number_of(property, "usage") & GDBLOOD_PROPERTY_USAGE_EDITOR) {
                snprintf(text, sizeof(text), "`%s` has no field `%s` any more. Open objects keep their values for it until the "
                    "editor closes. If you renamed it, run `gdblood rename %s.%s %s.NEW_NAME` before that, or scenes lose them",
                    cls->name, name, cls->name, name, cls->name);
                gdblood_note(text);
            }
        } else if (!has_same_type) {
            snprintf(text, sizeof(text), "`%s.%s` has another type now. Open objects keep their old values for it, which do not "
                "fit: set them again in the inspector, or the game starts from the default", cls->name, name);
            gdblood_note(text);
        }
        free(name);
        gdblood_sys_variant_box_free(property);
    }
    gdblood_sys_variant_box_free(list);
    gdblood_sys_variant_box_free(now);
}

// Registers a stand-in for each class of the last build that this one lacks.
static void gdblood_stand_in_for_missing_classes(void) {
    gdblood_variant_t *classes = gdblood_saved_classes();
    const int64_t count = gdblood_saved_class_count(classes);
    for (int64_t i = 0; i < count; ++i) {
        gdblood_variant_t *saved = (gdblood_variant_t *)gdblood_sys_variant_index_box(classes, i);
        char *name = gdblood_text_at(saved, GDBLOOD_SAVED_NAME);
        char text[GDBLOOD_MAX_NAME_BYTES + 256];
        gdblood_class_t *cls = gdblood_class_of_saved(saved);
        if (cls && cls->registered && cls->is_dormant) {
            gdblood_keep_dropped_properties(cls, saved);
        }
        if (!cls) {
            if (!(gdblood_number_at(saved, GDBLOOD_SAVED_FLAGS) & GDBLOOD_SAVED_IS_GONE)) {
                snprintf(text, sizeof(text), "the new build has no class `%s`. Its objects keep their values until the editor "
                    "closes. If you renamed it, run `gdblood rename %s NEW_NAME` before that, or scenes lose them", name, name);
                gdblood_note(text);
            }
            // Another extension may have the class now.
            if (!gdblood_class_exists((const uint8_t *)name, strlen(name))) {
                gdblood_add_stand_in(saved);
            }
        }
        if (!gdblood_class_exists((const uint8_t *)name, strlen(name))) {
            snprintf(text, sizeof(text), "Godot did not take the class `%s`. Its objects are plain engine objects now. Close "
                "their scenes without saving, or the files lose the class", name);
            gdblood_note(text);
        }
        free(name);
        gdblood_sys_variant_box_free(saved);
    }
    gdblood_sys_variant_box_free(classes);
    gdblood_print_notes(0);
}

// The class that a saved object had, if this build lacks it, to be freed; or NULL.
static char *gdblood_lost_class_of(uint64_t object_id) {
    if (!g_has_saved || object_id == GDBLOOD_SAVED_CLASSES) {
        return NULL;
    }
    gdblood_variant_t key;
    gdblood_sys_variant_from_i64(&key, (int64_t)object_id);
    gdblood_variant_t *entry = (gdblood_variant_t *)gdblood_sys_variant_key_box(&g_saved, &key);
    const uint8_t is_lost =
        gdblood_sys_variant_get_type(entry) == GDEXTENSION_VARIANT_TYPE_ARRAY && !gdblood_class_of_saved(entry);
    char *name = is_lost ? gdblood_text_at(entry, GDBLOOD_SAVED_NAME) : NULL;
    gdblood_sys_variant_box_free(entry);
    gdblood_destroy_variant_safe(&key);
    return name;
}

uint8_t gdblood_sys_state_object_is_lost(uint64_t object_id) {
    char *name = gdblood_lost_class_of(object_id);
    free(name);
    return name != NULL;
}

void gdblood_sys_state_refuse(uint64_t object_id, const uint8_t *field, size_t field_len) {
    char *name = gdblood_lost_class_of(object_id);
    if (name) {
        char text[3 * GDBLOOD_MAX_NAME_BYTES + 512];
        snprintf(text, sizeof(text), "`%.*s` holds a `%s`, a class that the new build does not have, and would lose it. So the old "
            "build goes on. If you renamed the class, save your scenes, run `gdblood rename %s NEW_NAME`, then choose Project > "
            "Reload Current Project", (int)field_len, (const char *)field, name, name);
        gdblood_note(text);
        g_refusals++;
        free(name);
    }
}

// Tries the state of every saved object on the class it has now. A stand-in keeps the objects of a class that is gone,
// but a field that held one has another type in this build, or it would not compile, and would start from its default.
static void gdblood_try_saved_states(void) {
    gdblood_variant_t *ids = gdblood_call_with(&g_saved, "keys", NULL, 0);
    const int64_t count = gdblood_size_of(ids);
    for (int64_t i = 0; i < count; ++i) {
        const int64_t id = gdblood_number_at(ids, i);
        if (id == GDBLOOD_SAVED_CLASSES) {
            continue;
        }
        gdblood_variant_t key;
        gdblood_sys_variant_from_i64(&key, id);
        gdblood_variant_t *entry = (gdblood_variant_t *)gdblood_sys_variant_key_box(&g_saved, &key);
        const gdblood_class_t *cls = gdblood_class_of_saved(entry);
        gdblood_sys_variant_box_free(entry);
        gdblood_destroy_variant_safe(&key);
        if (cls) {
            g_tried_id = id;
            gdblood_frame_t frame = {0};
            if (gdblood_run_frame(&frame, GDBLOOD_EVENT_TRY, cls - g_classes, 0) == 0) {
                char text[GDBLOOD_MAX_NAME_BYTES + 128];
                snprintf(text, sizeof(text), "the new build ends with an error as it takes over the state of a `%s`", cls->name);
                gdblood_note(text);
                g_refusals++;
            }
            g_tried_id = 0;
        }
    }
    gdblood_sys_variant_box_free(ids);
}

// Whether this build can take over from the last one. Where not even a stand-in would keep the values of objects, this
// build does not start, and the old one goes on.
static uint8_t gdblood_can_take_over(void) {
    if (!gdblood_copy_saved_from_engine()) {
        return 1;
    }
    gdblood_name_classes();
    gdblood_variant_t *classes = gdblood_saved_classes();
    const int64_t count = gdblood_saved_class_count(classes);
    int64_t refused = 0;
    uint8_t lacks_one = 0;
    for (int64_t i = 0; i < count; ++i) {
        gdblood_variant_t *saved = (gdblood_variant_t *)gdblood_sys_variant_index_box(classes, i);
        const gdblood_class_t *cls = gdblood_class_of_saved(saved);
        if (cls && cls->is_tool && !(gdblood_number_at(saved, GDBLOOD_SAVED_FLAGS) & GDBLOOD_SAVED_IS_TOOL)) {
            gdblood_variant_t *properties = (gdblood_variant_t *)gdblood_sys_variant_index_box(saved, GDBLOOD_SAVED_PROPERTIES);
            if (gdblood_size_of(properties) > 0) {
                char text[GDBLOOD_MAX_NAME_BYTES + 256];
                snprintf(text, sizeof(text), "`%s` runs in the editor in the new build, as `@tool`, and Godot would not give its open "
                    "objects their values back. Save your scenes, then choose Project > Reload Current Project to run the new "
                    "build", cls->name);
                gdblood_note(text);
                refused++;
            }
            gdblood_sys_variant_box_free(properties);
        }
        if (!cls) {
            lacks_one = 1;
            char *name = gdblood_text_at(saved, GDBLOOD_SAVED_NAME);
            char *parent = gdblood_text_at(saved, GDBLOOD_SAVED_PARENT);
            const int64_t flags = gdblood_number_at(saved, GDBLOOD_SAVED_FLAGS);
            const char *now = NULL;
            for (int c = 1; c < GDBLOOD_MAX_CLASSES && g_classes[c].name; ++c) {
                now = strcmp(g_classes[c].name, name) == 0 ? g_classes[c].parent : now;
            }
            char text[3 * GDBLOOD_MAX_NAME_BYTES + 256];
            const char *cure = "Save your scenes, then choose Project > Reload Current Project to run the new build";
            if (now) {
                snprintf(text, sizeof(text), "`%s` extends `%s` in the new build and `%s` in the old one, which Godot cannot change "
                    "while it runs. %s", name, now, parent, cure);
            } else {
                snprintf(text, sizeof(text), "the new build has no class `%s`, and the values that its `_get_property_list` names "
                    "would be lost. %s", name, cure);
            }
            if (now || (flags & GDBLOOD_SAVED_IS_TOOL && flags & GDBLOOD_SAVED_LISTS_PROPERTIES)) {
                gdblood_note(text);
                refused++;
            }
            free(parent);
            free(name);
        }
        gdblood_sys_variant_box_free(saved);
    }
    gdblood_sys_variant_box_free(classes);
    if (lacks_one && refused == 0) {
        g_refusals = 0;
        gdblood_try_saved_states();
        refused = g_refusals;
    }
    gdblood_print_notes(1);
    gdblood_forget_saved();
    return refused == 0;
}

static void gdblood_take_saved_from_engine(void) {
    if (!gdblood_copy_saved_from_engine()) {
        return;
    }
    gdblood_variant_t ignored = {{0}};
    gdblood_engine_meta("remove_meta", NULL, &ignored);
    gdblood_destroy_variant_safe(&ignored);
    gdblood_stand_in_for_missing_classes();
}

// ---------------------------------------------------------------------------
// The runs of `@steps` functions (waiting_steps.blood)
// ---------------------------------------------------------------------------

// No two runs have the same number, whatever their objects. So a wait that `duplicate` copied is never taken for one
// of the copy's own.
static _Atomic int64_t g_last_steps_run;

int64_t gdblood_sys_steps_new_run(void) { return atomic_fetch_add(&g_last_steps_run, 1) + 1; }

static gdblood_steps_t *gdblood_find_steps(const gdblood_instance_t *instance, const uint8_t *name, size_t name_len) {
    gdblood_steps_t *steps = instance ? instance->steps : NULL;
    while (steps && !(strlen(steps->name) == name_len && memcmp(steps->name, name, name_len) == 0)) {
        steps = steps->next;
    }
    return steps;
}

static void gdblood_set_steps_run(gdblood_instance_t *instance, const uint8_t *name, size_t name_len, int64_t run) {
    gdblood_steps_t *steps = gdblood_find_steps(instance, name, name_len);
    if (!steps) {
        steps = (gdblood_steps_t *)calloc(1, sizeof(*steps) + name_len + 1);
        if (!steps) {
            abort();
        }
        memcpy(steps->name, name, name_len);
        steps->next = instance->steps;
        instance->steps = steps;
    }
    steps->run = run;
}

static void gdblood_free_steps(gdblood_instance_t *instance) {
    while (instance->steps) {
        gdblood_steps_t *steps = instance->steps;
        instance->steps = steps->next;
        free(steps);
    }
}

// A node whose own type is written in Blood can also carry a Blood script, so scripts use a separate binding token.
static const char g_script_token;
static gdblood_instance_t *gdblood_script_instance_of(void *object) {
    return (gdblood_instance_t *)g_rt.object_get_instance_binding(object, (void *)(uintptr_t)&g_script_token, NULL);
}

static gdblood_instance_t *gdblood_instance_of(uint64_t object_id, uint8_t is_script) {
    // Once another build has the object, its record belongs to that build.
    void *object = atomic_load(&g_build_phase) == GDBLOOD_BUILD_LEAVES ? NULL : gdblood_find_object(object_id);
    if (!object) {
        return NULL;
    }
    return is_script
        ? gdblood_script_instance_of(object)
        : (gdblood_instance_t *)g_rt.object_get_instance_binding(object, g_rt.library, NULL);
}

static gdblood_instance_t *gdblood_steps_instance_of(uint64_t object_id, const uint8_t *name, size_t name_len) {
    gdblood_instance_t *node = gdblood_instance_of(object_id, 0);
    gdblood_instance_t *script = gdblood_instance_of(object_id, 1);
    if (node && script) {
        static const char prefix[] = "__gdblood_steps_";
        const size_t plen = sizeof(prefix) - 1;
        if (name_len > plen && memcmp(name, prefix, plen) == 0) {
            const gdblood_class_t *scls = &g_classes[script->class_id];
            if (name_len > plen + scls->name_len &&
                memcmp(name + plen, scls->name, scls->name_len) == 0 &&
                name[plen + scls->name_len] == '_') {
                return script;
            }
            const gdblood_class_t *ncls = &g_classes[node->class_id];
            if (name_len > plen + ncls->name_len &&
                memcmp(name + plen, ncls->name, ncls->name_len) == 0 &&
                name[plen + ncls->name_len] == '_') {
                return node;
            }
        }
    }
    if (g_frame && g_frame->instance && g_frame->instance->object_id == object_id) {
        return g_frame->instance;
    }
    return node ? node : script;
}

int64_t gdblood_sys_steps_run(uint64_t object_id, const uint8_t *name, size_t name_len) {
    const gdblood_steps_t *steps = gdblood_find_steps(gdblood_steps_instance_of(object_id, name, name_len), name, name_len);
    return steps ? steps->run : 0;
}

void gdblood_sys_steps_set_run(uint64_t object_id, const uint8_t *name, size_t name_len, int64_t run) {
    gdblood_instance_t *instance = gdblood_steps_instance_of(object_id, name, name_len);
    if (instance) {
        gdblood_set_steps_run(instance, name, name_len, run);
    }
}

// Pushes the runs as one array: a name, its number, the next name.
static void gdblood_push_steps(const gdblood_steps_t *steps) {
    int64_t count = 0;
    for (; steps; steps = steps->next) {
        gdblood_sys_value_push_text(GDEXTENSION_VARIANT_TYPE_STRING, (const uint8_t *)steps->name, strlen(steps->name));
        gdblood_sys_value_push_i64(steps->run);
        count += 2;
    }
    gdblood_sys_value_push_array(count);
}

// The connections of the steps outlast the reload, so their numbers have to as well.
static void gdblood_restore_steps(gdblood_instance_t *instance) {
    gdblood_variant_t key;
    gdblood_sys_variant_from_i64(&key, (int64_t)instance->object_id);
    gdblood_variant_t *entry = (gdblood_variant_t *)gdblood_sys_variant_key_box(&g_saved, &key);
    gdblood_variant_t *saved = gdblood_sys_variant_get_type(entry) == GDEXTENSION_VARIANT_TYPE_ARRAY
        ? (gdblood_variant_t *)gdblood_sys_variant_index_box(entry, 4) : gdblood_box_new_nil();
    int64_t count = 0;
    if (gdblood_sys_variant_get_type(saved) == GDEXTENSION_VARIANT_TYPE_ARRAY) {
        gdblood_variant_t *size = (gdblood_variant_t *)gdblood_sys_variant_call_box(saved, (const uint8_t *)"size", 4);
        count = gdblood_sys_variant_to_i64(size);
        gdblood_sys_variant_box_free(size);
    }
    for (int64_t i = 0; i + 1 < count; i += 2) {
        void *name = gdblood_sys_variant_index_box(saved, i);
        void *number = gdblood_sys_variant_index_box(saved, i + 1);
        const int64_t run = gdblood_sys_variant_to_i64(number);
        const int64_t name_len = gdblood_sys_variant_to_utf8_len(name);
        uint8_t *text = (uint8_t *)malloc((size_t)name_len + 1);
        if (!text) {
            abort();
        }
        gdblood_sys_variant_to_utf8_copy(name, text, (size_t)name_len);
        gdblood_set_steps_run(instance, text, (size_t)name_len, run);
        free(text);
        const int64_t used = run < 0 ? -run : run;
        if (used > atomic_load(&g_last_steps_run)) {
            atomic_store(&g_last_steps_run, used);
        }
        gdblood_sys_variant_box_free(number);
        gdblood_sys_variant_box_free(name);
    }
    gdblood_sys_variant_box_free(saved);
    gdblood_sys_variant_box_free(entry);
    gdblood_destroy_variant_safe(&key);
}

#ifndef __OPTIMIZE__
// The object whose fields a tool asked for; see "Looking at a running game".
static gdblood_instance_t *g_inspected;
static uint8_t g_inspect_mode;
static char g_inspected_field[GDBLOOD_MAX_NAME_BYTES];
static size_t g_inspected_field_len;
#endif

uint8_t gdblood_sys_state_is_moving(void) {
#ifndef __OPTIMIZE__
    if (g_inspected && g_frame && g_frame->instance == g_inspected) {
        return g_inspect_mode;
    }
#endif
    return atomic_load(&g_build_phase) == GDBLOOD_BUILD_LEAVES && g_is_main_thread && g_frame &&
        g_frame->event == GDBLOOD_EVENT_FREE && g_frame->instance;
}

int64_t gdblood_sys_state_field_copy(uint8_t *out_buf, size_t max_len) {
#ifndef __OPTIMIZE__
    if (!g_inspected || g_inspect_mode != GDBLOOD_STATE_IS_FIELD || g_inspected_field_len == 0) {
        return 0;
    }
    if (!out_buf || max_len == 0) {
        return (int64_t)g_inspected_field_len;
    }
    const size_t n = g_inspected_field_len < max_len ? g_inspected_field_len : max_len;
    memcpy(out_buf, g_inspected_field, n);
    return (int64_t)n;
#else
    (void)out_buf;
    (void)max_len;
    return 0;
#endif
}

static uint8_t gdblood_is_editor(void) {
    uint64_t engine = gdblood_sys_get_singleton((const uint8_t *)"Engine", 6);
    void *is_editor_hint = gdblood_sys_get_method_bind(
        (const uint8_t *)"Engine", 6, (const uint8_t *)"is_editor_hint", 14, GDBLOOD_HASH_ENGINE_IS_EDITOR_HINT);
    if (!engine || !is_editor_hint) {
        return 0;
    }
    gdblood_sys_ptrcall_begin(is_editor_hint, engine);
    return gdblood_sys_ptrcall_commit_bool();
}

static void gdblood_keep_saved(int64_t id, const gdblood_variant_t *entry) {
    if (!g_has_saved) {
        gdblood_sys_value_push_dictionary(0);
        g_saved = gdblood_value_pop();
        g_has_saved = 1;
    }
    gdblood_variant_t key;
    gdblood_sys_variant_from_i64(&key, id);
    GDExtensionBool valid = 0;
    g_rt.variant_set(&g_saved, &key, entry, &valid);
    gdblood_destroy_variant_safe(&key);
}

// Adds an object of this class to what the next build gets. Takes the saved fields, and as many
// resources as `resource_count`, from the value stack.
static void gdblood_save_entry(
    uint64_t object_id, const gdblood_class_t *cls, int64_t resource_count, const gdblood_steps_t *steps) {
    gdblood_sys_value_push_array(resource_count);
    gdblood_sys_value_push_text(GDEXTENSION_VARIANT_TYPE_STRING, (const uint8_t *)cls->parent, cls->parent_len);
    gdblood_push_steps(steps);
    gdblood_sys_value_push_array(5);
    gdblood_variant_t entry = gdblood_value_pop();
    gdblood_keep_saved((int64_t)object_id, &entry);
    gdblood_destroy_variant_safe(&entry);
}

static gdblood_variant_t *gdblood_ask_class_db(const char *method, const gdblood_class_t *cls, const gdblood_variant_t *second) {
    gdblood_variant_t class_db;
    gdblood_variant_from_object(&class_db, gdblood_find_singleton((const uint8_t *)"ClassDB", 7));
    gdblood_variant_t args[2];
    gdblood_sys_variant_from_string_name_utf8(&args[0], (const uint8_t *)cls->name, cls->name_len);
    g_rt.variant_new_copy(&args[1], second);
    gdblood_variant_t *answer = gdblood_call_with(&class_db, method, args, 2);
    gdblood_destroy_variant_safe(&args[1]);
    gdblood_destroy_variant_safe(&args[0]);
    gdblood_destroy_variant_safe(&class_db);
    return answer;
}

// Pushes the properties of the class that a scene saves, each with its default value.
static void gdblood_push_properties(const gdblood_class_t *cls) {
    gdblood_variant_t only_own;
    gdblood_sys_variant_from_bool(&only_own, 1);
    gdblood_variant_t *properties = gdblood_ask_class_db("class_get_property_list", cls, &only_own);
    gdblood_destroy_variant_safe(&only_own);
    const int64_t count = gdblood_size_of(properties);
    int64_t kept = 0;
    for (int64_t i = 0; i < count; ++i) {
        gdblood_variant_t *property = (gdblood_variant_t *)gdblood_sys_variant_index_box(properties, i);
        // The rest are headings of the inspector.
        if (gdblood_number_of(property, "usage") & GDBLOOD_PROPERTY_USAGE_STORAGE) {
            gdblood_variant_t *name = gdblood_field_of(property, "name");
            gdblood_variant_t *value = gdblood_ask_class_db("class_get_property_default_value", cls, name);
            gdblood_variant_t key;
            gdblood_sys_string_set_variant(&key, (const uint8_t *)"default", 7);
            GDExtensionBool valid = 0;
            g_rt.variant_set(property, &key, value, &valid);
            gdblood_destroy_variant_safe(&key);
            gdblood_sys_variant_box_free(value);
            gdblood_sys_variant_box_free(name);
            g_rt.variant_new_copy(gdblood_value_slot(), property);
            kept++;
        }
        gdblood_sys_variant_box_free(property);
    }
    gdblood_sys_variant_box_free(properties);
    gdblood_sys_value_push_array(kept);
}

// Leaves with the next build what it needs to stand in for each class that it lacks.
static void gdblood_save_classes(void) {
    gdblood_variant_t engine;
    gdblood_variant_from_object(&engine, gdblood_find_singleton((const uint8_t *)"Engine", 6));
    void *main_loop = gdblood_sys_variant_call_box(&engine, (const uint8_t *)"get_main_loop", 13);
    // When the editor closes, its main loop goes before its extensions do.
    const uint8_t is_running = gdblood_sys_variant_to_object(main_loop) != 0;
    gdblood_sys_variant_box_free(main_loop);
    gdblood_destroy_variant_safe(&engine);
    if (!is_running) {
        return;
    }
    int64_t count = 0;
    for (int i = 1; i < GDBLOOD_MAX_CLASSES && g_classes[i].name; ++i) {
        const gdblood_class_t *cls = &g_classes[i];
        if (!cls->registered || cls->is_script) {
            continue;
        }
        gdblood_sys_value_push_text(GDEXTENSION_VARIANT_TYPE_STRING, (const uint8_t *)cls->name, cls->name_len);
        gdblood_push_properties(cls);
        gdblood_variant_t only_own;
        gdblood_sys_variant_from_bool(&only_own, 1);
        gdblood_variant_t *signals = gdblood_ask_class_db("class_get_signal_list", cls, &only_own);
        gdblood_destroy_variant_safe(&only_own);
        g_rt.variant_new_copy(gdblood_value_slot(), signals);
        gdblood_sys_variant_box_free(signals);
        gdblood_sys_value_push_text(GDEXTENSION_VARIANT_TYPE_STRING, (const uint8_t *)cls->parent, cls->parent_len);
        gdblood_sys_value_push_i64((cls->is_dormant ? 0 : GDBLOOD_SAVED_IS_TOOL) |
            (cls->hook_members[GDBLOOD_HOOK_PROPERTY_LIST] ? GDBLOOD_SAVED_LISTS_PROPERTIES : 0));
        gdblood_sys_value_push_array(GDBLOOD_SAVED_CLASS_SIZE);
        count++;
    }
    for (gdblood_stand_in_t *cls = g_stand_ins; cls; cls = cls->next) {
        gdblood_variant_t place;
        gdblood_variant_t flags;
        gdblood_sys_variant_from_i64(&place, GDBLOOD_SAVED_FLAGS);
        gdblood_sys_variant_from_i64(&flags, gdblood_number_at(&cls->saved, GDBLOOD_SAVED_FLAGS) | GDBLOOD_SAVED_IS_GONE);
        GDExtensionBool valid = 0;
        g_rt.variant_set(&cls->saved, &place, &flags, &valid);
        gdblood_destroy_variant_safe(&flags);
        gdblood_destroy_variant_safe(&place);
        g_rt.variant_new_copy(gdblood_value_slot(), &cls->saved);
        count++;
    }
    gdblood_sys_value_push_array(count);
    gdblood_variant_t classes = gdblood_value_pop();
    gdblood_keep_saved(GDBLOOD_SAVED_CLASSES, &classes);
    gdblood_destroy_variant_safe(&classes);
}

void gdblood_sys_state_save(const uint8_t *too_deep, size_t len) {
    const gdblood_instance_t *instance = g_frame->instance;
    const gdblood_class_t *cls = &g_classes[instance->class_id];
    // A field may hold an object that was freed; it is null in the saved value.
    if (gdblood_take_bad_value() == GDBLOOD_DEEP_VALUE) {
        char message[1024];
        snprintf(message, sizeof(message), "`%.*s.%.*s` is nested over 100 deep, and a reload loses what is deeper",
            (int)cls->name_len, cls->name, (int)len, (const char *)too_deep);
        gdblood_report_in_caller(message);
    }
    gdblood_variant_t fields = gdblood_value_pop();
#ifndef __OPTIMIZE__
    if (g_inspected == instance) {
        *(gdblood_variant_t *)g_frame->ret = fields;
        return;
    }
#endif
    gdblood_sys_value_push_text(GDEXTENSION_VARIANT_TYPE_STRING, (const uint8_t *)cls->name, cls->name_len);
    *gdblood_value_slot() = fields;
    // The saved fields hold ids. These references keep the resources among them alive.
    const size_t count = instance->kept.count;
    for (size_t i = 0; i < count; ++i) {
        g_rt.variant_new_copy(gdblood_value_slot(), &instance->kept.items[i].holder);
    }
    gdblood_save_entry(instance->object_id, cls, (int64_t)count, instance->steps);
}

void *gdblood_sys_state_saved_box(void) {
    gdblood_variant_t *fields = NULL;
    const int64_t id = g_frame && g_frame->instance ? (int64_t)g_frame->instance->object_id : g_tried_id;
    if (g_has_saved && id != 0) {
        gdblood_variant_t key;
        gdblood_sys_variant_from_i64(&key, id);
        gdblood_variant_t *entry = (gdblood_variant_t *)gdblood_sys_variant_key_box(&g_saved, &key);
        if (gdblood_sys_variant_get_type(entry) == GDEXTENSION_VARIANT_TYPE_ARRAY) {
            fields = (gdblood_variant_t *)gdblood_sys_variant_index_box(entry, 1);
        }
        gdblood_sys_variant_box_free(entry);
        gdblood_destroy_variant_safe(&key);
    }
    return fields ? fields : gdblood_box_new_nil();
}

static void gdblood_start_waiting(gdblood_instance_t *instance) {
    atomic_store(&instance->waiting, 1);
    instance->previous = g_last_waiting;
    instance->next = NULL;
    *(g_last_waiting ? &g_last_waiting->next : &g_waiting) = instance;
    g_last_waiting = instance;
}

static void gdblood_leave_waiting_list(gdblood_instance_t *instance) {
    if (instance != g_waiting && !instance->previous) {
        return;  // Its struct is being filled right now.
    }
    *(instance->previous ? &instance->previous->next : &g_waiting) = instance->next;
    *(instance->next ? &instance->next->previous : &g_last_waiting) = instance->previous;
    instance->previous = instance->next = NULL;
}

// Fills the new structs. It waits until every object has one, since they may refer to each other,
// and runs before the first call that could look at one.
static void gdblood_restore_waiting(void) {
    if (g_restoring) {
        return;
    }
    g_restoring = 1;
    const int64_t before = g_moved_count;
    while (g_waiting) {
        gdblood_instance_t *instance = g_waiting;
        gdblood_leave_waiting_list(instance);
        if (g_has_saved) {
            gdblood_restore_steps(instance);
        }
        gdblood_frame_t frame = {0};
        frame.instance = instance;
        gdblood_run_frame(&frame, GDBLOOD_EVENT_RESTORE, instance->class_id, 0);
        if (frame.instance) {
            atomic_store(&instance->waiting, 0);
        }
        g_moved_count++;
    }
    gdblood_forget_saved();
    atomic_store(&g_build_phase, GDBLOOD_BUILD_RUNS);
    g_restoring = 0;
    if (g_moved_count != before) {
        char text[96];
        snprintf(text, sizeof(text), "Reload: %lld open object(s) keep their state.",
            (long long)(g_moved_count - before));
        gdblood_sys_print((const uint8_t *)text, strlen(text));
    }
    gdblood_print_notes(0);
}

GDBLOOD_COLD uint8_t gdblood_can_serve_slow(const gdblood_instance_t *instance) {
    if (g_is_main_thread) {
        if (atomic_load(&g_build_phase) == GDBLOOD_BUILD_WAITS) {
            gdblood_restore_waiting();
        }
        return 1;
    }
    return atomic_load(&g_build_phase) != GDBLOOD_BUILD_LEAVES && !atomic_load(&instance->waiting);
}

// Whether a call for this object can run. False for a short time on other threads while the main
// thread reloads the extension; the caller then gets the error Godot has for a missing instance.
GDBLOOD_HOT uint8_t gdblood_can_serve(const gdblood_instance_t *instance) {
    return instance && !atomic_load_explicit(&instance->gone, memory_order_relaxed) && instance->class_id != 0 && (atomic_load_explicit(&g_build_phase, memory_order_acquire) == GDBLOOD_BUILD_RUNS ||
        gdblood_can_serve_slow(instance));
}

// ---------------------------------------------------------------------------
// Showing what changed
//
// A class may have a `changed`, which shows its state. A change only puts the object on a list. The list is gone through
// from Godot's queue of deferred calls, which is where Godot redraws and sorts its own controls. So `changed` never runs
// at a moment that only Godot knows, such as while a node enters the tree, and several changes before that are shown
// once. An object that does not change is never looked at.
//
// The call goes to the end of the queue once more when its turn comes, because Godot's controls tell from there too what the
// player did: a `LineEdit` its text.
//
// Godot empties the queue several times a frame, the last time just before it draws. So the first change after each
// of these asks for another go. What `changed` changes is shown in the same go, new objects included, but an
// object only GDBLOOD_MOST_ROUNDS times. The rest waits for the next frame, or Godot would never get to draw.
// ---------------------------------------------------------------------------

typedef struct {
    uint64_t object_id;
    uint8_t is_script;
} gdblood_change_ref_t;

typedef struct {
    gdblood_change_ref_t *items;
    size_t count;
    size_t capacity;
} gdblood_changes_t;

// A slider that `changed` sets makes Godot call the object, which may change it again. Two rounds are normal.
#define GDBLOOD_MOST_ROUNDS 8
// With a deferred call `changed` can bring about another go before the frame is drawn, and so on.
#define GDBLOOD_MOST_IN_A_FRAME 100
// A chain in which each object changes the next gets further in every frame, and a circle never does. So the same object
// at a limit in this many frames running is an error, and before that the rest only waits for the next frame.
#define GDBLOOD_ENDLESS_FRAMES 3

// These are only for the main thread. The objects to show, those that were shown already in this round, and those that
// wait for the next frame.
static gdblood_changes_t g_changes;
static gdblood_changes_t g_changes_again;
static gdblood_changes_t g_changes_later;
// What other threads change. It is asked for once a frame, or a busy one would never let the queue get empty.
static gdblood_changes_t g_changes_elsewhere;
static atomic_flag g_changes_lock = ATOMIC_FLAG_INIT;
static _Atomic uint8_t g_has_changes_elsewhere;
static uint8_t g_is_showing;
static uint64_t g_show_number;  // Another one for each run of a `changed`.
static uint64_t g_round = 1;
static uint64_t g_frame_number = 2;

static void gdblood_changes_add(gdblood_changes_t *list, gdblood_change_ref_t ref) {
    if (list->count == list->capacity) {
        size_t capacity = list->capacity ? list->capacity * 2 : 64;
        gdblood_change_ref_t *grown = (gdblood_change_ref_t *)realloc(list->items, capacity * sizeof(*grown));
        if (!grown) {
            abort();
        }
        list->items = grown;
        list->capacity = capacity;
    }
    list->items[list->count++] = ref;
}

static atomic_flag g_wake_lock = ATOMIC_FLAG_INIT;
// Whether a call is in Godot's queue: 0 for one of another thread, 1 for one of the main thread.
static _Atomic uint8_t g_is_woken[2];
static uint8_t gdblood_class_exists(const uint8_t *class_name, size_t class_len);

#ifdef GDBLOOD_MOCK_TEST
static void gdblood_add_waker(void) {}
static void gdblood_remove_waker(void) {}
static void gdblood_ask_to_wake(int argument) { (void)argument; }
#else
// An object of gdblood's own that hears a notification. Godot finds it by its id, so a call that is still in the queue when
// the library closes does nothing. A callable of the library would not outlive that.
#define GDBLOOD_WAKE 0x676462
#define GDBLOOD_SHOW 0x676463
static char g_waker_class[GDBLOOD_MAX_NAME_BYTES];
static void *g_waker;
static gdblood_variant_t g_wake_arguments[3];
static gdblood_string_name_t g_call_deferred;
static void gdblood_on_wake(void);
static void gdblood_ask_to_wake(int argument);

static void gdblood_waker_hears(GDExtensionClassInstancePtr instance, int32_t what, GDExtensionBool reversed) {
    (void)instance, (void)reversed;
    // A thread that Godot gave a queue of its own may get here. Then gdblood_begin_frame asks again.
    if (!g_is_main_thread) {
        return;
    }
    // A `LineEdit` tells what was typed from this queue too. `changed` goes behind what is in there now, or it would show a
    // state without the last letter, and so take it away.
    if (what == GDBLOOD_WAKE) {
        gdblood_lock(&g_wake_lock);
        gdblood_ask_to_wake(2);
        gdblood_unlock(&g_wake_lock);
    } else if (what == GDBLOOD_SHOW) {
        gdblood_on_wake();
    }
}

static void gdblood_free_waker(void *class_userdata, GDExtensionClassInstancePtr instance) {
    (void)class_userdata, (void)instance;
}

static void gdblood_add_waker(void) {
    // Another game's extension in the same project may have one.
    int number = 0;
    do {
        snprintf(g_waker_class, sizeof(g_waker_class), "GdbloodChanges%d", ++number);
    } while (gdblood_class_exists((const uint8_t *)g_waker_class, strlen(g_waker_class)));
    gdblood_string_name_t name = {{0}};
    gdblood_string_name_t parent = {{0}};
    g_rt.string_name_new_utf8(&name, g_waker_class, (GDExtensionInt)strlen(g_waker_class));
    g_rt.string_name_new_utf8(&parent, "Object", 6);
    GDExtensionClassCreationInfo6 info;
    memset(&info, 0, sizeof(info));
    info.notification_func = gdblood_waker_hears;
    info.free_instance_func = gdblood_free_waker;
    g_rt.classdb_register_class6(g_rt.library, &name, &parent, &info);
    void *waker = gdblood_construct_object((const uint8_t *)"Object", 6);
    if (waker) {
        gdblood_sys_object_set_instance(waker, (const uint8_t *)g_waker_class, strlen(g_waker_class), &g_waker);
        gdblood_sys_string_set_variant(&g_wake_arguments[0], (const uint8_t *)"notification", 12);
        gdblood_sys_variant_from_i64(&g_wake_arguments[1], GDBLOOD_WAKE);
        gdblood_sys_variant_from_i64(&g_wake_arguments[2], GDBLOOD_SHOW);
        g_rt.string_name_new_utf8(&g_call_deferred, "call_deferred", 13);
    }
    gdblood_destroy_string_name_safe(&parent);
    gdblood_destroy_string_name_safe(&name);
    gdblood_lock(&g_wake_lock);
    g_waker = waker;
    gdblood_unlock(&g_wake_lock);
}

static void gdblood_remove_waker(void) {
    gdblood_lock(&g_wake_lock);
    void *waker = g_waker;
    g_waker = NULL;
    gdblood_unlock(&g_wake_lock);
    if (waker) {
        g_rt.object_destroy(waker);
        gdblood_destroy_string_name_safe(&g_call_deferred);
        gdblood_destroy_variant_safe(&g_wake_arguments[2]);
        gdblood_destroy_variant_safe(&g_wake_arguments[1]);
        gdblood_destroy_variant_safe(&g_wake_arguments[0]);
        gdblood_sys_unregister_class((const uint8_t *)g_waker_class, strlen(g_waker_class));
    }
}

// With the lock held. `argument` is the place of what the waker hears.
static void gdblood_ask_to_wake(int argument) {
    if (!g_waker) {
        return;
    }
    gdblood_variant_t self;
    gdblood_variant_t ignored = {{0}};
    gdblood_variant_from_object(&self, g_waker);
    const void *arguments[2] = {&g_wake_arguments[0], &g_wake_arguments[argument]};
    GDExtensionCallError error;
    memset(&error, 0, sizeof(error));
    g_rt.variant_call(&self, &g_call_deferred, arguments, 2, &ignored, &error);
    gdblood_destroy_variant_safe(&ignored);
    gdblood_destroy_variant_safe(&self);
}
#endif

// Has the list gone through before the next frame is drawn.
static void gdblood_wake(void) {
    if (!atomic_exchange(&g_is_woken[g_is_main_thread], 1)) {
        gdblood_lock(&g_wake_lock);
        gdblood_ask_to_wake(1);
        gdblood_unlock(&g_wake_lock);
    }
}

static void gdblood_list_change(gdblood_instance_t *instance) {
    const gdblood_change_ref_t ref = {instance->object_id, g_classes[instance->class_id].is_script};
    if (!g_is_main_thread) {
        if (!atomic_exchange(&instance->is_listed_elsewhere, 1)) {
            gdblood_lock(&g_changes_lock);
            gdblood_changes_add(&g_changes_elsewhere, ref);
            atomic_store(&g_has_changes_elsewhere, 1);
            gdblood_unlock(&g_changes_lock);
            gdblood_wake();
        }
        return;
    }
    if (atomic_exchange(&instance->is_listed, 1)) {
        return;
    }
    const gdblood_frame_t *call = g_frame && g_frame->event == GDBLOOD_EVENT_CALL ? g_frame : NULL;
    instance->changer_object = call ? call->object_id : 0;
    instance->changer_class = call ? call->class_id : 0;
    instance->changer_member = call ? call->member : 0;
    gdblood_changes_add(&g_changes, ref);
    if (!g_is_showing) {
        gdblood_wake();
    }
}

// Nothing here can trap, so the box may be open.
void gdblood_sys_state_changed(uint64_t cell) {
    gdblood_instance_t *instance = gdblood_record_in(cell);
    if (!instance) {
        return;
    }
    const gdblood_class_t *cls = &g_classes[instance->class_id];
    if (cls->changed_member == 0 || cls->is_dormant) {
        return;
    }
    atomic_fetch_add(&instance->changes, 1);
    gdblood_list_change(instance);
}

// A new object has its first values to show. So has one that got a new struct in a reload.
static void gdblood_begin_showing(gdblood_instance_t *instance) {
    const gdblood_class_t *cls = &g_classes[instance->class_id];
    instance->shows = GDBLOOD_SHOWS_NOTHING;
    if (cls->changed_member == 0 || cls->is_dormant) {
        return;
    }
    instance->shows = cls->is_node ? GDBLOOD_SHOWS_WHEN_READY : GDBLOOD_SHOWS_STATE;
    instance->shown = 0;
    instance->shown_round = 0;
    instance->shown_frame = 0;
    instance->frame_shows = 0;
    instance->limit_frame = 0;
    instance->limits_running = 0;
    instance->is_reported = 0;
    atomic_store(&instance->changes, 1);
    atomic_store(&instance->is_listed, 0);
    atomic_store(&instance->is_listed_elsewhere, 0);
    gdblood_list_change(instance);
}

static uint8_t gdblood_is_ready(gdblood_instance_t *instance) {
    if (instance->shows == GDBLOOD_SHOWS_WHEN_READY) {
        void *is_ready = gdblood_sys_get_method_bind(
            (const uint8_t *)"Node", 4, (const uint8_t *)"is_node_ready", 13, GDBLOOD_HASH_NODE_IS_NODE_READY);
        GDExtensionBool ready = 0;
        if (is_ready) {
            g_rt.object_ptrcall(is_ready, atomic_load(&instance->object), NULL, &ready);
        }
        if (ready) {
            instance->shows = GDBLOOD_SHOWS_STATE;
        }
    }
    return instance->shows == GDBLOOD_SHOWS_STATE;
}

// Only `gdblood.show_changes` can come in the middle of an `edit`.
static uint8_t gdblood_is_held(const gdblood_instance_t *instance) {
    for (size_t i = 0; i < g_held_count; ++i) {
        if (g_held[i].object_id == instance->object_id) {
            return 1;
        }
    }
    return 0;
}

// Its `changed` ran as often as it may in a frame. If that goes on, says so once, with the call that changed it last.
static void gdblood_reach_limit(gdblood_instance_t *instance) {
    if (instance->limit_frame != g_frame_number) {
        instance->limits_running = instance->limit_frame + 1 == g_frame_number ? instance->limits_running + 1 : 1;
        instance->limit_frame = g_frame_number;
    }
    if (instance->is_reported || instance->limits_running < GDBLOOD_ENDLESS_FRAMES) {
        return;
    }
    instance->is_reported = 1;
    const char *class_name = g_classes[instance->class_id].name;
    const int64_t changer = instance->changer_class;
    char text[3 * GDBLOOD_MAX_NAME_BYTES + 1400];
    int used = snprintf(text, sizeof(text),
        "`changed` ran %u times in a frame, and each time the object changed again. gdblood goes on in the next frame. ",
        (unsigned)instance->frame_shows);
    char *rest = text + used;
    const size_t left = sizeof(text) - (size_t)used;
    if (changer > 0 && instance->changer_member == g_classes[changer].changed_member) {
        if (instance->changer_object == instance->object_id) {
            snprintf(rest, left, "It changes the object itself, which is for a rule to do.");
        } else {
            snprintf(rest, left, "`%s.changed` changes this `%s`, whose own `changed` leads back to the other. Let only one of them "
                "change the other.", g_classes[changer].name, class_name);
        }
    } else if (changer > 0) {
        char *member = gdblood_member_text(changer, instance->changer_member);
        char name[2 * GDBLOOD_MAX_NAME_BYTES];
        snprintf(name, sizeof(name), "%s.%s", g_classes[changer].name, member ? member : "?");
        free(member);
        char place[1024] = "";
        gdblood_author_line_t line;
        if (gdblood_author_declaration(name, &line)) {
            snprintf(place, sizeof(place), " (%s:%d)", line.file, line.line);
        }
        snprintf(rest, left, "Something it does runs `%s`%s, which changes the object. Do that only when it makes a "
            "difference, or set a value without its signal, as `set_value_no_signal` does.", name, place);
    }
    char function[GDBLOOD_MAX_NAME_BYTES + 16];
    snprintf(function, sizeof(function), "%s.changed", class_name);
    if (g_rt.print_error) {
        gdblood_print_with_place(g_rt.print_error, text, function, NULL);
    }
}

static void gdblood_show_in_next_frame(gdblood_instance_t *instance) {
    atomic_store(&instance->is_listed, 1);
    const gdblood_change_ref_t ref = {instance->object_id, g_classes[instance->class_id].is_script};
    gdblood_changes_add(&g_changes_later, ref);
}

// Runs `changed`, if the object is another one than it showed. That counts as shown when it begins, so that a mistake in
// it is reported once and not in every frame.
static void gdblood_show(gdblood_instance_t *instance, uint8_t is_asked) {
    // A node that is not ready is listed again when it is.
    if (atomic_load(&instance->changes) == instance->shown || !gdblood_is_ready(instance)) {
        return;
    }
    if (instance->shown_frame != g_frame_number) {
        if (instance->shown_frame + 1 < g_frame_number) {
            instance->is_reported = 0;
        }
        instance->shown_frame = g_frame_number;
        instance->frame_shows = 0;
    }
    const uint8_t is_endless = !is_asked && instance->frame_shows >= GDBLOOD_MOST_IN_A_FRAME;
    if (is_endless) {
        gdblood_reach_limit(instance);
    }
    if (is_endless || gdblood_is_held(instance)) {
        gdblood_show_in_next_frame(instance);
        return;
    }
    ++instance->frame_shows;
    ++g_show_number;
    instance->shown_round = g_round;
    instance->shown = atomic_load(&instance->changes);
    gdblood_frame_t frame = {0};
    frame.instance = instance;
    gdblood_run_frame(&frame, GDBLOOD_EVENT_CALL, instance->class_id, g_classes[instance->class_id].changed_member);
}

static void gdblood_take_changes_elsewhere(void) {
    if (!atomic_load(&g_has_changes_elsewhere)) {
        return;
    }
    gdblood_lock(&g_changes_lock);
    gdblood_changes_t taken = g_changes_elsewhere;
    memset(&g_changes_elsewhere, 0, sizeof(g_changes_elsewhere));
    atomic_store(&g_has_changes_elsewhere, 0);
    gdblood_unlock(&g_changes_lock);
    for (size_t i = 0; i < taken.count; ++i) {
        gdblood_instance_t *instance = gdblood_instance_of(taken.items[i].object_id, taken.items[i].is_script);
        if (instance) {
            atomic_store(&instance->is_listed_elsewhere, 0);
            if (!atomic_exchange(&instance->is_listed, 1)) {
                instance->changer_class = 0;
                gdblood_changes_add(&g_changes, taken.items[i]);
            }
        }
    }
    free(taken.items);
}

// Which container each `gdblood.show_rows` filled since the list was begun, for the message below.
typedef struct {
    uint64_t container_id;
    uint64_t object_id;
    int64_t class_id;
    uint64_t show_number;
    gdblood_stack_t *stack;  // NULL in a build without lines.
} gdblood_filled_t;

static gdblood_filled_t *g_filled;
static size_t g_filled_count;
static size_t g_filled_capacity;

static void gdblood_forget_filled(void) {
    for (size_t i = 0; i < g_filled_count; ++i) {
        free(g_filled[i].stack);
    }
    free(g_filled);
    g_filled = NULL;
    g_filled_count = g_filled_capacity = 0;
}

void gdblood_sys_rows_filled(uint64_t container_id, uint8_t removed) {
    const gdblood_frame_t *frame = g_frame;
    if (!g_is_main_thread || !g_is_showing || !frame || frame->event != GDBLOOD_EVENT_CALL ||
        frame->member != g_classes[frame->class_id].changed_member) {
        return;
    }
    size_t at = 0;
    while (at < g_filled_count && g_filled[at].container_id != container_id) {
        ++at;
    }
    if (at == g_filled_count) {
        if (at == g_filled_capacity) {
            const size_t capacity = at ? at * 2 : 16;
            gdblood_filled_t *grown = (gdblood_filled_t *)realloc(g_filled, capacity * sizeof(*grown));
            if (!grown) {
                return;
            }
            g_filled = grown;
            g_filled_capacity = capacity;
        }
        memset(&g_filled[g_filled_count++], 0, sizeof(*g_filled));
        g_filled[at].container_id = container_id;
    } else if (removed && (g_filled[at].show_number == g_show_number || g_filled[at].object_id != frame->object_id)) {
        char place[1024 + 16] = "";
        gdblood_author_line_t line;
        if (g_filled[at].stack && gdblood_author_lines(g_filled[at].stack, &line, 1) > 0) {
            snprintf(place, sizeof(place), " at %.1000s:%d", line.file, line.line);
        }
        char text[GDBLOOD_MAX_NAME_BYTES + 1400];
        snprintf(text, sizeof(text),
            "this `show_rows` took away the rows that another one%s, in `%s.changed`, had just put into the same container. "
            "Give each list a container of its own.", place, g_classes[g_filled[at].class_id].name);
        gdblood_report_in_caller(text);
    }
    gdblood_filled_t *filled = &g_filled[at];
    filled->object_id = frame->object_id;
    filled->class_id = frame->class_id;
    filled->show_number = g_show_number;
    if (gdblood_has_author_lines()) {
        if (!filled->stack) {
            filled->stack = (gdblood_stack_t *)malloc(sizeof(*filled->stack));
        }
        if (filled->stack) {
            gdblood_stack_take(filled->stack);
        }
    }
}

// Goes through the list on the main thread. `is_asked` is for `gdblood.show_changes`.
static void gdblood_show_changes(uint8_t is_asked) {
    // While objects wait for their state in a reload, the list waits too.
    if (g_is_showing || atomic_load(&g_build_phase) != GDBLOOD_BUILD_RUNS) {
        return;
    }
    gdblood_take_changes_elsewhere();
    g_is_showing = 1;
    // The last in the list is next, and at first that is what changed first.
    for (size_t i = 0, last = g_changes.count; i + 1 < last; ++i) {
        const gdblood_change_ref_t moved = g_changes.items[i];
        g_changes.items[i] = g_changes.items[--last];
        g_changes.items[last] = moved;
    }
    // An object that was shown in this round waits until all others have been. So a total that every object of a long chain
    // changes is shown twice, and only what goes in a circle gets to the last round.
    //
    // What `changed` changes comes next, before what was in the list already. So a chain that changed in several places
    // is gone through from each of them, up to where another one went on, and only about half of these places are left for
    // the next round. With the list from front to back they would all be left, and a long chain would take many frames.
    for (int round = 0; round < GDBLOOD_MOST_ROUNDS && g_changes.count > 0; ++round) {
        ++g_round;
        while (g_changes.count > 0) {
            const gdblood_change_ref_t ref = g_changes.items[--g_changes.count];
            gdblood_instance_t *instance = gdblood_instance_of(ref.object_id, ref.is_script);
            if (!instance || !instance->shows) {
                continue;
            }
            if (instance->shown_round == g_round) {
                gdblood_changes_add(&g_changes_again, ref);
                continue;
            }
            atomic_store(&instance->is_listed, 0);
            gdblood_show(instance, is_asked);
        }
        const gdblood_changes_t empty = g_changes;
        g_changes = g_changes_again;
        g_changes_again = empty;
    }
    for (size_t i = 0; i < g_changes.count; ++i) {
        gdblood_instance_t *instance = gdblood_instance_of(g_changes.items[i].object_id, g_changes.items[i].is_script);
        if (instance) {
            if (instance->frame_shows >= GDBLOOD_MOST_ROUNDS) {
                gdblood_reach_limit(instance);
            }
            gdblood_show_in_next_frame(instance);
        }
    }
    g_changes.count = 0;
    gdblood_forget_filled();
    g_is_showing = 0;
}

uint8_t gdblood_sys_show_changes(void) {
    if (!g_is_main_thread || g_is_showing) {
        return 0;
    }
    gdblood_show_changes(1);
    return 1;
}

// Called by Godot from its queue, after gdblood_wake.
static void gdblood_on_wake(void) {
    atomic_store(&g_is_woken[1], 0);
    // A modal dialog runs frames inside a callback, whose object `changed` could free. gdblood_begin_frame asks again.
    if (!g_frame) {
        gdblood_show_changes(0);
    }
}

#ifdef GDBLOOD_MOCK_TEST
// Does what Godot does with the deferred call. Returns whether there was one.
uint8_t gdblood_test_wake(void) {
    const uint8_t is_woken = atomic_load(&g_is_woken[0]) || atomic_load(&g_is_woken[1]);
    if (is_woken) {
        gdblood_on_wake();
    }
    return is_woken;
}
#endif

// Godot has drawn a frame. Asks for the next one if something waits for it, or if Godot's queue was emptied when nothing
// could be shown.
static void gdblood_begin_frame(void) {
    ++g_frame_number;
    atomic_store_explicit(&g_is_woken[0], 0, memory_order_relaxed);
    if (g_changes_later.count > 0 && !g_is_showing) {
        for (size_t i = 0; i < g_changes_later.count; ++i) {
            gdblood_changes_add(&g_changes, g_changes_later.items[i]);
        }
        g_changes_later.count = 0;
    }
    if (g_changes.count > 0 || atomic_load_explicit(&g_has_changes_elsewhere, memory_order_relaxed)) {
        gdblood_wake();
    }
}

// This build ends. If the next one cannot start, this one does again, and must not count on a call that went to the old
// waker. Every object then gets a new struct and lists itself.
static void gdblood_forget_changes(void) {
    gdblood_remove_waker();
    g_changes.count = 0;
    g_changes_later.count = 0;
    gdblood_lock(&g_changes_lock);
    g_changes_elsewhere.count = 0;
    atomic_store(&g_has_changes_elsewhere, 0);
    gdblood_unlock(&g_changes_lock);
    atomic_store(&g_is_woken[0], 0);
    atomic_store(&g_is_woken[1], 0);
}

void gdblood_sys_listen_changes(int64_t class_id, int64_t member, uint8_t is_node) {
    if (class_id > 0 && class_id < GDBLOOD_MAX_CLASSES) {
        g_classes[class_id].changed_member = member;
        g_classes[class_id].is_node = is_node;
    }
}

// ---------------------------------------------------------------------------
// Background jobs
//
// A job is a Blood function that runs in the export `gdblood_background`, which has no access to Godot, on a
// thread that Blood starts (background_job.blood). Everything that crosses between it and the object it is for
// goes through here: the input, the progress, the wish to stop and the result. Godot calls in after every frame, and
// only then, on the main thread, are handlers called and jobs taken off the list.
//
// Up to GDBLOOD_JOB_THREADS jobs run at once, and the others wait for their turn, in the order they were started. A
// thread that is done with a job takes the next, and ends when none waits.
// ---------------------------------------------------------------------------

enum {
    GDBLOOD_JOB_WAITS = 0,
    GDBLOOD_JOB_RUNS,       // The fields below the line in gdblood_job_t belong to its thread.
    GDBLOOD_JOB_HAS_ENDED,  // They belong to the main thread, and its handler is next.
};

typedef struct gdblood_job {
    struct gdblood_job *next;
    uint64_t run;  // Its number on the main thread. The job's own thread has a pointer, and never outlives it.
    uint64_t function;
    uint64_t object_id;
    gdblood_variant_t handler;
    char *name;
    uint64_t *lent;  // The boxes of the frozen values that it reads. One can be there twice.
    size_t lent_count;
    uint8_t state;
    uint8_t is_answering;  // The handler runs. It can run frames of its own, in a modal dialog of the editor.
    _Atomic uint64_t total;
    _Atomic uint64_t steps;
    _Atomic uint8_t is_cancelled;
    _Atomic uint8_t is_left;       // Godot goes on without it, or is gone.
    _Atomic uint8_t is_in_godot;   // Its thread calls Godot to make a value.
    uint8_t is_let_go;  // It was in a field of its object and is in none now. It is cancelled too.
    uint8_t is_in_field;
    // ---
    uint8_t has_run;  // Whether `box` is the result, and not the input any more.
    uint64_t box;
    char *problem;    // Why there is no result.
    gdblood_references_t kept;  // The values that it made ready for Godot.
    gdblood_stack_t trap;  // Where that happened, in a debug build.
} gdblood_job_t;

typedef struct gdblood_job_thread {
    struct gdblood_job_thread *next;
    uint64_t handle;  // Blood's, or 0 if there is nothing to join.
    uint8_t has_ended;
} gdblood_job_thread_t;

// More than most computers have cores, because a job may also wait for a file or the network. A thousand threads would
// run slower than these, and a system can refuse them.
#define GDBLOOD_JOB_THREADS 16
// Jobs that never end could hold all of them. So if jobs wait and none could begin for this long, there is one
// thread more each time. A long list of jobs that do end never gets there.
#define GDBLOOD_LONGEST_STANDSTILL_MS 1000
// Nobody needs so many at once. More likely jobs that should have ended go on, or each does a small part of some heavy
// work, so the log names them.
#define GDBLOOD_MANY_JOB_THREADS 64

// How long an extension that is unloaded waits for jobs that do not ask whether to stop, and when it says so.
#define GDBLOOD_LONGEST_WAIT_FOR_JOBS_MS 5000
#define GDBLOOD_SILENT_WAIT_FOR_JOBS_MS 500

// Held to read or change the lists, the states and what is below. Only the main thread takes something off a list.
static atomic_flag g_jobs_lock = ATOMIC_FLAG_INIT;
static gdblood_job_t *g_jobs;  // The oldest first.
static gdblood_job_t *g_last_job;
static gdblood_job_t *g_waiting_job;  // No job before it waits.
static gdblood_job_thread_t *g_job_threads;
static int g_job_thread_count;  // Until they are joined, so that no more than 16 are made in a frame.
static int g_more_job_threads;  // Above GDBLOOD_JOB_THREADS, for the jobs that do not end.
static uint64_t g_jobs_begun;
static uint64_t g_last_run;
static uint8_t g_jobs_open;
// How many are on the two lists, for a look at them without the lock.
static _Atomic uint64_t g_jobs_and_threads;

// The job or thread goes in place of the member, since no object is involved.
static int64_t gdblood_ask_for_jobs(int32_t event, uint64_t subject) {
    gdblood_frame_t frame = {0};
    return gdblood_run_frame(&frame, event, GDBLOOD_JOBS_CLASS_ID, (int64_t)subject);
}

static void gdblood_free_job(gdblood_job_t *job) {
    gdblood_destroy_variant_safe(&job->handler);
    gdblood_references_release(&job->kept);
    for (size_t i = 0; i < job->lent_count; ++i) {
        gdblood_frozen_count(job->lent[i], -1, 1);
    }
    free(job->lent);
    free(job->problem);
    free(job->name);
    free(job);
}

// The first job that waits. A cancelled one never runs. With the lock held.
static gdblood_job_t *gdblood_next_waiting_job(void) {
    while (g_waiting_job && (g_waiting_job->state != GDBLOOD_JOB_WAITS || atomic_load(&g_waiting_job->is_cancelled))) {
        if (g_waiting_job->state == GDBLOOD_JOB_WAITS) {
            g_waiting_job->state = GDBLOOD_JOB_HAS_ENDED;
        }
        g_waiting_job = g_waiting_job->next;
    }
    return g_waiting_job;
}

// Starts one more thread for the jobs that wait, unless there are enough. If the system has none, the threads that are
// there will come to `job`, or the next frame tries again. Only without any thread does it fail.
static void gdblood_start_job_thread(gdblood_job_t *job) {
    gdblood_lock(&g_jobs_lock);
    const uint8_t is_needed = g_job_thread_count < GDBLOOD_JOB_THREADS + g_more_job_threads;
    g_job_thread_count += is_needed;
    gdblood_unlock(&g_jobs_lock);
    if (!is_needed) {
        return;
    }
    gdblood_job_thread_t *thread = (gdblood_job_thread_t *)calloc(1, sizeof(*thread));
    const int64_t handle = thread
        ? gdblood_ask_for_jobs(GDBLOOD_EVENT_START_JOB_THREAD, (uint64_t)(uintptr_t)thread) : 0;
    gdblood_lock(&g_jobs_lock);
    if (handle != 0) {
        thread->handle = handle == GDBLOOD_JOB_THREAD_IS_OVER ? 0 : (uint64_t)handle;
        thread->next = g_job_threads;
        g_job_threads = thread;
        atomic_fetch_add(&g_jobs_and_threads, 1);
    } else {
        free(thread);
        if (--g_job_thread_count == 0 && job->state == GDBLOOD_JOB_WAITS) {
            job->problem = gdblood_dup_cstr((const uint8_t *)"the system has no thread for it", 31);
            job->state = GDBLOOD_JOB_HAS_ENDED;
        }
    }
    gdblood_unlock(&g_jobs_lock);
}

uint64_t gdblood_sys_job_start(
    uint64_t function, uint64_t input, const uint64_t *lent, size_t lent_count, uint64_t object_id, const uint8_t *name, size_t name_len) {
    gdblood_job_t *job = (gdblood_job_t *)calloc(1, sizeof(*job));
    uint64_t *boxes = lent_count ? (uint64_t *)malloc(lent_count * sizeof(*boxes)) : NULL;
    if (!job || (lent_count && !boxes)) {
        abort();
    }
    job->function = function;
    job->object_id = object_id;
    job->handler = gdblood_value_pop();
    job->name = gdblood_dup_cstr(name, name_len);
    job->box = input;
    job->lent = boxes;
    job->lent_count = lent_count;
    for (size_t i = 0; i < lent_count; ++i) {
        boxes[i] = lent[i];
        gdblood_frozen_count(lent[i], 1, 1);
    }
    gdblood_lock(&g_jobs_lock);
    const uint8_t is_open = g_jobs_open;
    uint64_t run = 0;
    if (is_open) {
        run = job->run = ++g_last_run;
        *(g_last_job ? &g_last_job->next : &g_jobs) = job;
        g_last_job = job;
        if (input) {
            g_waiting_job = g_waiting_job ? g_waiting_job : job;
        } else {
            // Its handler hears that it failed, after a frame like any other.
            job->state = GDBLOOD_JOB_HAS_ENDED;
        }
        atomic_fetch_add(&g_jobs_and_threads, 1);
    }
    gdblood_unlock(&g_jobs_lock);
    if (!is_open) {
        g_rt.print_error("a job cannot start while the extension is being unloaded", job->name, "gdblood", 0, 0);
        if (input) {
            gdblood_background(GDBLOOD_JOB_DROP_INPUT, function, 0, input);
        }
        gdblood_free_job(job);
        return 0;
    }
    if (input) {
        gdblood_start_job_thread(job);
    }
    return run;
}

// With the lock held.
static gdblood_job_t *gdblood_find_job(uint64_t run) {
    gdblood_job_t *job = g_jobs;
    while (job && job->run != run) {
        job = job->next;
    }
    return job;
}

uint8_t gdblood_sys_job_is_running(uint64_t run) {
    gdblood_lock(&g_jobs_lock);
    const gdblood_job_t *job = gdblood_find_job(run);
    uint8_t is_running = job && !job->is_answering && !job->is_let_go;
    gdblood_unlock(&g_jobs_lock);
    return is_running;
}

double gdblood_sys_job_progress(uint64_t run) {
    gdblood_lock(&g_jobs_lock);
    gdblood_job_t *job = gdblood_find_job(run);
    double progress = run ? 1.0 : 0.0;
    if (job && job->state != GDBLOOD_JOB_HAS_ENDED && !job->is_let_go) {
        uint64_t total = atomic_load_explicit(&job->total, memory_order_relaxed);
        uint64_t steps = atomic_load_explicit(&job->steps, memory_order_relaxed);
        progress = total == 0 ? 0.0 : steps >= total ? 1.0 : (double)steps / (double)total;
    }
    gdblood_unlock(&g_jobs_lock);
    return progress;
}

void gdblood_sys_job_cancel(uint64_t run) {
    gdblood_lock(&g_jobs_lock);
    gdblood_job_t *job = gdblood_find_job(run);
    if (job) {
        atomic_store(&job->is_cancelled, 1);
    }
    gdblood_unlock(&g_jobs_lock);
}

// Between these two the job's thread may call Godot, whose other half waits for that in `gdblood_stop_jobs`: a thread that is
// left behind must not get there any more. Each side writes its own flag first and then reads the other's.
uint8_t gdblood_sys_job_enter_godot(uint64_t handle) {
    gdblood_job_t *job = (gdblood_job_t *)(uintptr_t)handle;
    atomic_store(&job->is_in_godot, 1);
    if (atomic_load(&job->is_left)) {
        atomic_store(&job->is_in_godot, 0);
        return 0;
    }
    g_makes_job_value = 1;
    return 1;
}

void gdblood_sys_job_leave_godot(uint64_t handle) {
    g_makes_job_value = 0;
    atomic_store(&((gdblood_job_t *)(uintptr_t)handle)->is_in_godot, 0);
}

void gdblood_sys_job_fields(uint64_t object_id, const uint64_t *runs, size_t count) {
    if (atomic_load_explicit(&g_jobs_and_threads, memory_order_relaxed) == 0) {
        return;
    }
    gdblood_lock(&g_jobs_lock);
    for (gdblood_job_t *job = g_jobs; job; job = job->next) {
        if (job->object_id != object_id) {
            continue;
        }
        uint8_t is_in_field = 0;
        for (size_t i = 0; i < count; ++i) {
            is_in_field |= runs[i] == job->run;
        }
        if (job->is_in_field && !is_in_field) {
            job->is_let_go = 1;
            atomic_store(&job->is_cancelled, 1);
        }
        job->is_in_field = is_in_field;
    }
    gdblood_unlock(&g_jobs_lock);
}

static void gdblood_run_job(gdblood_job_t *job) {
    gdblood_stack_forget_trap();
    if (!g_stack_floor) {
        g_stack_floor = gdblood_find_stack_floor();
        gdblood_crash_log_add_thread(&g_frame);
    }
    const uint64_t traps_before = gdblood_trap_count();
    uint64_t result = gdblood_background(GDBLOOD_JOB_RUN, job->function, (uint64_t)(uintptr_t)job, job->box);
    if (blood_cdylib_last_trap && blood_last_trap_msg && blood_cdylib_last_trap()) {
        gdblood_frame_t frame = {0};
        frame.class_id = GDBLOOD_JOBS_CLASS_ID;
        frame.traps_before = traps_before;
        gdblood_stack_take_trap(&job->trap, &frame);
        free(job->problem);
        job->problem = gdblood_trap_message(&frame, &job->trap);
        // The error may have come from in there.
        gdblood_sys_job_leave_godot((uint64_t)(uintptr_t)job);
        if (gdblood_sys_job_enter_godot((uint64_t)(uintptr_t)job)) {
            gdblood_clear_value_stack();
            gdblood_sys_job_leave_godot((uint64_t)(uintptr_t)job);
        }
        g_bad_value = NULL;
        atomic_fetch_add(&g_errors, 1);
        result = 0;
    }
    job->has_run = 1;
    job->box = result;
}

// All that a thread does. The three functions below run on it too, inside a job.
void gdblood_sys_job_work(uint64_t handle) {
    gdblood_job_thread_t *thread = (gdblood_job_thread_t *)(uintptr_t)handle;
    for (gdblood_job_t *job = NULL;;) {
        gdblood_lock(&g_jobs_lock);
        if (job) {
            job->state = GDBLOOD_JOB_HAS_ENDED;
        }
        job = gdblood_next_waiting_job();
        if (job) {
            job->state = GDBLOOD_JOB_RUNS;
            ++g_jobs_begun;
        } else {
            // The main thread starts another if a job comes after this.
            thread->has_ended = 1;
        }
        gdblood_unlock(&g_jobs_lock);
        if (!job) {
            return;
        }
        gdblood_run_job(job);
    }
}

void gdblood_sys_job_total(uint64_t handle, uint64_t steps) {
    atomic_store_explicit(&((gdblood_job_t *)(uintptr_t)handle)->total, steps, memory_order_relaxed);
}

uint8_t gdblood_sys_job_is_cancelled(uint64_t handle) {
    return atomic_load_explicit(&((gdblood_job_t *)(uintptr_t)handle)->is_cancelled, memory_order_relaxed);
}

uint8_t gdblood_sys_job_step(uint64_t handle) {
    atomic_fetch_add_explicit(&((gdblood_job_t *)(uintptr_t)handle)->steps, 1, memory_order_relaxed);
    return !gdblood_sys_job_is_cancelled(handle);
}

// The job's object hears of the end, if it is still there and has not let go of the job. The job stays on the list meanwhile, for its progress.
static void gdblood_answer_job(gdblood_job_t *job) {
    if (job->problem) {
        gdblood_print_with_place(g_rt.print_error, job->problem, job->name, &job->trap);
    }
    // Only now: a `Logger` of the game may have let go of it just then.
    gdblood_lock(&g_jobs_lock);
    const uint8_t is_let_go = job->is_let_go;
    gdblood_unlock(&g_jobs_lock);
    const uint8_t is_cancelled = atomic_load(&job->is_cancelled);
    if (!is_let_go && gdblood_find_object(job->object_id)) {
        gdblood_variant_t answer = {{0}};
        gdblood_variant_t ignored = {{0}};
        // 0 and 1 are `RESULT_FAILED` and `RESULT_CANCELLED` in background_job.blood.
        gdblood_sys_variant_from_i64(&answer, is_cancelled ? 1 : job->has_run ? (int64_t)job->box : 0);
        gdblood_variant_call(&job->handler, "call", &answer, &ignored);
        gdblood_destroy_variant_safe(&ignored);
        gdblood_destroy_variant_safe(&answer);
    }
    // Unless the handler took it.
    if (job->box) {
        gdblood_background(job->has_run ? GDBLOOD_JOB_DROP_RESULT : GDBLOOD_JOB_DROP_INPUT, job->function, 0, job->box);
    }
}

static void gdblood_take_job_off_list(gdblood_job_t *job) {
    gdblood_lock(&g_jobs_lock);
    gdblood_job_t *before = NULL;
    for (gdblood_job_t *other = g_jobs; other != job; other = other->next) {
        before = other;
    }
    *(before ? &before->next : &g_jobs) = job->next;
    if (g_last_job == job) {
        g_last_job = before;
    }
    if (g_waiting_job == job) {
        g_waiting_job = job->next;
    }
    atomic_fetch_sub(&g_jobs_and_threads, 1);
    gdblood_unlock(&g_jobs_lock);
}

// These have nothing left to do but to end.
static void gdblood_join_job_threads(void) {
    gdblood_job_thread_t *ended = NULL;
    gdblood_lock(&g_jobs_lock);
    for (gdblood_job_thread_t **link = &g_job_threads; *link;) {
        gdblood_job_thread_t *thread = *link;
        if (!thread->has_ended) {
            link = &thread->next;
            continue;
        }
        *link = thread->next;
        thread->next = ended;
        ended = thread;
        --g_job_thread_count;
        atomic_fetch_sub(&g_jobs_and_threads, 1);
    }
    gdblood_unlock(&g_jobs_lock);
    while (ended) {
        gdblood_job_thread_t *thread = ended;
        ended = thread->next;
        if (thread->handle) {
            gdblood_ask_for_jobs(GDBLOOD_EVENT_JOIN_JOB_THREAD, thread->handle);
        }
        free(thread);
    }
}

// For the jobs that came when all threads were there but had just ended.
static void gdblood_start_waiting_jobs(void) {
    gdblood_job_t *waiting[GDBLOOD_JOB_THREADS];
    int count = 0;
    gdblood_lock(&g_jobs_lock);
    for (gdblood_job_t *job = gdblood_next_waiting_job(); job && count < GDBLOOD_JOB_THREADS; job = job->next) {
        waiting[count++] = job;
    }
    gdblood_unlock(&g_jobs_lock);
    // Only this thread takes jobs off the list, so they are all still there.
    for (int i = 0; i < count; ++i) {
        gdblood_start_job_thread(waiting[i]);
    }
}

// Says once which jobs have so many threads.
static void gdblood_warn_about_many_jobs(int threads) {
    static uint8_t has_warned;
    if (has_warned) {
        return;
    }
    has_warned = 1;
    // The one that most threads run, or the oldest of several.
    const char *name = "";
    int most = 0;
    gdblood_lock(&g_jobs_lock);
    for (const gdblood_job_t *job = g_jobs; job; job = job->next) {
        // Far more may wait.
        if (job->state != GDBLOOD_JOB_RUNS) {
            continue;
        }
        int count = 0;
        for (const gdblood_job_t *other = job; other; other = other->next) {
            count += other->state == GDBLOOD_JOB_RUNS && strcmp(other->name, job->name) == 0;
        }
        if (count > most) {
            most = count;
            name = job->name;
        }
    }
    gdblood_unlock(&g_jobs_lock);
    // Only this thread frees jobs, so the name is still there.
    char text[GDBLOOD_MAX_NAME_BYTES + 384];
    snprintf(text, sizeof(text), "%d background jobs run at once and have run for long, %d of them `%s`. Each has a thread. "
        "For many pieces of heavy work start one job, and use `std.tasks.par_map` in it. Cancel the jobs that are not needed "
        "any more, and let them ask `gdblood.Progress`.", threads, most, name);
    g_rt.print_warning(text, name, "gdblood", 0, 0);
}

// Lets the jobs that wait pass those that hold all threads. Only then does it look at the clock. The place that is added
// stays until fewer than the usual number run, so that later jobs need not wait again.
static void gdblood_end_standstill(void) {
    static uint64_t begun;
    static int64_t since_ms;  // 0 while nothing stands still.
    gdblood_lock(&g_jobs_lock);
    gdblood_job_t *waiting = gdblood_next_waiting_job();
    const int threads = g_job_thread_count;
    if (threads < GDBLOOD_JOB_THREADS) {
        g_more_job_threads = 0;
    }
    const uint8_t has_moved = g_jobs_begun != begun;
    begun = g_jobs_begun;
    gdblood_unlock(&g_jobs_lock);
    if (!waiting) {
        since_ms = 0;
        return;
    }
    const int64_t now_ms = gdblood_ask_for_jobs(GDBLOOD_EVENT_CLOCK_FOR_JOBS, 0);
    if (has_moved || since_ms == 0) {
        since_ms = now_ms;
    } else if (now_ms - since_ms >= GDBLOOD_LONGEST_STANDSTILL_MS) {
        since_ms = now_ms;
        gdblood_lock(&g_jobs_lock);
        // Not from the number that was allowed: the system may not have had the last one.
        g_more_job_threads = threads + 1 - GDBLOOD_JOB_THREADS;
        gdblood_unlock(&g_jobs_lock);
        gdblood_start_job_thread(waiting);
        if (threads + 1 >= GDBLOOD_MANY_JOB_THREADS) {
            gdblood_warn_about_many_jobs(threads);
        }
    }
}

// Looks at every job once, the oldest first. A handler can start others, which are left for the next frame, and even
// run frames of its own, which come here again and take jobs away. So after a handler the next job is
// looked up by its number.
static void gdblood_look_at_jobs(void) {
    gdblood_join_job_threads();
    gdblood_start_waiting_jobs();
    gdblood_end_standstill();
    gdblood_lock(&g_jobs_lock);
    const uint64_t newest = g_last_run;
    gdblood_unlock(&g_jobs_lock);
    uint64_t last = 0;
    gdblood_job_t *job = NULL;
    for (;;) {
        gdblood_lock(&g_jobs_lock);
        job = job ? job->next : g_jobs;
        while (job && (job->run <= last || job->is_answering)) {
            job = job->next;
        }
        if (!job || job->run > newest) {
            gdblood_unlock(&g_jobs_lock);
            return;
        }
        last = job->run;
        if (job->state == GDBLOOD_JOB_WAITS && atomic_load(&job->is_cancelled)) {
            job->state = GDBLOOD_JOB_HAS_ENDED;
        }
        job->is_answering = job->state == GDBLOOD_JOB_HAS_ENDED;
        const uint8_t is_answering = job->is_answering;
        gdblood_unlock(&g_jobs_lock);
        if (!is_answering) {
            if (!gdblood_find_object(job->object_id)) {
                atomic_store(&job->is_cancelled, 1);
            }
            continue;
        }
        gdblood_answer_job(job);
        gdblood_take_job_off_list(job);
        gdblood_free_job(job);
        job = NULL;
    }
}

// Asks each class, and then the jobs, to do something with the value in `box`, whose type only one of them may know.
static uint8_t gdblood_ask_about_frozen(int32_t event, int32_t request, uint64_t box) {
    for (int64_t class_id = 1; class_id < GDBLOOD_MAX_CLASSES; ++class_id) {
        gdblood_frame_t frame = {0};
        if (g_classes[class_id].name && gdblood_run_frame(&frame, event, class_id, (int64_t)box)) {
            return 1;
        }
    }
    return gdblood_background(request, 0, 0, box) != 0;
}

// Gives back the references that errors left behind, or the value would never go. Blood 0.0.29 ends an error with a jump,
// past the code that would do this, and nothing else can. For the main thread, when no callback runs and no job has the value.
// Returns whether the number is right now.
static uint8_t gdblood_mend_frozen(uint64_t box, uint8_t is_in_field) {
    g_mended_box = is_in_field ? box : 0;
    return gdblood_ask_about_frozen(GDBLOOD_EVENT_MEND_FROZEN, GDBLOOD_JOB_MEND_FROZEN, box);
}

// A reload moves the values of an object out of their boxes, which nobody else may have. Those who only look at the fields
// do it too.
static void gdblood_mend_before_saving(const gdblood_references_t *kept) {
    if (!g_is_main_thread || atomic_load(&g_callbacks_elsewhere) > 0 || (g_frame && (g_frame->prev || g_frame->event != GDBLOOD_EVENT_UNLOAD))) {
        return;
    }
    const uint64_t errors = atomic_load(&g_errors);
    for (size_t i = 0; i < kept->count; ++i) {
        const uint64_t box = kept->items[i].object_id;
        gdblood_lock(&g_frozen_lock);
        gdblood_frozen_t *frozen = gdblood_is_frozen(box) && g_frozen_slots ? *gdblood_frozen_link(box) : NULL;
        const uint8_t needs_it = frozen && frozen->jobs == 0 && frozen->errors != errors;
        gdblood_unlock(&g_frozen_lock);
        // The field keeps it, so it is still there.
        if (needs_it && gdblood_mend_frozen(box, 1)) {
            frozen->errors = errors;
        }
    }
}

// Drops the frozen values that no state has. Blood has to know a value's type to drop it, so each class is asked, and
// then the jobs.
static void gdblood_drop_frozen(void) {
    gdblood_frozen_t *gone = NULL;
    gdblood_lock(&g_frozen_lock);
    // A callback that starts after this look reads the fields after it, and they have none of these any more.
    if (atomic_load(&g_callbacks_elsewhere) > 0) {
        gdblood_unlock(&g_frozen_lock);
        return;
    }
    atomic_store(&g_frozen_may_go, 0);
    while (g_frozen_idle) {
        gdblood_frozen_t *frozen = g_frozen_idle;
        g_frozen_idle = frozen->next_idle;
        frozen->is_idle = 0;
        if (frozen->references == 0) {
            *gdblood_frozen_link(frozen->box) = frozen->next;
            --g_frozen_values;
            frozen->next = gone;
            gone = frozen;
        }
    }
    if (g_frozen_values == 0) {
        free(g_frozen);
        g_frozen = NULL;
        g_frozen_slots = 0;
    }
    gdblood_unlock(&g_frozen_lock);
    while (gone) {
        gdblood_frozen_t *frozen = gone;
        gone = frozen->next;
        if (frozen->errors != atomic_load(&g_errors)) {
            gdblood_mend_frozen(frozen->box, 0);
        }
        if (!gdblood_ask_about_frozen(GDBLOOD_EVENT_DROP_FROZEN, GDBLOOD_JOB_DROP_FROZEN, frozen->box)) {
            g_rt.print_warning("a `Frozen` value was never in a field of a class, nor given to a job, so its memory is lost. "
                "Keep it in a field.", "Frozen", "gdblood", 0, 0);
        }
        free(frozen);
    }
}

static void gdblood_after_frame(void) {
    // A modal dialog runs frames inside a callback.
    if (atomic_load_explicit(&g_frozen_may_go, memory_order_relaxed) && !g_frame) {
        gdblood_drop_frozen();
    }
    if (atomic_load_explicit(&g_states_need_mending, memory_order_relaxed)) {
        gdblood_mend_states();
    }
    if (atomic_load_explicit(&g_jobs_and_threads, memory_order_relaxed) > 0) {
        gdblood_look_at_jobs();
    }
    gdblood_look_at_resources();
    // Last, since all of the above may change objects.
    gdblood_begin_frame();
}

static uint8_t gdblood_variant_try_call(
    void *self, const char *method, const gdblood_variant_t *arg0, const gdblood_variant_t *arg1,
    gdblood_variant_t *out) {
    gdblood_string_name_t method_sn = {{0}};
    g_rt.string_name_new_utf8(&method_sn, method, (GDExtensionInt)strlen(method));
    GDExtensionConstVariantPtr args[2] = {arg0, arg1};
    const GDExtensionInt argc = arg1 ? 2 : (arg0 ? 1 : 0);
    GDExtensionCallError err;
    memset(&err, 0, sizeof(err));
    g_rt.variant_call(self, &method_sn, args, argc, out, &err);
    gdblood_destroy_string_name_safe(&method_sn);
    return err.error == GDEXTENSION_CALL_OK;
}

static uint8_t gdblood_env_nonempty(const char *name) {
    const char *v = getenv(name);
    return v != NULL && v[0] != '\0';
}

static uint8_t gdblood_variant_is_true(const gdblood_variant_t *v) {
    return gdblood_sys_variant_get_type(v) == GDEXTENSION_VARIANT_TYPE_BOOL &&
        gdblood_sys_variant_to_bool(v);
}

static uint8_t gdblood_engine_has_meta(const char *name) {
    gdblood_variant_t answer = {{0}};
    gdblood_call_engine_meta(name, "has_meta", NULL, &answer);
    const uint8_t has = gdblood_variant_is_true(&answer);
    gdblood_destroy_variant_safe(&answer);
    return has;
}

static void gdblood_main_loop_startup(void) {
    // 1. Never attach inside the Godot editor.
    if (gdblood_is_editor()) {
        return;
    }
    // 2. Cheapest environment short-circuits before any engine/ResourceLoader work.
    const char *pins_env = getenv("GDBLOOD_PINS");
    if ((pins_env && strcmp(pins_env, "0") == 0) ||
        gdblood_env_nonempty("GDBLOOD_PLAY_SOCKET") ||
        gdblood_env_nonempty("GDBLOOD_CHECK_REPORT")) {
        return;
    }
    // 3. Skip headless runs so check/test/CI pay zero GDScript compile cost.
    void *display_obj = gdblood_find_singleton((const uint8_t *)"DisplayServer", 13);
    if (!display_obj) {
        return;
    }
    gdblood_variant_t display = {{0}};
    gdblood_variant_t display_name = {{0}};
    gdblood_variant_from_object(&display, display_obj);
    const uint8_t got_display = gdblood_variant_try_call(&display, "get_name", NULL, NULL, &display_name);
    const uint8_t is_headless = !got_display || gdblood_text_equals(&display_name, "headless");
    gdblood_destroy_variant_safe(&display_name);
    gdblood_destroy_variant_safe(&display);
    if (is_headless) {
        return;
    }
    // 4. Skip if `play_server.gd` owns pins or another extension already attached the overlay.
    if (gdblood_engine_has_meta("gdblood_play_server") ||
        gdblood_engine_has_meta("gdblood_playtest_pins_attached")) {
        return;
    }
    // 5. Require a live SceneTree with a non-null root that does not already have the overlay node.
    void *engine_obj = gdblood_find_singleton((const uint8_t *)"Engine", 6);
    if (!engine_obj) {
        return;
    }
    gdblood_variant_t engine = {{0}};
    gdblood_variant_t main_loop = {{0}};
    gdblood_variant_from_object(&engine, engine_obj);
    const uint8_t got_loop = gdblood_variant_try_call(&engine, "get_main_loop", NULL, NULL, &main_loop);
    gdblood_destroy_variant_safe(&engine);
    if (!got_loop || gdblood_sys_variant_get_type(&main_loop) != GDEXTENSION_VARIANT_TYPE_OBJECT ||
        g_rt.variant_get_object_instance_id(&main_loop) == 0) {
        gdblood_destroy_variant_safe(&main_loop);
        return;
    }
    gdblood_variant_t tree_cls = {{0}};
    gdblood_variant_t is_tree_var = {{0}};
    gdblood_sys_string_set_variant(&tree_cls, (const uint8_t *)"SceneTree", 9);
    const uint8_t is_tree = gdblood_variant_try_call(&main_loop, "is_class", &tree_cls, NULL, &is_tree_var) &&
        gdblood_variant_is_true(&is_tree_var);
    gdblood_destroy_variant_safe(&is_tree_var);
    gdblood_destroy_variant_safe(&tree_cls);
    if (!is_tree) {
        gdblood_destroy_variant_safe(&main_loop);
        return;
    }
    gdblood_variant_t root = {{0}};
    const uint8_t got_root = gdblood_variant_try_call(&main_loop, "get_root", NULL, NULL, &root);
    gdblood_destroy_variant_safe(&main_loop);
    if (!got_root || gdblood_sys_variant_get_type(&root) != GDEXTENSION_VARIANT_TYPE_OBJECT ||
        g_rt.variant_get_object_instance_id(&root) == 0) {
        gdblood_destroy_variant_safe(&root);
        return;
    }
    static const char *const GDBLOOD_PINS_NODE_NAME = "_GdBloodPlaytestPins";
    gdblood_variant_t node_name_arg = {{0}};
    gdblood_variant_t has_node_var = {{0}};
    gdblood_sys_string_set_variant(&node_name_arg, (const uint8_t *)GDBLOOD_PINS_NODE_NAME, strlen(GDBLOOD_PINS_NODE_NAME));
    const uint8_t already_in_tree = gdblood_variant_try_call(&root, "has_node", &node_name_arg, NULL, &has_node_var) &&
        gdblood_variant_is_true(&has_node_var);
    gdblood_destroy_variant_safe(&has_node_var);
    gdblood_destroy_variant_safe(&node_name_arg);
    if (already_in_tree) {
        gdblood_destroy_variant_safe(&root);
        return;
    }
    // 6. Feature gate: explicit outbox, debug build, or Godot `playtest` feature tag.
    uint8_t feature_ok = gdblood_env_nonempty("GDBLOOD_PIN_OUTBOX");
    if (!feature_ok) {
        void *os_obj = gdblood_find_singleton((const uint8_t *)"OS", 2);
        if (os_obj) {
            gdblood_variant_t os_var = {{0}};
            gdblood_variant_t is_debug_var = {{0}};
            gdblood_variant_from_object(&os_var, os_obj);
            if (gdblood_variant_try_call(&os_var, "is_debug_build", NULL, NULL, &is_debug_var) &&
                gdblood_variant_is_true(&is_debug_var)) {
                feature_ok = 1;
            }
            gdblood_destroy_variant_safe(&is_debug_var);
            if (!feature_ok) {
                gdblood_variant_t feat_arg = {{0}};
                gdblood_variant_t has_feat = {{0}};
                gdblood_sys_string_set_variant(&feat_arg, (const uint8_t *)"playtest", 8);
                if (gdblood_variant_try_call(&os_var, "has_feature", &feat_arg, NULL, &has_feat) &&
                    gdblood_variant_is_true(&has_feat)) {
                    feature_ok = 1;
                }
                gdblood_destroy_variant_safe(&has_feat);
                gdblood_destroy_variant_safe(&feat_arg);
            }
            gdblood_destroy_variant_safe(&os_var);
        }
    }
    if (!feature_ok) {
        gdblood_destroy_variant_safe(&root);
        return;
    }
    // 7. Load via ResourceLoader so exported .pck / .app / self-contained .exe bundles work.
    static const char *const GDBLOOD_PINS_SCRIPT = "res://addons/gdblood/runtime/playtest_pins.gd";
    void *loader_obj = gdblood_find_singleton((const uint8_t *)"ResourceLoader", 14);
    if (!loader_obj) {
        gdblood_destroy_variant_safe(&root);
        return;
    }
    gdblood_variant_t loader = {{0}};
    gdblood_variant_t script_path = {{0}};
    gdblood_variant_t exists_var = {{0}};
    gdblood_variant_from_object(&loader, loader_obj);
    gdblood_sys_string_set_variant(&script_path, (const uint8_t *)GDBLOOD_PINS_SCRIPT, strlen(GDBLOOD_PINS_SCRIPT));
    const uint8_t exists_ok = gdblood_variant_try_call(&loader, "exists", &script_path, NULL, &exists_var) &&
        gdblood_variant_is_true(&exists_var);
    gdblood_destroy_variant_safe(&exists_var);
    if (!exists_ok) {
        gdblood_destroy_variant_safe(&script_path);
        gdblood_destroy_variant_safe(&loader);
        gdblood_destroy_variant_safe(&root);
        return;
    }
    gdblood_variant_t script_var = {{0}};
    const uint8_t loaded_ok = gdblood_variant_try_call(&loader, "load", &script_path, NULL, &script_var) &&
        gdblood_sys_variant_get_type(&script_var) == GDEXTENSION_VARIANT_TYPE_OBJECT &&
        g_rt.variant_get_object_instance_id(&script_var) != 0;
    gdblood_destroy_variant_safe(&script_path);
    gdblood_destroy_variant_safe(&loader);
    if (!loaded_ok) {
        gdblood_destroy_variant_safe(&script_var);
        gdblood_destroy_variant_safe(&root);
        return;
    }
    gdblood_variant_t overlay = {{0}};
    const uint8_t made_ok = gdblood_variant_try_call(&script_var, "new", NULL, NULL, &overlay) &&
        gdblood_sys_variant_get_type(&overlay) == GDEXTENSION_VARIANT_TYPE_OBJECT &&
        g_rt.variant_get_object_instance_id(&overlay) != 0;
    gdblood_destroy_variant_safe(&script_var);
    if (!made_ok) {
        gdblood_destroy_variant_safe(&overlay);
        gdblood_destroy_variant_safe(&root);
        return;
    }
    gdblood_variant_t attached_val = {{0}};
    gdblood_variant_t ignored_meta = {{0}};
    gdblood_sys_variant_from_bool(&attached_val, 1);
    gdblood_call_engine_meta("gdblood_playtest_pins_attached", "set_meta", &attached_val, &ignored_meta);
    gdblood_destroy_variant_safe(&ignored_meta);
    gdblood_destroy_variant_safe(&attached_val);

    gdblood_variant_t set_name_arg = {{0}};
    gdblood_variant_t ignored_name = {{0}};
    gdblood_sys_string_set_variant(&set_name_arg, (const uint8_t *)GDBLOOD_PINS_NODE_NAME, strlen(GDBLOOD_PINS_NODE_NAME));
    gdblood_variant_try_call(&overlay, "set_name", &set_name_arg, NULL, &ignored_name);
    gdblood_destroy_variant_safe(&ignored_name);
    gdblood_destroy_variant_safe(&set_name_arg);

    gdblood_variant_t ignored_add = {{0}};
    if (!gdblood_variant_try_call(&root, "add_child", &overlay, NULL, &ignored_add)) {
        gdblood_destroy_variant_safe(&ignored_add);
        gdblood_variant_t deferred_method = {{0}};
        gdblood_variant_t ignored_deferred = {{0}};
        gdblood_sys_string_set_variant(&deferred_method, (const uint8_t *)"add_child", 9);
        gdblood_variant_try_call(&root, "call_deferred", &deferred_method, &overlay, &ignored_deferred);
        gdblood_destroy_variant_safe(&ignored_deferred);
        gdblood_destroy_variant_safe(&deferred_method);
    } else {
        gdblood_destroy_variant_safe(&ignored_add);
    }
    gdblood_destroy_variant_safe(&overlay);
    gdblood_destroy_variant_safe(&root);
}

static void gdblood_open_jobs(void) {
    // Godot keeps one set of these for a library: another call would replace it.
    const GDExtensionMainLoopCallbacks callbacks = {gdblood_main_loop_startup, NULL, gdblood_after_frame};
    g_rt.register_main_loop_callbacks(g_rt.library, &callbacks);
    gdblood_lock(&g_jobs_lock);
    g_jobs_open = 1;
    gdblood_unlock(&g_jobs_lock);
}

// The job's name goes in the text too: Godot's console shows the place in small print, and its log files not always.
static void gdblood_warn_about_job(const gdblood_job_t *job, const char *text) {
    char message[GDBLOOD_MAX_NAME_BYTES + 256];
    snprintf(message, sizeof(message), "The background job `%s` %s", job->name, text);
    g_rt.print_warning(message, job->name, "gdblood", 0, 0);
}

// Before the classes go: in a reload the objects are still there, and their handlers hear `Cancelled`.
static void gdblood_stop_jobs(void) {
    gdblood_lock(&g_jobs_lock);
    g_jobs_open = 0;
    for (gdblood_job_t *job = g_jobs; job; job = job->next) {
        atomic_store(&job->is_cancelled, 1);
    }
    gdblood_unlock(&g_jobs_lock);
    int64_t begin = 0;
    uint8_t has_said = 0;
    while (atomic_load(&g_jobs_and_threads) > 0) {
        gdblood_look_at_jobs();
        int64_t now = gdblood_ask_for_jobs(GDBLOOD_EVENT_REST_FOR_JOBS, 0);
        begin = begin ? begin : now;
        if (!has_said && now - begin > GDBLOOD_SILENT_WAIT_FOR_JOBS_MS) {
            has_said = 1;
            // No job is added any more, and only this thread removes one.
            for (const gdblood_job_t *job = g_jobs; job; job = job->next) {
                gdblood_warn_about_job(job, "was asked to stop and still runs. The extension waits for it, up to 5 seconds.");
            }
        }
        if (now - begin > GDBLOOD_LONGEST_WAIT_FOR_JOBS_MS) {
            break;
        }
    }
    // A job that is left runs on in the code of this library, which therefore has to stay in memory after Godot has
    // closed it. On Linux it does: gdblood_hold_first_build in library_builds.c. The other half of that
    // file says what a port to Windows has to do. Without it, the process crashes after this.
    while (g_jobs) {
        gdblood_job_t *job = g_jobs;
        gdblood_warn_about_job(job,
            "did not stop within 5 seconds. It is left to itself, and what it makes is lost. A long job should ask "
            "`gdblood.Progress` now and then whether to stop.");
        gdblood_take_job_off_list(job);
        // Its thread still uses the job, so the memory stays. It may be making a value for Godot, and no step of that is long.
        atomic_store(&job->is_left, 1);
        while (atomic_load(&job->is_in_godot)) {
            gdblood_yield();
        }
        gdblood_references_release(&job->kept);
        gdblood_destroy_variant_safe(&job->handler);
    }
}

// ---------------------------------------------------------------------------
// The author's lines in every error of Godot's
//
// Godot prints a backtrace of each script language below an error, and hands it to loggers. So a running
// game gets a language named Blood. It can do nothing but answer where Blood code is.
// The editor would offer such a language for new scripts, and does not get it.
// ---------------------------------------------------------------------------

#ifdef GDBLOOD_HAS_AUTHOR_LINES


#define GDBLOOD_MAX_BACKTRACE 32
static void *g_language;
// Each game's extension in a project needs a class, a name and an extension of its own.
static char g_language_class[32];
static char g_language_name[24] = "Blood";
static char g_language_extension[16];

static void gdblood_set_entry(gdblood_variant_t *dictionary, const char *name, const gdblood_variant_t *value) {
    gdblood_variant_t key = {{0}};
    GDExtensionBool valid = 0;
    gdblood_sys_string_set_variant(&key, (const uint8_t *)name, strlen(name));
    g_rt.variant_set(dictionary, &key, value, &valid);
    gdblood_destroy_variant_safe(&key);
}

static void gdblood_language_stack(void *self, const GDExtensionConstTypePtr *args, void *ret) {
    (void)self, (void)args;
    gdblood_stack_t here;
    if (!g_printed_stack) {
        gdblood_stack_take(&here);
    }
    gdblood_author_line_t lines[GDBLOOD_MAX_BACKTRACE];
    const int count = gdblood_author_lines(g_printed_stack ? g_printed_stack : &here, lines, GDBLOOD_MAX_BACKTRACE);
    if (count == 0) {
        return;
    }
    gdblood_variant_t array = {{0}};
    gdblood_variant_construct(GDEXTENSION_VARIANT_TYPE_ARRAY, &array, NULL, 0);
    for (int i = 0; i < count; ++i) {
        gdblood_variant_t entry = {{0}};
        gdblood_variant_t value = {{0}};
        gdblood_variant_t ignored = {{0}};
        gdblood_variant_construct(GDEXTENSION_VARIANT_TYPE_DICTIONARY, &entry, NULL, 0);
        char file[1024];
        snprintf(file, sizeof(file), "%s", lines[i].file);
        gdblood_name_for_godot(file, sizeof(file));
        gdblood_sys_string_set_variant(&value, (const uint8_t *)file, strlen(file));
        gdblood_set_entry(&entry, "file", &value);
        gdblood_destroy_variant_safe(&value);
        gdblood_sys_string_set_variant(&value, (const uint8_t *)lines[i].function, strlen(lines[i].function));
        gdblood_set_entry(&entry, "func", &value);
        gdblood_destroy_variant_safe(&value);
        gdblood_sys_variant_from_i64(&value, lines[i].line);
        gdblood_set_entry(&entry, "line", &value);
        gdblood_destroy_variant_safe(&value);
        gdblood_variant_call(&array, "push_back", &entry, &ignored);
        gdblood_destroy_variant_safe(&ignored);
        gdblood_destroy_variant_safe(&entry);
    }
    g_rt.destroy_type[GDEXTENSION_VARIANT_TYPE_ARRAY](ret);
    g_rt.to_type[GDEXTENSION_VARIANT_TYPE_ARRAY](ret, &array);
    gdblood_destroy_variant_safe(&array);
}

static void gdblood_language_name(void *self, const GDExtensionConstTypePtr *args, void *ret) {
    (void)self, (void)args;
    g_rt.destroy_string(ret);
    gdblood_sys_string_new_utf8(ret, (const uint8_t *)g_language_name, strlen(g_language_name));
}

static void gdblood_language_extension(void *self, const GDExtensionConstTypePtr *args, void *ret) {
    (void)self, (void)args;
    g_rt.destroy_string(ret);
    gdblood_sys_string_new_utf8(ret, (const uint8_t *)g_language_extension, strlen(g_language_extension));
}

// Godot's slots for these results hold whatever was on the stack before.
static void gdblood_language_number(void *self, const GDExtensionConstTypePtr *args, void *ret) {
    (void)self, (void)args;
    memset(ret, 0, sizeof(int64_t));
}

static void gdblood_language_no(void *self, const GDExtensionConstTypePtr *args, void *ret) {
    (void)self, (void)args;
    memset(ret, 0, sizeof(GDExtensionBool));
}

// Everything else keeps the empty text or list that Godot made for the result.
static void gdblood_language_nothing(void *self, const GDExtensionConstTypePtr *args, void *ret) {
    (void)self, (void)args, (void)ret;
}

static void gdblood_free_language(void *class_userdata, GDExtensionClassInstancePtr instance) {
    (void)class_userdata, (void)instance;
}

static GDExtensionObjectPtr gdblood_create_language(void *class_userdata, GDExtensionBool notify) {
    (void)class_userdata, (void)notify;
    void *object = gdblood_construct_object((const uint8_t *)"ScriptLanguageExtension", 23);
    if (object) {
        // Godot only asks an object for its virtuals once it has an instance, of which this one needs nothing.
        gdblood_sys_object_set_instance(object, (const uint8_t *)g_language_class, strlen(g_language_class), &g_language);
    }
    return object;
}

static GDExtensionClassCallVirtual gdblood_language_virtual(
    void *class_userdata, GDExtensionConstStringNamePtr name, uint32_t hash) {
    (void)class_userdata, (void)hash;
    static const struct {
        const char *name;
        GDExtensionClassCallVirtual answer;
    } answers[] = {
        {"_debug_get_current_stack_info", gdblood_language_stack},
        {"_get_name", gdblood_language_name},
        {"_get_type", gdblood_language_name},
        {"_get_extension", gdblood_language_extension},
        {"_create_script", gdblood_language_number},
        {"_debug_get_stack_level_count", gdblood_language_number},
        {"_debug_get_stack_level_instance", gdblood_language_number},
        {"_debug_get_stack_level_line", gdblood_language_number},
        {"_find_function", gdblood_language_number},
        {"_open_in_external_editor", gdblood_language_number},
        {"_preferred_file_name_casing", gdblood_language_number},
        {"_profiling_get_accumulated_data", gdblood_language_number},
        {"_profiling_get_frame_data", gdblood_language_number},
        {"_can_inherit_from_file", gdblood_language_no},
        {"_can_make_function", gdblood_language_no},
        {"_handles_global_class_type", gdblood_language_no},
        {"_has_named_classes", gdblood_language_no},
        {"_is_control_flow_keyword", gdblood_language_no},
        {"_is_using_templates", gdblood_language_no},
        {"_overrides_external_editor", gdblood_language_no},
        {"_supports_builtin_mode", gdblood_language_no},
        {"_supports_documentation", gdblood_language_no},
    };
    for (size_t i = 0; i < sizeof(answers) / sizeof(answers[0]); ++i) {
        if (gdblood_sys_string_name_equals_utf8(name, (const uint8_t *)answers[i].name, strlen(answers[i].name))) {
            return answers[i].answer;
        }
    }
    return gdblood_language_nothing;
}

// Calls a method of the `Engine` singleton that takes `argument`.
static void gdblood_tell_engine(const char *method, void *argument) {
    gdblood_variant_t engine;
    gdblood_variant_t value;
    gdblood_variant_t ignored = {{0}};
    gdblood_variant_from_object(&engine, gdblood_find_singleton((const uint8_t *)"Engine", 6));
    gdblood_variant_from_object(&value, argument);
    gdblood_variant_call(&engine, method, &value, &ignored);
    gdblood_destroy_variant_safe(&ignored);
    gdblood_destroy_variant_safe(&value);
    gdblood_destroy_variant_safe(&engine);
}

static void gdblood_add_language(void) {
    // Another game's extension in the same project may have added it.
    if (g_language || !gdblood_has_author_lines() || gdblood_is_editor()) {
        return;
    }
    int number = 0;
    do {
        ++number;
        snprintf(g_language_class, sizeof(g_language_class), "GdbloodBacktraces%d", number);
    } while (gdblood_class_exists((const uint8_t *)g_language_class, strlen(g_language_class)));
    if (number > 1) {
        snprintf(g_language_name, sizeof(g_language_name), "Blood %d", number);
    } else if (gdblood_class_exists((const uint8_t *)"BloodLanguage", 13)) {
        snprintf(g_language_name, sizeof(g_language_name), "Blood backtraces");
    } else {
        snprintf(g_language_name, sizeof(g_language_name), "Blood");
    }
    snprintf(g_language_extension, sizeof(g_language_extension), "blood%d", number);
    gdblood_string_name_t name = {{0}};
    gdblood_string_name_t parent = {{0}};
    g_rt.string_name_new_utf8(&name, g_language_class, (GDExtensionInt)strlen(g_language_class));
    g_rt.string_name_new_utf8(&parent, "ScriptLanguageExtension", 23);
    GDExtensionClassCreationInfo6 info;
    memset(&info, 0, sizeof(info));
    info.get_virtual_func = gdblood_language_virtual;
    info.create_instance_func = gdblood_create_language;
    info.free_instance_func = gdblood_free_language;
    g_rt.classdb_register_class6(g_rt.library, &name, &parent, &info);
    g_language = gdblood_create_language(NULL, 1);
    gdblood_destroy_string_name_safe(&parent);
    gdblood_destroy_string_name_safe(&name);
    if (g_language) {
        gdblood_tell_engine("register_script_language", g_language);
    }
}

static void gdblood_remove_language(void) {
    if (g_language) {
        gdblood_tell_engine("unregister_script_language", g_language);
        g_rt.object_destroy(g_language);
        g_language = NULL;
        gdblood_sys_unregister_class((const uint8_t *)g_language_class, strlen(g_language_class));
    }
}

#else

static void gdblood_add_language(void) {}
static void gdblood_remove_language(void) {}

#endif

// ---------------------------------------------------------------------------
// The author's comments and icons in the editor
// ---------------------------------------------------------------------------

// Writes the path that Godot loaded this library from, and returns its length. 0 if nobody can say, or if there is no `room`.
static size_t gdblood_copy_library_path(char *path, size_t room) {
    GDExtensionInterfaceGetLibraryPath get_library_path = NULL;
    gdblood_load_symbol((void **)&get_library_path, "get_library_path");
    if (!get_library_path) {
        return 0;
    }
    gdblood_string_t library = {{0}};
    get_library_path(g_rt.library, &library);
    const GDExtensionInt length = g_rt.string_to_utf8(&library, path, (GDExtensionInt)room - 1);
    gdblood_destroy_string_safe(&library);
    if (length <= 0 || length >= (GDExtensionInt)room) {
        return 0;
    }
    path[length] = '\0';
    return (size_t)length;
}

// Opens a file for reading. Godot's paths are UTF-8, and Windows would take one for a path in the letters of its own country.
static FILE *gdblood_open_file(const char *path) {
#ifdef _WIN32
    wchar_t wide[4096];
    return MultiByteToWideChar(CP_UTF8, 0, path, -1, wide, 4096) > 0 ? _wfopen(wide, L"rb") : NULL;
#else
    return fopen(path, "rb");
#endif
}

// Reads the file that the `gdblood` command left beside the library, under its name and `ending`. NULL if there is
// none. The caller frees it.
static char *gdblood_read_beside_library(const char *ending, size_t *size_out) {
    char path[4096];
    const size_t length = gdblood_copy_library_path(path, sizeof(path) - strlen(ending));
    if (length == 0) {
        return NULL;
    }
    strcpy(path + length, ending);
    FILE *file = gdblood_open_file(path);
    if (!file) {
        return NULL;
    }
    const long size = fseek(file, 0, SEEK_END) == 0 ? ftell(file) : 0;
    char *text = size > 0 && fseek(file, 0, SEEK_SET) == 0 ? (char *)malloc((size_t)size) : NULL;
    if (text && fread(text, 1, (size_t)size, file) != (size_t)size) {
        free(text);
        text = NULL;
    }
    fclose(file);
    *size_out = (size_t)size;
    return text;
}

static void gdblood_add_class_docs(void) {
    GDExtensionsInterfaceEditorHelpLoadXmlFromUtf8CharsAndLen load = NULL;
    gdblood_load_symbol((void **)&load, "editor_help_load_xml_from_utf8_chars_and_len");
    size_t size = 0;
    char *text = load ? gdblood_read_beside_library(".xml", &size) : NULL;
    if (text) {
        load(text, (GDExtensionInt)size);
    }
    free(text);
}

// Godot leaves this to the extension; Control and others finish their setup in it.
static void gdblood_notify_created(void *object) {
    void *notification = gdblood_sys_get_method_bind(
        (const uint8_t *)"Object", 6, (const uint8_t *)"notification", 12,
        GDBLOOD_HASH_OBJECT_NOTIFICATION);
    // This call cannot reach the object whose method is constructing this one.
    size_t outer_base = g_held_base;
    g_held_base = g_held_count;
    gdblood_sys_ptrcall_begin(notification, gdblood_id_of(object));
    gdblood_sys_ptrcall_push_i64(0);  // Object.NOTIFICATION_POSTINITIALIZE
    gdblood_sys_ptrcall_push_bool(0);
    gdblood_sys_ptrcall_commit_void();
    g_held_base = outer_base;
}

// Records of instances. Their memory is used again but never given back, so that a thread still running a method of
// an object that another thread freed reads a record that names no object, or another one, and not something else.
typedef union gdblood_record_block {
    union gdblood_record_block *previous;  // Keeps the block reachable, which is what leak checkers look for.
    gdblood_instance_t records[64];
} gdblood_record_block_t;

static atomic_flag g_records_lock = ATOMIC_FLAG_INIT;
static gdblood_instance_t *g_free_records;
static gdblood_record_block_t *g_record_blocks;

static gdblood_instance_t *gdblood_take_record(void) {
    gdblood_lock(&g_records_lock);
    if (!g_free_records) {
        gdblood_record_block_t *block = (gdblood_record_block_t *)calloc(1, sizeof(*block));
        if (block) {
            block->previous = g_record_blocks;
            g_record_blocks = block;
        }
        for (size_t i = 1; block && i < sizeof(block->records) / sizeof(block->records[0]); ++i) {
            block->records[i].next = g_free_records;
            g_free_records = &block->records[i];
        }
    }
    gdblood_instance_t *record = g_free_records;
    if (record) {
        g_free_records = record->next;
        record->next = NULL;
    }
    gdblood_unlock(&g_records_lock);
    return record;
}

static void gdblood_give_record(gdblood_instance_t *record) {
    record->class_id = 0;
    record->handle = 0;
    record->cell = 0;
    record->object_id = 0;
    record->plain_slot = NULL;
    atomic_store(&record->gone, 0);
    atomic_store(&record->waiting, 0);
    gdblood_lock(&g_records_lock);
    record->next = g_free_records;
    g_free_records = record;
    gdblood_unlock(&g_records_lock);
}

// Only with the lock, like the next two.
static void gdblood_link_block(gdblood_class_t *cls, gdblood_block_t *block) {
    block->next = NULL;
    block->previous = cls->last_with_room;
    *(block->previous ? &block->previous->next : &cls->with_room) = block;
    cls->last_with_room = block;
    cls->with_room_count++;
}

static void gdblood_unlink_block(gdblood_class_t *cls, gdblood_block_t *block) {
    *(block->previous ? &block->previous->next : &cls->with_room) = block->next;
    *(block->next ? &block->next->previous : &cls->last_with_room) = block->previous;
    block->previous = block->next = NULL;
    cls->with_room_count--;
}

// How many structs the next box is for. Only one thread at a time can have a box open, so threads that work on
// different objects should meet in one as seldom as possible. So objects share none until a game has very
// many, and then no more than it takes: all boxes together hold several times Godot's 16,777,216 objects.
static uint32_t gdblood_next_block_size(void) {
    static const struct { uint32_t boxes, size; } steps[] = {{32768, 1}, {42000, 8}, {50000, 64}, {54000, 512}};
    const uint32_t boxes = g_block_count - g_free_block_number_count;
    for (size_t i = 0; i < sizeof(steps) / sizeof(steps[0]); ++i) {
        if (boxes < steps[i].boxes) {
            return steps[i].size;
        }
    }
    return 4096;
}

// A block for this thread alone, until gdblood_publish_block. NULL without memory or numbers.
static gdblood_block_t *gdblood_new_block(int64_t class_id, uint32_t size) {
    gdblood_block_t *block = (gdblood_block_t *)calloc(1, sizeof(*block) + size * sizeof(block->cells[0]));
    if (!block) {
        return NULL;
    }
    block->class_id = class_id;
    block->size = size;
    block->first_free = 1;
    for (uint32_t i = 0; i + 1 < size; ++i) {
        block->cells[i].next_free = i + 2;
    }
    gdblood_lock(&g_blocks_lock);
    const uint8_t has_number = g_free_block_number_count > 0 || g_block_count < GDBLOOD_MAX_BLOCKS;
    if (has_number) {
        block->number = g_free_block_number_count > 0
            ? g_free_block_numbers[--g_free_block_number_count] : g_block_count++;
        g_blocks[block->number] = block;
    }
    gdblood_unlock(&g_blocks_lock);
    if (!has_number) {
        free(block);
        return NULL;
    }
    return block;
}

static void gdblood_fill_free_cell(gdblood_block_t *block, gdblood_instance_t *record) {
    const uint32_t index = block->first_free - 1;
    block->first_free = (uint32_t)block->cells[index].next_free;
    block->cells[index].record = record;
    block->live++;
    record->cell = ((uint64_t)block->number << GDBLOOD_CELL_INDEX_BITS) | index;
    record->handle = block->handle;
}

// Only with the lock. The next object goes to another block, because objects made one after the other are often
// worked on at the same time.
static gdblood_block_t *gdblood_use_room(gdblood_class_t *cls, gdblood_instance_t *record) {
    gdblood_block_t *block = cls->with_room;
    if (block) {
        gdblood_fill_free_cell(block, record);
        cls->live++;
        cls->free--;
        cls->empty = cls->empty == block ? NULL : cls->empty;
        gdblood_unlink_block(cls, block);
        if (block->first_free) {
            gdblood_link_block(cls, block);
        }
    }
    return block;
}

// Finds a place for the struct of `record`: in a new block, which has no box yet, if the class has few free cells.
static gdblood_block_t *gdblood_take_cell(int64_t class_id, gdblood_instance_t *record) {
    gdblood_class_t *cls = &g_classes[class_id];
    gdblood_lock(&g_blocks_lock);
    const uint32_t size = gdblood_next_block_size();
    const uint8_t has_few = size > 1 && cls->with_room_count < 64 && cls->free * 4 < cls->live;
    gdblood_block_t *block = has_few ? NULL : gdblood_use_room(cls, record);
    gdblood_unlock(&g_blocks_lock);
    if (block) {
        return block;
    }
    block = gdblood_new_block(class_id, size);
    if (block) {
        gdblood_fill_free_cell(block, record);
        return block;
    }
    gdblood_lock(&g_blocks_lock);
    block = gdblood_use_room(cls, record);
    gdblood_unlock(&g_blocks_lock);
    return block;
}

// Lets the class use a block whose box now exists.
static void gdblood_publish_block(gdblood_block_t *block, uint64_t handle) {
    gdblood_class_t *cls = &g_classes[block->class_id];
    gdblood_lock(&g_blocks_lock);
    block->handle = handle;
    cls->live += block->live;
    cls->free += block->size - block->live;
    if (block->first_free) {
        gdblood_link_block(cls, block);
    }
    gdblood_unlock(&g_blocks_lock);
}

// Only with the lock, for a block without objects. It is then in no list, and its number is free.
static void gdblood_forget_block(gdblood_block_t *block) {
    gdblood_class_t *cls = &g_classes[block->class_id];
    if (block->handle) {
        cls->free -= block->size;
        cls->empty = cls->empty == block ? NULL : cls->empty;
        gdblood_unlink_block(cls, block);
    }
    g_blocks[block->number] = NULL;
    g_free_block_numbers[g_free_block_number_count++] = (uint16_t)block->number;
}

// Frees a forgotten block, and its box in Blood.
static void gdblood_free_block(gdblood_block_t *block) {
    if (block->handle) {
        gdblood_instance_t nobody = {.handle = block->handle};
        gdblood_frame_t frame = {0};
        frame.instance = &nobody;
        gdblood_run_frame(&frame, GDBLOOD_EVENT_FREE_BLOCK, block->class_id, 0);
    }
    free(block);
}

// Gives back the place of a struct that is gone. A class keeps one empty block, or an object that comes and
// goes would make and free one each time.
static void gdblood_return_cell(gdblood_block_t *block, uint64_t cell) {
    gdblood_class_t *cls = &g_classes[block->class_id];
    const uint32_t index = (uint32_t)(cell & ((1u << GDBLOOD_CELL_INDEX_BITS) - 1));
    gdblood_lock(&g_blocks_lock);
    if (block->handle) {
        cls->live--;
        cls->free++;
        if (!block->first_free) {
            gdblood_link_block(cls, block);
        }
    }
    block->cells[index].next_free = block->first_free;
    block->first_free = index + 1;
    const uint8_t is_surplus = --block->live == 0 && (!block->handle || cls->empty);
    if (is_surplus) {
        gdblood_forget_block(block);
    } else if (block->live == 0) {
        cls->empty = block;
    }
    gdblood_unlock(&g_blocks_lock);
    if (is_surplus) {
        gdblood_free_block(block);
    }
}

// Players send logs, and this names the source that the lines in them belong to. `gdblood source` finds it.
static void gdblood_print_build(void) {
    const char *build = gdblood_author_build();
    if (!build || gdblood_is_editor()) {
        return;
    }
    const int hash_length = (int)strcspn(build, " ");
    char text[256];
    snprintf(text, sizeof(text), "gdblood:%s is build %.*s", build + hash_length, hash_length, build);
    gdblood_sys_print((const uint8_t *)text, strlen(text));
}

// Which builds the `.gdextension` file at `path` wants from the library called `file`: 1 for debug, 2 for release, 3 for both.
static int gdblood_wanted_kinds(const char *path, const char *file) {
    FILE *extension = gdblood_open_file(path);
    char line[4096];
    int kinds = 0;
    while (extension && fgets(line, sizeof(line), extension)) {
        char *value = line[0] == ';' ? NULL : strchr(line, '=');
        char *name = value ? strstr(value, file) : NULL;
        // The whole name, and not the end of another.
        if (!name || (name[-1] != '/' && name[-1] != '"') || name[strlen(file)] != '"') {
            continue;
        }
        *value = '\0';
        const uint8_t is_debug = strstr(line, "debug") != NULL;
        const uint8_t is_release = strstr(line, "release") != NULL;
        kinds |= is_debug == is_release ? 3 : is_debug ? 1 : 2;
    }
    if (extension) {
        fclose(extension);
    }
    return kinds;
}

// Says so if another kind of build lies at a path than the project's `.gdextension` file names there. Whoever measures a
// game would take the one for the other. `gdblood build --release` puts one there on purpose, and its note beside the library
// says so. An exported game has no `.gdextension` file on the disk, and says nothing.
static void gdblood_say_wrong_kind(const char *kind) {
    char library[4096];
    if (gdblood_copy_library_path(library, sizeof(library)) == 0) {
        return;
    }
    size_t size = 0;
    char *note = gdblood_read_beside_library(".made-from", &size);
    char own[32];
    const size_t own_length = (size_t)snprintf(own, sizeof(own), "\nkind %s\n", kind);
    uint8_t is_intended = 0;
    for (size_t at = 0; note && !is_intended && at + own_length <= size; ++at) {
        is_intended = memcmp(note + at, own, own_length) == 0;
    }
    free(note);
    if (is_intended) {
        return;
    }
    const char *slash = strrchr(library, '/');
    const char *file = slash ? slash + 1 : library;
    const int is_debug = strcmp(kind, "debug") == 0;
    gdblood_sys_value_push_object(gdblood_sys_get_singleton((const uint8_t *)"GDExtensionManager", 18));
    void *manager = gdblood_value_take_box();
    gdblood_sys_value_push_object(gdblood_sys_get_singleton((const uint8_t *)"ProjectSettings", 15));
    void *settings = gdblood_value_take_box();
    void *extensions = gdblood_call_box(manager, "get_loaded_extensions", 0);
    const int64_t count = gdblood_size_of(extensions);
    for (int64_t i = 0; i < count; ++i) {
        void *named = gdblood_sys_variant_index_box(extensions, i);
        gdblood_value_push_copy(named);
        void *on_disk = gdblood_call_box(settings, "globalize_path", 1);
        char path[4096] = {0};
        gdblood_sys_variant_to_utf8_copy(on_disk, (uint8_t *)path, sizeof(path) - 1);
        if (gdblood_wanted_kinds(path, file) == (is_debug ? 2 : 1)) {
            const char *name = strrchr(path, '/');
            char text[2 * sizeof(path)];
            snprintf(text, sizeof(text), "gdblood: %s is a %s build, but %s names it for %s", file, kind,
                name ? name + 1 : path, is_debug ? "release" : "debug");
            gdblood_sys_print((const uint8_t *)text, strlen(text));
        }
        gdblood_sys_variant_box_free(on_disk);
        gdblood_sys_variant_box_free(named);
    }
    gdblood_sys_variant_box_free(extensions);
    gdblood_sys_variant_box_free(settings);
    gdblood_sys_variant_box_free(manager);
}

// Tells whoever started the game which build Godot has loaded. That can be another than was asked for: an old library may
// lie at the path, or the project may name one file for both. The C of a debug build is compiled without optimization.
//
// `check` and `play` read `gdblood_build` of `Engine`, and `run` has it printed.
static void gdblood_offer_scripts(void);
static void gdblood_withdraw_scripts(void);
static void gdblood_tell_kind(void) {
    gdblood_offer_scripts();
#ifdef __OPTIMIZE__
    const char *kind = "release";
#else
    const char *kind = "debug";
#endif
    gdblood_variant_t value = {{0}};
    gdblood_variant_t ignored = {{0}};
    gdblood_sys_string_set_variant(&value, (const uint8_t *)kind, strlen(kind));
    gdblood_call_engine_meta("gdblood_build", "set_meta", &value, &ignored);
    gdblood_destroy_variant_safe(&ignored);
    gdblood_destroy_variant_safe(&value);
    const char *said = getenv("GDBLOOD_SAY_BUILD");
    if (said && strcmp(said, "1") == 0 && !gdblood_is_editor()) {
        char text[32];
        snprintf(text, sizeof(text), "gdblood: %s build", kind);
        gdblood_sys_print((const uint8_t *)text, strlen(text));
    }
    gdblood_say_wrong_kind(kind);
}

// `running` is a thread's `g_frame`.
static const char *gdblood_running_class(const void *running) {
    const gdblood_frame_t *frame = *(gdblood_frame_t *const *)running;
    return frame && frame->class_id > 0 && frame->class_id < GDBLOOD_MAX_CLASSES ? g_classes[frame->class_id].name : NULL;
}

// Has a crash written into Godot's log.
static void gdblood_watch_for_crashes(void) {
    if (!gdblood_author_build() || gdblood_is_editor()) {
        return;
    }
    gdblood_variant_t settings;
    gdblood_variant_t text = {{0}};
    gdblood_variant_t setting = {{0}};
    gdblood_variant_t path = {{0}};
    gdblood_variant_from_object(&settings, gdblood_find_singleton((const uint8_t *)"ProjectSettings", 15));
    gdblood_sys_string_set_variant(&text, (const uint8_t *)"debug/file_logging/log_path", 27);
    gdblood_variant_call(&settings, "get_setting", &text, &setting);
    gdblood_variant_call(&settings, "globalize_path", &setting, &path);
    char log[4096];
    const int64_t length = gdblood_sys_variant_to_utf8_copy(&path, (uint8_t *)log, sizeof(log) - 1);
    log[length > 0 && length < (int64_t)sizeof(log) ? length : 0] = '\0';
    gdblood_crash_log_open(log, gdblood_running_class, gdblood_class_exists((const uint8_t *)"CSharpScript", 12));
    // Godot's main thread, whose crashes are worth a line even before any code of the author's has run.
    gdblood_crash_log_add_thread(&g_frame);
    gdblood_destroy_variant_safe(&path);
    gdblood_destroy_variant_safe(&setting);
    gdblood_destroy_variant_safe(&text);
    gdblood_destroy_variant_safe(&settings);
}

// Gives back what this build needs no more, once another one has its objects.
static void gdblood_free_unused_blocks(void) {
    for (uint32_t i = 0; i < GDBLOOD_MAX_BLOCKS; ++i) {
        gdblood_lock(&g_blocks_lock);
        const uint8_t is_last = i >= g_block_count;
        gdblood_block_t *block = is_last ? NULL : g_blocks[i];
        if (block && block->live == 0) {
            gdblood_forget_block(block);
        } else {
            block = NULL;
        }
        gdblood_unlock(&g_blocks_lock);
        if (is_last) {
            return;
        }
        if (block) {
            gdblood_free_block(block);
        }
    }
}

// ---------------------------------------------------------------------------
// Looking at a running game
//
// `gdblood play` starts a game with GDBLOOD_INSPECT=1. Then `object.get("gdblood_fields")` is a dictionary
// with every field of a Blood object, exported or not; `object.get("gdblood_field:<name>")` serializes only
// that one field (or `{}` if there is none); `object.get("gdblood_field_names")` lists the field names without
// serializing any value; `object.get("gdblood_state_version")` is an integer that changes whenever the object's
// state is written. `gdblood_run_7` is how far the job with the number 7 is, or null once it has ended.
// `gdblood_called` names every member that Godot has called, of any class: "Boat._ready Boat.hit". Only a debug
// build, which Blood compiles without optimization, has any of this: what an author exports has no way to read
// its fields, and no `_play_` methods.
// ---------------------------------------------------------------------------

#ifndef __OPTIMIZE__

// Debug-only structured decision/event ring buffer. Zero heap allocation on write,
// guarded by g_trace_lock so concurrent writes from threads are race-free, and
// compiled completely out in optimized (release) builds.
#define GDBLOOD_TRACE_CAPACITY 512u
#define GDBLOOD_TRACE_TAG_BYTES 48u
#define GDBLOOD_TRACE_DECISION_BYTES 48u
#define GDBLOOD_TRACE_MSG_BYTES 192u

typedef struct {
    uint64_t seq;
    uint64_t time_us;
    int64_t actor;
    uint8_t is_decision;
    uint8_t tag_len;
    uint8_t decision_len;
    uint8_t msg_len;
    char tag[GDBLOOD_TRACE_TAG_BYTES];
    char decision[GDBLOOD_TRACE_DECISION_BYTES];
    char msg[GDBLOOD_TRACE_MSG_BYTES];
} gdblood_trace_entry_t;

static atomic_flag g_trace_lock = ATOMIC_FLAG_INIT;
static gdblood_trace_entry_t g_trace_ring[GDBLOOD_TRACE_CAPACITY];
static uint64_t g_trace_seq;
static uint32_t g_trace_head;
static uint32_t g_trace_count;
static uint64_t g_trace_dropped;

static uint64_t gdblood_trace_now_us(void) {
#ifdef _WIN32
    return (uint64_t)GetTickCount64() * 1000u;
#else
    struct timespec ts;
    if (clock_gettime(CLOCK_MONOTONIC, &ts) == 0) {
        return (uint64_t)ts.tv_sec * 1000000u + (uint64_t)(ts.tv_nsec / 1000);
    }
    return 0;
#endif
}

static uint8_t gdblood_trace_copy_str(char *dst, size_t cap, const uint8_t *src, size_t len) {
    if (cap == 0) {
        return 0;
    }
    if (!src || len == 0) {
        dst[0] = '\0';
        return 0;
    }
    size_t n = len < cap - 1 ? len : cap - 1;
    if (n < len) {
        // Walk back past UTF-8 continuation bytes so multi-byte codepoints are never split.
        while (n > 0 && (src[n] & 0xC0u) == 0x80u) {
            --n;
        }
    }
    if (n > 0) {
        memcpy(dst, src, n);
    }
    dst[n] = '\0';
    return (uint8_t)n;
}

static void gdblood_trace_append(
    const uint8_t *tag, size_t tag_len, int64_t actor, uint8_t is_decision,
    const uint8_t *decision, size_t decision_len, const uint8_t *msg, size_t msg_len) {
    const uint64_t now_us = gdblood_trace_now_us();
    gdblood_lock(&g_trace_lock);
    gdblood_trace_entry_t *slot = &g_trace_ring[g_trace_head];
    slot->seq = ++g_trace_seq;
    slot->time_us = now_us;
    slot->actor = actor;
    slot->is_decision = is_decision;
    slot->tag_len = gdblood_trace_copy_str(slot->tag, sizeof(slot->tag), tag, tag_len);
    slot->decision_len = gdblood_trace_copy_str(slot->decision, sizeof(slot->decision), decision, decision_len);
    slot->msg_len = gdblood_trace_copy_str(slot->msg, sizeof(slot->msg), msg, msg_len);
    g_trace_head = (g_trace_head + 1u) % GDBLOOD_TRACE_CAPACITY;
    if (g_trace_count < GDBLOOD_TRACE_CAPACITY) {
        g_trace_count++;
    } else {
        g_trace_dropped++;
    }
    gdblood_unlock(&g_trace_lock);
}

int32_t gdblood_sys_trace_enabled(void) {
    return 1;
}

void gdblood_sys_trace(const uint8_t *tag, size_t tag_len, int64_t actor, const uint8_t *msg, size_t msg_len) {
    gdblood_trace_append(tag, tag_len, actor, 0, NULL, 0, msg, msg_len);
}

void gdblood_sys_trace_decision(
    const uint8_t *tag, size_t tag_len, int64_t actor,
    const uint8_t *decision, size_t decision_len,
    const uint8_t *detail, size_t detail_len) {
    gdblood_trace_append(tag, tag_len, actor, 1, decision, decision_len, detail, detail_len);
}

uint64_t gdblood_sys_trace_count(void) {
    gdblood_lock(&g_trace_lock);
    const uint64_t count = g_trace_count;
    gdblood_unlock(&g_trace_lock);
    return count;
}

uint64_t gdblood_sys_trace_dropped(void) {
    gdblood_lock(&g_trace_lock);
    const uint64_t dropped = g_trace_dropped;
    gdblood_unlock(&g_trace_lock);
    return dropped;
}

void gdblood_sys_trace_clear(void) {
    gdblood_lock(&g_trace_lock);
    g_trace_head = 0;
    g_trace_count = 0;
    g_trace_dropped = 0;
    g_trace_seq = 0;
    gdblood_unlock(&g_trace_lock);
}

typedef struct {
    char *buf;
    size_t cap;
    size_t len;
} gdblood_json_writer_t;

static void gdblood_json_put_char(gdblood_json_writer_t *w, char ch) {
    if (w->buf && w->len < w->cap) {
        w->buf[w->len] = ch;
    }
    w->len++;
}

static void gdblood_json_put_raw(gdblood_json_writer_t *w, const char *s) {
    while (*s) {
        gdblood_json_put_char(w, *s++);
    }
}

static void gdblood_json_put_str(gdblood_json_writer_t *w, const char *s, size_t len) {
    gdblood_json_put_char(w, '"');
    for (size_t i = 0; i < len; ++i) {
        unsigned char c = (unsigned char)s[i];
        if (c == '"') {
            gdblood_json_put_raw(w, "\\\"");
        } else if (c == '\\') {
            gdblood_json_put_raw(w, "\\\\");
        } else if (c == '\b') {
            gdblood_json_put_raw(w, "\\b");
        } else if (c == '\f') {
            gdblood_json_put_raw(w, "\\f");
        } else if (c == '\n') {
            gdblood_json_put_raw(w, "\\n");
        } else if (c == '\r') {
            gdblood_json_put_raw(w, "\\r");
        } else if (c == '\t') {
            gdblood_json_put_raw(w, "\\t");
        } else if (c < 0x20u) {
            char esc[8];
            snprintf(esc, sizeof(esc), "\\u%04x", (unsigned)c);
            gdblood_json_put_raw(w, esc);
        } else {
            gdblood_json_put_char(w, (char)c);
        }
    }
    gdblood_json_put_char(w, '"');
}

static size_t gdblood_trace_format_snapshot(
    const gdblood_trace_entry_t *entries, uint32_t count, uint64_t dropped, char *buf, size_t cap) {
    gdblood_json_writer_t w = {buf, cap, 0};
    char num[128];
    snprintf(num, sizeof(num), "{\"capacity\":%u,\"dropped\":%llu,\"entries\":[",
        (unsigned)GDBLOOD_TRACE_CAPACITY, (unsigned long long)dropped);
    gdblood_json_put_raw(&w, num);
    for (uint32_t i = 0; i < count; ++i) {
        const gdblood_trace_entry_t *e = &entries[i];
        if (i > 0) {
            gdblood_json_put_char(&w, ',');
        }
        snprintf(num, sizeof(num), "{\"seq\":%llu,\"time_us\":%llu,\"actor\":%lld,\"tag\":",
            (unsigned long long)e->seq, (unsigned long long)e->time_us, (long long)e->actor);
        gdblood_json_put_raw(&w, num);
        gdblood_json_put_str(&w, e->tag, e->tag_len);
        if (e->is_decision) {
            gdblood_json_put_raw(&w, ",\"decision\":");
            gdblood_json_put_str(&w, e->decision, e->decision_len);
        }
        gdblood_json_put_raw(&w, ",\"msg\":");
        gdblood_json_put_str(&w, e->msg, e->msg_len);
        gdblood_json_put_char(&w, '}');
    }
    gdblood_json_put_raw(&w, "]}");
    return w.len;
}

static uint32_t gdblood_trace_snapshot(gdblood_trace_entry_t *out, uint64_t *dropped_out) {
    gdblood_lock(&g_trace_lock);
    const uint32_t count = g_trace_count;
    const uint32_t start = (g_trace_head + GDBLOOD_TRACE_CAPACITY - count) % GDBLOOD_TRACE_CAPACITY;
    for (uint32_t i = 0; i < count; ++i) {
        out[i] = g_trace_ring[(start + i) % GDBLOOD_TRACE_CAPACITY];
    }
    *dropped_out = g_trace_dropped;
    gdblood_unlock(&g_trace_lock);
    return count;
}

int64_t gdblood_sys_trace_dump_json(uint8_t *out_buf, size_t max_len) {
    gdblood_trace_entry_t *snap = (gdblood_trace_entry_t *)malloc(GDBLOOD_TRACE_CAPACITY * sizeof(*snap));
    if (!snap) {
        return 0;
    }
    uint64_t dropped = 0;
    const uint32_t count = gdblood_trace_snapshot(snap, &dropped);
    const size_t total = gdblood_trace_format_snapshot(snap, count, dropped, (char *)out_buf, max_len);
    free(snap);
    return (int64_t)total;
}

static void gdblood_list_trace(void *ret) {
    gdblood_trace_entry_t *snap = (gdblood_trace_entry_t *)malloc(GDBLOOD_TRACE_CAPACITY * sizeof(*snap));
    if (!snap) {
        g_rt.variant_new_nil(ret);
        return;
    }
    uint64_t dropped = 0;
    const uint32_t count = gdblood_trace_snapshot(snap, &dropped);
    const size_t total = gdblood_trace_format_snapshot(snap, count, dropped, NULL, 0);
    char *json = (char *)malloc(total + 1);
    if (!json) {
        free(snap);
        g_rt.variant_new_nil(ret);
        return;
    }
    gdblood_trace_format_snapshot(snap, count, dropped, json, total);
    json[total] = '\0';
    gdblood_sys_string_set_variant(ret, (const uint8_t *)json, total);
    free(json);
    free(snap);
}

// Null if there were too many.
static void gdblood_list_called(void *ret) {
    const size_t size = g_called_count * 2 * GDBLOOD_MAX_NAME_BYTES + 1;
    char *text = g_called_count + 1 < GDBLOOD_CALLED_SLOTS ? (char *)malloc(size) : NULL;
    if (!text) {
        g_rt.variant_new_nil(ret);
        return;
    }
    size_t used = 0;
    text[0] = '\0';
    for (size_t i = 0; i < GDBLOOD_CALLED_SLOTS; ++i) {
        const int64_t class_id = g_called[i].class_id;
        const char *class_name = class_id > 0 && class_id < GDBLOOD_MAX_CLASSES ? g_classes[class_id].name : NULL;
        if (!class_name) {
            continue;
        }
        char *member = gdblood_member_text(class_id, g_called[i].member);
        const int wrote = snprintf(text + used, size - used, used ? " %s.%s" : "%s.%s", class_name, member ? member : "");
        free(member);
        if (wrote < 0 || (size_t)wrote >= size - used) {
            break;
        }
        used += (size_t)wrote;
    }
    gdblood_sys_string_set_variant(ret, (const uint8_t *)text, used);
    free(text);
}

static uint8_t gdblood_blood_inspect(void *instance_ptr, const void *name, void *ret) {
    gdblood_instance_t *instance = (gdblood_instance_t *)instance_ptr;
    if (!g_allows_inspection || !g_is_main_thread || g_inspected || !gdblood_can_serve(instance)) {
        return 0;
    }
    char asked[GDBLOOD_MAX_NAME_BYTES + 24];
    const int64_t length = gdblood_sys_string_name_to_utf8_len(name);
    if (length < 8 || length >= (int64_t)sizeof(asked)) {
        return 0;
    }
    gdblood_sys_string_name_to_utf8_copy(name, (uint8_t *)asked, (size_t)length);
    asked[length] = '\0';
    if (strncmp(asked, "gdblood_run_", 12) == 0) {
        const uint64_t run = strtoull(asked + 12, NULL, 10);
        if (gdblood_sys_job_is_running(run)) {
            gdblood_sys_variant_from_f64(ret, gdblood_sys_job_progress(run));
        } else {
            g_rt.variant_new_nil(ret);
        }
        return 1;
    }
    if (strcmp(asked, "gdblood_called") == 0) {
        gdblood_list_called(ret);
        return 1;
    }
    if (strcmp(asked, "gdblood_trace") == 0) {
        gdblood_list_trace(ret);
        return 1;
    }
    if (strcmp(asked, "gdblood_trace_clear") == 0) {
        gdblood_sys_trace_clear();
        gdblood_sys_variant_from_bool(ret, 1);
        return 1;
    }
    uint8_t mode = 0;
    const char *field = NULL;
    size_t field_len = 0;
    if (strcmp(asked, "gdblood_fields") == 0) {
        mode = GDBLOOD_STATE_IS_READ;
    } else if (strcmp(asked, "gdblood_state_version") == 0) {
        mode = GDBLOOD_STATE_IS_VERSION;
    } else if (strcmp(asked, "gdblood_field_names") == 0) {
        mode = GDBLOOD_STATE_IS_FIELD_NAMES;
    } else if (strncmp(asked, "gdblood_field:", 14) == 0) {
        field = asked + 14;
        field_len = (size_t)(length - 14);
        if (field_len == 0 || field_len >= GDBLOOD_MAX_NAME_BYTES || (field_len == 1 && field[0] == '*')) {
            return 0;
        }
        mode = GDBLOOD_STATE_IS_FIELD;
    } else {
        return 0;
    }
    gdblood_frame_t frame = {0};
    frame.instance = instance;
    frame.ret = ret;
    g_inspected = instance;
    g_inspect_mode = mode;
    g_inspected_field_len = field_len;
    if (field_len > 0) {
        memcpy(g_inspected_field, field, field_len);
    }
    if (mode == GDBLOOD_STATE_IS_READ || mode == GDBLOOD_STATE_IS_FIELD) {
        gdblood_mend_before_saving(&instance->kept);
    }
    gdblood_run_frame(&frame, GDBLOOD_EVENT_FREE, instance->class_id, 0);
    g_inspected = NULL;
    g_inspect_mode = 0;
    g_inspected_field_len = 0;
    return 1;
}

static void gdblood_allow_inspection(void) {
    const char *asked = getenv("GDBLOOD_INSPECT");
    g_allows_inspection = asked && strcmp(asked, "1") == 0;
}

static uint8_t gdblood_can_inspect(void) {
    return g_allows_inspection;
}

#else

int32_t gdblood_sys_trace_enabled(void) {
    return 0;
}

void gdblood_sys_trace(const uint8_t *tag, size_t tag_len, int64_t actor, const uint8_t *msg, size_t msg_len) {
    (void)tag;
    (void)tag_len;
    (void)actor;
    (void)msg;
    (void)msg_len;
}

void gdblood_sys_trace_decision(
    const uint8_t *tag, size_t tag_len, int64_t actor,
    const uint8_t *decision, size_t decision_len,
    const uint8_t *detail, size_t detail_len) {
    (void)tag;
    (void)tag_len;
    (void)actor;
    (void)decision;
    (void)decision_len;
    (void)detail;
    (void)detail_len;
}

uint64_t gdblood_sys_trace_count(void) {
    return 0;
}

uint64_t gdblood_sys_trace_dropped(void) {
    return 0;
}

void gdblood_sys_trace_clear(void) {}

int64_t gdblood_sys_trace_dump_json(uint8_t *out_buf, size_t max_len) {
    (void)out_buf;
    (void)max_len;
    return 0;
}

static void gdblood_allow_inspection(void) {}

static uint8_t gdblood_can_inspect(void) {
    return 0;
}

#endif

static void gdblood_warn_of_script_classes(void);

static void gdblood_blood_init_level(int32_t level) {
    // A game that the editor's program runs has this level too.
    if (level == GDEXTENSION_INITIALIZATION_EDITOR && gdblood_is_editor()) {
        gdblood_add_class_docs();
    }
    if (level == GDEXTENSION_INITIALIZATION_SCENE) {
        g_is_main_thread = 1;
        gdblood_lower_new_threads();
        gdblood_resources_add_loader();
        gdblood_allow_inspection();
        gdblood_sys_trace_clear();
        gdblood_print_build();
        gdblood_tell_kind();
        gdblood_watch_for_crashes();
        gdblood_add_language();
        gdblood_add_waker();
        // A property may hold a class that comes later in the list.
        gdblood_name_classes();
        gdblood_frame_t frame = {0};
        gdblood_run_frame(&frame, GDBLOOD_EVENT_LOAD, 0, 0);
        gdblood_warn_of_script_classes();
        gdblood_open_jobs();
        gdblood_take_saved_from_engine();
    }
}

static void gdblood_blood_deinit_level(int32_t level) {
    if (level != GDEXTENSION_INITIALIZATION_SCENE) {
        return;
    }
    g_is_main_thread = 1;
    gdblood_withdraw_scripts();
    gdblood_stop_jobs();
    gdblood_forget_saved();
    if (gdblood_can_reload() && gdblood_is_editor()) {
        gdblood_save_classes();
    }
    atomic_store(&g_build_phase, GDBLOOD_BUILD_LEAVES);
    // In a reload, Godot frees the struct of every object of a class as the class goes.
    gdblood_frame_t frame = {0};
    gdblood_run_frame(&frame, GDBLOOD_EVENT_UNLOAD, 0, 0);
    gdblood_end_stand_ins();
    if (g_has_saved) {
        gdblood_leave_saved_with_engine();
    }
    gdblood_print_notes(0);
    gdblood_references_release(&g_unloaded_references);
    gdblood_drop_frozen();
    gdblood_free_unused_blocks();
    int64_t live = gdblood_sys_live_instances();
    if (live > 0 && g_rt.print_warning) {
        char text[96];
        snprintf(text, sizeof(text), "%lld Blood object(s) were never freed", (long long)live);
        g_rt.print_warning(text, "gdblood", "gdextension_dispatch.c", 0, 0);
    }
    gdblood_forget_changes();
    gdblood_remove_language();
    gdblood_resources_remove_loader();
    // The names stay: another thread may still be in a method that reports an error with them.
}

// A struct of this class for `object`, or NULL after reporting why there is none.
static gdblood_instance_t *gdblood_new_instance(int64_t class_id, void *object) {
    GDBLOOD_TEST_RACE(GDBLOOD_RACE_TAKE);
    gdblood_instance_t *instance = gdblood_take_record();
    gdblood_block_t *block = instance ? gdblood_take_cell(class_id, instance) : NULL;
    if (instance && !block) {
        gdblood_give_record(instance);
        instance = NULL;
    }
    if (!instance) {
        gdblood_report_internal_error("no memory for another object of a Blood class", "gdblood");
        return NULL;
    }
    instance->object_id = gdblood_id_of(object);
    gdblood_frame_t frame = {0};
    frame.instance = instance;
    GDBLOOD_TEST_RACE(GDBLOOD_RACE_INIT);
    int64_t handle = gdblood_run_frame(&frame, GDBLOOD_EVENT_CREATE, class_id, 0);
    if (handle == 0) {
        gdblood_return_cell(block, instance->cell);
        gdblood_give_record(instance);
        return NULL;
    }
    if (!block->handle) {
        gdblood_publish_block(block, (uint64_t)handle);
    }
    instance->handle = (uint64_t)handle;
    instance->plain_slot = ((uint64_t)handle & GDBLOOD_PLAIN_HANDLE_BIT)
        ? gdblood_plain_lookup((uint64_t)handle, instance->cell) : NULL;
    instance->class_id = class_id;
    // The address before the id; see gdblood_find_callee.
    GDBLOOD_TEST_RACE(GDBLOOD_RACE_SET_ADDRESS);
    atomic_store_explicit(&instance->object, object, memory_order_release);
    GDBLOOD_TEST_RACE(GDBLOOD_RACE_SET_ID);
    atomic_store_explicit(&instance->live_id, instance->object_id, memory_order_release);
    atomic_fetch_add(&g_live_instances, 1);
    gdblood_begin_showing(instance);
    return instance;
}

// Lets gdblood_sys_object_state find the struct again. The record is freed with the object.
static void gdblood_bind_instance(void *object, gdblood_instance_t *instance) {
    static const GDExtensionInstanceBindingCallbacks no_callbacks = {NULL, NULL, NULL};
    g_rt.object_set_instance_binding(object, g_rt.library, instance, &no_callbacks);
}

static uint8_t gdblood_is_class_id(int64_t class_id) {
    return class_id > 0 && class_id < GDBLOOD_MAX_CLASSES && g_classes[class_id].name;
}

static void *gdblood_blood_create(int64_t class_id, uint8_t notify_postinitialize) {
    if (!gdblood_is_class_id(class_id)) {
        return NULL;
    }
    const gdblood_class_t *cls = &g_classes[class_id];
    void *object = gdblood_construct_object((const uint8_t *)cls->parent, cls->parent_len);
    if (!object) {
        return NULL;
    }
    gdblood_instance_t *instance = gdblood_new_instance(class_id, object);
    if (!instance) {
        g_rt.object_destroy(object);
        return NULL;
    }
    gdblood_sys_object_set_instance(object, (const uint8_t *)cls->name, cls->name_len, instance);
    gdblood_bind_instance(object, instance);
    if (notify_postinitialize) {
        gdblood_notify_created(object);
    }
    return object;
}

// Godot asks for a struct for each object that was open when the extension was reloaded.
static GDExtensionClassInstancePtr gdblood_blood_recreate(void *class_userdata, GDExtensionObjectPtr object) {
    const int64_t class_id = (int64_t)(intptr_t)class_userdata;
    gdblood_instance_t *instance = gdblood_is_class_id(class_id) ? gdblood_new_instance(class_id, object) : NULL;
    if (!instance) {
        return NULL;
    }
    gdblood_bind_instance(object, instance);
    gdblood_start_waiting(instance);
    atomic_store(&g_build_phase, GDBLOOD_BUILD_WAITS);
    return instance;
}

static void gdblood_blood_free(int64_t class_id, void *instance_ptr) {
    gdblood_instance_t *instance = (gdblood_instance_t *)instance_ptr;
    if (!instance) {
        return;
    }
    if (atomic_load(&instance->waiting)) {
        gdblood_leave_waiting_list(instance);
    }
    instance->shows = GDBLOOD_SHOWS_NOTHING;
    GDBLOOD_TEST_RACE(GDBLOOD_RACE_CLEAR_ID);
    atomic_store(&instance->live_id, 0);
    gdblood_frame_t frame = {0};
    frame.instance = instance;
    if (atomic_load(&g_build_phase) == GDBLOOD_BUILD_LEAVES) {
        gdblood_mend_before_saving(&instance->kept);
    }
    gdblood_run_frame(&frame, GDBLOOD_EVENT_FREE, class_id, 0);
    gdblood_free_steps(instance);
    gdblood_references_t kept = instance->kept;
    memset(&instance->kept, 0, sizeof(instance->kept));
    atomic_fetch_sub(&g_live_instances, 1);
    if (atomic_load(&g_build_phase) == GDBLOOD_BUILD_LEAVES && g_is_main_thread) {
        // The object lives on. Another thread may be in one of its methods, which still needs the
        // record. And Godot is going through the objects of this class: a reference let go now
        // could free one of them under it.
        for (size_t i = 0; i < kept.count; ++i) {
            gdblood_references_add(&g_unloaded_references, kept.items[i]);
        }
        free(kept.items);
        atomic_store(&instance->gone, 1);
        gdblood_return_cell(g_blocks[instance->cell >> GDBLOOD_CELL_INDEX_BITS], instance->cell);
        return;
    }
    gdblood_hold_keepers(&kept);
    gdblood_references_release(&kept);
    // A method can free its own object; its frame must not touch the record afterwards.
    for (gdblood_frame_t *outer = g_frame; outer; outer = outer->prev) {
        if (outer->instance == instance) {
            outer->instance = NULL;
        }
    }
    gdblood_return_cell(g_blocks[instance->cell >> GDBLOOD_CELL_INDEX_BITS], instance->cell);
    GDBLOOD_TEST_RACE(GDBLOOD_RACE_GIVE);
    gdblood_give_record(instance);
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

GDBLOOD_COLD void gdblood_finish_fast_f64_trap(gdblood_instance_t *instance, int64_t real_member) {
    gdblood_frame_t frame = {0};
    frame.event = GDBLOOD_EVENT_CALL;
    frame.class_id = instance->class_id;
    frame.member = real_member;
    frame.instance = instance;
    frame.object_id = instance->object_id;
    frame.traps_before = gdblood_trap_count();
    gdblood_end_after_trap(&frame, g_held_count, g_values.count);
    if (g_frame) {
        g_frame->traps_before = gdblood_trap_count();
    }
    atomic_store(&g_states_need_mending, 1);
    gdblood_mend_states();
}

// Fast path for pure plain-state `_process(mut s, delta)` and `_physics_process(mut s, delta)`:
// bypasses `gdblood_frame_t` setup, 11-service `provide`, `frame_arg_f64`, and `state_hold`/`state_release`.
// Returns 1 if handled (including traps), or 0 to fall back to the full `gdblood_run_frame` path.
static uint8_t gdblood_call_fast_f64(gdblood_instance_t *instance, int64_t real_member, double delta) {
    if (!gdblood_dispatch_tick || gdblood_is_stack_full(g_stack_floor)) {
        return 0;
    }
#ifndef __OPTIMIZE__
    gdblood_note_called(instance->class_id, real_member);
#endif
    const uint8_t is_elsewhere = !g_frame && !g_is_main_thread;
    if (GDBLOOD_UNLIKELY(is_elsewhere)) {
        atomic_fetch_add(&g_callbacks_elsewhere, 1);
    }
    gdblood_stack_forget_trap();
    int64_t status = -1;
    gdblood_plain_cell_t *plain_slot = NULL;
    uint64_t plain_words[GDBLOOD_PLAIN_MAX_WORDS];
    uint8_t plain_wc = 0;
    uint64_t plain_ver = 0;
    if (GDBLOOD_LIKELY((instance->handle & GDBLOOD_PLAIN_HANDLE_BIT) != 0)) {
        plain_slot = instance->plain_slot;
        if (GDBLOOD_UNLIKELY(!plain_slot)) {
            plain_slot = gdblood_plain_lookup(instance->handle, instance->cell);
            if (!plain_slot) {
                if (GDBLOOD_UNLIKELY(is_elsewhere)) {
                    atomic_fetch_sub(&g_callbacks_elsewhere, 1);
                }
                return 0;
            }
            instance->plain_slot = plain_slot;
        }
        // Wait-free seqlock snapshot of the plain state before calling Blood (zero atomic RMW on load).
        uint8_t loaded = 0;
        for (;;) {
            const uint64_t s1 = atomic_load_explicit(&plain_slot->seq, memory_order_acquire);
            if (GDBLOOD_UNLIKELY((s1 & 1u) != 0)) {
                gdblood_yield();
                continue;
            }
            const uint64_t owner = atomic_load_explicit(&plain_slot->owner, memory_order_relaxed);
            const uint64_t editor = atomic_load_explicit(&plain_slot->editor, memory_order_relaxed);
            const uint8_t has_plain = atomic_load_explicit(&plain_slot->has_plain, memory_order_relaxed);
            const uint8_t wc = atomic_load_explicit(&plain_slot->word_count, memory_order_relaxed);
            plain_ver = atomic_load_explicit(&plain_slot->version, memory_order_relaxed);
            if (GDBLOOD_UNLIKELY(owner != instance->object_id || editor != 0 || !has_plain || wc == 0 || wc > GDBLOOD_PLAIN_MAX_WORDS)) {
                atomic_thread_fence(memory_order_acquire);
                if (atomic_load_explicit(&plain_slot->seq, memory_order_relaxed) != s1) {
                    continue;
                }
                break;
            }
            plain_wc = wc;
            for (uint8_t i = 0; i < wc; ++i) {
                plain_words[i] = atomic_load_explicit(&plain_slot->words[i], memory_order_relaxed);
            }
            atomic_thread_fence(memory_order_acquire);
            if (GDBLOOD_LIKELY(atomic_load_explicit(&plain_slot->seq, memory_order_relaxed) == s1)) {
                loaded = 1;
                break;
            }
        }
        if (GDBLOOD_UNLIKELY(!loaded)) {
            if (GDBLOOD_UNLIKELY(is_elsewhere)) {
                atomic_fetch_sub(&g_callbacks_elsewhere, 1);
            }
            return 0;
        }
        status = gdblood_dispatch_tick(
            instance->class_id, real_member, instance->handle, instance->object_id, instance->cell, delta,
            plain_words, plain_wc);
    } else {
        status = gdblood_dispatch_tick(
            instance->class_id, real_member, instance->handle, instance->object_id, instance->cell, delta, NULL, 0);
    }
    // Blood @export returns 0 on trap; non-zero status (3 = slab commit, 1 = shown changed, 2 = shown unchanged)
    // guarantees no trap occurred, skipping the external blood_cdylib_last_trap() check on the hot path.
    const uint8_t has_trapped = GDBLOOD_UNLIKELY(status == 0)
        && blood_cdylib_last_trap && blood_last_trap_msg && blood_cdylib_last_trap();
    if (GDBLOOD_UNLIKELY(has_trapped)) {
        atomic_fetch_add(&g_errors, 1);
    }
    if (GDBLOOD_UNLIKELY(is_elsewhere)) {
        atomic_fetch_sub(&g_callbacks_elsewhere, 1);
    }
    if (GDBLOOD_UNLIKELY(has_trapped)) {
        gdblood_finish_fast_f64_trap(instance, real_member);
        return 1;
    }
    if (GDBLOOD_UNLIKELY(status < 0)) {
        return 0;
    }
    if (GDBLOOD_LIKELY(plain_slot != NULL) && status != 2) {
        uint64_t expected = 0u;
        uint8_t committed = 0u;
        if (GDBLOOD_LIKELY(atomic_compare_exchange_strong_explicit(
                &plain_slot->editor, &expected, GDBLOOD_PLAIN_LOCK_BIT,
                memory_order_acquire, memory_order_relaxed))) {
            const uint8_t still_ok = atomic_load_explicit(&plain_slot->owner, memory_order_relaxed) == instance->object_id
                && atomic_load_explicit(&plain_slot->has_plain, memory_order_relaxed) != 0
                && atomic_load_explicit(&plain_slot->version, memory_order_relaxed) == plain_ver;
            if (GDBLOOD_LIKELY(still_ok)) {
                const uint64_t s = atomic_load_explicit(&plain_slot->seq, memory_order_relaxed);
                atomic_store_explicit(&plain_slot->seq, s + 1u, memory_order_relaxed);
                atomic_thread_fence(memory_order_release);
                for (uint8_t i = 0; i < plain_wc; ++i) {
                    atomic_store_explicit(&plain_slot->words[i], plain_words[i], memory_order_relaxed);
                }
                atomic_store_explicit(&plain_slot->version, plain_ver + 1u, memory_order_relaxed);
                atomic_store_explicit(&plain_slot->seq, s + 2u, memory_order_release);
                committed = 1u;
            }
            atomic_store_explicit(&plain_slot->editor, 0u, memory_order_release);
        }
        if (GDBLOOD_UNLIKELY(!committed)) {
            return 0;
        }
    }
    if (status == 1) {
        const gdblood_class_t *cls = &g_classes[instance->class_id];
        if (cls->changed_member != 0 && !cls->is_dormant) {
            atomic_fetch_add(&instance->changes, 1);
            gdblood_list_change(instance);
        }
    }
    return 1;
}

static void gdblood_blood_call_virtual(
    GDExtensionClassInstancePtr instance_ptr, GDExtensionConstStringNamePtr name,
    void *member, const GDExtensionConstTypePtr *args, GDExtensionTypePtr ret) {
    (void)name;
    gdblood_instance_t *instance = (gdblood_instance_t *)instance_ptr;
    if (!gdblood_can_serve(instance)) {
        return;
    }
    uintptr_t raw_member = (uintptr_t)member;
    if (GDBLOOD_LIKELY((raw_member & GDBLOOD_VIRTUAL_FAST_F64_BIT) != 0)) {
        const int64_t real_member = (int64_t)(raw_member & ~GDBLOOD_VIRTUAL_FAST_F64_BIT);
        const double delta = (args && args[0]) ? *(const double *)args[0] : 0.0;
        if (GDBLOOD_LIKELY(gdblood_call_fast_f64(instance, real_member, delta))) {
            return;
        }
        raw_member = (uintptr_t)real_member;
    }
    gdblood_frame_t frame = {0};
    frame.instance = instance;
    frame.args = (const void *const *)args;
    frame.arg_count = GDBLOOD_MAX_STAGED_ARGS;  // Godot does not say; the virtual's hash fixes it.
    frame.typed = 1;
    frame.ret = ret;
    gdblood_run_frame(&frame, GDBLOOD_EVENT_CALL, instance->class_id, (int64_t)raw_member);
}

// `Node.NOTIFICATION_POST_ENTER_TREE`. Godot runs `_ready` before it tells an extension of `NOTIFICATION_READY`, so
// this is the last word before it. The nodes below are ready by then.
#define GDBLOOD_NOTIFICATION_POST_ENTER_TREE 27
#define GDBLOOD_NOTIFICATION_READY 13

static void gdblood_blood_notification(void *instance_ptr, int32_t what, uint8_t reversed) {
    (void)reversed;
    gdblood_instance_t *instance = (gdblood_instance_t *)instance_ptr;
    if (!gdblood_can_serve(instance)) {
        return;
    }
    // Every object gets many of these, so a class that does not listen costs no Blood call.
    const gdblood_class_t *cls = &g_classes[instance->class_id];
    if (what == GDBLOOD_NOTIFICATION_POST_ENTER_TREE && cls->scene_places && !cls->is_dormant) {
        gdblood_frame_t fill = {0};
        fill.instance = instance;
        gdblood_run_frame(&fill, GDBLOOD_EVENT_FILL, instance->class_id, 0);
    }
    if (what == GDBLOOD_NOTIFICATION_READY && instance->shows) {
        // The list may have been gone through before the object was ready.
        gdblood_list_change(instance);
    }
    const int64_t member = cls->notification_member;
    // The editor makes one object of a dormant class, to read the default values of its properties.
    if (member == 0 || cls->is_dormant) {
        return;
    }
    const int64_t code = what;
    const void *args[1] = {&code};
    gdblood_frame_t frame = {0};
    frame.instance = instance;
    frame.args = args;
    frame.arg_count = 1;
    frame.typed = 1;
    gdblood_run_frame(&frame, GDBLOOD_EVENT_CALL, instance->class_id, member);
}

void gdblood_sys_set_scene_places(int64_t class_id, const uint8_t *places, size_t places_len) {
    if (class_id > 0 && class_id < GDBLOOD_MAX_CLASSES) {
        free(g_classes[class_id].scene_places);
        g_classes[class_id].scene_places = gdblood_dup_cstr(places, places_len);
    }
}

void *gdblood_sys_scene_places_box(void) {
    const char *places = g_frame && g_frame->instance ? g_classes[g_frame->instance->class_id].scene_places : NULL;
    if (!places) {
        return gdblood_box_new_nil();
    }
    gdblood_variant_t *box = gdblood_box_new();
    gdblood_sys_string_set_variant(box, (const uint8_t *)places, strlen(places));
    return box;
}

void gdblood_sys_listen_hook(int64_t class_id, int32_t hook, int64_t member) {
    if (class_id > 0 && class_id < GDBLOOD_MAX_CLASSES && hook >= 0 && hook < GDBLOOD_HOOK_COUNT) {
        g_classes[class_id].hook_members[hook] = member;
    }
}

// Runs the class's own answer to one of Godot's questions, with Variants in and out. Returns 0, and leaves
// `ret` alone, if the class has none. Godot asks often, so that costs no Blood call.
static uint8_t gdblood_run_hook(
    void *instance_ptr, int32_t hook, const gdblood_variant_t *args, int64_t arg_count, gdblood_variant_t *ret) {
    gdblood_instance_t *instance = (gdblood_instance_t *)instance_ptr;
    if (!instance) {
        return 0;
    }
    const gdblood_class_t *cls = &g_classes[instance->class_id];
    // The editor makes one object of a dormant class, to read the default values of its properties.
    if (cls->hook_members[hook] == 0 || cls->is_dormant || !gdblood_can_serve(instance)) {
        return 0;
    }
    const void *pointers[2] = {arg_count > 0 ? &args[0] : NULL, arg_count > 1 ? &args[1] : NULL};
    gdblood_frame_t frame = {0};
    frame.instance = instance;
    frame.args = pointers;
    frame.arg_count = arg_count;
    frame.ret = ret;
    g_rt.variant_new_nil(ret);
    gdblood_run_frame(&frame, GDBLOOD_EVENT_CALL, instance->class_id, cls->hook_members[hook]);
    return 1;
}

static void gdblood_note_property(
    const uint8_t *class_name, size_t class_len, const gdblood_string_name_t *property) {
    gdblood_class_t *cls = NULL;
    for (int64_t i = 1; i < GDBLOOD_MAX_CLASSES && g_classes[i].name && !cls; ++i) {
        if (g_classes[i].name_len == class_len && memcmp(g_classes[i].name, class_name, class_len) == 0) {
            cls = &g_classes[i];
        }
    }
    gdblood_string_name_t *grown = cls ? (gdblood_string_name_t *)realloc(
        cls->properties, (cls->property_count + 1) * sizeof(*grown)) : NULL;
    if (!grown) {
        return;
    }
    cls->properties = grown;
    gdblood_variant_t name = {{0}};
    gdblood_sys_variant_from_string_name(&name, property);
    memset(&grown[cls->property_count], 0, sizeof(*grown));
    gdblood_sys_variant_to_string_name(&name, &grown[cls->property_count]);
    gdblood_destroy_variant_safe(&name);
    cls->property_count++;
}

// Whether the class declares the property. Then `_get` and `_set` are not asked, as in GDScript, so that
// they can use `me.fields()` without coming back to themselves.
static uint8_t gdblood_declares(const void *instance_ptr, const void *name_sn) {
    const gdblood_class_t *cls = &g_classes[((const gdblood_instance_t *)instance_ptr)->class_id];
    for (size_t i = 0; i < cls->property_count; ++i) {
        // Godot has each StringName once.
        if (memcmp(&cls->properties[i], name_sn, sizeof(gdblood_string_name_t)) == 0) {
            return 1;
        }
    }
    return 0;
}

static uint8_t gdblood_has_hook(const void *instance_ptr, int32_t hook) {
    return instance_ptr && g_classes[((const gdblood_instance_t *)instance_ptr)->class_id].hook_members[hook] != 0;
}

// Asks a question about one property, whose answer is a list with the value or an empty one.
static uint8_t gdblood_ask_value(void *instance, int32_t hook, const void *name_sn, void *ret_var) {
    gdblood_variant_t name = {{0}};
    gdblood_variant_t answer = {{0}};
    gdblood_sys_variant_from_string_name(&name, name_sn);
    uint8_t found = 0;
    if (gdblood_run_hook(instance, hook, &name, 1, &answer)) {
        GDExtensionBool valid = 0;
        GDExtensionBool out_of_bounds = 1;
        gdblood_variant_t value = {{0}};
        if (gdblood_sys_variant_get_type(&answer) == GDEXTENSION_VARIANT_TYPE_ARRAY && gdblood_size_of(&answer) == 1) {
            g_rt.variant_get_indexed(&answer, 0, &value, &valid, &out_of_bounds);
            if (valid && !out_of_bounds) {
                gdblood_destroy_variant_safe((gdblood_variant_t *)ret_var);
                g_rt.variant_new_copy(ret_var, &value);
                found = 1;
            }
            gdblood_destroy_variant_safe(&value);
        }
        gdblood_destroy_variant_safe(&answer);
    }
    gdblood_destroy_variant_safe(&name);
    return found;
}

// The value that a property kept for open objects has in a new one, which is how Godot learns the default.
static uint8_t gdblood_get_dropped(const void *instance, const void *name_sn, void *ret_var) {
    gdblood_variant_t *dropped = g_classes[((const gdblood_instance_t *)instance)->class_id].dropped;
    if (!dropped) {
        return 0;
    }
    gdblood_variant_t key = {{0}};
    gdblood_sys_variant_from_string_name(&key, name_sn);
    const uint8_t found = gdblood_has_key(dropped, &key);
    if (found) {
        gdblood_variant_t *value = (gdblood_variant_t *)gdblood_sys_variant_key_box(dropped, &key);
        gdblood_destroy_variant_safe((gdblood_variant_t *)ret_var);
        g_rt.variant_new_copy(ret_var, value);
        gdblood_sys_variant_box_free(value);
    }
    gdblood_destroy_variant_safe(&key);
    return found;
}

static uint8_t gdblood_blood_get(void *instance, const void *name_sn, void *ret_var) {
#ifndef __OPTIMIZE__
    if (gdblood_blood_inspect(instance, name_sn, ret_var)) {
        return 1;
    }
#endif
    if (instance && gdblood_get_dropped(instance, name_sn, ret_var)) {
        return 1;
    }
    return gdblood_has_hook(instance, GDBLOOD_HOOK_GET) && !gdblood_declares(instance, name_sn) &&
        gdblood_ask_value(instance, GDBLOOD_HOOK_GET, name_sn, ret_var);
}

static uint8_t gdblood_blood_get_revert(void *instance, const void *name_sn, void *ret_var) {
    return gdblood_has_hook(instance, GDBLOOD_HOOK_GET_REVERT) &&
        gdblood_ask_value(instance, GDBLOOD_HOOK_GET_REVERT, name_sn, ret_var);
}

// Asks a question about one property that is answered with yes or no.
static uint8_t gdblood_ask_yes(void *instance, int32_t hook, const void *name_sn, const void *value_var) {
    gdblood_variant_t args[2] = {{{0}}};
    gdblood_variant_t answer = {{0}};
    gdblood_sys_variant_from_string_name(&args[0], name_sn);
    if (value_var) {
        g_rt.variant_new_copy(&args[1], value_var);
    }
    uint8_t yes = 0;
    if (gdblood_run_hook(instance, hook, args, value_var ? 2 : 1, &answer)) {
        yes = gdblood_sys_variant_to_bool(&answer) != 0;
        gdblood_destroy_variant_safe(&answer);
    }
    if (value_var) {
        gdblood_destroy_variant_safe(&args[1]);
    }
    gdblood_destroy_variant_safe(&args[0]);
    return yes;
}

static uint8_t gdblood_blood_set(void *instance, const void *name_sn, const void *value_var) {
    return gdblood_has_hook(instance, GDBLOOD_HOOK_SET) && !gdblood_declares(instance, name_sn) &&
        gdblood_ask_yes(instance, GDBLOOD_HOOK_SET, name_sn, value_var);
}

static uint8_t gdblood_blood_can_revert(void *instance, const void *name_sn) {
    return gdblood_has_hook(instance, GDBLOOD_HOOK_CAN_REVERT) &&
        gdblood_ask_yes(instance, GDBLOOD_HOOK_CAN_REVERT, name_sn, NULL);
}

static void gdblood_blood_to_string(void *instance, uint8_t *r_is_valid, void *out_string) {
    gdblood_variant_t text = {{0}};
    if (!gdblood_run_hook(instance, GDBLOOD_HOOK_TO_STRING, NULL, 0, &text)) {
        return;
    }
    // Godot hands over an empty String, which owns nothing.
    gdblood_sys_variant_to_string(&text, out_string);
    gdblood_destroy_variant_safe(&text);
    *r_is_valid = 1;
}

// The dictionary that `Object.get_property_list` has for a property.
static gdblood_variant_t gdblood_describe_property(const GDExtensionPropertyInfo *info) {
    gdblood_sys_value_push_text(GDEXTENSION_VARIANT_TYPE_STRING, (const uint8_t *)"name", 4);
    gdblood_sys_variant_from_string_name(gdblood_value_slot(), info->name);
    gdblood_sys_value_push_text(GDEXTENSION_VARIANT_TYPE_STRING, (const uint8_t *)"class_name", 10);
    gdblood_sys_variant_from_string_name(gdblood_value_slot(), info->class_name);
    gdblood_sys_value_push_text(GDEXTENSION_VARIANT_TYPE_STRING, (const uint8_t *)"type", 4);
    gdblood_sys_value_push_i64(info->type);
    gdblood_sys_value_push_text(GDEXTENSION_VARIANT_TYPE_STRING, (const uint8_t *)"hint", 4);
    gdblood_sys_value_push_i64(info->hint);
    gdblood_sys_value_push_text(GDEXTENSION_VARIANT_TYPE_STRING, (const uint8_t *)"hint_string", 11);
    gdblood_sys_variant_from_string(gdblood_value_slot(), info->hint_string);
    gdblood_sys_value_push_text(GDEXTENSION_VARIANT_TYPE_STRING, (const uint8_t *)"usage", 5);
    gdblood_sys_value_push_i64(info->usage);
    gdblood_sys_value_push_dictionary(6);
    return gdblood_value_pop();
}

static gdblood_variant_t *gdblood_field_box(const gdblood_variant_t *dictionary, const char *key) {
    gdblood_sys_value_push_text(GDEXTENSION_VARIANT_TYPE_STRING, (const uint8_t *)key, strlen(key));
    gdblood_variant_t name = gdblood_value_pop();
    gdblood_variant_t *box = (gdblood_variant_t *)gdblood_sys_variant_key_box(dictionary, &name);
    gdblood_destroy_variant_safe(&name);
    return box;
}

static int64_t gdblood_number_field(const gdblood_variant_t *dictionary, const char *key) {
    gdblood_variant_t *box = gdblood_field_box(dictionary, key);
    const int64_t number = gdblood_sys_variant_to_i64(box);
    gdblood_sys_variant_box_free(box);
    return number;
}

// Overwrites the description, but for the name, which is how Godot found the property.
static void gdblood_read_property(const gdblood_variant_t *dictionary, GDExtensionPropertyInfo *info) {
    info->type = (GDExtensionVariantType)gdblood_number_field(dictionary, "type");
    info->hint = (uint32_t)gdblood_number_field(dictionary, "hint");
    info->usage = (uint32_t)gdblood_number_field(dictionary, "usage");
    gdblood_variant_t *box = gdblood_field_box(dictionary, "class_name");
    gdblood_destroy_string_name_safe((gdblood_string_name_t *)info->class_name);
    gdblood_sys_variant_to_string_name(box, info->class_name);
    gdblood_sys_variant_box_free(box);
    box = gdblood_field_box(dictionary, "hint_string");
    gdblood_destroy_string_safe((gdblood_string_t *)info->hint_string);
    gdblood_sys_variant_to_string(box, info->hint_string);
    gdblood_sys_variant_box_free(box);
}

static GDExtensionBool gdblood_blood_validate_property(
    GDExtensionClassInstancePtr instance, GDExtensionPropertyInfo *info) {
    if (!gdblood_has_hook(instance, GDBLOOD_HOOK_VALIDATE_PROPERTY)) {
        return 0;
    }
    gdblood_variant_t property = gdblood_describe_property(info);
    gdblood_variant_t answer = {{0}};
    uint8_t changed = 0;
    if (gdblood_run_hook(instance, GDBLOOD_HOOK_VALIDATE_PROPERTY, &property, 1, &answer)) {
        // An empty one comes from a function that a mistake stopped.
        if (gdblood_sys_variant_get_type(&answer) == GDEXTENSION_VARIANT_TYPE_DICTIONARY && gdblood_size_of(&answer) == 6) {
            gdblood_read_property(&answer, info);
            changed = 1;
        }
        gdblood_destroy_variant_safe(&answer);
    }
    gdblood_destroy_variant_safe(&property);
    return changed;
}

// One property in the list that Godot gets, with what its description points to.
typedef struct {
    gdblood_string_name_t name;
    gdblood_string_name_t class_name;
    gdblood_string_t hint_string;
} gdblood_property_texts_t;

static const GDExtensionPropertyInfo *gdblood_blood_property_list(
    GDExtensionClassInstancePtr instance, uint32_t *r_count) {
    *r_count = 0;
    gdblood_variant_t list = {{0}};
    if (!gdblood_run_hook(instance, GDBLOOD_HOOK_PROPERTY_LIST, NULL, 0, &list)) {
        return NULL;
    }
    const int64_t count = gdblood_sys_variant_get_type(&list) == GDEXTENSION_VARIANT_TYPE_ARRAY ? gdblood_size_of(&list) : 0;
    // The texts follow the descriptions in one block.
    GDExtensionPropertyInfo *infos = count > 0
        ? (GDExtensionPropertyInfo *)calloc((size_t)count, sizeof(*infos) + sizeof(gdblood_property_texts_t)) : NULL;
    gdblood_property_texts_t *texts = infos ? (gdblood_property_texts_t *)(infos + count) : NULL;
    for (int64_t i = 0; infos && i < count; ++i) {
        gdblood_variant_t *property = (gdblood_variant_t *)gdblood_sys_variant_index_box(&list, i);
        gdblood_variant_t *name = gdblood_field_box(property, "name");
        gdblood_sys_variant_to_string_name(name, &texts[i].name);
        gdblood_sys_variant_box_free(name);
        infos[i].name = &texts[i].name;
        infos[i].class_name = &texts[i].class_name;
        infos[i].hint_string = &texts[i].hint_string;
        gdblood_read_property(property, &infos[i]);
        gdblood_sys_variant_box_free(property);
    }
    gdblood_destroy_variant_safe(&list);
    *r_count = infos ? (uint32_t)count : 0;
    return infos;
}

static void gdblood_blood_free_property_list(
    GDExtensionClassInstancePtr instance, const GDExtensionPropertyInfo *list, uint32_t count) {
    (void)instance;
    gdblood_property_texts_t *texts = (gdblood_property_texts_t *)(list + count);
    for (uint32_t i = 0; list && i < count; ++i) {
        gdblood_destroy_property_info(&texts[i].name, &texts[i].class_name, &texts[i].hint_string);
    }
    free((void *)list);
}

// A static function has no object to tell its class, so its number has both.
#define GDBLOOD_STATIC_MEMBER INT64_C(0x4000000000000000)

static uint8_t gdblood_is_static(int64_t tag) {
    return tag >= GDBLOOD_STATIC_MEMBER;
}

static int64_t gdblood_static_class(int64_t tag) {
    return (tag - GDBLOOD_STATIC_MEMBER) >> 32;
}

static int64_t gdblood_member_of(int64_t tag) {
    return gdblood_is_static(tag) ? (tag & INT64_C(0xffffffff)) : tag;
}

// Fills in who is called, or returns 0 if nobody can answer.
static uint8_t gdblood_find_called(
    gdblood_frame_t *frame, int64_t tag, void *instance_ptr, int64_t *class_id) {
    if (gdblood_is_static(tag)) {
        *class_id = gdblood_static_class(tag);
        return atomic_load_explicit(&g_build_phase, memory_order_acquire) != GDBLOOD_BUILD_LEAVES;
    }
    frame->instance = (gdblood_instance_t *)instance_ptr;
    if (!gdblood_can_serve(frame->instance)) {
        return 0;
    }
    *class_id = frame->instance->class_id;
    return 1;
}

static int32_t gdblood_blood_call(
    int64_t tag, void *instance_ptr, const void *const *args, int64_t arg_count, void *ret) {
    gdblood_frame_t frame = {0};
    int64_t class_id = 0;
    if (!gdblood_find_called(&frame, tag, instance_ptr, &class_id)) {
        return (int32_t)GDEXTENSION_CALL_ERROR_INSTANCE_IS_NULL;
    }
    frame.args = args;
    frame.arg_count = arg_count;
    frame.ret = ret;
    gdblood_run_frame(&frame, GDBLOOD_EVENT_CALL, class_id, gdblood_member_of(tag));
    return frame.error;
}

static void gdblood_blood_ptrcall(
    int64_t tag, void *instance_ptr, const void *const *args, void *ret) {
    gdblood_frame_t frame = {0};
    int64_t class_id = 0;
    if (!gdblood_find_called(&frame, tag, instance_ptr, &class_id)) {
        return;
    }
    frame.args = args;
    frame.arg_count = GDBLOOD_MAX_STAGED_ARGS;  // The caller checked the count against the signature.
    frame.typed = 1;
    frame.ret = ret;
    gdblood_run_frame(&frame, GDBLOOD_EVENT_CALL, class_id, gdblood_member_of(tag));
    // A typed call cannot return an error, so Godot would carry on with the zero result.
    if (frame.error != GDEXTENSION_CALL_OK) {
        char text[96];
        snprintf(text, sizeof(text), "argument %d does not fit the method's type, so the method did not run",
            (int)g_call_error_argument + 1);
        gdblood_report_in_frame(text, &frame);
    }
}

static void gdblood_report_build(const char *message) {
    gdblood_report_internal_error(message, "gdblood");
}

// Starts this build again, when Godot reloads and there is no new one to open. Other threads may be
// running its code, so what they read stays in place.
static void gdblood_start_again(void *r_initialization) {
    atomic_store(&g_build_phase, GDBLOOD_BUILD_RUNS);
    GDExtensionInitialization *init = (GDExtensionInitialization *)r_initialization;
    init->minimum_initialization_level = GDEXTENSION_INITIALIZATION_SCENE;
    init->userdata = NULL;
    init->initialize = gdblood_trampoline_init;
    init->deinitialize = gdblood_trampoline_deinit;
}

// Embedded ownership sentinel recognized by gdblood when `.made-from` is missing or mismatched.
// Kept alive across `-fdata-sections -Wl,--gc-sections`, `-Wl,-dead_strip`, LTO, and `strip`
// via an exported accessor and a volatile anchor referenced from `gdblood_sys_library_init`.
#if defined(_WIN32)
#define GDBLOOD_MARKER_EXPORT __declspec(dllexport)
#if defined(_MSC_VER)
#pragma comment(linker, "/export:gdblood_owned_marker")
#endif
#elif defined(__GNUC__) || defined(__clang__)
#define GDBLOOD_MARKER_EXPORT __attribute__((visibility("default"), used))
#else
#define GDBLOOD_MARKER_EXPORT
#endif

#if defined(__GNUC__) || defined(__clang__)
#define GDBLOOD_MARKER_USED __attribute__((used))
#else
#define GDBLOOD_MARKER_USED
#endif

static const char GDBLOOD_MARKER_USED gdblood_owned_library_marker[] = "GDBLOOD_OWNED_LIBRARY_V1";
static const char *volatile gdblood_owned_library_marker_anchor = gdblood_owned_library_marker;

GDBLOOD_MARKER_EXPORT const char *gdblood_owned_marker(void) {
    return gdblood_owned_library_marker_anchor;
}

uint8_t gdblood_sys_library_init(void *get_proc_address, void *library, void *r_initialization) {
    if (!gdblood_owned_library_marker_anchor || gdblood_owned_library_marker_anchor[0] == '\0') {
        return 0;
    }
    if (!gdblood_dispatch) {
        return 0;
    }
    gdblood_author_lines_open();
    const int32_t opened = gdblood_open_build(get_proc_address, library, r_initialization, gdblood_report_build);
    if (opened != GDBLOOD_BUILD_IS_THIS) {
        return opened == GDBLOOD_BUILD_IS_OPEN;
    }
    if (atomic_load(&g_build_phase) == GDBLOOD_BUILD_LEAVES && g_rt.library == library) {
        gdblood_start_again(r_initialization);
        return 1;
    }
    if (!gdblood_sys_init(
            get_proc_address, library, r_initialization, GDEXTENSION_INITIALIZATION_SCENE,
            gdblood_blood_init_level, gdblood_blood_deinit_level)) {
        return 0;
    }
    gdblood_answers_begin();
    gdblood_sys_set_dispatch_callbacks(
        gdblood_blood_create, gdblood_blood_free, gdblood_blood_set, gdblood_blood_get, NULL, gdblood_blood_notification,
        gdblood_blood_call);
    gdblood_sys_set_extended_callbacks(
        gdblood_blood_can_revert, gdblood_blood_get_revert, gdblood_blood_to_string, NULL, NULL,
        gdblood_blood_ptrcall);
    g_rt.property_list_cb = gdblood_blood_property_list;
    g_rt.free_property_list_cb = gdblood_blood_free_property_list;
    g_rt.validate_property_cb = gdblood_blood_validate_property;
    g_rt.recreate_cb = gdblood_can_reload() ? gdblood_blood_recreate : NULL;
    g_rt.virtual_data_cb = gdblood_blood_find_virtual;
    g_rt.virtual_call_cb = gdblood_blood_call_virtual;
    return !gdblood_can_reload() || gdblood_can_take_over();
}

// Says why a class cannot be added, and what to do about it. The build only knows the engine classes of its own
// version of Godot, and none of another extension.
static void gdblood_report_taken_name(const uint8_t *class_name, size_t class_len) {
    enum { API_EXTENSION = 2, API_EDITOR_EXTENSION = 3 };
    int64_t owner = 0;
    uint64_t class_db = gdblood_sys_get_singleton((const uint8_t *)"ClassDB", 7);
    void *get_api_type = gdblood_sys_get_method_bind(
        (const uint8_t *)"ClassDB", 7, (const uint8_t *)"class_get_api_type", 18, GDBLOOD_HASH_CLASSDB_CLASS_GET_API_TYPE);
    if (class_db && get_api_type) {
        gdblood_sys_ptrcall_begin(get_api_type, class_db);
        gdblood_sys_ptrcall_push_string_name_utf8(class_name, class_len);
        owner = gdblood_sys_ptrcall_commit_i64();
    }
    const int is_extension = owner == API_EXTENSION || owner == API_EDITOR_EXTENSION;
    char text[GDBLOOD_MAX_NAME_BYTES + 256];
    snprintf(text, sizeof(text),
        "the Blood class `%.*s` is missing from the game: %s has a class with that name, and Godot only takes one. "
        "Rename yours, in the code and in the scenes that use it.",
        (int)(class_len < GDBLOOD_MAX_NAME_BYTES ? class_len : GDBLOOD_MAX_NAME_BYTES), (const char *)class_name,
        is_extension ? "another extension of this project" : "this version of Godot");
    gdblood_report_internal_error(text, "gdblood_sys_register_blood_class");
}

static const gdblood_class_t *gdblood_find_class(const uint8_t *name, size_t len) {
    for (int64_t i = 1; i < GDBLOOD_MAX_CLASSES && g_classes[i].name; ++i) {
        if (g_classes[i].name_len == len && memcmp(g_classes[i].name, name, len) == 0) {
            return &g_classes[i];
        }
    }
    return NULL;
}

uint8_t gdblood_sys_class_inherits(
    const uint8_t *class_name, size_t class_len,
    const uint8_t *ancestor, size_t ancestor_len) {
    // Godot may not have a class of this extension yet, so its own list says what that extends.
    for (;;) {
        if (class_len == ancestor_len && memcmp(class_name, ancestor, class_len) == 0) {
            return 1;
        }
        const gdblood_class_t *own = gdblood_find_class(class_name, class_len);
        if (!own) {
            break;
        }
        class_name = (const uint8_t *)own->parent;
        class_len = own->parent_len;
    }
    uint64_t class_db = gdblood_sys_get_singleton((const uint8_t *)"ClassDB", 7);
    void *is_parent_class = gdblood_sys_get_method_bind(
        (const uint8_t *)"ClassDB", 7, (const uint8_t *)"is_parent_class", 15,
        GDBLOOD_HASH_CLASSDB_IS_PARENT_CLASS);
    if (!class_db || !is_parent_class) {
        return 0;
    }
    gdblood_sys_ptrcall_begin(is_parent_class, class_db);
    gdblood_sys_ptrcall_push_string_name_utf8(class_name, class_len);
    gdblood_sys_ptrcall_push_string_name_utf8(ancestor, ancestor_len);
    return gdblood_sys_ptrcall_commit_bool();
}

// Warns of each script with a global class named like one of ours. For C# Godot says nothing, and GDScript then gets
// ours. No more than a warning, because the list is what the last import found: a script may have a new name since.
static void gdblood_warn_of_script_classes(void) {
    uint64_t settings = gdblood_sys_get_singleton((const uint8_t *)"ProjectSettings", 15);
    void *get_list = gdblood_sys_get_method_bind((const uint8_t *)"ProjectSettings", 15,
        (const uint8_t *)"get_global_class_list", 21, GDBLOOD_HASH_PROJECT_SETTINGS_GET_GLOBAL_CLASS_LIST);
    if (!settings || !get_list || !g_rt.print_warning) {
        return;
    }
    gdblood_sys_ptrcall_begin(get_list, settings);
    void *list = gdblood_sys_ptrcall_commit_value(GDEXTENSION_VARIANT_TYPE_ARRAY);
    gdblood_variant_t class_key = {{0}};
    gdblood_variant_t path_key = {{0}};
    gdblood_sys_string_set_variant(&class_key, (const uint8_t *)"class", 5);
    gdblood_sys_string_set_variant(&path_key, (const uint8_t *)"path", 4);
    const int64_t count = gdblood_size_of(list);
    for (int64_t i = 0; i < count; ++i) {
        void *entry = gdblood_sys_variant_index_box(list, i);
        void *name = gdblood_sys_variant_key_box(entry, &class_key);
        char class_name[GDBLOOD_MAX_NAME_BYTES] = {0};
        gdblood_sys_variant_to_utf8_copy(name, (uint8_t *)class_name, sizeof(class_name) - 1);
        const gdblood_class_t *found = gdblood_find_class((const uint8_t *)class_name, strlen(class_name));
        if (found && !found->is_script) {
            void *path = gdblood_sys_variant_key_box(entry, &path_key);
            char script[512] = {0};
            gdblood_sys_variant_to_utf8_copy(path, (uint8_t *)script, sizeof(script) - 1);
            char text[GDBLOOD_MAX_NAME_BYTES + sizeof(script) + 160];
            snprintf(text, sizeof(text),
                "%s has a global class `%s`, and so has the Blood code. Other scripts get the one in Blood. Rename one of them.",
                script, class_name);
            g_rt.print_warning(text, "gdblood", "gdextension_dispatch.c", 0, 0);
            gdblood_sys_variant_box_free(path);
        }
        gdblood_sys_variant_box_free(name);
        gdblood_sys_variant_box_free(entry);
    }
    gdblood_destroy_variant_safe(&path_key);
    gdblood_destroy_variant_safe(&class_key);
    gdblood_sys_variant_box_free(list);
}

uint8_t gdblood_sys_class_is_dormant(const uint8_t *class_name, size_t class_len) {
    const gdblood_class_t *cls = gdblood_find_class(class_name, class_len);
    return cls && cls->is_dormant;
}

uint8_t gdblood_sys_register_blood_class(
    int64_t class_id,
    const uint8_t *class_name, size_t class_len,
    const uint8_t *parent_name, size_t parent_len,
    uint8_t is_tool) {
    if (class_id <= 0 || class_id >= GDBLOOD_MAX_CLASSES) {
        gdblood_report_internal_error("too many classes in one extension", "gdblood_sys_register_blood_class");
        return 0;
    }
    gdblood_class_t *cls = &g_classes[class_id];
    if (class_id > g_class_count) {
        g_class_count = class_id;
    }
    // Known already if the build starts again, or was asked for its classes before it started.
    if (!cls->name) {
        cls->name = gdblood_dup_cstr(class_name, class_len);
        cls->name_len = class_len;
        cls->parent = gdblood_dup_cstr(parent_name, parent_len);
        cls->parent_len = parent_len;
    }
    if (!cls->name || !cls->parent) {
        return 0;
    }
    cls->is_tool = is_tool == 1;
    cls->is_script = is_tool == 2;
    if (g_only_names_classes) {
        return 0;
    }
    if (cls->is_script) {
        cls->is_dormant = gdblood_is_editor();
        cls->registered = 1;
        return 1;
    }
    // Godot would refuse the class but still add its methods to the one that has the name, whose
    // instances belong to a different struct.
    if (gdblood_class_exists(class_name, class_len)) {
        gdblood_report_taken_name(class_name, class_len);
        return 0;
    }
    // Godot gives the editor placeholders of a runtime class, which hold property values and run nothing.
    cls->is_dormant = !is_tool && gdblood_is_editor();
    gdblood_sys_register_class(class_name, class_len, parent_name, parent_len, class_id, 0, 0, 1, !is_tool);
    // Godot has said why if it refused the class, such as one that extends another class since the
    // last build. Its methods would fail one by one.
    cls->registered = gdblood_class_exists(class_name, class_len);
    return cls->registered;
}

// Takes the values on top of the value stack as the defaults of the last arguments of the staged method.
void gdblood_sys_method_spec_take_defaults(int64_t class_id, int64_t count) {
    gdblood_variant_t *values = gdblood_values_detach(count);
    gdblood_defaults_t *defaults = values && count <= GDBLOOD_MAX_STAGED_ARGS
        ? (gdblood_defaults_t *)calloc(1, sizeof(*defaults)) : NULL;
    if (defaults && class_id > 0 && class_id < GDBLOOD_MAX_CLASSES) {
        defaults->member = gdblood_member_of(g_method_stage.tag);
        defaults->count = count;
        for (int64_t i = 0; i < count; ++i) {
            g_rt.variant_new_copy(&defaults->values[i], &values[i]);
            // For the stage to destroy, once Godot has made its own copy.
            g_rt.variant_new_copy(&g_method_stage.default_args[g_method_stage.default_arg_count++], &values[i]);
        }
        defaults->next = g_classes[class_id].defaults;
        g_classes[class_id].defaults = defaults;
    }
    gdblood_values_free(values, count);
}

static void gdblood_forget_properties(gdblood_class_t *cls) {
    if (!gdblood_can_reload()) {
        for (size_t i = 0; i < cls->property_count; ++i) {
            gdblood_destroy_string_name_safe(&cls->properties[i]);
        }
        free(cls->properties);
    }
    cls->property_count = 0;
    cls->properties = NULL;
}

static void gdblood_forget_defaults(gdblood_class_t *cls) {
    // In the editor another thread may still be in a call that reads them, and the build stays in memory.
    if (gdblood_can_reload()) {
        cls->defaults = NULL;
        return;
    }
    while (cls->defaults) {
        gdblood_defaults_t *next = cls->defaults->next;
        for (int64_t i = 0; i < cls->defaults->count; ++i) {
            gdblood_destroy_variant_safe(&cls->defaults->values[i]);
        }
        free(cls->defaults);
        cls->defaults = next;
    }
}

void gdblood_sys_unregister_blood_class(int64_t class_id) {
    if (class_id > 0 && class_id < GDBLOOD_MAX_CLASSES && g_classes[class_id].registered) {
        if (!g_classes[class_id].is_script) {
            gdblood_sys_unregister_class((const uint8_t *)g_classes[class_id].name, g_classes[class_id].name_len);
        }
        g_classes[class_id].registered = 0;
        gdblood_sys_variant_box_free(g_classes[class_id].dropped);
        g_classes[class_id].dropped = NULL;
        gdblood_forget_defaults(&g_classes[class_id]);
        gdblood_forget_properties(&g_classes[class_id]);
    }
}

void gdblood_sys_listen_notifications(int64_t class_id, int64_t member) {
    if (class_id > 0 && class_id < GDBLOOD_MAX_CLASSES) {
        g_classes[class_id].notification_member = member;
    }
}

uint8_t gdblood_sys_object_is_class(uint64_t object_id, const uint8_t *class_name, size_t class_len) {
    void *object = gdblood_find_object(object_id);
    void *is_class = gdblood_sys_get_method_bind(
        (const uint8_t *)"Object", 6, (const uint8_t *)"is_class", 8, GDBLOOD_HASH_OBJECT_IS_CLASS);
    if (!object || !is_class) {
        return 0;
    }
    gdblood_string_name_t wanted = {{0}};
    g_rt.string_name_new_utf8(&wanted, (const char *)class_name, (GDExtensionInt)class_len);
    GDExtensionConstTypePtr args[1] = {&wanted};
    uint8_t belongs = 0;
    g_rt.object_ptrcall(is_class, object, args, &belongs);
    gdblood_destroy_string_name_safe(&wanted);
    return belongs;
}

static _Thread_local uint64_t g_found_cell;

uint64_t gdblood_sys_object_state(uint64_t object_id, const uint8_t *class_name, size_t class_len) {
    const gdblood_instance_t *instance = gdblood_instance_of(object_id, 0);
    if (instance) {
        const gdblood_class_t *cls = &g_classes[instance->class_id];
        if (cls->name_len != class_len || memcmp(cls->name, class_name, class_len) != 0) {
            instance = NULL;
        }
    }
    if (!instance) {
        instance = gdblood_instance_of(object_id, 1);
    }
    if (!instance || (atomic_load(&instance->waiting) && !g_is_main_thread)) {
        return 0;
    }
    const gdblood_class_t *cls = &g_classes[instance->class_id];
    if (cls->name_len != class_len || memcmp(cls->name, class_name, class_len) != 0) {
        return 0;
    }
    g_found_cell = instance->cell;
    return instance->handle;
}

uint64_t gdblood_sys_object_cell(void) { return g_found_cell; }

int64_t gdblood_sys_live_instances(void) {
    return (int64_t)atomic_load(&g_live_instances);
}

uint64_t gdblood_sys_frame_object(void) {
    return g_frame ? g_frame->object_id : 0;
}

uint32_t gdblood_sys_frame_block_size(void) {
    return g_frame && g_frame->instance ? g_blocks[g_frame->instance->cell >> GDBLOOD_CELL_INDEX_BITS]->size : 0;
}

void gdblood_sys_frame_report(const uint8_t *utf8, size_t len) {
    char *message = gdblood_dup_cstr(utf8, len);
    if (message) {
        gdblood_report_in_caller(message);
        free(message);
    }
}

void gdblood_sys_frame_explain(const uint8_t *utf8, size_t len) {
    if (g_frame) {
        free(g_frame->text);
        g_frame->text = gdblood_dup_cstr(utf8, len);
    }
}

void gdblood_sys_state_hold(uint64_t handle, uint64_t object_id, uint8_t in_place) {
    if (g_held_count == g_held_cap) {
        size_t cap = g_held_cap ? g_held_cap * 2 : 16;
        gdblood_held_t *grown = (gdblood_held_t *)realloc(g_held, cap * sizeof(*grown));
        if (!grown) {
            abort();  // A trap would leave a forgotten object closed for good.
        }
        g_held = grown;
        g_held_cap = cap;
        gdblood_free_at_thread_end();
    }
    g_held[g_held_count++] = (gdblood_held_t){handle, object_id, in_place};
}

void gdblood_sys_state_release(void) {
    if (g_held_count > 0) {
        --g_held_count;
    }
}

// Time this thread has run, which stands still while others have the processor. Windows counts that in
// steps of 15 ms, so there it is the time on the clock.
static uint64_t gdblood_thread_ns(uint64_t now_ns) {
#ifdef _WIN32
    return now_ns;
#else
    struct timespec run;
    return clock_gettime(CLOCK_THREAD_CPUTIME_ID, &run) == 0
        ? (uint64_t)run.tv_sec * 1000000000u + (uint64_t)run.tv_nsec : now_ns;
#endif
}

// Asking for a thread's time costs more than most edits. So a copy is only measured with it when one
// that looked long was made less than 100 ms ago: 20 in a second leave 50 ms between them. Any thread
// may have made that one, or copies on threads that make a single one each would never count.
#define GDBLOOD_COPIES_MEASURED_NS 100000000u
static _Atomic uint64_t g_measure_copies_until;

uint64_t gdblood_sys_state_copy_begins(uint64_t now_ns) {
    return now_ns < atomic_load_explicit(&g_measure_copies_until, memory_order_relaxed) ? gdblood_thread_ns(now_ns) : 0;
}

uint64_t gdblood_sys_state_copy_ends(uint64_t now_ns, uint64_t begun_ns, uint64_t long_ns) {
    uint64_t spent_ns = begun_ns ? gdblood_thread_ns(now_ns) - begun_ns : 0;
    if (!begun_ns || spent_ns >= long_ns) {
        atomic_store_explicit(&g_measure_copies_until, now_ns + GDBLOOD_COPIES_MEASURED_NS, memory_order_relaxed);
    }
    return spent_ns >= long_ns ? spent_ns : 0;
}

uint64_t gdblood_sys_state_copied(
    const uint8_t *class_name, size_t class_len, uint64_t now_ns, uint64_t spent_ns) {
    static atomic_flag lock = ATOMIC_FLAG_INIT;
    gdblood_class_t *cls = NULL;
    for (int64_t i = 1; i <= g_class_count && !cls; ++i) {
        if (g_classes[i].name && g_classes[i].name_len == class_len &&
            memcmp(g_classes[i].name, class_name, class_len) == 0) {
            cls = &g_classes[i];
        }
    }
    if (!cls) {
        return 0;
    }
    while (atomic_flag_test_and_set_explicit(&lock, memory_order_acquire)) {
        gdblood_yield();
    }
    if (now_ns - cls->copies_since > 1000000000u) {
        cls->copies_since = now_ns;
        cls->copies_ns = 0;
        cls->copies = 0;
    }
    cls->copies_ns += spent_ns;
    cls->copies += 1;
    uint32_t copies = cls->copies;
    uint64_t total_ns = cls->copies_ns;
    // A few long copies are one busy moment of the machine, or a click that nobody will notice.
    uint8_t reports = !cls->copies_reported && copies >= 20 && total_ns >= 10000000u;
    cls->copies_reported |= reports;
    atomic_flag_clear_explicit(&lock, memory_order_release);
    if (!reports) {
        return 0;
    }
    const uint64_t total_ms = total_ns / 1000000u;
    return ((uint64_t)copies << 32) | (total_ms < UINT32_MAX ? total_ms : UINT32_MAX);
}

void gdblood_sys_warn_of_copies(const uint8_t *utf8, size_t len) {
    const char *class_name = g_frame && g_frame->class_id > 0 && g_frame->class_id < GDBLOOD_MAX_CLASSES
        ? g_classes[g_frame->class_id].name : NULL;
    char *member = class_name && g_frame->event == GDBLOOD_EVENT_CALL
        ? gdblood_member_text(g_frame->class_id, g_frame->member) : NULL;
    const size_t size = len + 2 * GDBLOOD_MAX_NAME_BYTES + 32;
    char *message = (char *)malloc(size);
    if (message) {
        if (member) {
            snprintf(message, size, "`edit` in `%s.%s` %.*s", class_name, member, (int)len, (const char *)utf8);
        } else {
            snprintf(message, size, "`edit` %.*s", (int)len, (const char *)utf8);
        }
        gdblood_print_in_frame(g_rt.print_warning, message, g_frame, NULL);
        free(message);
    }
    free(member);
}

// Takes over one reference to a RefCounted object and gives it back when the callback returns, by
// when Godot or the object's state has a reference of its own.
void gdblood_sys_frame_take_reference(uint64_t object_id) {
    void *object = gdblood_find_object(object_id);
    if (!g_frame || !object) {
        return;
    }
    gdblood_references_add(&g_frame->held, gdblood_reference_to(object_id));
    // Not the last one, so nothing is freed and no Blood code runs.
    GDExtensionBool last = 0;
    g_rt.object_ptrcall(g_rt.mb_refcounted_unreference, object, NULL, &last);
}

// Takes over the box, whose value lives until the callback returns.
void gdblood_sys_frame_take_box(void *box) {
    if (g_frame) {
        gdblood_reference_t reference = {0, {{0}}};
        g_rt.variant_new_copy(&reference.holder, box);
        gdblood_references_add(&g_frame->held, reference);
    }
    gdblood_sys_variant_box_free(box);
}

// A new RefCounted object that has `value`, and lives as long as the reference.
static gdblood_reference_t gdblood_keep_value(const gdblood_variant_t *value) {
    void *keeper = gdblood_construct_object((const uint8_t *)"RefCounted", 10);
    if (!keeper) {
        return (gdblood_reference_t){0, {{0}}};
    }
    const uint64_t keeper_id = gdblood_id_of(keeper);
    gdblood_variant_t args[2];
    memset(args, 0, sizeof(args));
    gdblood_reference_t reference = gdblood_reference_to(keeper_id);
    gdblood_sys_variant_from_string_name_utf8(
        &args[0], (const uint8_t *)GDBLOOD_KEPT_META, strlen(GDBLOOD_KEPT_META));
    g_rt.variant_new_copy(&args[1], value);
    const void *arg_ptrs[2] = {&args[0], &args[1]};
    gdblood_string_name_t method = {{0}};
    g_rt.string_name_new_utf8(&method, "set_meta", 8);
    gdblood_variant_t ignored = {{0}};
    GDExtensionCallError err;
    memset(&err, 0, sizeof(err));
    g_rt.variant_call(&reference.holder, &method, arg_ptrs, 2, &ignored, &err);
    gdblood_destroy_variant_safe(&ignored);
    gdblood_destroy_string_name_safe(&method);
    gdblood_destroy_variant_safe(&args[1]);
    gdblood_destroy_variant_safe(&args[0]);
    // The reference that the object was made with.
    GDExtensionBool last = 0;
    g_rt.object_ptrcall(g_rt.mb_refcounted_unreference, keeper, NULL, &last);
    return reference;
}

static uint64_t gdblood_keep_callable(const gdblood_variant_t *callable) {
    if (!g_frame) {
        return 0;
    }
    const gdblood_reference_t reference = gdblood_keep_value(callable);
    if (reference.object_id) {
        gdblood_references_add(&g_frame->held, reference);
    }
    return reference.object_id;
}

// Its handler comes after the job, so nobody else has the list now.
uint64_t gdblood_sys_job_keep_value(uint64_t handle) {
    gdblood_job_t *job = (gdblood_job_t *)(uintptr_t)handle;
    // The main thread says it when it answers the job, once however many values there are.
    const char *bad = gdblood_take_bad_value();
    if (bad && !job->problem) {
        char text[GDBLOOD_MAX_NAME_BYTES + 256];
        snprintf(text, sizeof(text), bad == GDBLOOD_DEEP_VALUE
            ? "the job `%s` made a `GodotValue` that is nested over 100 deep, and what is deeper arrives as null"
            : "the job `%s` put an object into a `GodotValue`, which arrives as null: the scene may free it while the job runs. "
              "Give the handler what the job found out, and use the object there", job->name);
        job->problem = gdblood_dup_cstr((const uint8_t *)text, strlen(text));
        gdblood_stack_take(&job->trap);
    }
    if (!gdblood_sys_job_enter_godot(handle)) {
        return 0;
    }
    uint64_t keeper_id = 0;
    gdblood_variant_t value = gdblood_value_pop();
    // Metadata cannot be null.
    if (g_rt.variant_get_type(&value) != GDEXTENSION_VARIANT_TYPE_NIL) {
        const gdblood_reference_t reference = gdblood_keep_value(&value);
        if (reference.object_id) {
            gdblood_references_add(&job->kept, reference);
        }
        keeper_id = reference.object_id;
    }
    gdblood_destroy_variant_safe(&value);
    gdblood_sys_job_leave_godot(handle);
    return keeper_id;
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

// Godot leaves it to an extension to put in the default values of arguments that a caller left out.
static uint8_t gdblood_fill_defaults(gdblood_frame_t *frame, int64_t count) {
    const gdblood_defaults_t *defaults = g_classes[frame->class_id].defaults;
    while (defaults && defaults->member != frame->member) {
        defaults = defaults->next;
    }
    const int64_t missing = count - frame->arg_count;
    if (!defaults || missing <= 0 || missing > defaults->count) {
        return 0;
    }
    frame->filled_args = (const void **)calloc((size_t)count, sizeof(void *));
    if (!frame->filled_args) {
        return 0;
    }
    for (int64_t i = 0; i < count; ++i) {
        frame->filled_args[i] = i < frame->arg_count
            ? frame->args[i] : &defaults->values[defaults->count - count + i];
    }
    frame->args = frame->filled_args;
    frame->arg_count = count;
    return 1;
}

uint8_t gdblood_sys_frame_begin_call(int64_t count, int32_t result_type) {
    if (!g_frame) {
        return 0;
    }
    g_frame->result_type = result_type;
    if (g_frame->typed || g_frame->arg_count == count || gdblood_fill_defaults(g_frame, count)) {
        return 1;
    }
    gdblood_sys_frame_fail(
        g_frame->arg_count < count
            ? GDEXTENSION_CALL_ERROR_TOO_FEW_ARGUMENTS : GDEXTENSION_CALL_ERROR_TOO_MANY_ARGUMENTS,
        (int32_t)count, (int32_t)count);
    return 0;
}

// The types with a reader of their own below; the rest cross as a boxed Variant.
static uint8_t gdblood_has_direct_reader(int32_t type) {
    switch (type) {
        case GDEXTENSION_VARIANT_TYPE_BOOL:
        case GDEXTENSION_VARIANT_TYPE_INT:
        case GDEXTENSION_VARIANT_TYPE_FLOAT:
        case GDEXTENSION_VARIANT_TYPE_STRING:
        case GDEXTENSION_VARIANT_TYPE_OBJECT:
        case GDEXTENSION_VARIANT_TYPE_VECTOR2:
        case GDEXTENSION_VARIANT_TYPE_VECTOR3:
        case GDEXTENSION_VARIANT_TYPE_COLOR: return 1;
        default: return 0;
    }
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
        (got == GDEXTENSION_VARIANT_TYPE_NIL && wanted == GDEXTENSION_VARIANT_TYPE_OBJECT) ||
        wanted == GDEXTENSION_VARIANT_TYPE_NIL ||
        (!gdblood_has_direct_reader(wanted) &&
            g_rt.variant_can_convert_strict((GDExtensionVariantType)got, (GDExtensionVariantType)wanted));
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

uint64_t gdblood_sys_frame_arg_object(int64_t index) {
    const void *arg = g_frame->args[index];
    if (g_frame->typed) {
        return gdblood_id_of(gdblood_sys_slot_read_ptr(arg, 0));
    }
    return gdblood_sys_variant_to_object(arg);
}

int64_t gdblood_sys_frame_arg_utf8(int64_t index) {
    const void *arg = g_frame->args[index];
    return g_frame->typed ? gdblood_capture_godot_string_utf8(arg) : gdblood_sys_variant_read_utf8(arg);
}

#define GDBLOOD_FRAME_ARG(suffix, type, variant_type) \
    type gdblood_sys_frame_arg_##suffix(int64_t index) { \
        const gdblood_frame_t *frame = g_frame; \
        type value; \
        if (frame->typed) { \
            memcpy(&value, frame->args[index], sizeof(value)); \
        } else { \
            g_rt.to_type[variant_type](&value, (GDExtensionVariantPtr)(uintptr_t)frame->args[index]); \
        } \
        return value; \
    }
GDBLOOD_FRAME_ARG(vec2, gdblood_vec2_t, GDEXTENSION_VARIANT_TYPE_VECTOR2)
GDBLOOD_FRAME_ARG(vec3, gdblood_vec3_t, GDEXTENSION_VARIANT_TYPE_VECTOR3)
GDBLOOD_FRAME_ARG(color, gdblood_color_t, GDEXTENSION_VARIANT_TYPE_COLOR)

// Argument of any type as a Variant of type `wanted` (0: as it is), which the caller frees.
void *gdblood_sys_frame_arg_box(int64_t index, int32_t wanted) {
    const void *arg = g_frame->args[index];
    gdblood_variant_t *box = gdblood_box_new();
    if (g_frame->typed && wanted != 0) {
        g_rt.from_type[wanted](box, (GDExtensionTypePtr)(uintptr_t)arg);
    } else if (wanted == 0 || gdblood_sys_variant_get_type(arg) == wanted) {
        g_rt.variant_new_copy(box, arg);
    } else {
        gdblood_variant_construct(wanted, box, arg, 1);
    }
    return box;
}

// Argument of a virtual that is a plain value type, read with gdblood_sys_last_f32 or last_i32.
void gdblood_sys_frame_arg_pod(int64_t index, int32_t byte_size) {
    gdblood_sys_load_pod(g_frame->args[index], byte_size);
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

void gdblood_sys_frame_return_object(uint64_t object_id) {
    void *ret = gdblood_frame_result();
    if (!ret) {
        return;
    }
    void *object = gdblood_find_object(object_id);
    if (g_frame->typed) {
        // The caller drops one reference to a RefCounted result. Making a Variant takes that
        // reference, so the Variant is left undestroyed. It holds nothing else.
        gdblood_variant_t owner = {{0}};
        gdblood_variant_from_object(&owner, object);
        gdblood_sys_slot_write_ptr(ret, 0, object);
    } else {
        gdblood_variant_from_object(ret, object);
    }
}

// Returns the value on top of the value stack as `type` (0: as any Variant).
void gdblood_sys_frame_return_value(int32_t type) {
    void *ret = gdblood_frame_result();
    if (ret) {
        gdblood_sys_value_pop_into(ret, g_frame->typed ? type : 0);
    } else {
        gdblood_take_bad_value();
        gdblood_variant_t dropped = gdblood_value_pop();
        gdblood_destroy_variant_safe(&dropped);
    }
}

// Returns a RefCounted object from a virtual. Godot takes a reference of its own.
void gdblood_sys_frame_return_ref(uint64_t object_id) {
    gdblood_sys_ref_set_object(gdblood_frame_result(), gdblood_find_object(object_id));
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
        case GDEXTENSION_VARIANT_TYPE_OBJECT: gdblood_sys_frame_return_object(0); break;
        case GDEXTENSION_VARIANT_TYPE_VECTOR2:
        case GDEXTENSION_VARIANT_TYPE_VECTOR3:
        case GDEXTENSION_VARIANT_TYPE_COLOR: gdblood_sys_frame_return_floats(type, 0, 0, 0, 0); break;
        default:
            gdblood_variant_construct(type, gdblood_value_slot(), NULL, 0);
            gdblood_sys_frame_return_value(type);
            break;
    }
    g_frame = outer;
}

// ---------------------------------------------------------------------------
// Behaviour bridge for `.blood` scripts
//
// The portable C script host (`blood_host.c`) looks up this table in `Engine`
// metadata (`GDBLOOD_SCRIPT_META`) with a monotonic generation counter so live
// reload and unload are detected cleanly without caching stale pointers.
// ---------------------------------------------------------------------------

#include "script_behaviour.h"

static uint8_t gdblood_is_script_class(const uint8_t *name, size_t len) {
    for (int64_t i = 1; i <= g_class_count; ++i) {
        if (g_classes[i].is_script && g_classes[i].name_len == len && memcmp(g_classes[i].name, name, len) == 0) {
            return 1;
        }
    }
    return 0;
}

static int64_t gdblood_script_find_class(const char *name) {
    for (int64_t i = 1; i <= g_class_count; ++i) {
        if (g_classes[i].is_script && g_classes[i].registered && strcmp(g_classes[i].name, name) == 0) {
            return i;
        }
    }
    return 0;
}

static const char *gdblood_script_base(int64_t class_id) {
    return (class_id > 0 && class_id <= g_class_count) ? g_classes[class_id].parent : "";
}

static int64_t gdblood_script_find_member(int64_t class_id, const char *name, int32_t kind) {
    if (class_id <= 0 || class_id > g_class_count) {
        return 0;
    }
    const gdblood_class_t *cls = &g_classes[class_id];
    if (kind != GDBLOOD_SCRIPT_METHOD) {
        gdblood_string_name_t wanted = {{0}};
        g_rt.string_name_new_utf8(&wanted, name, (GDExtensionInt)strlen(name));
        int64_t member = 0;
        for (size_t i = 0; i < cls->property_count && !member; ++i) {
            if (memcmp(&cls->properties[i], &wanted, sizeof(wanted)) == 0) {
                member = -((int64_t)i * 2 + (kind == GDBLOOD_SCRIPT_SETTER ? 1 : 2));
            }
        }
        gdblood_destroy_string_name_safe(&wanted);
        return member;
    }
    for (int64_t member = 1;; ++member) {
        char *text = gdblood_member_text(class_id, member);
        const uint8_t is_it = text && strcmp(text, name) == 0;
        const uint8_t is_end = !text;
        free(text);
        if (is_it || is_end) {
            return is_it ? member : 0;
        }
    }
}

static _Thread_local gdblood_instance_t *g_binding_of_new_script;
static void *gdblood_script_bind(void *token, void *object) {
    (void)token;
    (void)object;
    return g_binding_of_new_script;
}

static void *gdblood_script_attach(int64_t class_id, void *object) {
    gdblood_instance_t *instance = gdblood_new_instance(class_id, object);
    if (instance) {
        static const GDExtensionInstanceBindingCallbacks callbacks = {gdblood_script_bind, NULL, NULL};
        g_binding_of_new_script = instance;
        g_rt.object_get_instance_binding(object, (void *)(uintptr_t)&g_script_token, &callbacks);
        g_binding_of_new_script = NULL;
    }
    return instance;
}

static void gdblood_script_detach(void *instance, void *object) {
    static GDExtensionInterfaceObjectFreeInstanceBinding free_binding;
    if (!free_binding) {
        gdblood_load_symbol((void **)&free_binding, "object_free_instance_binding");
    }
    if (free_binding) {
        free_binding(object, (void *)(uintptr_t)&g_script_token);
    }
    gdblood_blood_free(((gdblood_instance_t *)instance)->class_id, instance);
}

static int32_t gdblood_script_call(
    void *instance,
    int64_t member,
    const void *const *args,
    int64_t count,
    void *ret,
    int32_t *argument,
    int32_t *expected) {
    const int32_t error = gdblood_blood_call(member, instance, args, count, ret);
    if (error) {
        *argument = g_call_error_argument;
        *expected = g_call_error_expected;
    }
    return error;
}

static gdblood_script_behaviour_t g_script_behaviour = {
    GDBLOOD_SCRIPT_VERSION,
    0,
    gdblood_script_find_class,
    gdblood_script_base,
    gdblood_script_find_member,
    gdblood_script_attach,
    gdblood_script_detach,
    gdblood_script_call,
    gdblood_blood_notification,
};

static void gdblood_offer_scripts(void) {
    gdblood_variant_t zero = {{0}};
    gdblood_variant_t prev_gen = {{0}};
    gdblood_sys_variant_from_i64(&zero, 0);
    gdblood_call_engine_meta(GDBLOOD_SCRIPT_GEN_META, "get_meta", &zero, &prev_gen);
    const uint64_t next_gen = (uint64_t)gdblood_sys_variant_to_i64(&prev_gen) + 1;
    gdblood_destroy_variant_safe(&prev_gen);
    gdblood_destroy_variant_safe(&zero);

    g_script_behaviour.generation = next_gen;

    gdblood_variant_t gen_val = {{0}};
    gdblood_variant_t ignored = {{0}};
    gdblood_sys_variant_from_i64(&gen_val, (int64_t)next_gen);
    gdblood_call_engine_meta(GDBLOOD_SCRIPT_GEN_META, "set_meta", &gen_val, &ignored);
    gdblood_destroy_variant_safe(&ignored);
    gdblood_destroy_variant_safe(&gen_val);

    gdblood_variant_t value = {{0}};
    memset(&ignored, 0, sizeof(ignored));
    gdblood_sys_variant_from_i64(&value, (int64_t)(intptr_t)&g_script_behaviour);
    gdblood_call_engine_meta(GDBLOOD_SCRIPT_META, "set_meta", &value, &ignored);
    gdblood_destroy_variant_safe(&ignored);
    gdblood_destroy_variant_safe(&value);
}

static void gdblood_withdraw_scripts(void) {
    gdblood_variant_t zero = {{0}};
    gdblood_variant_t current = {{0}};
    gdblood_sys_variant_from_i64(&zero, 0);
    gdblood_call_engine_meta(GDBLOOD_SCRIPT_META, "get_meta", &zero, &current);
    const int64_t ptr = gdblood_sys_variant_to_i64(&current);
    gdblood_destroy_variant_safe(&current);
    if (ptr == (int64_t)(intptr_t)&g_script_behaviour) {
        gdblood_variant_t ignored = {{0}};
        gdblood_call_engine_meta(GDBLOOD_SCRIPT_META, "remove_meta", NULL, &ignored);
        gdblood_destroy_variant_safe(&ignored);

        // Synchronously notify the script host before this library finishes deinitializing so
        // no live `instance_t` can dereference `g_script_behaviour` after unload.
        gdblood_variant_t cb_val = {{0}};
        gdblood_call_engine_meta(GDBLOOD_SCRIPT_UNLOAD_META, "get_meta", &zero, &cb_val);
        const int64_t cb_addr = gdblood_sys_variant_to_i64(&cb_val);
        gdblood_destroy_variant_safe(&cb_val);
        if (cb_addr != 0) {
            gdblood_script_on_unload_fn on_unload = NULL;
            const uintptr_t raw = (uintptr_t)cb_addr;
            memcpy(&on_unload, &raw, sizeof(on_unload));
            on_unload(g_script_behaviour.generation);
        }
    }
    gdblood_destroy_variant_safe(&zero);
}
