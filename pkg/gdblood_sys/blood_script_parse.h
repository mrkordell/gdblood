// Standalone portable C11 parser for `.blood` Godot script metadata.
// Reads class name, base type, global flag, exported fields (with hints/groups/defaults),
// signals, and methods directly from `.blood` source without any external manifest.
#ifndef GDBLOOD_BLOOD_SCRIPT_PARSE_H
#define GDBLOOD_BLOOD_SCRIPT_PARSE_H

#include <stddef.h>
#include <stdint.h>

typedef enum {
    BSP_DEF_NONE = 0,
    BSP_DEF_NIL,
    BSP_DEF_BOOL,
    BSP_DEF_INT,
    BSP_DEF_FLOAT,
    BSP_DEF_STRING,
    BSP_DEF_STRING_NAME,
    BSP_DEF_NODE_PATH,
    BSP_DEF_VEC2,
    BSP_DEF_VEC2I,
    BSP_DEF_VEC3,
    BSP_DEF_VEC3I,
    BSP_DEF_VEC4,
    BSP_DEF_VEC4I,
    BSP_DEF_RECT2,
    BSP_DEF_RECT2I,
    BSP_DEF_COLOR,
    BSP_DEF_EMPTY_ARRAY,
    BSP_DEF_EMPTY_DICT,
} bsp_default_kind_t;

typedef struct {
    bsp_default_kind_t kind;
    int64_t i[4];
    double f[4];
    char *s;
} bsp_default_t;

typedef struct {
    char *name;
    char *type_name;       // Raw Blood type (unwrapped from Option<...>)
    char *class_name;      // Godot class name for Object/Node/Resource, or ""
    char *hint_string;
    char *group;
    char *subgroup;
    int32_t variant_type;  // GDExtensionVariantType, or -1 if unresolved named type
    uint32_t hint;
    uint32_t usage;
    int is_optional;
    int has_default;
    bsp_default_t def;
    int32_t line;
} bsp_property_t;

typedef struct {
    char *name;
    char *type_name;
    int32_t variant_type;
} bsp_arg_t;

typedef struct {
    char *name;
    bsp_arg_t *args;
    size_t arg_count;
    int32_t return_type;
    int32_t line;
} bsp_method_t;

typedef struct {
    char *name;            // snake_case Godot signal name
    bsp_arg_t *args;
    size_t arg_count;
    int32_t line;
} bsp_signal_t;

typedef struct {
    int ok;                // 1 if a valid `@derive(...Class...) pub struct Name.State` was parsed
    int is_script;         // 1 if marked `/// @script`
    int is_global;         // 1 if marked `/// @script global` or `/// @global`
    int is_tool;           // 1 if marked `/// @tool`
    char *class_name;
    char *base_type;
    int32_t class_line;
    bsp_property_t *properties;
    size_t property_count;
    bsp_method_t *methods;
    size_t method_count;
    bsp_signal_t *signals;
    size_t signal_count;
} bsp_script_t;

// Parses `.blood` source code into `out`. Always call `bsp_script_free(out)` when done.
void bsp_parse_source(const char *source, bsp_script_t *out);
void bsp_script_free(bsp_script_t *script);

// Generates a minimal metadata-only `.blood` stub (class header, exported fields, signals,
// zero function bodies) suitable for exported `.pck` archives without shipping source code.
// Caller must `free()` the returned string. Returns NULL on allocation failure.
char *bsp_strip_source(const char *source);

#endif
