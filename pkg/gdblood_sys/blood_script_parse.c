// Standalone portable C11 parser for `.blood` Godot script metadata.
// Zero OS-specific headers, zero POSIX extensions (`strsep`/`stpcpy`/`strdup`/`strndup`).
#include "blood_script_parse.h"

#include <ctype.h>
#include <errno.h>
#include <limits.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

// Godot VariantType constants (stable across Godot 4.x).
enum {
    V_NIL = 0,
    V_BOOL = 1,
    V_INT = 2,
    V_FLOAT = 3,
    V_STRING = 4,
    V_VECTOR2 = 5,
    V_VECTOR2I = 6,
    V_RECT2 = 7,
    V_RECT2I = 8,
    V_VECTOR3 = 9,
    V_VECTOR3I = 10,
    V_TRANSFORM2D = 11,
    V_VECTOR4 = 12,
    V_VECTOR4I = 13,
    V_PLANE = 14,
    V_QUATERNION = 15,
    V_AABB = 16,
    V_BASIS = 17,
    V_TRANSFORM3D = 18,
    V_PROJECTION = 19,
    V_COLOR = 20,
    V_STRING_NAME = 21,
    V_NODE_PATH = 22,
    V_RID = 23,
    V_OBJECT = 24,
    V_CALLABLE = 25,
    V_SIGNAL = 26,
    V_DICTIONARY = 27,
    V_ARRAY = 28,
    V_PACKED_BYTE_ARRAY = 29,
    V_PACKED_INT32_ARRAY = 30,
    V_PACKED_INT64_ARRAY = 31,
    V_PACKED_FLOAT32_ARRAY = 32,
    V_PACKED_FLOAT64_ARRAY = 33,
    V_PACKED_STRING_ARRAY = 34,
    V_PACKED_VECTOR2_ARRAY = 35,
    V_PACKED_VECTOR3_ARRAY = 36,
    V_PACKED_COLOR_ARRAY = 37,
    V_PACKED_VECTOR4_ARRAY = 38,
};

// Godot PropertyHint constants.
enum {
    HINT_NONE = 0,
    HINT_RANGE = 1,
    HINT_ENUM = 2,
    HINT_FLAGS = 6,
    HINT_LAYERS_2D_RENDER = 7,
    HINT_LAYERS_2D_PHYSICS = 8,
    HINT_LAYERS_2D_NAVIGATION = 9,
    HINT_LAYERS_3D_RENDER = 10,
    HINT_LAYERS_3D_PHYSICS = 11,
    HINT_LAYERS_3D_NAVIGATION = 12,
    HINT_FILE = 13,
    HINT_DIR = 14,
    HINT_MULTILINE_TEXT = 18,
    HINT_PLACEHOLDER_TEXT = 19,
    HINT_COLOR_NO_ALPHA = 20,
    HINT_LAYERS_AVOIDANCE = 36,
};

// Godot PropertyUsageFlags.
enum {
    USAGE_DEFAULT = 6,
    USAGE_SCRIPT_VARIABLE = 4096,
    USAGE_NIL_IS_VARIANT = 131072,
};

// ---- Portable string utilities ---------------------------------------------

static char *bsp_strndup(const char *s, size_t n) {
    char *r = (char *)malloc(n + 1);
    if (!r) return NULL;
    if (n) memcpy(r, s, n);
    r[n] = '\0';
    return r;
}

static char *bsp_strdup(const char *s) {
    return bsp_strndup(s ? s : "", s ? strlen(s) : 0);
}

static int is_ident_start(unsigned char c) {
    return isalpha(c) || c == '_';
}

static int is_ident_char(unsigned char c) {
    return isalnum(c) || c == '_';
}

typedef struct {
    char *data;
    size_t len;
    size_t cap;
} strbuf_t;

static void sb_append_n(strbuf_t *sb, const char *s, size_t n) {
    if (sb->len + n + 1 > sb->cap) {
        size_t cap = sb->cap ? sb->cap * 2 : 128;
        while (cap < sb->len + n + 1) cap *= 2;
        char *grown = (char *)realloc(sb->data, cap);
        if (!grown) return;
        sb->data = grown;
        sb->cap = cap;
    }
    if (n) memcpy(sb->data + sb->len, s, n);
    sb->len += n;
    sb->data[sb->len] = '\0';
}

static void sb_append(strbuf_t *sb, const char *s) {
    if (s) sb_append_n(sb, s, strlen(s));
}

static void sb_push(strbuf_t *sb, char c) {
    sb_append_n(sb, &c, 1);
}

static char *sb_take(strbuf_t *sb) {
    if (!sb->data) return bsp_strdup("");
    char *r = sb->data;
    sb->data = NULL;
    sb->len = sb->cap = 0;
    return r;
}

// Convert PascalCase (e.g. "HalfTurn", "HPChanged") to Godot snake_case ("half_turn", "hp_changed").
static char *to_snake_case(const char *name) {
    strbuf_t sb = {0};
    const size_t n = strlen(name);
    for (size_t i = 0; i < n; ++i) {
        unsigned char c = (unsigned char)name[i];
        if (isupper(c)) {
            if (i > 0 && (islower((unsigned char)name[i - 1]) || isdigit((unsigned char)name[i - 1]) ||
                          (i + 1 < n && islower((unsigned char)name[i + 1]) && isupper((unsigned char)name[i - 1])))) {
                sb_push(&sb, '_');
            }
            sb_push(&sb, (char)tolower(c));
        } else {
            sb_push(&sb, (char)c);
        }
    }
    return sb_take(&sb);
}

// Convert PascalCase enum variant ("VeryRare") to Godot display choices ("Very Rare").
static char *to_spaced_choice(const char *name) {
    strbuf_t sb = {0};
    const size_t n = strlen(name);
    for (size_t i = 0; i < n; ++i) {
        unsigned char c = (unsigned char)name[i];
        if (i > 0 && isupper(c) && islower((unsigned char)name[i - 1])) sb_push(&sb, ' ');
        sb_push(&sb, (char)c);
    }
    return sb_take(&sb);
}

// ---- Local enum table (for `@derive(GodotType)` enums in the same file) ----

typedef struct {
    char *name;
    char **variants;
    size_t variant_count;
    char *choices;
} local_enum_t;

typedef struct {
    local_enum_t *items;
    size_t count;
} enum_table_t;

static void enum_table_free(enum_table_t *t) {
    for (size_t i = 0; i < t->count; ++i) {
        free(t->items[i].name);
        for (size_t j = 0; j < t->items[i].variant_count; ++j) free(t->items[i].variants[j]);
        free(t->items[i].variants);
        free(t->items[i].choices);
    }
    free(t->items);
    t->items = NULL;
    t->count = 0;
}

static const local_enum_t *enum_table_find(const enum_table_t *t, const char *name) {
    if (!name) return NULL;
    const char *dot = strrchr(name, '.');
    const char *short_name = dot ? dot + 1 : name;
    for (size_t i = 0; i < t->count; ++i) {
        if (strcmp(t->items[i].name, short_name) == 0) return &t->items[i];
    }
    return NULL;
}

// ---- Lexer helpers ---------------------------------------------------------

typedef struct {
    const char *src;
    size_t pos;
    size_t len;
    int32_t line;
} lexer_t;

static void lex_init(lexer_t *lx, const char *src) {
    lx->src = src ? src : "";
    lx->pos = 0;
    lx->len = strlen(lx->src);
    lx->line = 1;
}

static char lex_peek(const lexer_t *lx) {
    return lx->pos < lx->len ? lx->src[lx->pos] : '\0';
}

static char lex_peek_at(const lexer_t *lx, size_t off) {
    return lx->pos + off < lx->len ? lx->src[lx->pos + off] : '\0';
}

static char lex_next(lexer_t *lx) {
    if (lx->pos >= lx->len) return '\0';
    char c = lx->src[lx->pos++];
    if (c == '\n') lx->line++;
    return c;
}

static void skip_string(lexer_t *lx) {
    // Handles `"..."`, `r"..."`, `"""..."""`.
    if (lex_peek(lx) == 'r' && lex_peek_at(lx, 1) == '"') {
        lex_next(lx);
        lex_next(lx);
        while (lx->pos < lx->len && lex_peek(lx) != '"') lex_next(lx);
        if (lex_peek(lx) == '"') lex_next(lx);
        return;
    }
    if (lex_peek(lx) == '"' && lex_peek_at(lx, 1) == '"' && lex_peek_at(lx, 2) == '"') {
        lex_next(lx); lex_next(lx); lex_next(lx);
        while (lx->pos < lx->len) {
            if (lex_peek(lx) == '"' && lex_peek_at(lx, 1) == '"' && lex_peek_at(lx, 2) == '"') {
                lex_next(lx); lex_next(lx); lex_next(lx);
                return;
            }
            lex_next(lx);
        }
        return;
    }
    if (lex_peek(lx) == '"') {
        lex_next(lx);
        while (lx->pos < lx->len) {
            char c = lex_next(lx);
            if (c == '\\' && lx->pos < lx->len) { lex_next(lx); continue; }
            if (c == '"') return;
        }
    }
}

static void skip_char_lit(lexer_t *lx) {
    if (lex_peek(lx) != '\'') return;
    lex_next(lx);
    if (lex_peek(lx) == '\\') lex_next(lx);
    if (lx->pos < lx->len) lex_next(lx);
    if (lex_peek(lx) == '\'') lex_next(lx);
}

static void skip_line_comment(lexer_t *lx) {
    while (lx->pos < lx->len && lex_peek(lx) != '\n') lex_next(lx);
}

static void skip_ws_and_comments(lexer_t *lx) {
    while (lx->pos < lx->len) {
        unsigned char c = (unsigned char)lex_peek(lx);
        if (isspace(c)) {
            lex_next(lx);
        } else if (c == '/' && lex_peek_at(lx, 1) == '/') {
            skip_line_comment(lx);
        } else {
            break;
        }
    }
}

static void skip_ws_inline(lexer_t *lx) {
    while (lx->pos < lx->len && (lex_peek(lx) == ' ' || lex_peek(lx) == '\t' || lex_peek(lx) == '\r')) {
        lex_next(lx);
    }
}

// Skips balanced `open..close` (with current char at `open`).
static void skip_balanced(lexer_t *lx, char open_ch, char close_ch) {
    if (lex_peek(lx) != open_ch) return;
    int depth = 0;
    while (lx->pos < lx->len) {
        char c = lex_peek(lx);
        if (c == '/' && lex_peek_at(lx, 1) == '/') {
            skip_line_comment(lx);
            continue;
        }
        if (c == '"' || (c == 'r' && lex_peek_at(lx, 1) == '"')) {
            skip_string(lx);
            continue;
        }
        if (c == '\'') {
            skip_char_lit(lx);
            continue;
        }
        lex_next(lx);
        if (c == open_ch) depth++;
        else if (c == close_ch) {
            depth--;
            if (depth == 0) return;
        }
    }
}

// Reads a Blood string literal (at `"`) into a newly allocated unescaped C string.
static char *read_string_lit(lexer_t *lx) {
    strbuf_t sb = {0};
    if (lex_peek(lx) == 'r' && lex_peek_at(lx, 1) == '"') {
        lex_next(lx); lex_next(lx);
        while (lx->pos < lx->len && lex_peek(lx) != '"') sb_push(&sb, lex_next(lx));
        if (lex_peek(lx) == '"') lex_next(lx);
        return sb_take(&sb);
    }
    if (lex_peek(lx) != '"') return bsp_strdup("");
    lex_next(lx);
    while (lx->pos < lx->len) {
        char c = lex_next(lx);
        if (c == '"') break;
        if (c == '\\' && lx->pos < lx->len) {
            char e = lex_next(lx);
            switch (e) {
                case 'n': sb_push(&sb, '\n'); break;
                case 'r': sb_push(&sb, '\r'); break;
                case 't': sb_push(&sb, '\t'); break;
                case '\\': sb_push(&sb, '\\'); break;
                case '"': sb_push(&sb, '"'); break;
                case '0': sb_push(&sb, '\0'); break;
                default: sb_push(&sb, e); break;
            }
        } else {
            sb_push(&sb, c);
        }
    }
    return sb_take(&sb);
}

static char *read_ident(lexer_t *lx) {
    // Supports raw identifiers like `r#match` -> `match`.
    size_t start = lx->pos;
    if (lex_peek(lx) == 'r' && lex_peek_at(lx, 1) == '#' && is_ident_start((unsigned char)lex_peek_at(lx, 2))) {
        lex_next(lx);
        lex_next(lx);
        start = lx->pos;
    }
    while (lx->pos < lx->len && is_ident_char((unsigned char)lex_peek(lx))) lex_next(lx);
    return bsp_strndup(lx->src + start, lx->pos - start);
}

static char *read_dotted_ident(lexer_t *lx) {
    strbuf_t sb = {0};
    for (;;) {
        if (!is_ident_start((unsigned char)lex_peek(lx))) break;
        char *part = read_ident(lx);
        sb_append(&sb, part);
        free(part);
        if (lex_peek(lx) == '.' && is_ident_start((unsigned char)lex_peek_at(lx, 1))) {
            sb_push(&sb, lex_next(lx));
        } else {
            break;
        }
    }
    return sb_take(&sb);
}

// Reads a Blood type expression (e.g. `gdblood.Color`, `Option<gdblood.Node2D>`, `Vec<str>`, `Map<str, i64>`).
static char *read_type_expr(lexer_t *lx) {
    skip_ws_and_comments(lx);
    size_t start = lx->pos;
    int angle = 0, paren = 0, bracket = 0;
    while (lx->pos < lx->len) {
        char c = lex_peek(lx);
        if (angle == 0 && paren == 0 && bracket == 0) {
            if (c == '=' || c == ',' || c == ')' || c == '}' || c == '\n' || c == '\r' || c == '{') break;
            if (c == '/' && lex_peek_at(lx, 1) == '/') break;
            if (c == '-' && lex_peek_at(lx, 1) == '>') break;
            if (isspace((unsigned char)c)) {
                // Stop before `needs` / `fails` / `where` keywords or another token after a complete type.
                size_t saved_pos = lx->pos;
                int32_t saved_line = lx->line;
                skip_ws_inline(lx);
                char next = lex_peek(lx);
                if (next == '<' || next == '.') {
                    continue;
                }
                lx->pos = saved_pos;
                lx->line = saved_line;
                break;
            }
        }
        if (c == '<') angle++;
        else if (c == '>' && angle > 0) angle--;
        else if (c == '(') paren++;
        else if (c == ')' && paren > 0) paren--;
        else if (c == '[') bracket++;
        else if (c == ']' && bracket > 0) bracket--;
        lex_next(lx);
    }
    size_t end = lx->pos;
    while (end > start && isspace((unsigned char)lx->src[end - 1])) end--;
    return bsp_strndup(lx->src + start, end - start);
}

// ---- Type mapping ----------------------------------------------------------

static const char *strip_prefix(const char *s, const char *prefix) {
    size_t n = strlen(prefix);
    return strncmp(s, prefix, n) == 0 ? s + n : s;
}

static char *trim_copy(const char *s) {
    while (*s && isspace((unsigned char)*s)) s++;
    size_t n = strlen(s);
    while (n > 0 && isspace((unsigned char)s[n - 1])) n--;
    return bsp_strndup(s, n);
}

// Unwraps `Option<Inner>` or `std.Option<Inner>`. Returns NULL if not Option.
static char *unwrap_generic(const char *ty, const char *outer) {
    const char *p = strip_prefix(ty, "std.");
    size_t n = strlen(outer);
    if (strncmp(p, outer, n) != 0 || p[n] != '<') return NULL;
    size_t len = strlen(p);
    if (len <= n + 2 || p[len - 1] != '>') return NULL;
    char *inner = bsp_strndup(p + n + 1, len - n - 2);
    char *trimmed = trim_copy(inner);
    free(inner);
    return trimmed;
}

static int32_t map_blood_type(const char *raw_ty, const enum_table_t *enums, char **out_class_name, int *out_optional, char **out_enum_choices) {
    if (out_class_name) *out_class_name = NULL;
    if (out_optional) *out_optional = 0;
    if (out_enum_choices) *out_enum_choices = NULL;
    if (!raw_ty || !*raw_ty) return V_NIL;

    char *trimmed = trim_copy(raw_ty);
    char *opt = unwrap_generic(trimmed, "Option");
    if (opt) {
        if (out_optional) *out_optional = 1;
        free(trimmed);
        trimmed = opt;
    }

    const char *t = strip_prefix(trimmed, "gdblood.");
    t = strip_prefix(t, "std.");

    int32_t vt = -1;
    if (strcmp(t, "bool") == 0) vt = V_BOOL;
    else if (strcmp(t, "i8") == 0 || strcmp(t, "i16") == 0 || strcmp(t, "i32") == 0 || strcmp(t, "i64") == 0 ||
             strcmp(t, "u8") == 0 || strcmp(t, "u16") == 0 || strcmp(t, "u32") == 0 || strcmp(t, "u64") == 0) vt = V_INT;
    else if (strcmp(t, "f32") == 0 || strcmp(t, "f64") == 0) vt = V_FLOAT;
    else if (strcmp(t, "str") == 0) vt = V_STRING;
    else if (strcmp(t, "Vector2") == 0) vt = V_VECTOR2;
    else if (strcmp(t, "Vector2i") == 0) vt = V_VECTOR2I;
    else if (strcmp(t, "Rect2") == 0) vt = V_RECT2;
    else if (strcmp(t, "Rect2i") == 0) vt = V_RECT2I;
    else if (strcmp(t, "Vector3") == 0) vt = V_VECTOR3;
    else if (strcmp(t, "Vector3i") == 0) vt = V_VECTOR3I;
    else if (strcmp(t, "Transform2D") == 0) vt = V_TRANSFORM2D;
    else if (strcmp(t, "Vector4") == 0) vt = V_VECTOR4;
    else if (strcmp(t, "Vector4i") == 0) vt = V_VECTOR4I;
    else if (strcmp(t, "Plane") == 0) vt = V_PLANE;
    else if (strcmp(t, "Quaternion") == 0) vt = V_QUATERNION;
    else if (strcmp(t, "AABB") == 0) vt = V_AABB;
    else if (strcmp(t, "Basis") == 0) vt = V_BASIS;
    else if (strcmp(t, "Transform3D") == 0) vt = V_TRANSFORM3D;
    else if (strcmp(t, "Projection") == 0) vt = V_PROJECTION;
    else if (strcmp(t, "Color") == 0) vt = V_COLOR;
    else if (strcmp(t, "StringName") == 0) vt = V_STRING_NAME;
    else if (strcmp(t, "NodePath") == 0) vt = V_NODE_PATH;
    else if (strcmp(t, "RID") == 0) vt = V_RID;
    else if (strcmp(t, "Callable") == 0) vt = V_CALLABLE;
    else if (strcmp(t, "Signal") == 0) vt = V_SIGNAL;
    else if (strcmp(t, "Variant") == 0) vt = V_NIL;
    else if (strncmp(t, "Map<", 4) == 0) vt = V_DICTIONARY;
    else if (strncmp(t, "Flags<", 6) == 0) vt = V_INT;
    else {
        char *elem = unwrap_generic(trimmed, "Vec");
        if (elem) {
            const char *et = strip_prefix(elem, "gdblood.");
            if (strcmp(et, "u8") == 0) vt = V_PACKED_BYTE_ARRAY;
            else if (strcmp(et, "i32") == 0) vt = V_PACKED_INT32_ARRAY;
            else if (strcmp(et, "i64") == 0) vt = V_PACKED_INT64_ARRAY;
            else if (strcmp(et, "f32") == 0) vt = V_PACKED_FLOAT32_ARRAY;
            else if (strcmp(et, "f64") == 0) vt = V_PACKED_FLOAT64_ARRAY;
            else if (strcmp(et, "str") == 0) vt = V_PACKED_STRING_ARRAY;
            else if (strcmp(et, "Vector2") == 0) vt = V_PACKED_VECTOR2_ARRAY;
            else if (strcmp(et, "Vector3") == 0) vt = V_PACKED_VECTOR3_ARRAY;
            else if (strcmp(et, "Color") == 0) vt = V_PACKED_COLOR_ARRAY;
            else if (strcmp(et, "Vector4") == 0) vt = V_PACKED_VECTOR4_ARRAY;
            else vt = V_ARRAY;
            free(elem);
        } else {
            const local_enum_t *en = enums ? enum_table_find(enums, t) : NULL;
            if (en) {
                vt = V_INT;
                if (out_enum_choices) *out_enum_choices = bsp_strdup(en->choices);
            } else {
                // Engine object/Node/Resource class (or Godot enum like `Control.FocusMode` — resolved by host via ClassDB).
                vt = -1;
                if (out_class_name) *out_class_name = bsp_strdup(t);
            }
        }
    }

    free(trimmed);
    return vt;
}

// ---- Default expression parsing --------------------------------------------

static int parse_number_list(const char *s, double *out, int max_n) {
    int count = 0;
    const char *p = s;
    const char *open = strpbrk(s, "({");
    if (open) p = open + 1;
    while (*p && count < max_n) {
        while (*p) {
            if (isdigit((unsigned char)*p)) break;
            if ((*p == '-' || *p == '+') && (isdigit((unsigned char)p[1]) || (p[1] == '.' && isdigit((unsigned char)p[2])))) break;
            if (*p == '.' && isdigit((unsigned char)p[1])) break;
            p++;
        }
        if (!*p) break;
        char *end = NULL;
        double v = strtod(p, &end);
        if (end == p) { p++; continue; }
        out[count++] = v;
        p = end;
        // Skip optional type suffix like `i32`, `f64`.
        while (*p && (isalnum((unsigned char)*p) || *p == '_')) p++;
    }
    return count;
}

static int parse_i64_literal(const char *s, int64_t *out) {
    while (*s && isspace((unsigned char)*s)) s++;
    if (!*s) return 0;
    char buf[128];
    size_t n = 0;
    int sign = 1;
    if (*s == '-') { sign = -1; s++; }
    else if (*s == '+') { s++; }
    int base = 10;
    if (s[0] == '0' && (s[1] == 'x' || s[1] == 'X')) { base = 16; s += 2; }
    while (*s && n + 1 < sizeof(buf)) {
        if (*s == '_') { s++; continue; }
        if (base == 16 ? isxdigit((unsigned char)*s) : isdigit((unsigned char)*s)) {
            buf[n++] = *s++;
        } else {
            break;
        }
    }
    if (n == 0) return 0;
    buf[n] = '\0';
    // Reject floats (`.` followed by digit or `e`/`E` in base 10).
    if (base == 10 && (*s == '.' || *s == 'e' || *s == 'E')) return 0;
    errno = 0;
    char *end = NULL;
    uint64_t mag = strtoull(buf, &end, base);
    if (errno == ERANGE || end != buf + n) return 0;
    uint64_t limit = (uint64_t)INT64_MAX + (sign < 0 ? 1ULL : 0ULL);
    if (mag > limit) return 0;
    *out = sign < 0 ? (int64_t)(0ULL - mag) : (int64_t)mag;
    return 1;
}

static int parse_f64_literal(const char *s, double *out) {
    while (*s && isspace((unsigned char)*s)) s++;
    if (!*s) return 0;
    char buf[128];
    size_t n = 0;
    while (*s && n + 1 < sizeof(buf)) {
        if (*s == '_') { s++; continue; }
        if (isdigit((unsigned char)*s) || *s == '.' || *s == '-' || *s == '+' || *s == 'e' || *s == 'E') {
            buf[n++] = *s++;
        } else {
            break;
        }
    }
    if (n == 0) return 0;
    buf[n] = '\0';
    char *end = NULL;
    double v = strtod(buf, &end);
    if (end != buf + n) return 0;
    *out = v;
    return 1;
}

static int parse_default_expr(const char *raw_expr, int32_t variant_type, const char *raw_type, const enum_table_t *enums, bsp_default_t *out) {
    memset(out, 0, sizeof(*out));
    char *expr = trim_copy(raw_expr);
    if (!*expr) { free(expr); return 0; }

    // Unwrap `.Some(...)` for Option<T>.
    if (strncmp(expr, ".Some(", 6) == 0 && expr[strlen(expr) - 1] == ')') {
        char *inner = bsp_strndup(expr + 6, strlen(expr) - 7);
        int ok = parse_default_expr(inner, variant_type, raw_type, enums, out);
        free(inner);
        free(expr);
        return ok;
    }

    // `.None`, `Option.None`, `.Nil`, `Variant.Nil`, `*.none()`.
    size_t elen = strlen(expr);
    if (strcmp(expr, ".None") == 0 || strcmp(expr, "Option.None") == 0 || strcmp(expr, "std.Option.None") == 0 ||
        strcmp(expr, ".Nil") == 0 || strcmp(expr, "Variant.Nil") == 0 || strcmp(expr, "gdblood.Variant.Nil") == 0 ||
        (elen >= 7 && strcmp(expr + elen - 7, ".none()") == 0)) {
        out->kind = BSP_DEF_NIL;
        free(expr);
        return 1;
    }

    if (variant_type == V_BOOL) {
        if (strcmp(expr, "true") == 0 || strcmp(expr, "false") == 0) {
            out->kind = BSP_DEF_BOOL;
            out->i[0] = strcmp(expr, "true") == 0 ? 1 : 0;
            free(expr);
            return 1;
        }
    }

    if (variant_type == V_INT) {
        if (parse_i64_literal(expr, &out->i[0])) {
            out->kind = BSP_DEF_INT;
            free(expr);
            return 1;
        }
        // Local enum variant `.Common` or `Rarity.VeryRare`.
        const local_enum_t *en = enums ? enum_table_find(enums, raw_type) : NULL;
        if (en) {
            const char *dot = strrchr(expr, '.');
            const char *vname = dot ? dot + 1 : expr;
            for (size_t j = 0; j < en->variant_count; ++j) {
                if (strcmp(en->variants[j], vname) == 0) {
                    out->kind = BSP_DEF_INT;
                    out->i[0] = (int64_t)j;
                    free(expr);
                    return 1;
                }
            }
        }
    }

    if (variant_type == V_FLOAT) {
        if (parse_f64_literal(expr, &out->f[0])) {
            out->kind = BSP_DEF_FLOAT;
            free(expr);
            return 1;
        }
    }

    if (variant_type == V_STRING || variant_type == V_STRING_NAME || variant_type == V_NODE_PATH) {
        const char *q = strchr(expr, '"');
        if (q) {
            lexer_t lx;
            lex_init(&lx, q > expr && q[-1] == 'r' ? q - 1 : q);
            out->s = read_string_lit(&lx);
            out->kind = variant_type == V_STRING ? BSP_DEF_STRING
                      : variant_type == V_STRING_NAME ? BSP_DEF_STRING_NAME : BSP_DEF_NODE_PATH;
            free(expr);
            return 1;
        }
    }

    if (variant_type == V_COLOR) {
        out->kind = BSP_DEF_COLOR;
        out->f[0] = out->f[1] = out->f[2] = 0.0;
        out->f[3] = 1.0;
        if (strstr(expr, ".WHITE")) { out->f[0] = out->f[1] = out->f[2] = out->f[3] = 1.0; free(expr); return 1; }
        if (strstr(expr, ".BLACK")) { free(expr); return 1; }
        if (strstr(expr, ".TRANSPARENT")) { out->f[3] = 0.0; free(expr); return 1; }
        if (strstr(expr, ".RED")) { out->f[0] = 1.0; free(expr); return 1; }
        if (strstr(expr, ".GREEN")) { out->f[1] = 1.0; free(expr); return 1; }
        if (strstr(expr, ".BLUE")) { out->f[2] = 1.0; free(expr); return 1; }
        double nums[4] = {0, 0, 0, 1};
        int n = parse_number_list(expr, nums, 4);
        if (n >= 3) {
            out->f[0] = nums[0]; out->f[1] = nums[1]; out->f[2] = nums[2];
            out->f[3] = n >= 4 ? nums[3] : 1.0;
            free(expr);
            return 1;
        }
        out->kind = BSP_DEF_NONE;
    }

    if (variant_type == V_VECTOR2 || variant_type == V_VECTOR2I) {
        double nums[2] = {0, 0};
        int ok = 0;
        if (strstr(expr, ".ZERO")) { ok = 1; }
        else if (strstr(expr, ".ONE")) { nums[0] = nums[1] = 1.0; ok = 1; }
        else if (strstr(expr, ".UP")) { nums[1] = -1.0; ok = 1; }
        else if (strstr(expr, ".DOWN")) { nums[1] = 1.0; ok = 1; }
        else if (strstr(expr, ".LEFT")) { nums[0] = -1.0; ok = 1; }
        else if (strstr(expr, ".RIGHT")) { nums[0] = 1.0; ok = 1; }
        else if (parse_number_list(expr, nums, 2) == 2) { ok = 1; }
        if (ok) {
            out->kind = variant_type == V_VECTOR2 ? BSP_DEF_VEC2 : BSP_DEF_VEC2I;
            out->f[0] = nums[0]; out->f[1] = nums[1];
            out->i[0] = (int64_t)nums[0]; out->i[1] = (int64_t)nums[1];
            free(expr);
            return 1;
        }
    }

    if (variant_type == V_VECTOR3 || variant_type == V_VECTOR3I) {
        double nums[3] = {0, 0, 0};
        int ok = 0;
        if (strstr(expr, ".ZERO")) { ok = 1; }
        else if (strstr(expr, ".ONE")) { nums[0] = nums[1] = nums[2] = 1.0; ok = 1; }
        else if (parse_number_list(expr, nums, 3) == 3) { ok = 1; }
        if (ok) {
            out->kind = variant_type == V_VECTOR3 ? BSP_DEF_VEC3 : BSP_DEF_VEC3I;
            for (int k = 0; k < 3; ++k) { out->f[k] = nums[k]; out->i[k] = (int64_t)nums[k]; }
            free(expr);
            return 1;
        }
    }

    if (variant_type == V_VECTOR4 || variant_type == V_VECTOR4I || variant_type == V_RECT2 || variant_type == V_RECT2I) {
        double nums[4] = {0, 0, 0, 0};
        int ok = 0;
        if (strstr(expr, ".ZERO")) { ok = 1; }
        else if (strstr(expr, ".ONE")) { nums[0] = nums[1] = nums[2] = nums[3] = 1.0; ok = 1; }
        else if (parse_number_list(expr, nums, 4) == 4) { ok = 1; }
        if (ok) {
            out->kind = variant_type == V_VECTOR4 ? BSP_DEF_VEC4
                      : variant_type == V_VECTOR4I ? BSP_DEF_VEC4I
                      : variant_type == V_RECT2 ? BSP_DEF_RECT2 : BSP_DEF_RECT2I;
            for (int k = 0; k < 4; ++k) { out->f[k] = nums[k]; out->i[k] = (int64_t)nums[k]; }
            free(expr);
            return 1;
        }
    }

    if ((variant_type == V_ARRAY || (variant_type >= V_PACKED_BYTE_ARRAY && variant_type <= V_PACKED_VECTOR4_ARRAY)) &&
        (strcmp(expr, "[]") == 0 || strstr(expr, "Vec.new") != NULL)) {
        out->kind = BSP_DEF_EMPTY_ARRAY;
        free(expr);
        return 1;
    }

    if (variant_type == V_DICTIONARY && strstr(expr, "Map.new") != NULL) {
        out->kind = BSP_DEF_EMPTY_DICT;
        free(expr);
        return 1;
    }

    free(expr);
    return 0;
}

// ---- Attribute & doc-marker helpers ----------------------------------------

typedef struct {
    int is_export;
    uint32_t hint;
    char *hint_string;
    char *group;
    char *subgroup;
} field_attr_t;

static void field_attr_free(field_attr_t *a) {
    free(a->hint_string);
    free(a->group);
    free(a->subgroup);
    memset(a, 0, sizeof(*a));
}

static uint32_t layers_hint_of(const char *val) {
    if (strcmp(val, "2d_render") == 0) return HINT_LAYERS_2D_RENDER;
    if (strcmp(val, "2d_physics") == 0) return HINT_LAYERS_2D_PHYSICS;
    if (strcmp(val, "2d_navigation") == 0) return HINT_LAYERS_2D_NAVIGATION;
    if (strcmp(val, "3d_render") == 0) return HINT_LAYERS_3D_RENDER;
    if (strcmp(val, "3d_physics") == 0) return HINT_LAYERS_3D_PHYSICS;
    if (strcmp(val, "3d_navigation") == 0) return HINT_LAYERS_3D_NAVIGATION;
    if (strcmp(val, "avoidance") == 0) return HINT_LAYERS_AVOIDANCE;
    return HINT_NONE;
}

// Parses `@gdblood.Class(...)` or `@Class(...)` arguments (lx positioned at `(`).
static void parse_class_field_attr(lexer_t *lx, field_attr_t *out) {
    if (lex_peek(lx) != '(') return;
    lex_next(lx);  // consume '('
    while (lx->pos < lx->len) {
        size_t before = lx->pos;
        skip_ws_and_comments(lx);
        char c = lex_peek(lx);
        if (c == ')' || c == '\0') {
            if (c == ')') lex_next(lx);
            return;
        }
        if (!is_ident_start((unsigned char)c)) {
            if (c == '"' || (c == 'r' && lex_peek_at(lx, 1) == '"')) skip_string(lx);
            else if (c == '(') skip_balanced(lx, '(', ')');
            else if (c == '[') skip_balanced(lx, '[', ']');
            else if (c == '{') skip_balanced(lx, '{', '}');
            else lex_next(lx);
            continue;
        }
        char *key = read_ident(lx);
        skip_ws_and_comments(lx);
        if (lex_peek(lx) == ':') {
            lex_next(lx);
            skip_ws_and_comments(lx);
            char vc = lex_peek(lx);
            if (strcmp(key, "export") == 0) {
                char *val = read_ident(lx);
                if (strcmp(val, "true") == 0) out->is_export = 1;
                free(val);
            } else if (vc == '"' || (vc == 'r' && lex_peek_at(lx, 1) == '"')) {
                char *val = read_string_lit(lx);
                if (strcmp(key, "range") == 0) { out->hint = HINT_RANGE; free(out->hint_string); out->hint_string = val; }
                else if (strcmp(key, "options") == 0) { out->hint = HINT_ENUM; free(out->hint_string); out->hint_string = val; }
                else if (strcmp(key, "flags") == 0) { out->hint = HINT_FLAGS; free(out->hint_string); out->hint_string = val; }
                else if (strcmp(key, "layers") == 0) { out->hint = layers_hint_of(val); free(val); }
                else if (strcmp(key, "file") == 0) { out->hint = HINT_FILE; free(out->hint_string); out->hint_string = strcmp(val, "*") == 0 ? bsp_strdup("") : val; if (strcmp(val, "*") == 0) free(val); }
                else if (strcmp(key, "placeholder") == 0) { out->hint = HINT_PLACEHOLDER_TEXT; free(out->hint_string); out->hint_string = val; }
                else if (strcmp(key, "group") == 0) { free(out->group); out->group = val; }
                else if (strcmp(key, "subgroup") == 0) { free(out->subgroup); out->subgroup = val; }
                else free(val);
            } else if (is_ident_start((unsigned char)vc)) {
                char *val = read_ident(lx);
                free(val);
            } else if (vc != ',' && vc != ')' && vc != '\0') {
                // Skip malformed non-ident value token (e.g. `-1`, `123`, `(...)`) until `,` or `)`.
                while (lx->pos < lx->len && lex_peek(lx) != ',' && lex_peek(lx) != ')') {
                    char tc = lex_peek(lx);
                    if (tc == '"' || (tc == 'r' && lex_peek_at(lx, 1) == '"')) skip_string(lx);
                    else if (tc == '(') skip_balanced(lx, '(', ')');
                    else if (tc == '[') skip_balanced(lx, '[', ']');
                    else if (tc == '{') skip_balanced(lx, '{', '}');
                    else lex_next(lx);
                }
            }
        } else {
            if (strcmp(key, "export") == 0) out->is_export = 1;
            else if (strcmp(key, "dir") == 0) out->hint = HINT_DIR;
            else if (strcmp(key, "multiline") == 0) out->hint = HINT_MULTILINE_TEXT;
            else if (strcmp(key, "no_alpha") == 0) out->hint = HINT_COLOR_NO_ALPHA;
        }
        free(key);
        skip_ws_and_comments(lx);
        if (lex_peek(lx) == ',') lex_next(lx);
        else if (lex_peek(lx) != ')' && lex_peek(lx) != '\0' && lx->pos == before) lex_next(lx);
        if (lx->pos == before) lex_next(lx);
    }
}

// Parses `@derive(...)` arguments (lx positioned at `(`), setting flags for Class / Signal / GodotType.
static void parse_derive_attr(lexer_t *lx, int *has_class, int *has_signal, int *has_godot_type) {
    if (lex_peek(lx) != '(') return;
    lex_next(lx);
    while (lx->pos < lx->len) {
        size_t before = lx->pos;
        skip_ws_and_comments(lx);
        if (lex_peek(lx) == ')' || lex_peek(lx) == '\0') {
            if (lex_peek(lx) == ')') lex_next(lx);
            return;
        }
        char *name = read_dotted_ident(lx);
        if (strcmp(name, "Class") == 0 || strcmp(name, "gdblood.Class") == 0) *has_class = 1;
        else if (strcmp(name, "Signal") == 0 || strcmp(name, "gdblood.Signal") == 0) *has_signal = 1;
        else if (strcmp(name, "GodotType") == 0 || strcmp(name, "gdblood.GodotType") == 0) *has_godot_type = 1;
        free(name);
        skip_ws_and_comments(lx);
        if (lex_peek(lx) == ',') lex_next(lx);
        else if (lex_peek(lx) != ')' && lex_peek(lx) != '\0') lex_next(lx);
        if (lx->pos == before) lex_next(lx);
    }
}

// Reads a field default expression up to `,`, `}`, newline, or `//` (respecting balanced parens/braces/strings).
static char *read_default_expr(lexer_t *lx) {
    skip_ws_inline(lx);
    size_t start = lx->pos;
    int depth = 0;
    while (lx->pos < lx->len) {
        char c = lex_peek(lx);
        if (c == '/' && lex_peek_at(lx, 1) == '/') break;
        if (c == '"' || (c == 'r' && lex_peek_at(lx, 1) == '"')) { skip_string(lx); continue; }
        if (c == '\'') { skip_char_lit(lx); continue; }
        if (depth == 0 && (c == ',' || c == '}' || c == '\n' || c == '\r')) break;
        if (c == '(' || c == '{' || c == '[') depth++;
        else if ((c == ')' || c == '}' || c == ']') && depth > 0) depth--;
        lex_next(lx);
    }
    size_t end = lx->pos;
    while (end > start && isspace((unsigned char)lx->src[end - 1])) end--;
    return bsp_strndup(lx->src + start, end - start);
}

// ---- Pass 1: collect local `@derive(GodotType)` enums ----------------------

static void collect_local_enums(const char *source, enum_table_t *enums) {
    lexer_t lx;
    lex_init(&lx, source);
    int has_gt = 0;
    while (lx.pos < lx.len) {
        skip_ws_and_comments(&lx);
        char c = lex_peek(&lx);
        if (c == '\0') break;
        if (c == '@') {
            lex_next(&lx);
            char *aname = read_dotted_ident(&lx);
            skip_ws_and_comments(&lx);
            if (strcmp(aname, "derive") == 0 && lex_peek(&lx) == '(') {
                int dummy1 = 0, dummy2 = 0;
                parse_derive_attr(&lx, &dummy1, &dummy2, &has_gt);
            } else if (lex_peek(&lx) == '(') {
                skip_balanced(&lx, '(', ')');
            }
            free(aname);
            continue;
        }
        if (c == '"' || (c == 'r' && lex_peek_at(&lx, 1) == '"')) { skip_string(&lx); has_gt = 0; continue; }
        if (c == '{') { skip_balanced(&lx, '{', '}'); has_gt = 0; continue; }
        if (c == '(') { skip_balanced(&lx, '(', ')'); continue; }
        if (is_ident_start((unsigned char)c)) {
            char *word = read_ident(&lx);
            if (strcmp(word, "pub") == 0 || strcmp(word, "priv") == 0) {
                free(word);
                continue;
            }
            if (strcmp(word, "enum") == 0 && has_gt) {
                free(word);
                has_gt = 0;
                skip_ws_and_comments(&lx);
                char *ename = read_dotted_ident(&lx);
                skip_ws_and_comments(&lx);
                if (lex_peek(&lx) == '{') {
                    lex_next(&lx);
                    local_enum_t en = {0};
                    const char *dot = strrchr(ename, '.');
                    en.name = bsp_strdup(dot ? dot + 1 : ename);
                    strbuf_t choices = {0};
                    int valid = 1;
                    while (lx.pos < lx.len) {
                        skip_ws_and_comments(&lx);
                        if (lex_peek(&lx) == '}' || lex_peek(&lx) == '\0') {
                            if (lex_peek(&lx) == '}') lex_next(&lx);
                            break;
                        }
                        if (is_ident_start((unsigned char)lex_peek(&lx))) {
                            char *vname = read_ident(&lx);
                            skip_ws_and_comments(&lx);
                            if (lex_peek(&lx) == '{' || lex_peek(&lx) == '(') {
                                // Enum with payload is not a Godot int enum.
                                valid = 0;
                                skip_balanced(&lx, lex_peek(&lx), lex_peek(&lx) == '{' ? '}' : ')');
                            }
                            en.variants = (char **)realloc(en.variants, sizeof(char *) * (en.variant_count + 1));
                            en.variants[en.variant_count++] = vname;
                            if (choices.len > 0) sb_push(&choices, ',');
                            char *spaced = to_spaced_choice(vname);
                            sb_append(&choices, spaced);
                            free(spaced);
                            skip_ws_and_comments(&lx);
                            if (lex_peek(&lx) == ',') lex_next(&lx);
                        } else {
                            lex_next(&lx);
                        }
                    }
                    if (valid && en.variant_count > 0) {
                        en.choices = sb_take(&choices);
                        enums->items = (local_enum_t *)realloc(enums->items, sizeof(*enums->items) * (enums->count + 1));
                        enums->items[enums->count++] = en;
                    } else {
                        free(choices.data);
                        free(en.name);
                        for (size_t j = 0; j < en.variant_count; ++j) free(en.variants[j]);
                        free(en.variants);
                    }
                }
                free(ename);
                continue;
            }
            free(word);
            has_gt = 0;
            continue;
        }
        lex_next(&lx);
    }
}

// ---- Pass 2: parse class, properties, signals, methods ---------------------

static void parse_state_body(lexer_t *lx, const enum_table_t *enums, bsp_script_t *out) {
    if (lex_peek(lx) != '{') return;
    lex_next(lx);  // consume '{'
    field_attr_t attr = {0};

    while (lx->pos < lx->len) {
        skip_ws_and_comments(lx);
        char c = lex_peek(lx);
        if (c == '\0' || c == '}') {
            if (c == '}') lex_next(lx);
            break;
        }
        if (c == '@') {
            lex_next(lx);
            char *aname = read_dotted_ident(lx);
            skip_ws_and_comments(lx);
            if ((strcmp(aname, "Class") == 0 || strcmp(aname, "gdblood.Class") == 0) && lex_peek(lx) == '(') {
                parse_class_field_attr(lx, &attr);
            } else if (lex_peek(lx) == '(') {
                skip_balanced(lx, '(', ')');
            }
            free(aname);
            continue;
        }
        if (is_ident_start((unsigned char)c)) {
            int32_t field_line = lx->line;
            char *word = read_ident(lx);
            if (strcmp(word, "pub") == 0 || strcmp(word, "priv") == 0) {
                free(word);
                skip_ws_and_comments(lx);
                if (!is_ident_start((unsigned char)lex_peek(lx))) continue;
                word = read_ident(lx);
            }
            skip_ws_and_comments(lx);
            if (lex_peek(lx) != ':') {
                free(word);
                field_attr_free(&attr);
                continue;
            }
            lex_next(lx);  // consume ':'
            char *raw_ty = read_type_expr(lx);
            skip_ws_inline(lx);
            char *def_expr = NULL;
            if (lex_peek(lx) == '=') {
                lex_next(lx);
                def_expr = read_default_expr(lx);
            }
            skip_ws_inline(lx);
            if (lex_peek(lx) == ',') lex_next(lx);

            if (strcmp(word, "node") == 0) {
                const char *base = strip_prefix(raw_ty, "gdblood.");
                free(out->base_type);
                out->base_type = bsp_strdup(base);
            } else if (attr.is_export) {
                bsp_property_t prop = {0};
                prop.name = bsp_strdup(word);
                prop.type_name = bsp_strdup(raw_ty);
                prop.line = field_line;
                char *enum_choices = NULL;
                prop.variant_type = map_blood_type(raw_ty, enums, &prop.class_name, &prop.is_optional, &enum_choices);
                if (!prop.class_name) prop.class_name = bsp_strdup("");
                prop.hint = attr.hint;
                prop.hint_string = bsp_strdup(attr.hint_string ? attr.hint_string : "");
                if (prop.hint == HINT_NONE && enum_choices && *enum_choices) {
                    prop.hint = HINT_ENUM;
                    free(prop.hint_string);
                    prop.hint_string = enum_choices;
                    enum_choices = NULL;
                }
                free(enum_choices);
                prop.group = bsp_strdup(attr.group ? attr.group : "");
                prop.subgroup = bsp_strdup(attr.subgroup ? attr.subgroup : "");
                prop.usage = USAGE_DEFAULT | USAGE_SCRIPT_VARIABLE;
                if (prop.variant_type == V_NIL) prop.usage |= USAGE_NIL_IS_VARIANT;
                if (def_expr && *def_expr) {
                    prop.has_default = parse_default_expr(def_expr, prop.variant_type, raw_ty, enums, &prop.def);
                }
                out->properties = (bsp_property_t *)realloc(out->properties, sizeof(*out->properties) * (out->property_count + 1));
                out->properties[out->property_count++] = prop;
            }
            free(word);
            free(raw_ty);
            free(def_expr);
            field_attr_free(&attr);
            continue;
        }
        lex_next(lx);
    }
    field_attr_free(&attr);
}

static void parse_signal_body(lexer_t *lx, const enum_table_t *enums, const char *sig_name, int32_t line, bsp_script_t *out) {
    if (lex_peek(lx) != '{') return;
    lex_next(lx);
    bsp_signal_t sig = {0};
    sig.name = to_snake_case(sig_name);
    sig.line = line;

    while (lx->pos < lx->len) {
        skip_ws_and_comments(lx);
        char c = lex_peek(lx);
        if (c == '\0' || c == '}') {
            if (c == '}') lex_next(lx);
            break;
        }
        if (c == '@') {
            lex_next(lx);
            char *aname = read_dotted_ident(lx);
            free(aname);
            skip_ws_and_comments(lx);
            if (lex_peek(lx) == '(') skip_balanced(lx, '(', ')');
            continue;
        }
        if (is_ident_start((unsigned char)c)) {
            char *word = read_ident(lx);
            if (strcmp(word, "pub") == 0 || strcmp(word, "priv") == 0) {
                free(word);
                skip_ws_and_comments(lx);
                if (!is_ident_start((unsigned char)lex_peek(lx))) continue;
                word = read_ident(lx);
            }
            skip_ws_and_comments(lx);
            if (lex_peek(lx) == ':') {
                lex_next(lx);
                char *raw_ty = read_type_expr(lx);
                skip_ws_inline(lx);
                if (lex_peek(lx) == '=') {
                    lex_next(lx);
                    char *ignored = read_default_expr(lx);
                    free(ignored);
                }
                skip_ws_inline(lx);
                if (lex_peek(lx) == ',') lex_next(lx);
                bsp_arg_t arg = {0};
                arg.name = word;
                arg.type_name = raw_ty;
                int32_t vt = map_blood_type(raw_ty, enums, NULL, NULL, NULL);
                arg.variant_type = vt >= 0 ? vt : V_OBJECT;
                sig.args = (bsp_arg_t *)realloc(sig.args, sizeof(*sig.args) * (sig.arg_count + 1));
                sig.args[sig.arg_count++] = arg;
                continue;
            }
            free(word);
            continue;
        }
        lex_next(lx);
    }

    out->signals = (bsp_signal_t *)realloc(out->signals, sizeof(*out->signals) * (out->signal_count + 1));
    out->signals[out->signal_count++] = sig;
}

static void parse_fn_signature(lexer_t *lx, const enum_table_t *enums, const char *fn_name, int32_t line, int is_state_rule, bsp_script_t *out) {
    if (lex_peek(lx) != '(') return;
    lex_next(lx);  // consume '('
    bsp_method_t m = {0};
    m.name = bsp_strdup(fn_name);
    m.line = line;
    m.return_type = V_NIL;
    int param_index = 0;

    while (lx->pos < lx->len) {
        skip_ws_and_comments(lx);
        char c = lex_peek(lx);
        if (c == '\0' || c == ')') {
            if (c == ')') lex_next(lx);
            break;
        }
        if (is_ident_start((unsigned char)c)) {
            char *word = read_ident(lx);
            if (strcmp(word, "mut") == 0 || strcmp(word, "move") == 0) {
                free(word);
                skip_ws_and_comments(lx);
                if (!is_ident_start((unsigned char)lex_peek(lx))) continue;
                word = read_ident(lx);
            }
            skip_ws_and_comments(lx);
            if (lex_peek(lx) == ':') {
                lex_next(lx);
                char *raw_ty = read_type_expr(lx);
                skip_ws_and_comments(lx);
                if (lex_peek(lx) == '=') {
                    lex_next(lx);
                    char *ignored = read_default_expr(lx);
                    free(ignored);
                    skip_ws_and_comments(lx);
                }
                if (lex_peek(lx) == ',') lex_next(lx);
                // First parameter is `me: ClassName` or `s: ClassName.State` (receiver), skipped in Godot signature.
                if (param_index == 0) {
                    (void)is_state_rule;
                    free(word);
                    free(raw_ty);
                } else {
                    bsp_arg_t arg = {0};
                    arg.name = word;
                    arg.type_name = raw_ty;
                    int32_t vt = map_blood_type(raw_ty, enums, NULL, NULL, NULL);
                    arg.variant_type = vt >= 0 ? vt : V_OBJECT;
                    m.args = (bsp_arg_t *)realloc(m.args, sizeof(*m.args) * (m.arg_count + 1));
                    m.args[m.arg_count++] = arg;
                }
                param_index++;
                continue;
            }
            free(word);
        } else {
            lex_next(lx);
        }
    }

    skip_ws_and_comments(lx);
    if (lex_peek(lx) == '-' && lex_peek_at(lx, 1) == '>') {
        lex_next(lx); lex_next(lx);
        char *ret_ty = read_type_expr(lx);
        int32_t vt = map_blood_type(ret_ty, enums, NULL, NULL, NULL);
        m.return_type = vt >= 0 ? vt : V_OBJECT;
        free(ret_ty);
    }

    out->methods = (bsp_method_t *)realloc(out->methods, sizeof(*out->methods) * (out->method_count + 1));
    out->methods[out->method_count++] = m;
}

typedef struct {
    int is_script;
    int is_global;
    int is_tool;
    int is_method;
    int is_handler;
} doc_markers_t;

static void parse_doc_comment_line(const char *line_start, size_t len, doc_markers_t *m) {
    const char *p = line_start;
    const char *end = line_start + len;
    while (p < end && isspace((unsigned char)*p)) p++;
    if (p >= end || *p != '@') return;
    p++;
    const char *wstart = p;
    while (p < end && is_ident_char((unsigned char)*p)) p++;
    size_t wlen = (size_t)(p - wstart);
    if (wlen == 6 && strncmp(wstart, "script", 6) == 0) {
        m->is_script = 1;
        while (p < end && isspace((unsigned char)*p)) p++;
        if ((size_t)(end - p) >= 6 && strncmp(p, "global", 6) == 0 &&
            ((size_t)(end - p) == 6 || !is_ident_char((unsigned char)p[6]))) {
            m->is_global = 1;
        }
    } else if (wlen == 6 && strncmp(wstart, "global", 6) == 0) {
        m->is_global = 1;
    } else if (wlen == 4 && strncmp(wstart, "tool", 4) == 0) {
        m->is_tool = 1;
    } else if (wlen == 6 && strncmp(wstart, "method", 6) == 0) {
        m->is_method = 1;
    } else if (wlen == 7 && strncmp(wstart, "handler", 7) == 0) {
        m->is_handler = 1;
    }
}

void bsp_parse_source(const char *source, bsp_script_t *out) {
    memset(out, 0, sizeof(*out));
    if (!source || !*source) return;

    enum_table_t enums = {0};
    collect_local_enums(source, &enums);

    lexer_t lx;
    lex_init(&lx, source);

    doc_markers_t doc = {0};
    int has_class_derive = 0;
    int has_signal_derive = 0;
    int has_gt_derive = 0;
    int pending_pub = 0;
    int blank_lines = 0;

    while (lx.pos < lx.len) {
        char c = lex_peek(&lx);
        if (c == '\0') break;
        if (c == '\n') {
            lex_next(&lx);
            blank_lines++;
            if (blank_lines >= 2 && !has_class_derive && !has_signal_derive) {
                memset(&doc, 0, sizeof(doc));
            }
            continue;
        }
        if (isspace((unsigned char)c)) {
            lex_next(&lx);
            continue;
        }
        if (c == '/' && lex_peek_at(&lx, 1) == '/') {
            blank_lines = 0;
            if (lex_peek_at(&lx, 2) == '/') {
                lx.pos += 3;
                size_t start = lx.pos;
                while (lx.pos < lx.len && lex_peek(&lx) != '\n') lex_next(&lx);
                parse_doc_comment_line(lx.src + start, lx.pos - start, &doc);
            } else {
                skip_line_comment(&lx);
            }
            continue;
        }
        blank_lines = 0;

        if (c == '@') {
            lex_next(&lx);
            char *aname = read_dotted_ident(&lx);
            skip_ws_and_comments(&lx);
            if (strcmp(aname, "derive") == 0 && lex_peek(&lx) == '(') {
                parse_derive_attr(&lx, &has_class_derive, &has_signal_derive, &has_gt_derive);
            } else if (lex_peek(&lx) == '(') {
                skip_balanced(&lx, '(', ')');
            }
            free(aname);
            continue;
        }

        if (c == '"' || (c == 'r' && lex_peek_at(&lx, 1) == '"')) {
            skip_string(&lx);
            continue;
        }
        if (c == '\'') {
            skip_char_lit(&lx);
            continue;
        }
        if (c == '{') {
            skip_balanced(&lx, '{', '}');
            memset(&doc, 0, sizeof(doc));
            has_class_derive = has_signal_derive = has_gt_derive = pending_pub = 0;
            continue;
        }
        if (c == '(') {
            skip_balanced(&lx, '(', ')');
            continue;
        }

        if (is_ident_start((unsigned char)c)) {
            int32_t item_line = lx.line;
            char *word = read_ident(&lx);
            if (strcmp(word, "pub") == 0) {
                pending_pub = 1;
                free(word);
                continue;
            }
            if (strcmp(word, "priv") == 0 || strcmp(word, "linear") == 0) {
                pending_pub = 0;
                free(word);
                continue;
            }
            if (strcmp(word, "struct") == 0) {
                free(word);
                skip_ws_and_comments(&lx);
                char *sname = read_dotted_ident(&lx);
                skip_ws_and_comments(&lx);
                size_t slen = strlen(sname);
                if (has_class_derive && !out->ok && slen > 6 && strcmp(sname + slen - 6, ".State") == 0 && lex_peek(&lx) == '{') {
                    // Extract last identifier before `.State`.
                    char *prefix = bsp_strndup(sname, slen - 6);
                    const char *dot = strrchr(prefix, '.');
                    out->class_name = bsp_strdup(dot ? dot + 1 : prefix);
                    out->class_line = item_line;
                    out->is_script = doc.is_script;
                    out->is_global = doc.is_global;
                    out->is_tool = doc.is_tool;
                    free(prefix);
                    parse_state_body(&lx, &enums, out);
                    if (out->class_name && *out->class_name && out->base_type && *out->base_type) {
                        out->ok = 1;
                    }
                } else if (has_signal_derive && out->ok && lex_peek(&lx) == '{') {
                    const char *dot = strrchr(sname, '.');
                    if (dot) {
                        size_t owner_len = (size_t)(dot - sname);
                        char *owner = bsp_strndup(sname, owner_len);
                        const char *owner_dot = strrchr(owner, '.');
                        const char *owner_short = owner_dot ? owner_dot + 1 : owner;
                        if (strcmp(owner_short, out->class_name) == 0) {
                            parse_signal_body(&lx, &enums, dot + 1, item_line, out);
                        } else {
                            skip_balanced(&lx, '{', '}');
                        }
                        free(owner);
                    } else {
                        skip_balanced(&lx, '{', '}');
                    }
                } else if (lex_peek(&lx) == '{') {
                    skip_balanced(&lx, '{', '}');
                }
                free(sname);
                memset(&doc, 0, sizeof(doc));
                has_class_derive = has_signal_derive = has_gt_derive = pending_pub = 0;
                continue;
            }
            if (strcmp(word, "fn") == 0) {
                free(word);
                skip_ws_and_comments(&lx);
                char *fname = read_dotted_ident(&lx);
                skip_ws_and_comments(&lx);
                if (out->ok && pending_pub && lex_peek(&lx) == '(') {
                    const char *dot = strrchr(fname, '.');
                    if (dot) {
                        const char *mname = dot + 1;
                        char *owner = bsp_strndup(fname, (size_t)(dot - fname));
                        int is_owner = 0;
                        int is_state_rule = 0;
                        const char *owner_dot = strrchr(owner, '.');
                        const char *owner_short = owner_dot ? owner_dot + 1 : owner;
                        if (strcmp(owner_short, out->class_name) == 0) {
                            is_owner = 1;
                        } else {
                            size_t olen = strlen(owner);
                            if (olen > 6 && strcmp(owner + olen - 6, ".State") == 0) {
                                char *stem = bsp_strndup(owner, olen - 6);
                                const char *sdot = strrchr(stem, '.');
                                if (strcmp(sdot ? sdot + 1 : stem, out->class_name) == 0) {
                                    is_owner = 1;
                                    is_state_rule = 1;
                                }
                                free(stem);
                            }
                        }
                        int is_override = mname[0] == '_' && !is_state_rule;
                        if (is_owner && (doc.is_method || doc.is_handler || is_override)) {
                            parse_fn_signature(&lx, &enums, mname, item_line, is_state_rule, out);
                        }
                        free(owner);
                    }
                }
                free(fname);
                memset(&doc, 0, sizeof(doc));
                has_class_derive = has_signal_derive = has_gt_derive = pending_pub = 0;
                continue;
            }
            if (strcmp(word, "namespace") == 0 || strcmp(word, "use") == 0 || strcmp(word, "const") == 0 ||
                strcmp(word, "enum") == 0 || strcmp(word, "trait") == 0 || strcmp(word, "impl") == 0 ||
                strcmp(word, "test") == 0 || strcmp(word, "type") == 0) {
                memset(&doc, 0, sizeof(doc));
                has_class_derive = has_signal_derive = has_gt_derive = pending_pub = 0;
            }
            free(word);
            continue;
        }

        lex_next(&lx);
    }

    enum_table_free(&enums);
}

void bsp_script_free(bsp_script_t *script) {
    if (!script) return;
    free(script->class_name);
    free(script->base_type);
    for (size_t i = 0; i < script->property_count; ++i) {
        free(script->properties[i].name);
        free(script->properties[i].type_name);
        free(script->properties[i].class_name);
        free(script->properties[i].hint_string);
        free(script->properties[i].group);
        free(script->properties[i].subgroup);
        free(script->properties[i].def.s);
    }
    free(script->properties);
    for (size_t i = 0; i < script->method_count; ++i) {
        free(script->methods[i].name);
        for (size_t j = 0; j < script->methods[i].arg_count; ++j) {
            free(script->methods[i].args[j].name);
            free(script->methods[i].args[j].type_name);
        }
        free(script->methods[i].args);
    }
    free(script->methods);
    for (size_t i = 0; i < script->signal_count; ++i) {
        free(script->signals[i].name);
        for (size_t j = 0; j < script->signals[i].arg_count; ++j) {
            free(script->signals[i].args[j].name);
            free(script->signals[i].args[j].type_name);
        }
        free(script->signals[i].args);
    }
    free(script->signals);
    memset(script, 0, sizeof(*script));
}

char *bsp_strip_source(const char *source) {
    bsp_script_t parsed;
    bsp_parse_source(source, &parsed);
    if (!parsed.ok || !parsed.is_script) {
        bsp_script_free(&parsed);
        return bsp_strdup("");
    }
    strbuf_t sb = {0};
    sb_append(&sb, "// exported Blood script metadata\n");
    if (parsed.is_script) {
        sb_append(&sb, parsed.is_global ? "/// @script global\n" : "/// @script\n");
    } else if (parsed.is_global) {
        sb_append(&sb, "/// @global\n");
    }
    sb_append(&sb, "@derive(gdblood.Class)\npub struct ");
    sb_append(&sb, parsed.class_name);
    sb_append(&sb, ".State {\n    pub node: gdblood.");
    sb_append(&sb, parsed.base_type);
    sb_append(&sb, "\n");
    for (size_t i = 0; i < parsed.property_count; ++i) {
        const bsp_property_t *p = &parsed.properties[i];
        sb_append(&sb, "    @gdblood.Class(export");
        if (p->hint == HINT_RANGE && p->hint_string && *p->hint_string) {
            sb_append(&sb, ", range: \""); sb_append(&sb, p->hint_string); sb_append(&sb, "\"");
        } else if (p->hint == HINT_ENUM && p->hint_string && *p->hint_string) {
            sb_append(&sb, ", options: \""); sb_append(&sb, p->hint_string); sb_append(&sb, "\"");
        }
        sb_append(&sb, ") pub ");
        sb_append(&sb, p->name);
        sb_append(&sb, ": ");
        sb_append(&sb, p->type_name);
        sb_append(&sb, "\n");
    }
    sb_append(&sb, "}\n");
    for (size_t i = 0; i < parsed.signal_count; ++i) {
        const bsp_signal_t *sig = &parsed.signals[i];
        sb_append(&sb, "@derive(gdblood.Signal)\npub struct ");
        sb_append(&sb, parsed.class_name);
        sb_append(&sb, ".");
        // Convert snake_case back to PascalCase so re-parsing yields the exact same signal name.
        int cap = 1;
        for (const char *c = sig->name; *c; ++c) {
            if (*c == '_') { cap = 1; continue; }
            sb_push(&sb, cap ? (char)toupper((unsigned char)*c) : *c);
            cap = 0;
        }
        sb_append(&sb, " {");
        for (size_t j = 0; j < sig->arg_count; ++j) {
            sb_append(&sb, j == 0 ? " pub " : ", pub ");
            sb_append(&sb, sig->args[j].name);
            sb_append(&sb, ": ");
            sb_append(&sb, sig->args[j].type_name);
        }
        sb_append(&sb, " }\n");
    }
    bsp_script_free(&parsed);
    return sb_take(&sb);
}
