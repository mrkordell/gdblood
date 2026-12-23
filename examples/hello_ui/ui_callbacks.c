// Copyright 2026 gdblood authors.
// Minimal C11 callback address forwarder for the `hello_ui` extension.
//
// Same role as examples/hello_gdblood/hello_callbacks.c: Blood 0.0.19 cannot take
// the address of an `@export` function, so C hands those addresses to Godot.

#include <stddef.h>
#include <stdint.h>

typedef void (*gdblood_init_level_fn)(int32_t level);
typedef void (*gdblood_deinit_level_fn)(int32_t level);
typedef void *(*gdblood_create_instance_fn)(int64_t class_tag, uint8_t notify_postinitialize);
typedef void (*gdblood_free_instance_fn)(int64_t class_tag, void *instance);
typedef uint8_t (*gdblood_set_property_fn)(void *instance, const void *name_sn, const void *value_var);
typedef uint8_t (*gdblood_get_property_fn)(void *instance, const void *name_sn, void *ret_var);
typedef void (*gdblood_notification_fn)(void *instance, int32_t what, uint8_t reversed);
typedef void (*gdblood_call_virtual_fn)(void *instance, const void *const *args, void *ret);
typedef gdblood_call_virtual_fn (*gdblood_get_virtual_fn)(
    int64_t class_tag, const void *name_sn, uint32_t hash);
typedef int32_t (*gdblood_method_call_fn)(
    int64_t method_tag, void *instance, const void *const *args, int64_t arg_count, void *ret_var);

extern uint8_t gdblood_sys_init(
    void *get_proc_address, void *library, void *r_initialization, int32_t min_level,
    gdblood_init_level_fn on_init, gdblood_deinit_level_fn on_deinit);
extern void gdblood_sys_set_dispatch_callbacks(
    gdblood_create_instance_fn create_cb, gdblood_free_instance_fn free_cb,
    gdblood_set_property_fn set_cb, gdblood_get_property_fn get_cb,
    gdblood_get_virtual_fn get_virtual_cb, gdblood_notification_fn notification_cb,
    gdblood_method_call_fn method_call_cb);

// Exported by examples/hello_ui/extension_entry.blood.
extern void gdblood_ui_on_init(int32_t level);
extern void gdblood_ui_on_deinit(int32_t level);
extern void *gdblood_ui_create_instance(int64_t class_tag, uint8_t notify_postinitialize);
extern void gdblood_ui_free_instance(int64_t class_tag, void *instance);
extern int32_t gdblood_ui_select_virtual(int64_t class_tag, const void *name_sn, uint32_t hash);
extern void gdblood_ui_panel_ready(void *instance);
extern void gdblood_ui_meter_draw(void *instance);
extern void gdblood_ui_meter_minimum_size(void *instance, void *ret);
extern void gdblood_ui_meter_gui_input(void *instance, const void *const *args);
extern int32_t gdblood_ui_method_call(
    int64_t method_tag, void *instance, const void *const *args, int64_t arg_count, void *ret_var);

static const void *const k_empty_args = NULL;

static void forward_panel_ready(void *instance, const void *const *args, void *ret) {
    (void)args;
    (void)ret;
    gdblood_ui_panel_ready(instance);
}

static void forward_meter_draw(void *instance, const void *const *args, void *ret) {
    (void)args;
    (void)ret;
    gdblood_ui_meter_draw(instance);
}

static void forward_meter_minimum_size(void *instance, const void *const *args, void *ret) {
    (void)args;
    gdblood_ui_meter_minimum_size(instance, ret);
}

static void forward_meter_gui_input(void *instance, const void *const *args, void *ret) {
    (void)ret;
    gdblood_ui_meter_gui_input(instance, args);
}

static gdblood_call_virtual_fn resolve_virtual_callback(
    int64_t class_tag, const void *name_sn, uint32_t hash) {
    switch (gdblood_ui_select_virtual(class_tag, name_sn, hash)) {
        case 1: return forward_panel_ready;
        case 2: return forward_meter_draw;
        case 3: return forward_meter_minimum_size;
        case 4: return forward_meter_gui_input;
        default: return NULL;
    }
}

static int32_t forward_method_call(
    int64_t method_tag, void *instance, const void *const *args, int64_t arg_count, void *ret_var) {
    return gdblood_ui_method_call(method_tag, instance, args ? args : &k_empty_args, arg_count, ret_var);
}

uint8_t gdblood_ui_bootstrap(void *get_proc_address, void *library, void *r_initialization) {
    uint8_t ok = gdblood_sys_init(
        get_proc_address, library, r_initialization,
        2,  // GDEXTENSION_INITIALIZATION_SCENE
        gdblood_ui_on_init, gdblood_ui_on_deinit);
    if (!ok) {
        return 0;
    }
    gdblood_sys_set_dispatch_callbacks(
        gdblood_ui_create_instance, gdblood_ui_free_instance, NULL, NULL,
        resolve_virtual_callback, NULL, forward_method_call);
    return 1;
}
