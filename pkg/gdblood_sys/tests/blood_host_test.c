// Copyright 2026 gdblood authors.
// Unit, ASan/UBSan, and 8-thread TSan concurrency tests for `blood_script_parse.c` and `blood_host.c`.
//
// Tests:
//   1. Direct `.blood` source parsing (class, base, global flag, exported fields, all Godot types,
//      hints, groups/subgroups, defaults including Option<T>/.None/.none()/Color/Vector*/local enums,
//      signals in snake_case, methods with exact line numbers, comments/strings/raw-strings).
//   2. Broken/partial source resilience (invalid syntax does not overwrite known state).
//   3. Stripped export stub (`bsp_strip_source`) removes all function bodies while keeping
//      class/base/exports/signals parseable.
//   4. 8-thread TSan stress test of `find_member` (concurrent table growth + lookup + live-reload
//      generation invalidation via `sync_game`).

#define _POSIX_C_SOURCE 200809L

#include <assert.h>
#include <math.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

// Include `blood_host.c` directly under a mock Godot GDExtension harness so we can stress-test
// `find_member`, `sync_game`, `refresh`, `script_has_default`, and `script_free` under ASan + TSan.
#include "../blood_host.c"

// ---- Minimal mock Godot runtime for testing `blood_host.c` -----------------

typedef struct {
    char *str;
} mock_str_t;

static _Atomic uint64_t g_mock_sn_allocs = 0;

static void mock_sn_new(GDExtensionUninitializedStringNamePtr dest, const char *utf8) {
    char *copy_s = host_strdup(utf8 ? utf8 : "");
    atomic_fetch_add(&g_mock_sn_allocs, 1);
    memcpy(dest, &copy_s, sizeof(copy_s));
}

static void mock_sn_destroy(GDExtensionTypePtr p) {
    char *s = NULL;
    memcpy(&s, p, sizeof(s));
    if (s) {
        free(s);
        s = NULL;
        memcpy(p, &s, sizeof(s));
        atomic_fetch_sub(&g_mock_sn_allocs, 1);
    }
}

static void mock_str_new(GDExtensionUninitializedStringPtr dest, const char *utf8) {
    char *copy_s = host_strdup(utf8 ? utf8 : "");
    memcpy(dest, &copy_s, sizeof(copy_s));
}

static void mock_str_destroy(GDExtensionTypePtr p) {
    char *s = NULL;
    memcpy(&s, p, sizeof(s));
    free(s);
    s = NULL;
    memcpy(p, &s, sizeof(s));
}

static GDExtensionInt mock_str_to_utf8(GDExtensionConstStringPtr p, char *buf, GDExtensionInt max_len) {
    const char *s = NULL;
    memcpy(&s, p, sizeof(s));
    if (!s) s = "";
    size_t n = strlen(s);
    if (buf && max_len > 0) {
        size_t take = (size_t)max_len < n ? (size_t)max_len : n;
        memcpy(buf, s, take);
    }
    return (GDExtensionInt)n;
}

// Variant layout in mock: w[0] = type, w[1] = payload (pointer or int64/double bits).
static void mock_v_nil(GDExtensionUninitializedVariantPtr p) {
    memset(p, 0, sizeof(V));
}

static void mock_v_destroy(GDExtensionVariantPtr p) {
    V *v = (V *)p;
    if (v->w[0] == T(STRING) || v->w[0] == T(STRING_NAME)) {
        free((void *)(uintptr_t)v->w[1]);
    }
    memset(v, 0, sizeof(V));
}

static void mock_v_copy(GDExtensionUninitializedVariantPtr dst, GDExtensionConstVariantPtr src) {
    const V *s = (const V *)src;
    V *d = (V *)dst;
    *d = *s;
    if ((s->w[0] == T(STRING) || s->w[0] == T(STRING_NAME)) && s->w[1]) {
        d->w[1] = (uintptr_t)host_strdup((const char *)(uintptr_t)s->w[1]);
    }
}

static GDExtensionVariantType mock_v_type(GDExtensionConstVariantPtr p) {
    return (GDExtensionVariantType)((const V *)p)->w[0];
}

static void mock_from_sn(GDExtensionUninitializedVariantPtr dst, GDExtensionTypePtr src) {
    V *d = (V *)dst;
    memset(d, 0, sizeof(V));
    const char *s = NULL;
    memcpy(&s, src, sizeof(s));
    d->w[0] = T(STRING_NAME);
    d->w[1] = (uintptr_t)host_strdup(s ? s : "");
}

static void mock_to_sn(GDExtensionUninitializedTypePtr dst, GDExtensionVariantPtr src) {
    const V *v = (const V *)src;
    const char *s = (const char *)(uintptr_t)v->w[1];
    mock_sn_new(dst, s ? s : "");
}

static void mock_from_str(GDExtensionUninitializedVariantPtr dst, GDExtensionTypePtr src) {
    V *d = (V *)dst;
    memset(d, 0, sizeof(V));
    const char *s = NULL;
    memcpy(&s, src, sizeof(s));
    d->w[0] = T(STRING);
    d->w[1] = (uintptr_t)host_strdup(s ? s : "");
}

static void mock_to_str(GDExtensionUninitializedTypePtr dst, GDExtensionVariantPtr src) {
    const V *v = (const V *)src;
    const char *s = (const char *)(uintptr_t)v->w[1];
    mock_str_new(dst, s ? s : "");
}

static void mock_from_i64(GDExtensionUninitializedVariantPtr dst, GDExtensionTypePtr src) {
    V *d = (V *)dst;
    memset(d, 0, sizeof(V));
    d->w[0] = T(INT);
    memcpy(&d->w[1], src, sizeof(int64_t));
}

static void mock_to_i64(GDExtensionUninitializedTypePtr dst, GDExtensionVariantPtr src) {
    const V *v = (const V *)src;
    memcpy(dst, &v->w[1], sizeof(int64_t));
}

static void mock_from_obj(GDExtensionUninitializedVariantPtr dst, GDExtensionTypePtr src) {
    V *d = (V *)dst;
    memset(d, 0, sizeof(V));
    d->w[0] = T(OBJECT);
    memcpy(&d->w[1], src, sizeof(void *));
}

static void mock_v_construct(
    GDExtensionVariantType type,
    GDExtensionUninitializedVariantPtr base,
    const GDExtensionConstVariantPtr *args,
    int32_t count,
    GDExtensionCallError *err) {
    (void)err;
    V *d = (V *)base;
    memset(d, 0, sizeof(V));
    d->w[0] = (uint64_t)type;
    if (type == T(STRING) && count == 1) {
        const V *a = (const V *)args[0];
        const char *s = (const char *)(uintptr_t)a->w[1];
        d->w[1] = (uintptr_t)host_strdup(s ? s : "");
    }
}

static _Atomic(intptr_t) g_mock_engine_meta = 0;

static void mock_v_call(
    GDExtensionVariantPtr self,
    GDExtensionConstStringNamePtr method,
    const GDExtensionConstVariantPtr *args,
    GDExtensionInt count,
    GDExtensionVariantPtr ret,
    GDExtensionCallError *err) {
    (void)self; (void)args; (void)count;
    if (err) err->error = GDEXTENSION_CALL_OK;
    const char *m = NULL;
    memcpy(&m, method, sizeof(m));
    mock_v_nil(ret);
    if (m && strcmp(m, "get_meta") == 0) {
        V *r = (V *)ret;
        r->w[0] = T(INT);
        r->w[1] = (uint64_t)(int64_t)atomic_load(&g_mock_engine_meta);
    }
}

static void *mock_singleton(GDExtensionConstStringNamePtr name) {
    (void)name;
    static int dummy_engine;
    return &dummy_engine;
}

static void setup_mock_host_api(void) {
    variant_call = mock_v_call;
    variant_new_copy = mock_v_copy;
    variant_new_nil = mock_v_nil;
    variant_destroy = mock_v_destroy;
    variant_get_type = mock_v_type;
    variant_construct = mock_v_construct;
    string_new_with_utf8_chars = mock_str_new;
    string_to_utf8_chars = mock_str_to_utf8;
    string_name_new_with_utf8_chars = mock_sn_new;
    global_get_singleton = mock_singleton;
    from_type[T(STRING_NAME)] = mock_from_sn;
    to_type[T(STRING_NAME)] = mock_to_sn;
    destroy_type[T(STRING_NAME)] = mock_sn_destroy;
    from_type[T(STRING)] = mock_from_str;
    to_type[T(STRING)] = mock_to_str;
    destroy_type[T(STRING)] = mock_str_destroy;
    from_type[T(INT)] = mock_from_i64;
    to_type[T(INT)] = mock_to_i64;
    from_type[T(OBJECT)] = mock_from_obj;
}

// ---- Test 1: Direct `.blood` parser ----------------------------------------

static void test_parser_full(void) {
    const char *src =
        "namespace game\n"
        "\n"
        "@derive(gdblood.GodotType, Copy, Eq)\n"
        "pub enum Rarity { Common, VeryRare }\n"
        "\n"
        "/// Spinner script doc comment\n"
        "/// @script global\n"
        "@derive(gdblood.Class)\n"
        "pub struct Spinner.State {\n"
        "    pub node: gdblood.Node2D\n"
        "    @gdblood.Class(export, range: \"0,20,0.1\", group: \"Motion\") pub speed: f64 = 2.5\n"
        "    @gdblood.Class(export) pub title: str = \"wheel \\\"1\\\"\"\n"
        "    @gdblood.Class(export, no_alpha) pub tint: gdblood.Color = gdblood.Color.rgb(1.0, 0.5, 0.25)\n"
        "    @gdblood.Class(export) pub offset: gdblood.Vector2 = gdblood.Vector2.new(3.0, -4.0)\n"
        "    @gdblood.Class(export) pub target: Option<gdblood.Node2D> = .None\n"
        "    @gdblood.Class(export) pub icon: gdblood.Texture2D = gdblood.Texture2D.none()\n"
        "    @gdblood.Class(export) pub rarity: Rarity = .VeryRare\n"
        "    @gdblood.Class(export) pub tags: Vec<str> = []\n"
        "    @gdblood.Class(export) pub active: bool = true\n"
        "    @gdblood.Class(export) pub count: i64 = -42\n"
        "    pub hidden_turned: f64 = 0.0\n"
        "}\n"
        "\n"
        "@derive(Copy, gdblood.Signal)\n"
        "pub struct Spinner.HalfTurn { pub turned: f64, pub who: str }\n"
        "\n"
        "pub fn Spinner._ready(me: Spinner) needs { gdblood.Godot } {\n"
        "    let ignored = \"pub struct Fake.State { pub node: gdblood.Node }\"\n"
        "}\n"
        "\n"
        "pub fn Spinner._process(me: Spinner, delta: f64) needs { gdblood.Godot } {\n"
        "}\n"
        "\n"
        "/// @method\n"
        "pub fn Spinner.boost(me: Spinner, by: f64, names: Vec<str>) -> f64 needs { gdblood.Godot } {\n"
        "    by\n"
        "}\n"
        "\n"
        "/// @method\n"
        "pub fn Spinner.State.reset(mut s: Spinner.State) {\n"
        "    s.hidden_turned = 0.0\n"
        "}\n"
        "\n"
        "pub fn Spinner.helper_not_exposed(me: Spinner) -> i64 { 1 }\n";

    bsp_script_t p;
    bsp_parse_source(src, &p);
    assert(p.ok == 1);
    assert(p.is_script == 1);
    assert(p.is_global == 1);
    assert(p.is_tool == 0);
    assert(strcmp(p.class_name, "Spinner") == 0);
    assert(strcmp(p.base_type, "Node2D") == 0);
    assert(p.property_count == 10);

    // speed
    assert(strcmp(p.properties[0].name, "speed") == 0);
    assert(p.properties[0].variant_type == T(FLOAT));
    assert(p.properties[0].hint == 1);
    assert(strcmp(p.properties[0].hint_string, "0,20,0.1") == 0);
    assert(strcmp(p.properties[0].group, "Motion") == 0);
    assert(p.properties[0].has_default == 1 && p.properties[0].def.kind == BSP_DEF_FLOAT);
    assert(fabs(p.properties[0].def.f[0] - 2.5) < 1e-9);

    // title with escaped quotes
    assert(strcmp(p.properties[1].name, "title") == 0);
    assert(p.properties[1].variant_type == T(STRING));
    assert(p.properties[1].has_default == 1 && strcmp(p.properties[1].def.s, "wheel \"1\"") == 0);

    // tint Color
    assert(strcmp(p.properties[2].name, "tint") == 0);
    assert(p.properties[2].variant_type == T(COLOR));
    assert(p.properties[2].hint == 20);
    assert(p.properties[2].has_default == 1 && p.properties[2].def.kind == BSP_DEF_COLOR);
    assert(fabs(p.properties[2].def.f[1] - 0.5) < 1e-9 && fabs(p.properties[2].def.f[3] - 1.0) < 1e-9);

    // offset Vector2
    assert(strcmp(p.properties[3].name, "offset") == 0);
    assert(p.properties[3].variant_type == T(VECTOR2));
    assert(p.properties[3].has_default == 1 && fabs(p.properties[3].def.f[0] - 3.0) < 1e-9 && fabs(p.properties[3].def.f[1] + 4.0) < 1e-9);

    // target Option<Node2D> = .None
    assert(strcmp(p.properties[4].name, "target") == 0);
    assert(p.properties[4].is_optional == 1);
    assert(strcmp(p.properties[4].class_name, "Node2D") == 0);
    assert(p.properties[4].has_default == 1 && p.properties[4].def.kind == BSP_DEF_NIL);

    // icon Texture2D = .none()
    assert(strcmp(p.properties[5].name, "icon") == 0);
    assert(strcmp(p.properties[5].class_name, "Texture2D") == 0);
    assert(p.properties[5].has_default == 1 && p.properties[5].def.kind == BSP_DEF_NIL);

    // local enum Rarity = .VeryRare -> 1, choices "Common,Very Rare"
    assert(strcmp(p.properties[6].name, "rarity") == 0);
    assert(p.properties[6].variant_type == T(INT));
    assert(p.properties[6].hint == 2);
    assert(strcmp(p.properties[6].hint_string, "Common,Very Rare") == 0);
    assert(p.properties[6].has_default == 1 && p.properties[6].def.kind == BSP_DEF_INT && p.properties[6].def.i[0] == 1);

    // tags Vec<str> = [] -> PACKED_STRING_ARRAY
    assert(strcmp(p.properties[7].name, "tags") == 0);
    assert(p.properties[7].variant_type == T(PACKED_STRING_ARRAY));
    assert(p.properties[7].has_default == 1 && p.properties[7].def.kind == BSP_DEF_EMPTY_ARRAY);

    // active bool = true
    assert(strcmp(p.properties[8].name, "active") == 0);
    assert(p.properties[8].variant_type == T(BOOL) && p.properties[8].def.i[0] == 1);

    // count i64 = -42
    assert(strcmp(p.properties[9].name, "count") == 0);
    assert(p.properties[9].variant_type == T(INT) && p.properties[9].def.i[0] == -42);

    // Signals
    assert(p.signal_count == 1);
    assert(strcmp(p.signals[0].name, "half_turn") == 0);
    assert(p.signals[0].arg_count == 2);
    assert(strcmp(p.signals[0].args[0].name, "turned") == 0 && p.signals[0].args[0].variant_type == T(FLOAT));
    assert(strcmp(p.signals[0].args[1].name, "who") == 0 && p.signals[0].args[1].variant_type == T(STRING));

    // Methods (`_ready`, `_process`, `boost`, `reset`; NOT `helper_not_exposed`)
    assert(p.method_count == 4);
    assert(strcmp(p.methods[0].name, "_ready") == 0 && p.methods[0].arg_count == 0 && p.methods[0].line == 27);
    assert(strcmp(p.methods[1].name, "_process") == 0 && p.methods[1].arg_count == 1 && p.methods[1].line == 31);
    assert(strcmp(p.methods[2].name, "boost") == 0 && p.methods[2].arg_count == 2 && p.methods[2].return_type == T(FLOAT));
    assert(p.methods[2].args[1].variant_type == T(PACKED_STRING_ARRAY));
    assert(strcmp(p.methods[3].name, "reset") == 0 && p.methods[3].arg_count == 0);

    // Stripped export stub keeps metadata and removes ALL method bodies!
    char *stub = bsp_strip_source(src);
    assert(stub != NULL);
    assert(strstr(stub, "helper_not_exposed") == NULL);
    assert(strstr(stub, "Fake.State") == NULL);
    assert(strstr(stub, "hidden_turned") == NULL);
    assert(strstr(stub, "Spinner.State") != NULL);
    assert(strstr(stub, "HalfTurn") != NULL);

    // Re-parsing the stripped stub yields the exact same class, base, global, properties, and signals!
    bsp_script_t p2;
    bsp_parse_source(stub, &p2);
    assert(p2.ok == 1 && p2.is_script == 1 && p2.is_global == 1);
    assert(strcmp(p2.class_name, "Spinner") == 0 && strcmp(p2.base_type, "Node2D") == 0);
    assert(p2.property_count == 10);
    assert(p2.signal_count == 1 && strcmp(p2.signals[0].name, "half_turn") == 0);
    assert(p2.method_count == 0);
    bsp_script_free(&p2);
    free(stub);

    bsp_script_free(&p);
}

static void test_parser_broken_source(void) {
    const char *broken = "namespace game\n/// @script\n@derive(gdblood.Class)\npub struct Broken.State { // missing node";
    bsp_script_t p;
    bsp_parse_source(broken, &p);
    assert(p.ok == 0);
    bsp_script_free(&p);

    // Mid-edit malformed attributes must NEVER hang or loop infinitely.
    const char *malformed_cases[] = {
        "namespace g\n/// @script\n@derive(gdblood.Class)\npub struct M1.State {\n    pub node: gdblood.Node2D\n    @gdblood.Class(export = true) pub a: i64 = 1\n}\n",
        "namespace g\n/// @script\n@derive(gdblood.Class)\npub struct M2.State {\n    pub node: gdblood.Node2D\n    @gdblood.Class(export, range: -1) pub a: i64 = 1\n}\n",
        "namespace g\n/// @script\n@derive(gdblood.Class)\npub struct M3.State {\n    pub node: gdblood.Node2D\n    @gdblood.Class(123;) pub a: i64 = 1\n}\n",
        "namespace g\n/// @script\n@derive(123, gdblood.Class)\npub struct M4.State {\n    pub node: gdblood.Node2D\n    @gdblood.Class(export, range: [1, 2]) pub a: i64 = 1\n}\n",
    };
    for (size_t i = 0; i < sizeof(malformed_cases) / sizeof(malformed_cases[0]); ++i) {
        bsp_script_t mp;
        bsp_parse_source(malformed_cases[i], &mp);
        assert(mp.ok == 1);
        bsp_script_free(&mp);
    }

    // `i64.MIN` must parse cleanly under UBSan without signed negation overflow; overflow literals are rejected cleanly.
    const char *i64_edge =
        "namespace g\n/// @script\n@derive(gdblood.Class)\npub struct Edge.State {\n"
        "    pub node: gdblood.Node\n"
        "    @gdblood.Class(export) pub lo: i64 = -9223372036854775808\n"
        "    @gdblood.Class(export) pub hi: i64 = 9223372036854775807\n"
        "    @gdblood.Class(export) pub bad_lo: i64 = -9223372036854775809\n"
        "    @gdblood.Class(export) pub bad_hi: i64 = 9223372036854775808\n"
        "}\n";
    bsp_script_t ep;
    bsp_parse_source(i64_edge, &ep);
    assert(ep.ok == 1 && ep.property_count == 4);
    assert(ep.properties[0].has_default == 1 && ep.properties[0].def.i[0] == INT64_MIN);
    assert(ep.properties[1].has_default == 1 && ep.properties[1].def.i[0] == INT64_MAX);
    assert(ep.properties[2].has_default == 0);
    assert(ep.properties[3].has_default == 0);
    bsp_script_free(&ep);

    // Non-@script ClassDB class must be skipped (empty string) by `bsp_strip_source`.
    const char *plain_node =
        "namespace g\n@derive(gdblood.Class)\npub struct PlainNode.State {\n    pub node: gdblood.Node2D\n    @gdblood.Class(export) pub x: i64 = 1\n}\n";
    char *plain_stub = bsp_strip_source(plain_node);
    assert(plain_stub != NULL && strcmp(plain_stub, "") == 0);
    free(plain_stub);
}

// ---- Test 2: 8-thread TSan + ASan stress test of `find_member` + live reload ----

static int64_t mock_find_class_v1(const char *name) { return strcmp(name, "StressScript") == 0 ? 1 : 0; }
static int64_t mock_find_class_v2(const char *name) { return strcmp(name, "StressScript") == 0 ? 2 : 0; }
static const char *mock_base_of(int64_t cid) { (void)cid; return "Node2D"; }
static int64_t mock_find_member(int64_t cid, const char *name, int32_t kind) {
    if (kind != GDBLOOD_SCRIPT_METHOD) return 0;
    if (strncmp(name, "m_", 2) == 0) return cid * 1000 + atoi(name + 2);
    return 0;
}

static gdblood_script_behaviour_t g_table_v1 = {
    GDBLOOD_SCRIPT_VERSION, 1, mock_find_class_v1, mock_base_of, mock_find_member, NULL, NULL, NULL, NULL
};
static gdblood_script_behaviour_t g_table_v2 = {
    GDBLOOD_SCRIPT_VERSION, 2, mock_find_class_v2, mock_base_of, mock_find_member, NULL, NULL, NULL, NULL
};

typedef struct {
    script_t *script;
    P *names;
    int count;
    int tid;
} worker_arg_t;

static void *member_stress_worker(void *raw) {
    worker_arg_t *w = (worker_arg_t *)raw;
    for (int round = 0; round < 30; ++round) {
        if (w->tid == 0 && round == 15) {
            // Simulate live reload switching from library generation 1 -> 2 mid-flight!
            atomic_store(&g_mock_engine_meta, (intptr_t)&g_table_v2);
            sync_game();
        }
        const gdblood_script_behaviour_t *tbl = atomic_load(&game);
        if (!tbl) continue;
        for (int i = 0; i < w->count; ++i) {
            int idx = (i + w->tid * 17 + round * 7) % w->count;
            member_t m = find_member(w->script, &w->names[idx], tbl);
            if (m.method != 0) {
                assert(m.method % 1000 == idx);
            }
        }
    }
    return NULL;
}

static void test_find_member_multithreaded_and_reload(void) {
    setup_mock_host_api();
    host_mutex_init(&scripts_lock);

    script_t *s = (script_t *)calloc(1, sizeof(*s));
    host_mutex_init(&s->members_lock);
    s->class_name = host_strdup("StressScript");
    s->signal_names = (char **)calloc(1, sizeof(char *));
    s->signal_names[0] = host_strdup("pinged");
    s->signal_name_count = 1;
    scripts = s;

    atomic_store(&g_mock_engine_meta, (intptr_t)&g_table_v1);
    sync_game();
    assert(atomic_load(&game) == &g_table_v1 && atomic_load(&game_generation) == 1);

    // 200 distinct StringNames forces multiple hash-table resizes (64 -> 128 -> 256 -> 512) under 8 concurrent threads!
    const int N = 200;
    P *names = (P *)calloc((size_t)N, sizeof(P));
    for (int i = 0; i < N; ++i) {
        char buf[32];
        snprintf(buf, sizeof(buf), "m_%d", i);
        mock_sn_new(&names[i], buf);
    }

    pthread_t threads[8];
    worker_arg_t args[8];
    for (int t = 0; t < 8; ++t) {
        args[t] = (worker_arg_t){ s, names, N, t };
        assert(pthread_create(&threads[t], NULL, member_stress_worker, &args[t]) == 0);
    }
    for (int t = 0; t < 8; ++t) {
        assert(pthread_join(threads[t], NULL) == 0);
    }

    // After live reload to v2, `find_member` MUST return v2 IDs (2000 + i)!
    assert(atomic_load(&game) == &g_table_v2 && atomic_load(&game_generation) == 2);
    member_t after = find_member(s, &names[42], &g_table_v2);
    assert(after.method == 2042);

    P sig_sn = {0};
    mock_sn_new(&sig_sn, "pinged");
    member_t sig_m = find_member(s, &sig_sn, &g_table_v2);
    assert(sig_m.is_signal == 1);
    mock_sn_destroy(&sig_sn);

    // Synchronous unload notification must invalidate live instances so departing table is never dereferenced!
    instance_t live_inst = { s, (void *)0x1234, (void *)0x5678, &g_table_v2, 2, {{0}} };
    assert(instance_live_table(&live_inst) == &g_table_v2);
    on_game_unload(2);
    assert(atomic_load(&game) == NULL && atomic_load(&game_generation) == 0);
    assert(instance_live_table(&live_inst) == NULL);
    // `instance_has`, `instance_set`, `instance_get`, `instance_call`, `instance_notification` must safely no-op!
    assert(instance_has(&live_inst, &names[42]) == 0);
    GDExtensionCallError call_err = {0};
    instance_call(&live_inst, &names[42], NULL, 0, NULL, &call_err);
    assert(call_err.error == GDEXTENSION_CALL_ERROR_INSTANCE_IS_NULL);
    instance_notification(&live_inst, 13, 0);

    // Clean up and verify ZERO leaked StringNames!
    host_mutex_lock(&s->members_lock);
    clear_script_members_locked(s);
    for (size_t i = 0; i < s->signal_name_count; ++i) free(s->signal_names[i]);
    free(s->signal_names);
    host_mutex_unlock(&s->members_lock);
    host_mutex_destroy(&s->members_lock);
    free(s->class_name);
    free(s);
    scripts = NULL;
    for (int i = 0; i < N; ++i) mock_sn_destroy(&names[i]);
    free(names);
    host_mutex_destroy(&scripts_lock);
    assert(atomic_load(&g_mock_sn_allocs) == 0);
}

int main(void) {
    test_parser_full();
    test_parser_broken_source();
    test_find_member_multithreaded_and_reload();
    printf("ok: blood_host_test passed (parser, broken source, stripped export stub, 8-thread TSan + reload)\n");
    return 0;
}
