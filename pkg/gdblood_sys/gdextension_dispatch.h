// Copyright 2026 gdblood authors.
// Minimal C11 dispatch layer over Godot's gdextension_interface.h (4.7+).
//
// Responsibilities are intentionally narrow:
//   1. Resolve GDExtension interface function pointers once via get_proc_address.
//   2. Construct GDExtension C structs using Godot's own header definitions so
//      ABI layout, padding, and alignment stay exact.
//   3. Expose flat, non-variadic C-ABI functions callable from Blood's
//      `extern service GdExtensionDispatch`.
//
// No godot-cpp, no C++, and no game or class-binding logic live here.

#ifndef GDBLOOD_SYS_GDEXTENSION_DISPATCH_H_
#define GDBLOOD_SYS_GDEXTENSION_DISPATCH_H_

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

// Opaque handle sizes guaranteed by Godot 4.8 float_64 build configuration.
typedef struct {
    uint64_t opaque[1];
} gdblood_string_t;

typedef struct {
    uint64_t opaque[1];
} gdblood_string_name_t;

typedef struct {
    uint64_t opaque[3];
} gdblood_variant_t;

// Callback signatures implemented in Blood via @c_fn or @export.
typedef void (*gdblood_init_level_fn)(int32_t level);
typedef void (*gdblood_deinit_level_fn)(int32_t level);
typedef void *(*gdblood_create_instance_fn)(int64_t class_tag, uint8_t notify_postinitialize);
typedef void (*gdblood_free_instance_fn)(int64_t class_tag, void *instance);
typedef uint8_t (*gdblood_set_property_fn)(void *instance, const void *name_sn, const void *value_var);
typedef uint8_t (*gdblood_get_property_fn)(void *instance, const void *name_sn, void *ret_var);
typedef uint8_t (*gdblood_property_can_revert_fn)(void *instance, const void *name_sn);
typedef uint8_t (*gdblood_property_get_revert_fn)(void *instance, const void *name_sn, void *ret_var);
typedef void (*gdblood_notification_fn)(void *instance, int32_t what, uint8_t reversed);
typedef void (*gdblood_to_string_fn)(void *instance, uint8_t *r_is_valid, void *out_string);
typedef void (*gdblood_reference_fn)(void *instance);
typedef void (*gdblood_unreference_fn)(void *instance);
typedef void (*gdblood_call_virtual_fn)(void *instance, const void *const *args, void *ret);
typedef gdblood_call_virtual_fn (*gdblood_get_virtual_fn)(
    int64_t class_tag, const void *name_sn, uint32_t hash);
typedef int32_t (*gdblood_method_call_fn)(
    int64_t method_tag,
    void *instance,
    const void *const *args,
    int64_t arg_count,
    void *ret_var);
typedef void (*gdblood_method_ptrcall_fn)(
    int64_t method_tag,
    void *instance,
    const void *const *args,
    void *ret_ptr);

// Initialization and diagnostics.
uint8_t gdblood_sys_init(
    void *get_proc_address,
    void *library,
    void *r_initialization,
    int32_t min_level,
    gdblood_init_level_fn on_init,
    gdblood_deinit_level_fn on_deinit);

// Checks that the runtime ABI matches the configured precision ("single" for float_64).
uint8_t gdblood_sys_is_single_precision(void);

uint32_t gdblood_sys_godot_version_major(void);
uint32_t gdblood_sys_godot_version_minor(void);
uint32_t gdblood_sys_godot_version_patch(void);

// Diagnostics / cache observability (useful for unit tests and profiling).
// The size is of the table all threads share; the hits are this thread's.
uint64_t gdblood_sys_method_bind_cache_size(void);
uint64_t gdblood_sys_method_bind_cache_hits(void);
uint64_t gdblood_sys_name_lookups(void);
void gdblood_sys_reset_thread_caches(void);

void gdblood_sys_print(const uint8_t *utf8, size_t len);
void gdblood_sys_print_warning(
    const uint8_t *desc, size_t desc_len,
    const uint8_t *func, size_t func_len,
    const uint8_t *file, size_t file_len,
    int32_t line);
void gdblood_sys_print_error(
    const uint8_t *desc, size_t desc_len,
    const uint8_t *func, size_t func_len,
    const uint8_t *file, size_t file_len,
    int32_t line);

// Godot allocator.
void *gdblood_sys_mem_alloc(size_t bytes);
void gdblood_sys_mem_free(void *ptr);

// Godot String and StringName (caller owns 8-byte opaque storage).
void gdblood_sys_string_new_utf8(void *out_string, const uint8_t *utf8, size_t len);
void gdblood_sys_string_destroy(void *string_ptr);
int64_t gdblood_sys_string_to_utf8_len(const void *string_ptr);
int64_t gdblood_sys_string_to_utf8_copy(const void *string_ptr, uint8_t *out_buf, size_t max_len);

void gdblood_sys_string_name_new_utf8(void *out_sn, const uint8_t *utf8, size_t len);
void gdblood_sys_string_name_destroy(void *sn_ptr);
int64_t gdblood_sys_string_name_to_utf8_len(const void *sn_ptr);
int64_t gdblood_sys_string_name_to_utf8_copy(const void *sn_ptr, uint8_t *out_buf, size_t max_len);

// Godot Variant (caller owns 24-byte opaque storage).
void gdblood_sys_variant_new_nil(void *out_var);
void gdblood_sys_variant_new_copy(void *out_var, const void *src_var);
void gdblood_sys_variant_destroy(void *var_ptr);
int32_t gdblood_sys_variant_get_type(const void *var_ptr);

void gdblood_sys_variant_from_bool(void *out_var, uint8_t value);
uint8_t gdblood_sys_variant_to_bool(const void *var_ptr);
void gdblood_sys_variant_from_i64(void *out_var, int64_t value);
int64_t gdblood_sys_variant_to_i64(const void *var_ptr);
void gdblood_sys_variant_from_f64(void *out_var, double value);
double gdblood_sys_variant_to_f64(const void *var_ptr);
void gdblood_sys_variant_from_string(void *out_var, const void *string_ptr);
void gdblood_sys_variant_to_string(const void *var_ptr, void *out_string);
int64_t gdblood_sys_variant_to_utf8_len(const void *var_ptr);
int64_t gdblood_sys_variant_to_utf8_copy(const void *var_ptr, uint8_t *out_buf, size_t max_len);
void gdblood_sys_variant_from_string_name(void *out_var, const void *sn_ptr);
void gdblood_sys_variant_from_string_name_utf8(void *out_var, const uint8_t *utf8, size_t len);
void gdblood_sys_variant_to_string_name(const void *var_ptr, void *out_sn);
void gdblood_sys_variant_from_vector2(void *out_var, float x, float y);
void gdblood_sys_variant_to_vector2(const void *var_ptr, float *out_x, float *out_y);
void gdblood_sys_variant_from_vector3(void *out_var, float x, float y, float z);
void gdblood_sys_variant_to_vector3(const void *var_ptr, float *out_x, float *out_y, float *out_z);
void gdblood_sys_variant_from_color(void *out_var, float r, float g, float b, float a);
void gdblood_sys_variant_to_color(
    const void *var_ptr, float *out_r, float *out_g, float *out_b, float *out_a);
void gdblood_sys_variant_from_object(void *out_var, uint64_t object_id);
uint64_t gdblood_sys_variant_to_object(const void *var_ptr);

// ClassDB and Object interaction. An object is its Godot instance id, 0 for null. A call on or
// with an object that has been freed is reported and does nothing.
uint64_t gdblood_sys_get_singleton(const uint8_t *name, size_t name_len);
void *gdblood_sys_get_method_bind(
    const uint8_t *class_name, size_t class_len,
    const uint8_t *method_name, size_t method_len,
    int64_t hash);
void *gdblood_sys_get_utility_function(const uint8_t *name, size_t name_len, int64_t hash);
void *gdblood_sys_get_value_method(
    int32_t variant_type, const uint8_t *type_name, size_t type_len, const uint8_t *name, size_t name_len, int64_t hash);
void *gdblood_sys_get_value_constructor(int32_t variant_type, int32_t index);
void *gdblood_sys_get_value_operator(int32_t op, int32_t left_type, int32_t right_type);
uint64_t gdblood_sys_construct_object(const uint8_t *class_name, size_t class_len);
void gdblood_sys_object_destroy(uint64_t object_id);
uint8_t gdblood_sys_object_is_alive(uint64_t object_id);
void gdblood_sys_object_set_instance(
    void *object_ptr,
    const uint8_t *class_name, size_t class_len,
    void *instance);

// Typed ptrcall helpers for generated bindings (float params are double in GDExtension ptrcall).
void gdblood_sys_ptrcall_void_f64(void *method_bind, uint64_t object_id, double value);
void gdblood_sys_ptrcall_vec2_0(void *method_bind, uint64_t object_id, float *out_x, float *out_y);
void gdblood_sys_ptrcall_vec3_0(
    void *method_bind, uint64_t object_id, float *out_x, float *out_y, float *out_z);
void gdblood_sys_ptrcall_color_0(
    void *method_bind, uint64_t object_id, float *out_r, float *out_g, float *out_b, float *out_a);
void gdblood_sys_ptrcall_void_string_name(void *method_bind, uint64_t object_id, const void *sn_ptr);
void gdblood_sys_ptrcall_string_name_0(void *method_bind, uint64_t object_id, void *out_sn);
void gdblood_sys_ptrcall_string_0(void *method_bind, uint64_t object_id, void *out_string);
uint64_t gdblood_sys_ptrcall_obj_0(void *method_bind, uint64_t object_id);
void gdblood_sys_ptrcall_void_obj(void *method_bind, uint64_t object_id, uint64_t argument_id);

// Staged return-value accessors (thread-local; avoids raw stack-addr pointers in Blood).
float gdblood_sys_last_f32(int32_t index);
int64_t gdblood_sys_last_utf8_len(void);
int64_t gdblood_sys_last_utf8_copy(uint8_t *out_buf, size_t max_len);

int64_t gdblood_sys_variant_read_utf8(const void *var_ptr);
void gdblood_sys_variant_read_vec2(const void *var_ptr);
void gdblood_sys_variant_read_vec3(const void *var_ptr);
void gdblood_sys_variant_read_color(const void *var_ptr);

void gdblood_sys_ptrcall_commit_vec2_last(void);
void gdblood_sys_ptrcall_commit_vec3_last(void);
void gdblood_sys_ptrcall_commit_color_last(void);
int64_t gdblood_sys_ptrcall_commit_string_last(void);
int64_t gdblood_sys_ptrcall_commit_string_name_last(void);

// Staged generic ptrcall (supports multi-arg, static, String, StringName, Object, Color).
void gdblood_sys_ptrcall_begin(void *method_bind, uint64_t object_id);
void gdblood_sys_ptrcall_begin_static(void *method_bind);
void gdblood_sys_ptrcall_begin_utility(void *utility);
// A method of a Vector2 or its like, whose value is the first argument to push.
void gdblood_sys_ptrcall_begin_value_method(void *method);
void gdblood_sys_ptrcall_begin_static_value_method(void *method);
void gdblood_sys_ptrcall_begin_value_constructor(void *constructor);
void gdblood_sys_ptrcall_begin_value_operator(void *evaluator);
void gdblood_sys_ptrcall_push_bool(uint8_t value);
void gdblood_sys_ptrcall_push_i64(int64_t value);
void gdblood_sys_ptrcall_push_f64(double value);
void gdblood_sys_ptrcall_push_vec2(float x, float y);
void gdblood_sys_ptrcall_push_vec3(float x, float y, float z);
void gdblood_sys_ptrcall_push_color(float r, float g, float b, float a);
void gdblood_sys_ptrcall_push_obj(uint64_t object_id);
void gdblood_sys_ptrcall_push_string_utf8(const uint8_t *utf8, size_t len);
void gdblood_sys_ptrcall_push_string_name_utf8(const uint8_t *utf8, size_t len);
uint8_t gdblood_sys_ptrcall_commit_void(void);
double gdblood_sys_ptrcall_commit_f64(void);
int64_t gdblood_sys_ptrcall_commit_i64(void);
uint8_t gdblood_sys_ptrcall_commit_bool(void);
void gdblood_sys_ptrcall_commit_vec2(float *out_x, float *out_y);
void gdblood_sys_ptrcall_commit_vec3(float *out_x, float *out_y, float *out_z);
void gdblood_sys_ptrcall_commit_color(float *out_r, float *out_g, float *out_b, float *out_a);
uint64_t gdblood_sys_ptrcall_commit_obj(void);
int64_t gdblood_sys_ptrcall_commit_string_utf8(uint8_t *out_buf, size_t max_len);
void gdblood_sys_ptrcall_commit_string_raw(void *out_string);
void gdblood_sys_ptrcall_commit_string_name_raw(void *out_sn);

// Variant call helpers (supports varargs such as Object.emit_signal).
int32_t gdblood_sys_object_call(
    void *method_bind,
    void *object_ptr,
    const void *const *var_args,
    int64_t arg_count,
    void *ret_var);

int32_t gdblood_sys_object_emit_signal(
    void *object_ptr,
    const uint8_t *signal_name, size_t signal_len,
    const void *const *var_args,
    int64_t arg_count);

// ClassDB extension registration (Godot 4.8 GDExtensionClassCreationInfo6).
void gdblood_sys_set_dispatch_callbacks(
    gdblood_create_instance_fn create_cb,
    gdblood_free_instance_fn free_cb,
    gdblood_set_property_fn set_cb,
    gdblood_get_property_fn get_cb,
    gdblood_get_virtual_fn get_virtual_cb,
    gdblood_notification_fn notification_cb,
    gdblood_method_call_fn method_call_cb);

void gdblood_sys_set_extended_callbacks(
    gdblood_property_can_revert_fn can_revert_cb,
    gdblood_property_get_revert_fn get_revert_cb,
    gdblood_to_string_fn to_string_cb,
    gdblood_reference_fn reference_cb,
    gdblood_unreference_fn unreference_cb,
    gdblood_method_ptrcall_fn method_ptrcall_cb);

void gdblood_sys_register_class(
    const uint8_t *class_name, size_t class_len,
    const uint8_t *parent_name, size_t parent_len,
    int64_t class_tag,
    uint8_t is_virtual,
    uint8_t is_abstract,
    uint8_t is_exposed,
    uint8_t is_runtime);

void gdblood_sys_unregister_class(const uint8_t *class_name, size_t class_len);

// Staged method registration (avoids raw pointer arrays in Blood callers).
void gdblood_sys_method_spec_begin(
    const uint8_t *class_name, size_t class_len,
    const uint8_t *method_name, size_t method_len,
    int64_t method_tag,
    uint32_t method_flags,
    uint8_t has_return,
    int32_t return_variant_type);
void gdblood_sys_method_spec_set_return_class(
    const uint8_t *class_name, size_t class_len,
    uint32_t hint,
    const uint8_t *hint_string, size_t hint_len,
    uint32_t usage);
void gdblood_sys_method_spec_add_arg(
    const uint8_t *arg_name, size_t arg_len,
    int32_t variant_type);
void gdblood_sys_method_spec_add_arg_ex(
    const uint8_t *arg_name, size_t arg_len,
    int32_t variant_type,
    const uint8_t *class_name, size_t class_len,
    uint32_t hint,
    const uint8_t *hint_string, size_t hint_len,
    uint32_t usage);
void gdblood_sys_method_spec_add_default_bool(uint8_t value);
void gdblood_sys_method_spec_add_default_i64(int64_t value);
void gdblood_sys_method_spec_add_default_f64(double value);
void gdblood_sys_method_spec_add_default_utf8(const uint8_t *utf8, size_t len);
void gdblood_sys_method_spec_take_defaults(int64_t class_id, int64_t count);
int32_t gdblood_sys_method_spec_commit(void);

void gdblood_sys_register_property(
    const uint8_t *class_name, size_t class_len,
    const uint8_t *prop_name, size_t prop_len,
    int32_t variant_type,
    const uint8_t *object_class, size_t object_class_len,
    uint32_t hint,
    const uint8_t *hint_string, size_t hint_len,
    uint32_t usage,
    const uint8_t *setter_name, size_t setter_len,
    const uint8_t *getter_name, size_t getter_len);

// Staged signal registration (avoids raw pointer arrays in Blood callers).
void gdblood_sys_register_constant(
    const uint8_t *class_name, size_t class_len,
    const uint8_t *enum_name, size_t enum_len,
    const uint8_t *name, size_t name_len,
    int64_t value);
// A heading in the inspector for the properties registered after it.
void gdblood_sys_register_property_group(
    const uint8_t *class_name, size_t class_len,
    const uint8_t *title, size_t title_len,
    uint8_t is_subgroup);
void gdblood_sys_signal_spec_begin(
    const uint8_t *class_name, size_t class_len,
    const uint8_t *signal_name, size_t signal_len);
void gdblood_sys_signal_spec_add_arg(
    const uint8_t *arg_name, size_t arg_len,
    int32_t variant_type,
    const uint8_t *class_name, size_t class_len,
    uint32_t hint,
    const uint8_t *hint_string, size_t hint_len,
    uint32_t usage);
int32_t gdblood_sys_signal_spec_commit(void);

// Staged signal emission (avoids raw Variant** pointer arrays in Blood callers).
void gdblood_sys_emit_signal_begin(
    uint64_t object_id,
    const uint8_t *signal_name, size_t signal_len);
void gdblood_sys_emit_signal_push_bool(uint8_t value);
void gdblood_sys_emit_signal_push_i64(int64_t value);
void gdblood_sys_emit_signal_push_f64(double value);
void gdblood_sys_emit_signal_push_utf8(const uint8_t *utf8, size_t len);
void gdblood_sys_emit_signal_push_vector2(float x, float y);
void gdblood_sys_emit_signal_push_vector3(float x, float y, float z);
void gdblood_sys_emit_signal_push_color(float r, float g, float b, float a);
void gdblood_sys_emit_signal_push_object(uint64_t object_id);
int32_t gdblood_sys_emit_signal_commit(void);

// Direct raw-handle helpers (for Blood callbacks receiving C Variant/arg arrays).
void gdblood_sys_string_set_variant(void *out_var, const uint8_t *utf8, size_t len);
int32_t gdblood_sys_string_name_equals_utf8(const void *sn_ptr, const uint8_t *utf8, size_t len);

// Alignment-safe helpers for reading/writing raw arguments inside Blood callbacks.
const void *gdblood_sys_ptr_array_get(const void *const *arr, int64_t index);
double gdblood_sys_deref_f64(const void *ptr);
int64_t gdblood_sys_deref_i64(const void *ptr);
uint8_t gdblood_sys_deref_u8(const void *ptr);
void gdblood_sys_write_f64(void *ptr, double value);
void gdblood_sys_write_i64(void *ptr, int64_t value);
void gdblood_sys_write_u8(void *ptr, uint8_t value);

// Alignment-safe typed slot accessors for instance state buffers allocated via
// gdblood_sys_mem_alloc (avoids `std.Unsafe` in extension Blood code).
void *gdblood_sys_slot_read_ptr(const void *base, size_t byte_offset);
void gdblood_sys_slot_write_ptr(void *base, size_t byte_offset, void *value);
double gdblood_sys_slot_read_f64(const void *base, size_t byte_offset);
void gdblood_sys_slot_write_f64(void *base, size_t byte_offset, double value);
int64_t gdblood_sys_slot_read_i64(const void *base, size_t byte_offset);
void gdblood_sys_slot_write_i64(void *base, size_t byte_offset, int64_t value);
uint8_t gdblood_sys_slot_read_u8(const void *base, size_t byte_offset);
void gdblood_sys_slot_write_u8(void *base, size_t byte_offset, uint8_t value);

// Plain value types up to 64 bytes, the value stack used to build Variants bottom-up,
// and boxed Variants owned by Blood. See the comments in gdextension_dispatch.c.
void gdblood_sys_stage_f32x4(int32_t first_index, float a, float b, float c, float d);
void gdblood_sys_stage_i32x4(int32_t first_index, int32_t a, int32_t b, int32_t c, int32_t d);
int32_t gdblood_sys_last_i32(int32_t index);
void gdblood_sys_load_pod(const void *src, int32_t byte_size);
void gdblood_sys_store_staged_pod(void *dst, int32_t byte_size);
void gdblood_sys_ptrcall_commit_pod_last(void);
void gdblood_sys_value_push_nil(void);
// Null in place of a container that is nested too deeply; the next call is refused, as with a freed object.
void gdblood_sys_value_push_too_deep(void);
void gdblood_sys_value_push_bool(uint8_t value);
void gdblood_sys_value_push_i64(int64_t value);
void gdblood_sys_value_push_f64(double value);
void gdblood_sys_value_push_object(uint64_t object_id);
void gdblood_sys_value_push_rid(int64_t id);
void gdblood_sys_value_push_text(int32_t variant_type, const uint8_t *utf8, size_t len);
void gdblood_sys_value_push_staged_pod(int32_t variant_type);
void gdblood_sys_value_push_array(int64_t count);
// Makes the Array on top of the value stack one that only takes this type, and this class if it is Object.
void gdblood_sys_value_restrict_array(int32_t item_type, const uint8_t *class_name, size_t class_len);
void gdblood_sys_value_push_dictionary(int64_t pair_count);
void gdblood_sys_value_push_member(int32_t variant_type, uint64_t object_id, const uint8_t *name, size_t name_len);
void gdblood_sys_value_bind_callable(void);
// A Callable that is more than an object, a method and bound values, such as a lambda.
uint64_t gdblood_sys_value_keep_callable(const void *callable);
void gdblood_sys_value_push_kept_callable(uint64_t keeper_id);
void *gdblood_sys_value_pop_box(void);
void gdblood_sys_value_push_packed_u8(const uint8_t *data, size_t len);
void gdblood_sys_value_push_packed_i32(const int32_t *data, size_t len);
void gdblood_sys_value_push_packed_i64(const int64_t *data, size_t len);
void gdblood_sys_value_push_packed_f64(const double *data, size_t len);
void gdblood_sys_value_push_packed_f32(int32_t variant_type, const float *data, size_t len);
void gdblood_sys_value_push_strings(int64_t count);
int64_t gdblood_sys_packed_string_utf8(const void *var_ptr, int64_t index);
void gdblood_sys_ptrcall_push_value(int32_t variant_type);
void gdblood_sys_ptrcall_push_packed_f32(int32_t variant_type, const float *data, size_t len);
void gdblood_sys_value_pop_into(void *slot, int32_t variant_type);
void gdblood_sys_variant_box_free(void *box);
int64_t gdblood_sys_live_variant_boxes(void);
void *gdblood_sys_ptrcall_commit_value(int32_t variant_type);
void *gdblood_sys_object_call_values(void *method_bind, uint64_t object_id, int64_t arg_count);
void *gdblood_sys_utility_call_values(void *utility, int64_t arg_count, int32_t return_type);
void *gdblood_sys_variant_box_call(void *box, const uint8_t *method, size_t method_len, int64_t arg_count);
void gdblood_sys_variant_load_pod(const void *var_ptr, int32_t variant_type);
int64_t gdblood_sys_variant_to_rid(const void *var_ptr);
void *gdblood_sys_variant_call_box(const void *var_ptr, const uint8_t *method, size_t method_len);
const void *gdblood_sys_array_item(const void *var_ptr, int64_t index);
void *gdblood_sys_dictionary_list_box(const void *var_ptr, uint8_t values);
void *gdblood_sys_dictionary_named_box(const void *var_ptr, const uint8_t *name, size_t name_len);
void *gdblood_sys_variant_index_box(const void *var_ptr, int64_t index);
void *gdblood_sys_variant_key_box(const void *var_ptr, const void *key_ptr);
void gdblood_sys_variant_copy_bytes_i32(const void *var_ptr, int32_t *out, size_t len);
void gdblood_sys_ref_set_object(void *ref_ptr, void *object_ptr);

// Classes written in Blood. Every callback becomes one call of the extension's
// `gdblood_dispatch(event, class_id, member, instance, object, cell)` export. `instance` is the box that
// holds the struct, and the lower 16 bits of `cell` are its place there.
//
// For GDBLOOD_EVENT_CREATE it can be 0: then Blood makes a box for `gdblood_sys_frame_block_size` structs.
// It returns the box, or 0 if there is no struct.
#define GDBLOOD_MAX_CLASSES 65536

enum {
    GDBLOOD_EVENT_LOAD = 0,
    GDBLOOD_EVENT_UNLOAD = 1,
    GDBLOOD_EVENT_CREATE = 2,
    GDBLOOD_EVENT_FREE = 3,
    GDBLOOD_EVENT_FIND_VIRTUAL = 4,
    GDBLOOD_EVENT_CALL = 5,
    GDBLOOD_EVENT_DESCRIBE = 6,  // Name `member` with gdblood_sys_frame_explain.
    GDBLOOD_EVENT_RECOVER = 7,   // A trap ended an edit of `instance`: make its state usable again.
    // Hand the text in the box `instance` to gdblood_sys_frame_explain. The box goes, unless `member` is 1.
    GDBLOOD_EVENT_EXPLAIN = 8,
    GDBLOOD_EVENT_RESTORE = 9,   // Fill a state made after a reload with what the last build saved.
    GDBLOOD_EVENT_FREE_BLOCK = 10,  // Free the box `instance`, whose objects are all gone.
    // A trap may have ended this thread's change of a field: return the id of the object in the box `instance`
    // that lost its values to that, or 0.
    GDBLOOD_EVENT_FIND_LOST = 11,
    GDBLOOD_EVENT_FILL = 12,     // `instance` is about to be ready: find the nodes its fields hold.
    GDBLOOD_EVENT_DROP_FROZEN = 16,  // Drop the value in the box `member` if a field of the class can have it; answers 1.
    GDBLOOD_EVENT_MEND_FROZEN = 19,  // Give back what errors left of the value in the box `member`. Answers 1 if that is done.
    GDBLOOD_EVENT_MEND_STATES = 20,  // Give back what errors left of the states in the box `instance`.
    // This build may replace another one: try the saved state, and call state_refuse for each object that no field can
    // take back. Answer 1.
    GDBLOOD_EVENT_TRY = 18,
    // With GDBLOOD_JOBS_CLASS_ID as the class:
    GDBLOOD_EVENT_START_JOB_THREAD = 13,  // Call job_work(`member`) on a new thread; answers a handle to join.
    GDBLOOD_EVENT_JOIN_JOB_THREAD = 14,   // The thread with the handle `member` is done.
    GDBLOOD_EVENT_REST_FOR_JOBS = 15,     // Sleep for a moment and answer the time in milliseconds.
    GDBLOOD_EVENT_CLOCK_FOR_JOBS = 17,    // Answer the time in milliseconds, which is never 0.
};

#define GDBLOOD_JOBS_CLASS_ID (-1)
#define GDBLOOD_JOB_THREAD_IS_OVER 1

// What the extension's export `gdblood_background(request, function, job, box)` is asked for. It has no
// access to Godot. `box` is a Blood value, and it answers the box with a job's result.
enum {
    GDBLOOD_JOB_RUN = 0,
    GDBLOOD_JOB_DROP_INPUT = 1,
    GDBLOOD_JOB_DROP_RESULT = 2,
    GDBLOOD_JOB_DROP_FROZEN = 3,  // Of any job: `function` is 0. Answers 1 if a job knew its type.
    GDBLOOD_JOB_MEND_FROZEN = 4,  // Likewise.
};

uint8_t gdblood_sys_library_init(void *get_proc_address, void *library, void *r_initialization);
// Exported accessor keeping the embedded GDBLOOD_OWNED_LIBRARY_V1 marker alive across GC/LTO/strip.
const char *gdblood_owned_marker(void);
uint8_t gdblood_sys_register_blood_class(
    int64_t class_id,
    const uint8_t *class_name, size_t class_len,
    const uint8_t *parent_name, size_t parent_len,
    uint8_t is_tool);  // Whether its code runs in the editor too.
// Whether this is the editor and the class only runs in the game.
uint8_t gdblood_sys_class_is_dormant(const uint8_t *class_name, size_t class_len);
// Does nothing for a class that `gdblood_sys_register_blood_class` refused.
void gdblood_sys_unregister_blood_class(int64_t class_id);
// Sends the class's notifications to `member`; without this it gets none.
void gdblood_sys_listen_notifications(int64_t class_id, int64_t member);
// Where the author wrote the class's fields that hold a node of the scene. Only a class with this gets
// GDBLOOD_EVENT_FILL.
void gdblood_sys_set_scene_places(int64_t class_id, const uint8_t *places, size_t places_len);
// That text for the class of the running object, boxed; nil if there is none.
void *gdblood_sys_scene_places_box(void);
// The methods with which an object answers for itself, which Godot does not look up as virtual ones.
enum {
    GDBLOOD_HOOK_GET = 0,
    GDBLOOD_HOOK_SET = 1,
    GDBLOOD_HOOK_PROPERTY_LIST = 2,
    GDBLOOD_HOOK_VALIDATE_PROPERTY = 3,
    GDBLOOD_HOOK_CAN_REVERT = 4,
    GDBLOOD_HOOK_GET_REVERT = 5,
    GDBLOOD_HOOK_TO_STRING = 6,
    GDBLOOD_HOOK_COUNT,
};
void gdblood_sys_listen_hook(int64_t class_id, int32_t hook, int64_t member);
// Runs `member` before the next frame is drawn, for each object of the class that has changed. A new object has, and a
// node waits until it is ready.
void gdblood_sys_listen_changes(int64_t class_id, int64_t member, uint8_t is_node);
// Says so after a change of the struct in `cell`, with the box open. Nothing happens for a class without such a member.
void gdblood_sys_state_changed(uint64_t cell);
// Does it now. Returns 0 if that is not possible: on another thread, or while it is being done.
uint8_t gdblood_sys_show_changes(void);
// `gdblood.show_rows` is about to fill the container, and `removed` says whether it took rows away for that. Reports it if a
// `changed` has just put them there: another object's, or another call in this one.
void gdblood_sys_rows_filled(uint64_t container_id, uint8_t removed);
// Whether a class is `ancestor` or below it. Both must be registered.
uint8_t gdblood_sys_class_inherits(
    const uint8_t *class_name, size_t class_len, const uint8_t *ancestor, size_t ancestor_len);
int64_t gdblood_sys_live_instances(void);
// Whether a living object belongs to the class. Unlike a method call this may run while a struct is being
// changed, since Godot answers it without asking the object.
uint8_t gdblood_sys_object_is_class(uint64_t object_id, const uint8_t *class_name, size_t class_len);
// The box with the struct behind an object of the class `class_name`, or 0 if it is not one.
uint64_t gdblood_sys_object_state(uint64_t object_id, const uint8_t *class_name, size_t class_len);
// The cell of the object that gdblood_sys_object_state just found on this thread.
uint64_t gdblood_sys_object_cell(void);

// The callback being served. Argument readers follow a successful frame_arg_is.
uint64_t gdblood_sys_frame_object(void);
uint32_t gdblood_sys_frame_block_size(void);
// Replaces the message of the trap that is about to end this callback.
void gdblood_sys_frame_explain(const uint8_t *utf8, size_t len);
// Logs an error against the running callback, which carries on.
void gdblood_sys_frame_report(const uint8_t *utf8, size_t len);
// Tracks the objects this thread is editing, so that a trap can end their edits. An edit `in_place`
// has no old values to go back to.
void gdblood_sys_state_hold(uint64_t handle, uint64_t object_id, uint8_t in_place);
void gdblood_sys_state_release(void);
// Around the copy an `edit` makes. The first returns what the second wants as `begun_ns`. The second is
// only for a copy that took `long_ns` on the clock. It returns the time the thread itself spent on it, or
// 0 when that was less than `long_ns` or was not measured.
uint64_t gdblood_sys_state_copy_begins(uint64_t now_ns);
uint64_t gdblood_sys_state_copy_ends(uint64_t now_ns, uint64_t begun_ns, uint64_t long_ns);
// Notes that `edit` spent `spent_ns` on a copy of a state. When a class does so all the time, it returns once how many copies there were
// in the upper half, and in the lower how many milliseconds they took. Otherwise 0.
uint64_t gdblood_sys_state_copied(
    const uint8_t *class_name, size_t class_len, uint64_t now_ns, uint64_t spent_ns);
// Prints a warning that begins with the method that is running, as in "`edit` in `Shop.tick` ", and goes on with the text.
void gdblood_sys_warn_of_copies(const uint8_t *utf8, size_t len);
// Together these make the object keep a reference to each of these RefCounted objects, and to no others,
// until it is freed. Call `keeps` with the box open, which says whether it does so already. If not, call
// `prepare` with the box closed, `exchange` with it open again, and `release_dropped` at the very end, also
// if the object was freed meanwhile.
uint8_t gdblood_sys_state_keeps(uint64_t cell, const uint64_t *object_ids, size_t count);
void gdblood_sys_state_prepare(const uint64_t *object_ids, size_t count);
void gdblood_sys_state_exchange(uint64_t cell);
void gdblood_sys_state_release_dropped(void);
// Between the last two: what the object let go of stays alive until the callback returns.
void gdblood_sys_state_hold_dropped(void);
// Reloading in the editor. While a build is being replaced, GDBLOOD_EVENT_FREE saves the state
// first: push one value that holds its fields and call state_save.
enum {
    GDBLOOD_STATE_IS_DROPPED = 0,
    GDBLOOD_STATE_IS_MOVING = 1,
    // Only in debug builds: a tool asked for the fields. Save them and drop nothing.
    GDBLOOD_STATE_IS_READ = 2,
    // Only in debug builds: a tool asked for the state's change counter.
    GDBLOOD_STATE_IS_VERSION = 3,
    // Only in debug builds: a tool asked for one field, named by state_field_copy.
    GDBLOOD_STATE_IS_FIELD = 4,
    // Only in debug builds: a tool asked for the names of the fields, without their values.
    GDBLOOD_STATE_IS_FIELD_NAMES = 5,
};
uint8_t gdblood_sys_state_is_moving(void);
int64_t gdblood_sys_state_field_copy(uint8_t *out_buf, size_t max_len);
void gdblood_sys_state_save(const uint8_t *too_deep, size_t len);
// That value, boxed, during GDBLOOD_EVENT_RESTORE and GDBLOOD_EVENT_TRY; nil if the last build saved none.
void *gdblood_sys_state_saved_box(void);
// Whether the object had a class that this build lacks. No field of this build can hold it.
uint8_t gdblood_sys_state_object_is_lost(uint64_t object_id);
// During GDBLOOD_EVENT_TRY: `field` of the class being served holds that object. Refuses this build.
void gdblood_sys_state_refuse(uint64_t object_id, const uint8_t *field, size_t field_len);
// Says once, after the reload, what became of the objects of the class being served.
void gdblood_sys_reload_note(const uint8_t *utf8, size_t len);
// The run of the `@steps` function `name` of an object: 0 if there was none, negative while no step is to come. Kept
// through a reload, but not in a copy or a saved scene.
int64_t gdblood_sys_steps_run(uint64_t object_id, const uint8_t *name, size_t name_len);
void gdblood_sys_steps_set_run(uint64_t object_id, const uint8_t *name, size_t name_len, int64_t run);
int64_t gdblood_sys_steps_new_run(void);
// Takes over the box of a frozen value until no state has it and no callback runs. state_keep counts it like a resource.
void gdblood_sys_frozen_new(uint64_t box);
// Where in memory the value is that begins with `mark`, for `gdblood_sys_counter`.
uint64_t gdblood_sys_place_of(const uint64_t *mark, size_t mark_len);
// How often Blood has the value at `place`; puts `value` there unless it is 0. Of the box that is being mended, or, during
// GDBLOOD_EVENT_MEND_STATES, of an object's state.
uint64_t gdblood_sys_counter(uint64_t place, uint64_t align, uint64_t value);
// Background jobs, as the object sees them. Takes the handler, a Callable, from the value stack, and the box
// `input`, or 0 if there was no room for one: then its handler hears that the job failed. `name` is what errors call the
// job. `lent` are the boxes of frozen values that it reads. Returns the number of the run, or 0 after reporting an error.
uint64_t gdblood_sys_job_start(
    uint64_t function, uint64_t input, const uint64_t *lent, size_t lent_count, uint64_t object_id, const uint8_t *name, size_t name_len);
uint8_t gdblood_sys_job_is_running(uint64_t run);
double gdblood_sys_job_progress(uint64_t run);
void gdblood_sys_job_cancel(uint64_t run);
// What the object's fields for a run now have. A job that was in one of them and is in none now is let go: it is cancelled,
// and nobody hears of its end.
void gdblood_sys_job_fields(uint64_t object_id, const uint64_t *runs, size_t count);
// Runs jobs on a thread of their own until none waits.
void gdblood_sys_job_work(uint64_t thread);
// The same job as its own thread sees it.
void gdblood_sys_job_total(uint64_t job, uint64_t steps);
uint8_t gdblood_sys_job_step(uint64_t job);
// Before and after its thread makes a part of a value for Godot. If the first says 0, Godot is gone, and it must not.
uint8_t gdblood_sys_job_enter_godot(uint64_t job);
void gdblood_sys_job_leave_godot(uint64_t job);
// Takes the value from the top of the thread's stack and keeps it, in a new RefCounted object, until the job's handler has
// returned. Answers with the id of the object.
uint64_t gdblood_sys_job_keep_value(uint64_t handle);
uint8_t gdblood_sys_job_is_cancelled(uint64_t job);
void gdblood_sys_frame_take_box(void *box);
// Takes over one reference to a RefCounted object, given back when the callback returns.
void gdblood_sys_frame_take_reference(uint64_t object_id);
const void *gdblood_sys_frame_virtual_name(void);
uint32_t gdblood_sys_frame_virtual_hash(void);
void gdblood_sys_frame_fail(int32_t error, int32_t argument, int32_t expected);
// Checks the argument count and declares the result type, so that a call which fails before
// returning gives a zero of that type.
uint8_t gdblood_sys_frame_begin_call(int64_t count, int32_t result_type);
uint8_t gdblood_sys_frame_arg_is(int64_t index, int32_t wanted);
uint8_t gdblood_sys_frame_arg_bool(int64_t index);
int64_t gdblood_sys_frame_arg_i64(int64_t index);
double gdblood_sys_frame_arg_f64(int64_t index);
uint64_t gdblood_sys_frame_arg_object(int64_t index);
int64_t gdblood_sys_frame_arg_utf8(int64_t index);
void *gdblood_sys_frame_arg_box(int64_t index, int32_t wanted);
void gdblood_sys_frame_arg_pod(int64_t index, int32_t byte_size);
void gdblood_sys_frame_return_bool(uint8_t value);
void gdblood_sys_frame_return_i64(int64_t value);
void gdblood_sys_frame_return_f64(double value);
void gdblood_sys_frame_return_object(uint64_t object_id);
void gdblood_sys_frame_return_value(int32_t type);
void gdblood_sys_frame_return_ref(uint64_t object_id);
void gdblood_sys_frame_return_utf8(const uint8_t *utf8, size_t len);
void gdblood_sys_frame_return_floats(int32_t type, float a, float b, float c, float d);

// Numbered calls; see gdextension_dispatch.c.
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
typedef struct { int32_t v[2]; } gdblood_vec2i_t;
typedef struct { int32_t v[3]; } gdblood_vec3i_t;
typedef struct { int32_t v[4]; } gdblood_vec4i_t;
typedef struct { float v[6]; } gdblood_f32x6_t;
typedef struct { float v[9]; } gdblood_f32x9_t;
typedef struct { float v[12]; } gdblood_f32x12_t;
typedef struct { float v[16]; } gdblood_f32x16_t;
#define GDBLOOD_METHOD uint32_t number, const uint8_t *method, size_t method_len, int64_t hash
#define GDBLOOD_CELLS4 uint32_t layout, uint64_t a, uint64_t b, uint64_t c, uint64_t d
#define GDBLOOD_CELLS8 GDBLOOD_CELLS4, uint64_t e, uint64_t f, uint64_t g, uint64_t h
#define GDBLOOD_DECLARE_RESULT(suffix, type) \
    type gdblood_sys_call0_##suffix(GDBLOOD_METHOD, uint64_t object_id); \
    type gdblood_sys_call4_##suffix(GDBLOOD_METHOD, uint64_t object_id, GDBLOOD_CELLS4); \
    type gdblood_sys_call8_##suffix(GDBLOOD_METHOD, uint64_t object_id, GDBLOOD_CELLS8);
gdblood_vec2_t gdblood_sys_frame_arg_vec2(int64_t index);
gdblood_vec3_t gdblood_sys_frame_arg_vec3(int64_t index);
gdblood_color_t gdblood_sys_frame_arg_color(int64_t index);
GDBLOOD_DECLARE_RESULT(void, void)
GDBLOOD_DECLARE_RESULT(object, uint64_t)
GDBLOOD_DECLARE_RESULT(i64, int64_t)
GDBLOOD_DECLARE_RESULT(f64, double)
GDBLOOD_DECLARE_RESULT(vec2, gdblood_vec2_t)
GDBLOOD_DECLARE_RESULT(vec3, gdblood_vec3_t)
GDBLOOD_DECLARE_RESULT(vec4, gdblood_color_t)
GDBLOOD_DECLARE_RESULT(vec2i, gdblood_vec2i_t)
GDBLOOD_DECLARE_RESULT(vec3i, gdblood_vec3i_t)
GDBLOOD_DECLARE_RESULT(vec4i, gdblood_vec4i_t)
GDBLOOD_DECLARE_RESULT(f32x6, gdblood_f32x6_t)
GDBLOOD_DECLARE_RESULT(f32x9, gdblood_f32x9_t)
GDBLOOD_DECLARE_RESULT(f32x12, gdblood_f32x12_t)
GDBLOOD_DECLARE_RESULT(f32x16, gdblood_f32x16_t)
void gdblood_sys_call_void_f64(GDBLOOD_METHOD, uint64_t object_id, double value);
void gdblood_sys_call_void_i64(GDBLOOD_METHOD, uint64_t object_id, int64_t value);
void gdblood_sys_call_void_vec2(GDBLOOD_METHOD, uint64_t object_id, gdblood_vec2_t value);
void gdblood_sys_call_void_vec3(GDBLOOD_METHOD, uint64_t object_id, gdblood_vec3_t value);
void gdblood_sys_call_void_vec4(GDBLOOD_METHOD, uint64_t object_id, gdblood_color_t value);
void gdblood_sys_call_void_pod24(GDBLOOD_METHOD, uint64_t object_id, const void *value);
void gdblood_sys_call_void_pod36(GDBLOOD_METHOD, uint64_t object_id, const void *value);
void gdblood_sys_call_void_pod48(GDBLOOD_METHOD, uint64_t object_id, const void *value);
void gdblood_sys_call_void_pod64(GDBLOOD_METHOD, uint64_t object_id, const void *value);
void *gdblood_sys_numbered_method(GDBLOOD_METHOD);
void gdblood_sys_begin_numbered(GDBLOOD_METHOD, uint64_t object_id);
uint64_t gdblood_sys_numbered_singleton(uint32_t number, const uint8_t *name, size_t name_len);
void gdblood_sys_push_pod(const void *value, size_t byte_size);
int32_t gdblood_sys_emit_values(uint64_t object_id, const uint8_t *name, size_t name_len, int64_t count);
int32_t gdblood_sys_emit_values_hashed(
    uint64_t object_id, const uint8_t *name, size_t name_len, uint64_t name_hash, int64_t count);
int32_t gdblood_sys_emit_fast(
    uint64_t object_id, const uint8_t *name, size_t name_len, uint64_t name_hash,
    uint32_t count_and_tags, uint64_t a0, uint64_t a1, uint64_t a2, uint64_t a3);
int64_t gdblood_sys_packed_len(const void *var_ptr, int32_t variant_type);

// Zero-copy Godot PackedFloat32Array buffer handle (linear in Blood, frame-tracked on traps).
void *gdblood_sys_float_buffer_new(uint64_t len);
void *gdblood_sys_float_buffer_filled(uint64_t len, float value);
void gdblood_sys_float_buffer_free(void *handle);
uint64_t gdblood_sys_float_buffer_len(void *handle);
uint8_t gdblood_sys_float_buffer_resize(void *handle, uint64_t new_len);
void gdblood_sys_float_buffer_fill(void *handle, float value);
float gdblood_sys_float_buffer_get(void *handle, uint64_t index);
void gdblood_sys_float_buffer_set(void *handle, uint64_t index, float value);
void gdblood_sys_float_buffer_set_slice(void *handle, uint64_t offset, const float *data, size_t len);
uint8_t gdblood_sys_float_buffer_copy_into(void *handle, uint64_t offset, float *out, size_t len);
void gdblood_sys_float_buffer_set_identity_transforms3d(void *handle, uint64_t count);
void gdblood_sys_float_buffer_set_transform3d(void *handle, uint64_t instance, const void *transform3d);
void gdblood_sys_float_buffer_set_transform2d(void *handle, uint64_t instance, const void *transform2d);
void gdblood_sys_float_buffer_set_translations3d(void *handle, uint64_t start_instance, const void *positions, size_t count);
void gdblood_sys_ptrcall_push_float_buffer(void *handle);
void gdblood_sys_ptrcall_push_float_buffer_bytes(void *handle);
int64_t gdblood_sys_live_float_buffers(void);

// Lock-free seqlock C slab for plain-state classes (<= 16 u64 words), bypassing std.hot per-access crypto.
uint64_t gdblood_sys_plain_block_new(uint64_t count, uint64_t word_count);
void gdblood_sys_plain_block_free(uint64_t handle);
void gdblood_sys_plain_cell_init(
    uint64_t handle, uint64_t cell, uint64_t object_id, const uint64_t *words, size_t word_count);
int64_t gdblood_sys_plain_read(
    uint64_t handle, uint64_t cell, uint64_t object_id, uint64_t *out_words, size_t word_count);
int64_t gdblood_sys_plain_begin_edit(
    uint64_t handle, uint64_t cell, uint64_t object_id, uint8_t in_place, uint64_t *out_words, size_t word_count);
void gdblood_sys_plain_end_edit(
    uint64_t handle, uint64_t cell, uint64_t object_id, const uint64_t *in_words, size_t word_count);
int64_t gdblood_sys_plain_read_for_compare(
    uint64_t handle, uint64_t cell, uint64_t object_id, uint64_t *out_words, size_t word_count);
uint8_t gdblood_sys_plain_restore(
    uint64_t handle, uint64_t cell, uint64_t object_id, const uint64_t *defaults, size_t word_count);
uint8_t gdblood_sys_plain_recover(uint64_t handle, uint64_t cell, uint64_t object_id);
int64_t gdblood_sys_plain_version(uint64_t handle, uint64_t cell, uint64_t object_id);
int64_t gdblood_sys_plain_free(
    uint64_t handle, uint64_t cell, uint64_t object_id, uint8_t saves, uint8_t is_read, uint8_t force_take,
    uint64_t *out_words, size_t word_count);
uint8_t gdblood_sys_plain_take_last(
    uint64_t handle, uint64_t cell, uint64_t object_id, uint64_t *out_words, size_t word_count);
void gdblood_sys_plain_set_last(
    uint64_t handle, uint64_t cell, uint64_t object_id, const uint64_t *in_words, size_t word_count);
int64_t gdblood_sys_plain_find_lost(uint64_t handle);

// Debug-only structured decision/event ring buffer (zero-cost no-ops in release builds).
int32_t gdblood_sys_trace_enabled(void);
void gdblood_sys_trace(const uint8_t *tag, size_t tag_len, int64_t actor, const uint8_t *msg, size_t msg_len);
void gdblood_sys_trace_decision(
    const uint8_t *tag, size_t tag_len, int64_t actor,
    const uint8_t *decision, size_t decision_len,
    const uint8_t *detail, size_t detail_len);
uint64_t gdblood_sys_trace_count(void);
uint64_t gdblood_sys_trace_dropped(void);
void gdblood_sys_trace_clear(void);
int64_t gdblood_sys_trace_dump_json(uint8_t *out_buf, size_t max_len);

// library_builds.c: which build serves a call of the entry symbol.
enum {
    GDBLOOD_BUILD_IS_THIS = 0,  // Start the library this code is in.
    GDBLOOD_BUILD_IS_OPEN = 1,  // Another one has been started.
    GDBLOOD_BUILD_FAILED = 2,
};
typedef void (*gdblood_report_fn)(const char *message);
int32_t gdblood_open_build(
    void *get_proc_address, void *library, void *r_initialization, gdblood_report_fn report);
uint8_t gdblood_can_reload(void);
// Where the library lies that Godot has loaded; empty where that is not known.
const char *gdblood_first_build_path(void);
#ifdef __linux__
// The inode of the library that runs, or 0 if somebody replaced it while Godot loaded it.
uint64_t gdblood_running_file(void);
#endif

// The last value that was pushed, in a box, and the other way round.
void *gdblood_value_take_box(void);
void gdblood_value_push_copy(const void *var_ptr);
// Calls a method of any value or object with the last values that were pushed. Nil if that fails.
void *gdblood_call_box(void *box, const char *method, int64_t arg_count);
// By value, also in lists and dictionaries. Objects are equal if they are the same one.
uint8_t gdblood_boxes_equal(const void *a, const void *b);
// A box with a new object of a class made for it, which extends a RefCounted class of Godot's and has the virtual methods
// in `methods`. The last of those has no name, and the list has to stay.
typedef void (*gdblood_virtual_fn)(void *instance, const void *const *args, void *ret);
typedef struct {
    const char *name;
    gdblood_virtual_fn body;
} gdblood_own_method_t;
void *gdblood_make_own_object(const char *class_name, const char *parent, const gdblood_own_method_t *methods);
// Returns the length of the whole text. `out` ends with a zero.
int64_t gdblood_read_string(const void *string_ptr, char *out, size_t capacity);
// Whether this thread is in Blood code, which can run frames of its own.
uint8_t gdblood_is_in_callback(void);

// live_answers.c. Has the game look for changed resources if `gdblood watch` listens to this library.
void gdblood_answers_begin(void);
#ifdef __linux__
#include <sys/stat.h>
// A file beside the answers. Returns whether it is there.
uint8_t gdblood_live_file(const char *suffix, char *path, size_t capacity, struct stat *out);
uint8_t gdblood_is_same_state(const struct stat *a, const struct stat *b);
// One line for `watch`: the file this is about, by its number, and what became of it.
void gdblood_answer(const struct stat *file, const char *verdict, const char *detail);
#endif

// live_resources.c.
void gdblood_resources_begin(void);
void gdblood_resources_add_loader(void);
void gdblood_resources_remove_loader(void);
void gdblood_look_at_resources(void);  // After every frame.


#ifdef GDBLOOD_MOCK_TEST
// What a thread is about to do when it calls `g_test_race`.
enum {
    GDBLOOD_RACE_CLEAR_ID,
    GDBLOOD_RACE_GIVE,
    GDBLOOD_RACE_TAKE,
    GDBLOOD_RACE_INIT,
    GDBLOOD_RACE_SET_ADDRESS,
    GDBLOOD_RACE_SET_ID,
    GDBLOOD_RACE_DONE,
    GDBLOOD_RACE_READ_ID,
    GDBLOOD_RACE_READ_ADDRESS,
    GDBLOOD_RACE_READ_ID_AGAIN,
};
#endif

#ifdef __cplusplus
}
#endif

#endif  // GDBLOOD_SYS_GDEXTENSION_DISPATCH_H_
