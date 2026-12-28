// Copyright 2026 gdblood authors.
// Plays a tape with no Godot in the process; see call_tape.h.
//
// `gdblood replay` loads the game's library in a program of its own and calls the entry symbol with
// GDBLOOD_REPLAY set. Everything here ends that program with one of these.

#ifdef GDBLOOD_RECORDER

#define _GNU_SOURCE
#include "call_tape.h"

#include <fcntl.h>
#include <pthread.h>
#include <signal.h>
#include <stdarg.h>
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/resource.h>
#include <sys/stat.h>
#include <unistd.h>

#include "gdextension_dispatch.h"

enum {
    SAME = 0,       // Every record of the tape was used, and all was the same. Only `finish` decides that.
    UNREADABLE = 1,
    PARTED = 3,
    PAST_TRAP = 4,  // An event got past the trap that ended it in the recording.
    CRASHED = 5,
    INCOMPLETE = 6,  // Nothing differed, but not everything was compared.
};

extern int64_t gdblood_dispatch(int32_t event, int64_t class_id, int64_t member, uint64_t instance, uint64_t object)
    __attribute__((weak));
extern uint64_t gdblood_background(int32_t request, uint64_t function, uint64_t job, uint64_t box) __attribute__((weak));
extern int32_t blood_cdylib_last_trap(void) __attribute__((weak));
extern const char *blood_last_trap_msg(void) __attribute__((weak));

// Where a stream has the beginning of an edit, and the stamp of its end.
typedef struct {
    size_t at;
    uint64_t done;
} edit_t;

typedef struct {
    uint8_t *bytes;
    size_t len;
    size_t at;
    uint32_t thread;
    uint32_t parts;
    edit_t *edits;
    size_t edit_count;
    // Its outer events in the segment's list, and how many of them were played.
    size_t first_event;
    size_t event_count;
    size_t played;
    uint8_t is_playing;
} stream_t;

// An event that is in no other.
typedef struct {
    stream_t *stream;
    size_t at;
    uint64_t begin;
    uint64_t end;  // UINT64_MAX if the recording stops in it.
    uint64_t first_edit;  // UINT64_MAX if it edits no object.
    // Events that overlap are played one after another. An edit is seen by others once it is done, so this
    // is when the last one was done; for an event without an edit it is `end`.
    uint64_t when;
    uint8_t recovers;  // Cleans up after the trap of the event before it, which nobody comes in between.
} outer_event_t;

typedef struct {
    uint32_t number;
    stream_t *streams;
    size_t stream_count;
    outer_event_t *events;
    size_t event_count;
} segment_t;

// An object as it was when a segment began.
typedef struct {
    uint64_t object_id;
    const uint8_t *fields;
    uint32_t len;
    int64_t class_id;  // In this build.
} snapshot_t;

typedef struct {
    char *name;
    char **members[2];  // By number; those of properties, which count down from -1, are second.
    size_t member_count[2];
} class_names_t;

typedef struct {
    char *text;
    size_t len;
    size_t capacity;
} text_t;

// A beginning or an end that the game counted.
typedef struct {
    uint64_t number;
    uint8_t ends_event;
} stamp_t;

#define RECENT_CALLS 12
// How many times as much stack as in the game the event has that overflowed it. This build is optimized in another
// way than the game's, so a function can take several times as much, or as little.
#define MORE_STACK 4u
// The kernel keeps at least 128 MiB free for the stack of a program.
#define MOST_STACK (100u * 1024u * 1024u)
#define MOST_TRAPS_SHOWN 20

static struct {
    segment_t *segments;
    size_t segment_count;
    segment_t *segment;
    stream_t *stream;       // That the running event is read from.
    outer_event_t *outer;
    class_names_t recorded[GDBLOOD_MAX_CLASSES];
    class_names_t now[GDBLOOD_MAX_CLASSES];
    char game[256], godot[64], began[64];
    uint8_t is_closed;
    uint32_t ended;       // One of GDBLOOD_TAPE_ENDED_*.
    uint32_t overflowed;  // The thread whose stack overflowed at the end.
    uint32_t stack_room;
    uint64_t stamp;
    // What the tape has, to compare with what was played.
    uint64_t open_events, cut_records;
    stamp_t *stamps;
    size_t stamp_count;
    uint64_t *others_ended;  // What the marks of that kind say.
    size_t others_ended_count;
    // By letter: how many records the tape has, and how many were compared or given to Blood.
    uint64_t on_tape[128], used[128];
    uint32_t unchecked_inputs;
    text_t unchecked_jobs;
    uint32_t unchecked_fields;
    text_t unchecked_names;
    uint32_t unchecked_traps;
    const char *unchecked_overflow;
    // Options.
    uint8_t json;
    int trace;
    uint64_t until;
    uint64_t from;
    const char *function;  // Of which events are listed; empty for all.
    int errors;            // Where stderr went, while what comes before `from` is not shown.
    uint8_t is_listed;     // Whether the running event is.
    // The running event.
    uint64_t events, calls, number;
    int64_t recorded_class, recorded_member;
    uint64_t object;
    struct {
        const stream_t *stream;
        size_t at;
        uint64_t event;
    } recent[RECENT_CALLS];
    char explained[1024];
    // Answers that are not on the tape: to what the player itself asks Blood.
    uint8_t answers_itself;
    uint64_t own_answer;
    const snapshot_t *snapshot;
    const uint8_t *job_result;  // Or this, with its length.
    uint32_t job_result_len;
    // The handler of a job runs: the box with the result, when the game was recorded and now.
    uint64_t recorded_box, box;
    snapshot_t *snapshots;
    size_t snapshot_count;
    gdblood_tape_objects_t objects;
    gdblood_tape_objects_t never_made;  // Those whose creation trapped.
    // Methods that Godot found, by the pointer it gave.
    struct {
        uint64_t method;
        char *name;
    } *methods;
    size_t method_count;
    text_t traps;
    uint32_t trap_count;
    text_t notes;
    uint32_t note_count;
    text_t pending;  // A line of the trace that waits for its answer.
    // How deep in the stack the last call was, and whether the event has at least as much stack as in the game.
    size_t last_call_depth;
    uint8_t has_stack_room;
    // While states are compared: which minute begins, the event that the one before began with, and what differs.
    uint32_t minute;
    uint64_t minute_before;
    text_t field;
} g_play;

static uint8_t is_record(uint8_t letter) {
#define IS_LETTER(known, kind, name, values) || (letter & ~GDBLOOD_TAPE_OUTER) == known
    const uint8_t can_be_outer = (letter & ~GDBLOOD_TAPE_OUTER) == GDBLOOD_TAPE_RECORD_EVENT ||
        (letter & ~GDBLOOD_TAPE_OUTER) == GDBLOOD_TAPE_RECORD_RESULT;
    return (!(letter & GDBLOOD_TAPE_OUTER) || can_be_outer) && (0 GDBLOOD_TAPE_RECORDS(IS_LETTER));
#undef IS_LETTER
}

// Whoever compares a record or gives it to Blood says so. `finish` asks about those that nobody used.
static void use(gdblood_tape_record_t record) { g_play.used[record]++; }

// ---------------------------------------------------------------------------
// Text
// ---------------------------------------------------------------------------

static void *grow(void *memory, size_t size) {
    void *grown = realloc(memory, size ? size : 1);
    if (!grown) {
        abort();
    }
    return grown;
}

static void add_bytes(text_t *t, const char *bytes, size_t len) {
    if (t->len + len + 1 > t->capacity) {
        t->capacity = 2 * (t->len + len) + 64;
        t->text = (char *)grow(t->text, t->capacity);
    }
    memcpy(t->text + t->len, bytes, len);
    t->len += len;
    t->text[t->len] = 0;
}

__attribute__((format(printf, 2, 3))) static void add(text_t *t, const char *format, ...) {
    char line[2048];
    va_list args;
    va_start(args, format);
    int len = vsnprintf(line, sizeof(line), format, args);
    va_end(args);
    add_bytes(t, line, len < 0 ? 0 : (size_t)len < sizeof(line) ? (size_t)len : sizeof(line) - 1);
}

// How many bytes the character at `at` has, or 0 if a terminal should not get it: a byte that is no text, or one of the
// characters that control a terminal or turn the direction of the text.
static size_t size_of_character(const uint8_t *at, size_t len) {
    if (at[0] < 0x80) {
        return at[0] >= 0x20 && at[0] != 0x7f;
    }
    const size_t size = at[0] >= 0xf0 && at[0] < 0xf5 ? 4 : at[0] >= 0xe0 ? 3 : at[0] >= 0xc2 ? 2 : 0;
    if (!size || size > len || at[0] >= 0xf5) {
        return 0;
    }
    uint32_t code = at[0] & (0x7f >> size);
    for (size_t i = 1; i < size; ++i) {
        if ((at[i] & 0xc0) != 0x80) {
            return 0;
        }
        code = code << 6 | (at[i] & 0x3f);
    }
    const uint8_t is_too_long = (size == 3 && code < 0x800) || (size == 4 && code < 0x10000);
    const uint8_t turns = (code >= 0x202a && code <= 0x202e) || (code >= 0x2066 && code <= 0x2069);
    return is_too_long || turns || code < 0xa0 || code > 0x10ffff || (code >= 0xd800 && code < 0xe000) ? 0 : size;
}

// Text that may come from the tape. Whoever made that file must not get to write to the author's terminal, or a line
// that looks like one of the replay's own: so without `keeps_lines` the end of a line is spelled out too.
static void add_text(text_t *t, const char *text, size_t len, uint8_t keeps_lines) {
    for (size_t i = 0; i < len;) {
        const uint8_t *at = (const uint8_t *)text + i;
        const size_t size = size_of_character(at, len - i);
        if (size || (keeps_lines && *at == '\n')) {
            add_bytes(t, (const char *)at, size ? size : 1);
        } else if (*at == '\n' || *at == '\t') {
            add(t, *at == '\n' ? "\\n" : "\\t");
        } else {
            add(t, "\\x%02x", *at);
        }
        i += size ? size : 1;
    }
}

// The message of a trap can have several lines. All but the first are indented.
static void add_lines(text_t *t, const char *text, size_t len) {
    while (len > 0) {
        const char *end = (const char *)memchr(text, '\n', len);
        const size_t line = end ? (size_t)(end - text) : len;
        add_text(t, text, line, 0);
        if (!end) {
            return;
        }
        add(t, "\n    ");
        text = end + 1;
        len -= line + 1;
    }
}

// `text` as a string of JSON.
static void add_json(text_t *t, const char *text) {
    const size_t len = text ? strlen(text) : 0;
    add_bytes(t, "\"", 1);
    for (size_t i = 0; i < len;) {
        const uint8_t *at = (const uint8_t *)text + i;
        const size_t size = size_of_character(at, len - i);
        if (*at == '"' || *at == '\\') {
            add(t, "\\%c", *at);
        } else if (size) {
            add_bytes(t, (const char *)at, size);
        } else if (*at < 0x80) {
            add(t, "\\u%04x", *at);
        } else {
            add(t, "\\ufffd");
        }
        i += size ? size : 1;
    }
    add_bytes(t, "\"", 1);
}

static const char *text_of(const text_t *t) { return t->text ? t->text : ""; }

static size_t size_of_letter(char letter) {
    switch (letter) {
        case 'b': case 'h': return 1;
        case 'i': case 'u': case 'f': return 4;
        case 'T': case 'M': case 'X': case 'I': case 'L': case 'Q': case 'F': case 'D': return 0;
        default: return 8;
    }
}

static void add_number(text_t *t, char letter, const uint8_t *at) {
    int32_t i;
    int64_t l;
    uint64_t q;
    float f;
    double d;
    switch (letter) {
        case 'b': add(t, "%u", *at); return;
        case 'h': add(t, *at ? "its state" : "none"); return;
        case 'i': case 'I': memcpy(&i, at, 4); add(t, "%d", i); return;
        case 'u': memcpy(&i, at, 4); add(t, "%u", (uint32_t)i); return;
        case 'f': case 'F': memcpy(&f, at, 4); add(t, "%.9g", (double)f); return;
        case 'd': case 'D': memcpy(&d, at, 8); add(t, "%.17g", d); return;
        case 'l': case 'L': memcpy(&l, at, 8); add(t, "%lld", (long long)l); return;
        default: break;
    }
    memcpy(&q, at, 8);
    memcpy(&d, at, 8);
    const unsigned exponent = (unsigned)(q >> 52) & 0x7ff;
    // A cell has any type. What would be a common float is shown as one.
    if (letter == 'q' && exponent > 0x3ff - 64 && exponent < 0x3ff + 64) {
        add(t, "%.17g", d);
    } else if (letter == 'o' || letter == 'q') {
        add(t, "%s%llu", letter == 'o' ? "#" : "", (unsigned long long)q);
    } else {
        add(t, "%llx", (unsigned long long)q);
    }
}

static const char *name_of_method(uint64_t method) {
    for (size_t i = 0; i < g_play.method_count; ++i) {
        if (g_play.methods[i].method == method) {
            return g_play.methods[i].name;
        }
    }
    return NULL;
}

// Adds the values that `letters` describe and returns how many bytes they are, or 0 if they do not fit in `len`.
// `name` gets the method that is called, if the values say so.
static size_t add_values(text_t *t, const char *letters, const uint8_t *bytes, size_t len, const char **name, text_t *found) {
    size_t at = 0;
    uint8_t is_first = 1;
    for (const char *letter = letters; *letter; ++letter) {
        const size_t size = size_of_letter(*letter);
        uint32_t count = 0;
        if (at + (size ? size : 4) > len) {
            return 0;
        }
        if (size == 0) {
            memcpy(&count, bytes + at, 4);
            at += 4;
        }
        const uint8_t is_cut = name && count > GDBLOOD_TAPE_LONG_BYTES;
        const size_t stored = size ? size : is_cut ? GDBLOOD_TAPE_LONG_BYTES : count;
        if (at + stored > len) {
            return 0;
        }
        const uint8_t *value = bytes + at;
        at += stored;
        uint64_t word = 0;
        memcpy(&word, value, stored < 8 ? stored : 8);
        if (name && *letter == 'M') {
            found->len = 0;
            add_text(found, (const char *)value, stored, 0);
            *name = text_of(found);
            continue;
        }
        if (name && *letter == 'm' && name_of_method(word)) {
            *name = name_of_method(word);
            continue;
        }
        if (*letter == 'H') {
            continue;
        }
        if (!is_first) {
            add_bytes(t, ", ", 2);
        }
        is_first = 0;
        const size_t shown = is_cut ? GDBLOOD_TAPE_LONG_BYTES - 8 : stored;
        if (size) {
            add_number(t, *letter, value);
        } else if (*letter == 'T' || *letter == 'X') {
            uint8_t is_text = 1;
            for (size_t i = 0; i < shown; ++i) {
                is_text &= value[i] >= 0x20 || value[i] == '\n' || value[i] == '\t';
            }
            if (is_text) {
                size_t part = shown < 200 ? shown : 200;
                // Not in the middle of a character.
                while (part > 0 && part < stored && (value[part] & 0xc0) == 0x80) {
                    part--;
                }
                add(t, "\"");
                add_text(t, (const char *)value, part, 0);
                add(t, "\"");
            } else {
                add(t, "[%u bytes]", count);
            }
            if (shown > 200 || is_cut) {
                add(t, "...");
            }
        } else {
            const size_t each = *letter == 'I' || *letter == 'F' ? 4 : 8;
            const size_t items = shown / each;
            add_bytes(t, "(", 1);
            for (size_t i = 0; i < items && i < 16; ++i) {
                add_bytes(t, ", ", i ? 2 : 0);
                add_number(t, *letter, value + i * each);
            }
            add(t, items > 16 || is_cut ? ", ...)" : ")");
        }
    }
    return at + (letters[0] == 0);
}

// "Input.get_axis("left", "right")". Methods go by their name, and gdblood's own functions by theirs.
static void add_call(text_t *t, uint16_t call, const uint8_t *takes, size_t len) {
    if (call >= GDBLOOD_TAPE_CALL_COUNT) {
        add(t, "an unknown call");
        return;
    }
    text_t values = {0}, found = {0};
    const char *name = gdblood_tape_calls[call].name;
    add_values(&values, gdblood_tape_calls[call].takes, takes, len, &name, &found);
    add(t, "%s(", name);
    add_bytes(t, text_of(&values), values.len);
    add_bytes(t, ")", 1);
    free(values.text);
    free(found.text);
}

// What says nothing about the game.
static uint8_t is_bookkeeping(uint16_t call) {
    const char *name = call < GDBLOOD_TAPE_CALL_COUNT ? gdblood_tape_calls[call].name : "";
    return strcmp(name, "frame_begin_call") == 0 || strcmp(name, "frame_arg_is") == 0;
}

// ---------------------------------------------------------------------------
// Reading a tape
// ---------------------------------------------------------------------------

static const uint8_t *take(stream_t *in, size_t size) {
    if (size > in->len - in->at) {
        return NULL;
    }
    const uint8_t *bytes = in->bytes + in->at;
    in->at += size;
    return bytes;
}

static uint8_t take_into(stream_t *in, void *out, size_t size) {
    const uint8_t *bytes = take(in, size);
    if (bytes) {
        memcpy(out, bytes, size);
    }
    return bytes != NULL;
}

static uint8_t skip_values(stream_t *in, const char *letters, uint8_t are_cut) {
    for (; *letters; ++letters) {
        size_t size = size_of_letter(*letters);
        uint32_t count = 0;
        if (size == 0) {
            if (!take_into(in, &count, 4)) {
                return 0;
            }
            size = are_cut && count > GDBLOOD_TAPE_LONG_BYTES ? GDBLOOD_TAPE_LONG_BYTES : count;
        }
        if (!take(in, size)) {
            return 0;
        }
    }
    return 1;
}

typedef struct {
    uint8_t event;
    uint16_t class_id;
    int32_t member;
    uint64_t object;
    uint64_t begin;
} event_record_t;

// After its letter.
static uint8_t take_event(stream_t *in, uint8_t is_outer, event_record_t *out) {
    memset(out, 0, sizeof(*out));
    return take_into(in, &out->event, 1) && take_into(in, &out->class_id, 2) && take_into(in, &out->member, 4) &&
        take_into(in, &out->object, 8) && (!is_outer || take_into(in, &out->begin, 8));
}

typedef struct {
    uint8_t trapped;
    int64_t result;
    const char *trap;
    const char *explained;  // What the trap means, if that is on the tape too.
    uint32_t trap_len, explained_len;
    uint64_t end;
} result_record_t;

static uint8_t take_result(stream_t *in, uint8_t is_outer, result_record_t *out) {
    memset(out, 0, sizeof(*out));
    if (!take_into(in, &out->trapped, 1) || !take_into(in, &out->result, 8)) {
        return 0;
    }
    if (out->trapped) {
        if (!take_into(in, &out->trap_len, 4) || !(out->trap = (const char *)take(in, out->trap_len))) {
            return 0;
        }
    }
    return !is_outer || take_into(in, &out->end, 8);
}

typedef struct {
    const char *name;
    const char *problem;  // Empty if the job did not trap.
    const uint8_t *result;
    uint64_t function;
    uint64_t box;
    uint32_t name_len, problem_len, result_len;
    uint8_t has_result;
} job_record_t;

// After its letter.
static uint8_t take_job(stream_t *in, job_record_t *out) {
    memset(out, 0, sizeof(*out));
    if (!take_into(in, &out->name_len, 4) || !(out->name = (const char *)take(in, out->name_len)) ||
        !take_into(in, &out->function, 8) || !take_into(in, &out->box, 8) || !take_into(in, &out->problem_len, 4) ||
        !(out->problem = (const char *)take(in, out->problem_len)) || !take_into(in, &out->has_result, 1)) {
        return 0;
    }
    return !out->has_result || (take_into(in, &out->result_len, 4) && (out->result = take(in, out->result_len)));
}

__attribute__((noreturn)) static void fail_to_read(const char *why) {
    fprintf(stderr, "gdblood: this tape cannot be played: %s\n", why);
    _Exit(UNREADABLE);
}

typedef struct {
    uint8_t kind;
    const uint8_t *bytes;   // All of it, if the kind is 1.
    const uint8_t *hashes;  // Of its parts, if it is 2.
    uint32_t len, hashes_len;
    uint64_t hash;
} input_record_t;

// After its letter.
static uint8_t take_input(stream_t *in, input_record_t *out) {
    memset(out, 0, sizeof(*out));
    if (!take_into(in, &out->kind, 1) || out->kind > 2 || (out->kind && !take_into(in, &out->len, 4))) {
        return 0;
    }
    if (out->kind == 1) {
        return (out->bytes = take(in, out->len)) != NULL;
    }
    return out->kind == 0 || (take_into(in, &out->hash, 8) && take_into(in, &out->hashes_len, 4) &&
        (out->hashes = take(in, out->hashes_len)));
}

// The reason of a trap whose record was just read.
static uint8_t take_reason(stream_t *in, result_record_t *trap) {
    uint32_t len = 0;
    if (in->at >= in->len || in->bytes[in->at] != GDBLOOD_TAPE_RECORD_EXPLANATION) {
        return 0;
    }
    in->at++;
    take_into(in, &len, 4);
    const uint8_t *text = take(in, len);
    trap->explained = text ? (const char *)text : NULL;
    trap->explained_len = text ? len : 0;
    return 1;
}

// After its letter. `class_id` is its number in the recording.
static uint8_t take_object(stream_t *in, uint16_t *class_id, snapshot_t *out) {
    memset(out, 0, sizeof(*out));
    return take_into(in, class_id, 2) && take_into(in, &out->object_id, 8) && take_into(in, &out->len, 4) &&
        (out->fields = take(in, out->len));
}

// Goes past the objects at the beginning of a segment. 0 if they are not all there.
static uint8_t skip_snapshot(stream_t *in, uint64_t *stamp) {
    while (in->at < in->len && in->bytes[in->at] == GDBLOOD_TAPE_RECORD_OBJECT) {
        uint16_t class_id;
        snapshot_t object;
        in->at++;
        if (!take_object(in, &class_id, &object)) {
            return 0;
        }
    }
    return in->at < in->len && in->bytes[in->at++] == GDBLOOD_TAPE_RECORD_SNAPSHOT && take_into(in, stamp, 8);
}

static uint8_t begins_with_snapshot(const stream_t *in) {
    return in->len > 0 && (in->bytes[0] == 'O' || in->bytes[0] == 'Z');
}

static void add_stamp(uint64_t number, uint8_t ends_event) {
    if (g_play.stamp_count % 1024 == 0) {
        g_play.stamps = (stamp_t *)grow(g_play.stamps, (g_play.stamp_count + 1024) * sizeof(stamp_t));
    }
    g_play.stamps[g_play.stamp_count++] = (stamp_t){number, ends_event};
}

// Lists the outer events of a stream, and counts its records.
static void find_events(segment_t *segment, stream_t *in) {
    uint16_t *open = NULL;  // Calls that are not answered yet, as an event can be in one.
    size_t open_count = 0, open_capacity = 0;
    outer_event_t *event = NULL;
    size_t first_open = 0;  // Of the edits that the running outer event has not ended.
    uint64_t seen = 0;
    uint8_t in_snapshot = begins_with_snapshot(in);
    in->at = 0;
    in->first_event = segment->event_count;
    while (in->at < in->len) {
        const size_t begin = in->at;
        const uint8_t letter = in->bytes[in->at++];
        const uint8_t is_outer = letter & GDBLOOD_TAPE_OUTER;
        const gdblood_tape_record_t record = (gdblood_tape_record_t)(letter & ~GDBLOOD_TAPE_OUTER);
        const uint8_t of_snapshot = record == GDBLOOD_TAPE_RECORD_OBJECT || record == GDBLOOD_TAPE_RECORD_SNAPSHOT;
        if (!is_record(letter) || of_snapshot != in_snapshot) {
            fail_to_read("the file is damaged");
        }
        event_record_t started;
        result_record_t ended;
        uint8_t is_whole = 0;
        // Without a default, so that a new kind of record does not compile until it is read here.
        switch (record) {
            case GDBLOOD_TAPE_RECORD_OBJECT: {
                uint16_t class_id;
                snapshot_t object;
                is_whole = take_object(in, &class_id, &object);
                break;
            }
            case GDBLOOD_TAPE_RECORD_SNAPSHOT:
                is_whole = take_into(in, &seen, 8);
                in_snapshot = 0;
                break;
            case GDBLOOD_TAPE_RECORD_EVENT:
                is_whole = take_event(in, is_outer, &started);
                if (is_whole && is_outer) {
                    add_stamp(started.begin, 0);
                    segment->events =
                        (outer_event_t *)grow(segment->events, (segment->event_count + 1) * sizeof(outer_event_t));
                    event = &segment->events[segment->event_count++];
                    *event = (outer_event_t){in, begin, started.begin, UINT64_MAX, UINT64_MAX, 0, started.event == GDBLOOD_TAPE_RECOVERS};
                    in->event_count++;
                }
                break;
            case GDBLOOD_TAPE_RECORD_RESULT:
                is_whole = take_result(in, is_outer, &ended);
                if (is_whole && is_outer) {
                    add_stamp(ended.end, 1);
                }
                if (is_whole && is_outer && event) {
                    event->end = ended.end;
                    // A trap ends an edit without a mark.
                    for (; first_open < in->edit_count; ++first_open) {
                        edit_t *edit = &in->edits[first_open];
                        edit->done = edit->done ? edit->done : ended.end;
                    }
                    event->when = event->when ? event->when : ended.end;
                }
                break;
            case GDBLOOD_TAPE_RECORD_CALL:
                if (open_count == open_capacity) {
                    open_capacity = 2 * open_capacity + 64;
                    open = (uint16_t *)grow(open, open_capacity * sizeof(open[0]));
                }
                is_whole = take_into(in, &open[open_count], 2);
                if (is_whole && open[open_count] >= GDBLOOD_TAPE_CALL_COUNT) {
                    fail_to_read("the file is damaged");
                }
                is_whole = is_whole && skip_values(in, gdblood_tape_calls[open[open_count]].takes, 1);
                open_count += is_whole;
                break;
            case GDBLOOD_TAPE_RECORD_ANSWER:
                if (open_count == 0) {
                    fail_to_read("the file is damaged");
                }
                is_whole = skip_values(in, gdblood_tape_calls[open[open_count - 1]].answers, 0);
                open_count -= is_whole;
                break;
            case GDBLOOD_TAPE_RECORD_JOB: {
                job_record_t job;
                is_whole = take_job(in, &job);
                break;
            }
            case GDBLOOD_TAPE_RECORD_INPUT: {
                input_record_t input;
                is_whole = take_input(in, &input);
                break;
            }
            case GDBLOOD_TAPE_RECORD_EXPLANATION: {
                uint32_t len = 0;
                is_whole = take_into(in, &len, 4) && take(in, len);
                break;
            }
            case GDBLOOD_TAPE_RECORD_OTHERS_ENDED:
                is_whole = take_into(in, &seen, 8);
                if (is_whole) {
                    if (g_play.others_ended_count % 1024 == 0) {
                        g_play.others_ended = (uint64_t *)grow(g_play.others_ended, (g_play.others_ended_count + 1024) * sizeof(uint64_t));
                    }
                    g_play.others_ended[g_play.others_ended_count++] = seen;
                }
                break;
            case GDBLOOD_TAPE_RECORD_EDIT_BEGINS:
            case GDBLOOD_TAPE_RECORD_EDIT_ENDS:
                is_whole = take_into(in, &seen, 8);
                if (is_whole) {
                    add_stamp(seen, 0);
                }
                if (is_whole && record == GDBLOOD_TAPE_RECORD_EDIT_BEGINS) {
                    in->edits = (edit_t *)grow(in->edits, (in->edit_count + 1) * sizeof(edit_t));
                    in->edits[in->edit_count++] = (edit_t){begin, 0};
                } else if (is_whole) {
                    // It ends the last one that is open: edits are inside each other.
                    for (size_t i = in->edit_count; i-- > first_open;) {
                        if (!in->edits[i].done) {
                            in->edits[i].done = seen;
                            break;
                        }
                    }
                }
                if (is_whole && event) {
                    event->first_edit = event->first_edit == UINT64_MAX ? seen : event->first_edit;
                    event->when = record == GDBLOOD_TAPE_RECORD_EDIT_ENDS ? seen : event->when;
                }
                break;
        }
        g_play.on_tape[record] += is_whole;
        // A record that the game did not finish.
        if (!is_whole) {
            in->len = begin;
            g_play.cut_records++;
        }
    }
    // The answer of a call that the game died in is not missing: there was none.
    g_play.open_events += event && event->end == UINT64_MAX;
    free(open);
}

static int compare_stamps(const void *a, const void *b) {
    const uint64_t x = ((const stamp_t *)a)->number, y = ((const stamp_t *)b)->number;
    return x < y ? -1 : x > y;
}

static uint8_t is_end_of_event(uint64_t number) {
    const stamp_t wanted = {number, 0};
    const stamp_t *found = g_play.stamp_count
        ? (const stamp_t *)bsearch(&wanted, g_play.stamps, g_play.stamp_count, sizeof(stamp_t), compare_stamps) : NULL;
    return found && found->ends_event;
}

// The game counted every beginning and end, and wrote each number down once. So none is missing, there twice or in
// another minute. `begins` has the count at the beginning of each segment.
static void check_stamps(const uint64_t *begins, const size_t *counts) {
    const uint64_t first = g_play.segment_count ? begins[0] : 0;
    size_t before = 0;
    for (size_t i = 0; i < g_play.segment_count; ++i) {
        // No event ran at this moment.
        if (begins[i] != first + before) {
            fail_to_read("the file is damaged: events are missing");
        }
        for (size_t k = before; k < counts[i]; ++k) {
            if (g_play.stamps[k].number <= begins[i] || (i + 1 < g_play.segment_count && g_play.stamps[k].number > begins[i + 1])) {
                fail_to_read("the file is damaged: an event is in the wrong minute");
            }
        }
        before = counts[i];
    }
    if (g_play.stamp_count) {
        qsort(g_play.stamps, g_play.stamp_count, sizeof(stamp_t), compare_stamps);
    }
    for (size_t i = 0; i < g_play.stamp_count; ++i) {
        if (g_play.stamps[i].number > g_play.stamp || (i > 0 && g_play.stamps[i].number == g_play.stamps[i - 1].number)) {
            fail_to_read("the file is damaged: an event is there twice");
        }
    }
    // A tape that ended early may have the mark and not the event.
    for (size_t i = 0; !g_play.ended && i < g_play.others_ended_count; ++i) {
        if (!is_end_of_event(g_play.others_ended[i])) {
            fail_to_read("the file is damaged: an event of another thread is missing");
        }
    }
    // Each thread can die between counting an event and writing it down.
    const uint64_t streams = g_play.segment_count ? g_play.segments[g_play.segment_count - 1].stream_count : 0;
    const uint64_t may_miss = g_play.is_closed && !g_play.open_events ? 0 : streams;
    if (!g_play.ended && g_play.stamp - first - g_play.stamp_count > may_miss) {
        fail_to_read("the file is damaged: events are missing");
    }
    // The stamps are all that these say. They order the events, which play_others uses.
    static const gdblood_tape_record_t only_stamps[] = {GDBLOOD_TAPE_RECORD_OTHERS_ENDED, GDBLOOD_TAPE_RECORD_EDIT_BEGINS,
        GDBLOOD_TAPE_RECORD_EDIT_ENDS, GDBLOOD_TAPE_RECORD_SNAPSHOT};
    for (size_t i = 0; i < sizeof(only_stamps) / sizeof(only_stamps[0]); ++i) {
        g_play.used[only_stamps[i]] = g_play.on_tape[only_stamps[i]];
    }
}

static int compare_segments(const void *a, const void *b) {
    const uint32_t x = ((const segment_t *)a)->number, y = ((const segment_t *)b)->number;
    return x < y ? -1 : x > y;
}

static stream_t *stream_in(segment_t *segment, uint32_t thread) {
    for (size_t i = 0; i < segment->stream_count; ++i) {
        if (segment->streams[i].thread == thread) {
            return &segment->streams[i];
        }
    }
    segment->streams = (stream_t *)grow(segment->streams, (segment->stream_count + 1) * sizeof(stream_t));
    segment->streams[segment->stream_count] = (stream_t){.thread = thread};
    return &segment->streams[segment->stream_count++];
}

static segment_t *segment_numbered(uint32_t number) {
    for (size_t i = 0; i < g_play.segment_count; ++i) {
        if (g_play.segments[i].number == number) {
            return &g_play.segments[i];
        }
    }
    g_play.segments = (segment_t *)grow(g_play.segments, (g_play.segment_count + 1) * sizeof(segment_t));
    g_play.segments[g_play.segment_count] = (segment_t){.number = number};
    return &g_play.segments[g_play.segment_count++];
}

static void add_name(class_names_t *classes, int64_t class_id, int64_t member, const char *name) {
    if (class_id <= 0 || class_id >= GDBLOOD_MAX_CLASSES) {
        return;
    }
    class_names_t *names = &classes[class_id];
    if (member == 0) {
        names->name = strdup(name);
        return;
    }
    const int side = member < 0;
    const size_t index = (size_t)(side ? -member : member);
    if (index != names->member_count[side] + 1) {
        return;
    }
    names->members[side] = (char **)grow(names->members[side], index * sizeof(char *));
    names->members[side][index - 1] = strdup(name);
    names->member_count[side] = index;
}

static void read_names(char *all) {
    text_t clean = {0};
    add_text(&clean, all, strlen(all), 1);
    if (!clean.text) {
        return;
    }
    // The tab between two values.
    char *text = clean.text;
    for (char *tab; (tab = strstr(text, "\\t"));) {
        *tab = '\t';
        memmove(tab + 1, tab + 2, strlen(tab + 2) + 1);
    }
    for (char *line = strtok(text, "\n"); line; line = strtok(NULL, "\n")) {
        long long class_id = 0, member = 0;
        int at = 0;
        if (strncmp(line, "game\t", 5) == 0) {
            snprintf(g_play.game, sizeof(g_play.game), "%s", line + 5);
        } else if (strncmp(line, "godot\t", 6) == 0) {
            snprintf(g_play.godot, sizeof(g_play.godot), "%s", line + 6);
        } else if (strncmp(line, "began\t", 6) == 0) {
            snprintf(g_play.began, sizeof(g_play.began), "%s", line + 6);
        } else if (sscanf(line, "class\t%lld\t%n", &class_id, &at) == 1 && at) {
            add_name(g_play.recorded, class_id, 0, line + at);
        } else if (sscanf(line, "member\t%lld\t%lld\t%n", &class_id, &member, &at) == 2 && at) {
            add_name(g_play.recorded, class_id, member, line + at);
        }
    }
    free(clean.text);
}

typedef struct {
    const uint8_t *bytes;
    uint32_t part;
    uint32_t used;
    uint32_t thread;
    uint32_t segment;
} piece_t;

static int compare_pieces(const void *a, const void *b) {
    const piece_t *x = (const piece_t *)a, *y = (const piece_t *)b;
    if (x->segment != y->segment) {
        return x->segment < y->segment ? -1 : 1;
    }
    if (x->thread != y->thread) {
        return x->thread < y->thread ? -1 : 1;
    }
    return x->part < y->part ? -1 : x->part > y->part;
}

static uint8_t is_sum_right(const uint8_t *at, const gdblood_tape_piece_t *piece, uint32_t segment) {
    const uint32_t used = (uint32_t)piece->used_and_sum;
    return used >= sizeof(*piece) && used <= GDBLOOD_TAPE_PIECE_BYTES &&
        gdblood_tape_sum(gdblood_tape_first_sum(piece, segment), at + sizeof(*piece), used - sizeof(*piece)) ==
        (uint32_t)(piece->used_and_sum >> 32);
}

// Whether a piece that belongs to no segment did belong to one that counts, and lost its number.
static uint8_t is_lost(const uint8_t *at, const gdblood_tape_piece_t *piece, uint32_t first, uint32_t last) {
    if ((uint32_t)piece->used_and_sum <= sizeof(*piece)) {
        return 0;
    }
    uint8_t is_lost = is_sum_right(at, piece, GDBLOOD_TAPE_NAMES);
    for (uint32_t segment = first; segment <= last && !is_lost; ++segment) {
        is_lost = is_sum_right(at, piece, segment);
    }
    return is_lost;
}

static uint32_t take_twice(uint64_t both) {
    if (both && both != gdblood_tape_twice((uint32_t)both)) {
        fail_to_read("the file is damaged, at its beginning");
    }
    return (uint32_t)both;
}

// Everything the recorder promises of a tape is checked here, so that a part that is missing cannot go unnoticed:
// what each piece holds, that no piece is missing, and that no event or edit is.
static void read_tape(const char *path) {
    // Without waiting for somebody at the other end, if it is a pipe.
    const int file = open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC);
    struct stat about;
    if (file < 0 || fstat(file, &about) != 0) {
        fail_to_read("there is no such file, or it may not be read");
    }
    if (!S_ISREG(about.st_mode)) {
        fail_to_read("it is a folder or a device, and not a file");
    }
    const size_t size = (size_t)about.st_size;
    gdblood_tape_head_t head;
    if (size < GDBLOOD_TAPE_PIECE_BYTES || pread(file, &head, sizeof(head), GDBLOOD_TAPE_TEXT_BYTES) != sizeof(head) ||
        head.magic != GDBLOOD_TAPE_MAGIC) {
        fail_to_read("it is not a tape, or one of an older gdblood");
    }
    if (head.version != GDBLOOD_TAPE_VERSION) {
        fail_to_read("another version of gdblood recorded it, whose calls into Godot differ. Replay it with that version");
    }
    uint8_t *bytes = (uint8_t *)grow(NULL, size);
    for (size_t done = 0; done < size;) {
        const ssize_t part = read(file, bytes + done, size - done);
        if (part <= 0) {
            fail_to_read("it cannot be read to its end");
        }
        done += (size_t)part;
    }
    close(file);
    const uint32_t first = take_twice(head.first_segment);
    g_play.is_closed = take_twice(head.closed) != 0;
    g_play.ended = take_twice(head.ended);
    g_play.overflowed = take_twice(head.overflowed);
    g_play.stack_room = take_twice(head.stack_room);
    g_play.stamp = head.stamp;

    const size_t most = size / GDBLOOD_TAPE_PIECE_BYTES;
    // The game can die while it adds a piece. Then there are only zeros.
    for (size_t i = most * GDBLOOD_TAPE_PIECE_BYTES; i < size; ++i) {
        if (bytes[i]) {
            fail_to_read("the file is damaged: its end is missing");
        }
    }
    piece_t *pieces = (piece_t *)grow(NULL, most * sizeof(piece_t));
    size_t count = 0;
    uint32_t last_segment = first;
    char why[96];
    for (size_t i = 1; i < most; ++i) {
        gdblood_tape_piece_t piece;
        const uint8_t *at = bytes + i * GDBLOOD_TAPE_PIECE_BYTES;
        memcpy(&piece, at, sizeof(piece));
        if (piece.segment == 0) {
            continue;
        }
        if (!is_sum_right(at, &piece, piece.segment)) {
            snprintf(why, sizeof(why), "the file is damaged, in block %zu of %zu", i, most - 1);
            fail_to_read(why);
        }
        if (piece.segment < first && g_play.is_closed) {
            fail_to_read("the file is damaged, at its beginning");  // Only a game that died had no time to let go of it.
        }
        if (piece.segment >= first) {
            pieces[count++] = (piece_t){at + sizeof(piece), piece.part, (uint32_t)piece.used_and_sum - (uint32_t)sizeof(piece),
                piece.thread, piece.segment};
            last_segment = piece.segment != GDBLOOD_TAPE_NAMES && piece.segment > last_segment ? piece.segment : last_segment;
        }
    }
    for (size_t i = 1; i < most; ++i) {
        gdblood_tape_piece_t piece;
        const uint8_t *at = bytes + i * GDBLOOD_TAPE_PIECE_BYTES;
        memcpy(&piece, at, sizeof(piece));
        if (piece.segment == 0 && is_lost(at, &piece, first, last_segment)) {
            snprintf(why, sizeof(why), "the file is damaged, in block %zu of %zu", i, most - 1);
            fail_to_read(why);
        }
    }
    qsort(pieces, count, sizeof(pieces[0]), compare_pieces);
    text_t names = {0};
    uint32_t name_parts = 0;
    for (size_t i = 0; i < count; ++i) {
        stream_t *stream = pieces[i].segment == GDBLOOD_TAPE_NAMES ? NULL : stream_in(segment_numbered(pieces[i].segment), pieces[i].thread);
        if (pieces[i].part != (stream ? stream->parts++ : name_parts++)) {
            fail_to_read("the file is damaged: a block is missing");
        }
        if (!stream) {
            add_bytes(&names, (const char *)pieces[i].bytes, pieces[i].used);
            continue;
        }
        stream->bytes = (uint8_t *)grow(stream->bytes, stream->len + pieces[i].used);
        memcpy(stream->bytes + stream->len, pieces[i].bytes, pieces[i].used);
        stream->len += pieces[i].used;
    }
    free(pieces);
    free(bytes);
    if (!names.text) {
        fail_to_read("the file is damaged: it does not say what its numbers mean");
    }
    read_names(names.text);
    free(names.text);
    if (g_play.segment_count > 0) {
        qsort(g_play.segments, g_play.segment_count, sizeof(segment_t), compare_segments);
    }
    // The game may have ended while it wrote down the objects for a new segment. The one before has everything.
    uint64_t *begins = (uint64_t *)grow(NULL, g_play.segment_count * sizeof(uint64_t));
    size_t *counts = (size_t *)grow(NULL, g_play.segment_count * sizeof(size_t));
    for (size_t i = 0; i < g_play.segment_count; ++i) {
        segment_t *segment = &g_play.segments[i];
        uint8_t is_whole = segment->number == 1;
        begins[i] = 0;
        for (size_t s = 0; s < segment->stream_count; ++s) {
            segment->streams[s].at = 0;
            is_whole |= begins_with_snapshot(&segment->streams[s]) && skip_snapshot(&segment->streams[s], &begins[i]);
        }
        if (!is_whole && i > 0 && i + 1 == g_play.segment_count) {
            g_play.segment_count--;
        } else if (!is_whole || segment->number != first + i) {
            fail_to_read("the file is damaged: a minute of it is missing");
        }
    }
    for (size_t i = 0; i < g_play.segment_count; ++i) {
        segment_t *segment = &g_play.segments[i];
        for (size_t s = 0; s < segment->stream_count; ++s) {
            find_events(segment, &segment->streams[s]);
        }
        counts[i] = g_play.stamp_count;
    }
    check_stamps(begins, counts);
    free(begins);
    free(counts);
}

// ---------------------------------------------------------------------------
// The end of a replay
// ---------------------------------------------------------------------------

static const char *recorded_member_name(int64_t class_id, int64_t member) {
    const class_names_t *names = &g_play.recorded[class_id < 0 || class_id >= GDBLOOD_MAX_CLASSES ? 0 : class_id];
    const int side = member < 0;
    const size_t index = (size_t)(side ? -member : member);
    return index > 0 && index <= names->member_count[side] ? names->members[side][index - 1] : NULL;
}

// "Player._process", or what else the event was.
static void add_event_name(text_t *t, uint8_t event, int64_t class_id, int64_t member) {
    const char *name = class_id > 0 && class_id < GDBLOOD_MAX_CLASSES ? g_play.recorded[class_id].name : NULL;
    const char *what = recorded_member_name(class_id, member);
    add(t, "%s.%s", name ? name : "?",
        event == GDBLOOD_TAPE_CREATES ? "(created)" : event == GDBLOOD_TAPE_FREES ? "(freed)"
        : event == GDBLOOD_TAPE_RECOVERS ? "(edit undone)"
        : what ? what : "?");
}

static uint8_t g_event_kind;

static void add_recent_calls(text_t *t) {
    uint8_t is_first = 1;
    for (int i = RECENT_CALLS - 1; i >= 0; --i) {
        const uint64_t which = g_play.calls - (uint64_t)i;
        if ((uint64_t)i >= g_play.calls) {
            continue;
        }
        const size_t slot = which % RECENT_CALLS;
        if (!g_play.recent[slot].stream || g_play.recent[slot].event != g_play.number) {
            continue;
        }
        stream_t in = *g_play.recent[slot].stream;
        in.at = g_play.recent[slot].at;
        uint16_t call = 0;
        if (!take_into(&in, &call, 2) || is_bookkeeping(call) || call == GDBLOOD_TAPE_FRAME_EXPLAIN) {
            continue;
        }
        text_t line = {0};
        add_call(&line, call, in.bytes + in.at, in.len - in.at);
        if (skip_values(&in, gdblood_tape_calls[call].takes, 1) && in.at < in.len && in.bytes[in.at] == 'A' &&
            gdblood_tape_calls[call].answers[0]) {
            add(&line, " -> ");
            add_values(&line, gdblood_tape_calls[call].answers, in.bytes + in.at + 1, in.len - in.at - 1, NULL, NULL);
        }
        if (g_play.json) {
            add_bytes(t, ", ", is_first ? 0 : 2);
            add_json(t, line.text);
        } else {
            add(t, "    %s\n", line.text);
        }
        is_first = 0;
        free(line.text);
    }
}

static uint8_t overlaps_another_thread(void) {
    const outer_event_t *event = g_play.outer;
    for (size_t i = 0; event && i < g_play.segment->event_count; ++i) {
        const outer_event_t *other = &g_play.segment->events[i];
        if (other->stream != event->stream && other->begin < event->end && other->end > event->begin) {
            return 1;
        }
    }
    return 0;
}

static void print_trace(const char *format, ...);

// `dbg` writes to stderr, in every event that has one.
static void hide_errors(void) {
    fflush(stderr);
    g_play.errors = dup(STDERR_FILENO);
    const int nowhere = open("/dev/null", O_WRONLY);
    if (g_play.errors >= 0 && nowhere >= 0) {
        dup2(nowhere, STDERR_FILENO);
        close(nowhere);
    }
}

static void show_errors(void) {
    fflush(stderr);
    if (g_play.errors > 0) {
        dup2(g_play.errors, STDERR_FILENO);
        close(g_play.errors);
        g_play.errors = 0;
    }
}

// A reason why something on the tape was not compared. Each one is counted, and keeps a replay from being called the same.
__attribute__((format(printf, 3, 4))) static void add_reason(text_t *t, uint32_t *count, const char *format, ...) {
    char line[2048];
    va_list args;
    va_start(args, format);
    vsnprintf(line, sizeof(line), format, args);
    va_end(args);
    if (g_play.json) {
        add(t, *count ? ", " : "");
        add_json(t, line);
    } else {
        add(t, "  - %s\n", line);
    }
    ++*count;
}

static const char *plural(uint64_t count) { return count == 1 ? "" : "s"; }

static uint32_t add_reasons(text_t *t) {
    uint32_t count = 0;
    if (g_play.ended) {
        add_reason(t, &count, "The tape ends before the game did: %s.", g_play.ended == GDBLOOD_TAPE_ENDED_NO_ROOM
            ? "there was no room left on the disk" : g_play.ended == GDBLOOD_TAPE_ENDED_FULL
            ? "it was full, and Blood code ran at every moment when its oldest minute could have been dropped" : "for an unknown reason");
    }
    // What the last event of the tape has left is among these.
    static const struct {
        gdblood_tape_record_t record;
        const char *name;
    } records[] = {
#define NAME_OF_RECORD(letter, kind, name, values) {GDBLOOD_TAPE_RECORD_##kind, name},
        GDBLOOD_TAPE_RECORDS(NAME_OF_RECORD)
#undef NAME_OF_RECORD
    };
    text_t left = {0};
    for (size_t i = 0; i < sizeof(records) / sizeof(records[0]); ++i) {
        const uint64_t unused = g_play.on_tape[records[i].record] - g_play.used[records[i].record];
        if (unused) {
            add(&left, "%s%s: %llu", left.len ? ", " : "", records[i].name, (unsigned long long)unused);
        }
    }
    if (left.len) {
        add_reason(t, &count, "A part of the tape was not played: %s.", left.text);
    }
    free(left.text);
    if (g_play.cut_records) {
        add_reason(t, &count, "%llu step%s at the end of the tape could not be written whole.", (unsigned long long)g_play.cut_records,
            plural(g_play.cut_records));
    }
    if (g_play.unchecked_inputs) {
        add_reason(t, &count, "%u background job%s got an input of a type that a tape cannot hold, which may differ: %s.",
            g_play.unchecked_inputs, plural(g_play.unchecked_inputs), text_of(&g_play.unchecked_jobs));
    }
    if (g_play.unchecked_fields) {
        add_reason(t, &count, "%u field%s could not be compared at the beginning of a minute, because a tape cannot hold %s type or this "
            "build does not have %s: %s.", g_play.unchecked_fields, plural(g_play.unchecked_fields), g_play.unchecked_fields == 1 ? "its" : "their",
            g_play.unchecked_fields == 1 ? "it" : "them", text_of(&g_play.unchecked_names));
    }
    if (g_play.unchecked_traps) {
        add_reason(t, &count, "%u trap%s may have been in another function: the game's build did not name it.", g_play.unchecked_traps,
            plural(g_play.unchecked_traps));
    }
    if (g_play.unchecked_overflow) {
        add_reason(t, &count, "%s", g_play.unchecked_overflow);
    }
    if (g_play.note_count) {
        add_reason(t, &count, "%u field%s of the objects the tape begins with did not get the value from then%s", g_play.note_count,
            plural(g_play.note_count), g_play.json ? "." : ":");
        if (!g_play.json) {
            add_bytes(t, text_of(&g_play.notes), g_play.notes.len);
        }
    }
    return count;
}

// `now` and `then` can be of the tape, and have several lines.
__attribute__((noreturn)) static void finish(int status, const char *what, const char *now, const char *then) {
    static const char *const results[] = {"same", "unreadable", "", "parted", "past_trap", "crashed", "incomplete"};
    text_t event = {0}, out = {0}, calls = {0}, reasons = {0};
    print_trace(NULL);
    show_errors();
    if (g_play.number) {
        add_event_name(&event, g_event_kind, g_play.recorded_class, g_play.recorded_member);
    }
    if (status != SAME || what) {
        add_recent_calls(&calls);
    }
    if (add_reasons(&reasons) && status == SAME) {
        status = INCOMPLETE;
    }
    const uint8_t shared = (status == PARTED || status == PAST_TRAP) &&
        (g_play.minute ? g_play.segment[-1].stream_count > 1 : overlaps_another_thread());
    if (g_play.json) {
        add(&out, "{\"result\": \"%s\", \"events\": %llu, \"calls\": %llu", results[status],
            (unsigned long long)g_play.events, (unsigned long long)g_play.calls);
        add(&out, ", \"game_ended_by_itself\": %s", g_play.is_closed ? "true" : "false");
        if (what) {
            add(&out, ", \"what\": ");
            add_json(&out, what);
            if (g_play.minute) {
                add(&out, ", \"minute\": %u, \"field\": ", g_play.minute);
                add_json(&out, text_of(&g_play.field));
                add(&out, ", \"since_event\": %llu", (unsigned long long)g_play.minute_before);
            }
            add(&out, ", \"event\": %llu, \"function\": ", (unsigned long long)(g_play.minute ? g_play.events : g_play.number));
            add_json(&out, text_of(&event));
            add(&out, ", \"object\": %llu, \"calls_before\": [", (unsigned long long)g_play.object);
            add_bytes(&out, text_of(&calls), calls.len);
            add(&out, "]");
        }
        if (now) {
            add(&out, ", \"now\": ");
            add_json(&out, now);
        }
        if (then) {
            add(&out, ", \"recorded\": ");
            add_json(&out, then);
        }
        if (shared) {
            add(&out, ", \"other_threads\": true");
        }
        add(&out, ", \"traps\": [");
        add_bytes(&out, text_of(&g_play.traps), g_play.traps.len);
        add(&out, "], \"not_compared\": [");
        add_bytes(&out, text_of(&reasons), reasons.len);
        add(&out, "], \"not_restored\": [");
        add_bytes(&out, text_of(&g_play.notes), g_play.notes.len);
        add(&out, "]}\n");
    } else {
        if (what && g_play.minute) {
            add(&out, "The replay parts from the tape between event %llu and the next, where minute %u of the game begins: ",
                (unsigned long long)g_play.events, g_play.minute);
        } else if (what) {
            add(&out, "%s in event %llu, %s of object #%llu, after %llu calls: ",
                status == PARTED ? "The replay parts from the tape" : status == PAST_TRAP ? "Past the trap"
                : status == CRASHED ? "The replay crashed" : "Stopped",
                (unsigned long long)g_play.number, text_of(&event), (unsigned long long)g_play.object,
                (unsigned long long)g_play.calls);
        }
        if (what) {
            add_text(&out, what, strlen(what), 0);
            add(&out, "\n");
            if (now) {
                add(&out, "  now:      ");
                add_lines(&out, now, strlen(now));
                add(&out, "\n");
            }
            if (then) {
                add(&out, "  recorded: ");
                add_lines(&out, then, strlen(then));
                add(&out, "\n");
            }
            if (calls.len) {
                add(&out, "  its last calls before that:\n");
                add_bytes(&out, calls.text, calls.len);
            }
            if (shared) {
                add(&out, "  Another thread ran Blood code at the same time. If both used one object, its order is not on the tape.\n");
            }
        } else if (status == SAME) {
            add(&out, "Played %llu events and %llu calls into Godot, all as in the recording.\n",
                (unsigned long long)g_play.events, (unsigned long long)g_play.calls);
        } else {
            add(&out, "Played %llu events and %llu calls into Godot.\n", (unsigned long long)g_play.events,
                (unsigned long long)g_play.calls);
        }
        if (!what && !g_play.is_closed && !g_play.ended) {
            add(&out, "The game did not end by itself: it crashed outside of Blood code, or was killed.\n");
        }
        if (reasons.len) {
            add(&out, "%s\n", status == INCOMPLETE ? "Nothing differed so far, but not everything could be compared:" : "Not compared:");
            add_bytes(&out, reasons.text, reasons.len);
        }
    }
    fwrite(out.text, 1, out.len, stdout);
    fflush(stdout);
    _Exit(status);
}

static void print_trace(const char *format, ...) {
    if (g_play.pending.len) {
        fwrite(g_play.pending.text, 1, g_play.pending.len, stdout);
        fputc('\n', stdout);
        g_play.pending.len = 0;
    }
    if (format) {
        va_list args;
        va_start(args, format);
        vprintf(format, args);
        va_end(args);
        fputc('\n', stdout);
    }
    // In order with what `dbg` prints.
    fflush(stdout);
}

// ---------------------------------------------------------------------------
// Handles
// ---------------------------------------------------------------------------

// Where the state of an object is in this run.
uint64_t gdblood_tape_play_handle(uint64_t object_id) {
    const gdblood_tape_live_t *live = gdblood_tape_find(&g_play.objects, object_id);
    return live ? live->handle : 0;
}

uint64_t gdblood_tape_play_object(void) { return g_play.object; }

int64_t gdblood_tape_play_fields(uint8_t *out, size_t max_len) {
    if (g_play.job_result) {
        memcpy(out, g_play.job_result, g_play.job_result_len < max_len ? g_play.job_result_len : max_len);
        return g_play.job_result_len;
    }
    const snapshot_t *object = g_play.snapshot;
    if (!object) {
        return 0;
    }
    memcpy(out, object->fields, object->len < max_len ? object->len : max_len);
    return object->len;
}

// ---------------------------------------------------------------------------
// Asking Blood for something that is not on the tape
// ---------------------------------------------------------------------------

static uint64_t word_at(const uint8_t *bytes) {
    uint64_t word;
    memcpy(&word, bytes, sizeof(word));
    return word;
}

// The text at `at` in what a call takes.
static size_t text_at(const gdblood_tape_thread_t *t, size_t at, char *out, size_t capacity) {
    uint32_t len;
    memcpy(&len, t->takes + at, 4);
    const size_t stored = len > GDBLOOD_TAPE_LONG_BYTES ? GDBLOOD_TAPE_LONG_BYTES - 8 : len;
    snprintf(out, capacity, "%.*s", (int)stored, (const char *)t->takes + at + 4);
    return at + 4 + (len > GDBLOOD_TAPE_LONG_BYTES ? GDBLOOD_TAPE_LONG_BYTES : len);
}

static void answer_itself(gdblood_tape_thread_t *t) {
    char text[512];
    g_play.own_answer = 0;
    switch (t->call) {
        case GDBLOOD_TAPE_REGISTER_BLOOD_CLASS:
            text_at(t, 8, text, sizeof(text));
            add_name(g_play.now, (int64_t)word_at(t->takes), 0, text);
            g_play.own_answer = 1;
            break;
        case GDBLOOD_TAPE_CLASS_INHERITS:
            g_play.own_answer = 1;
            break;
        case GDBLOOD_TAPE_FRAME_EXPLAIN:
            text_at(t, 0, g_play.explained, sizeof(g_play.explained));
            break;
        case GDBLOOD_TAPE_OBJECT_STATE: {
            const gdblood_tape_live_t *live = gdblood_tape_find(&g_play.objects, word_at(t->takes));
            text_at(t, 8, text, sizeof(text));
            g_play.own_answer = live && g_play.now[live->class_id].name && strcmp(g_play.now[live->class_id].name, text) == 0;
            break;
        }
        default:
            break;
    }
}

static int64_t ask_blood(int32_t event, int64_t class_id, int64_t member, uint64_t instance) {
    gdblood_tape_thread_t *t = &gdblood_tape_this;
    const uint8_t before = g_play.answers_itself;
    g_play.answers_itself = 1;
    t->plays = 1;
    t->depth++;
    const int64_t result = gdblood_dispatch(event, class_id, member, instance, g_play.object);
    t->depth--;
    g_play.answers_itself = before;
    return result;
}

static uint64_t ask_for_job(int32_t request, uint64_t function, uint64_t box) {
    gdblood_tape_thread_t *t = &gdblood_tape_this;
    const uint8_t before = g_play.answers_itself;
    g_play.answers_itself = 1;
    t->depth++;
    const uint64_t answer = request == GDBLOOD_JOB_SAVE_INPUT ? gdblood_tape_catch(t, request, function, box) : gdblood_background(request, function, 0, box);
    t->depth--;
    g_play.answers_itself = before;
    return answer;
}

void gdblood_tape_drop_input(gdblood_tape_thread_t *t, uint64_t function, uint64_t input) {
    if (t->plays) {
        ask_for_job(GDBLOOD_JOB_DROP_INPUT, function, input);
    }
}

// The box with what the job made in the recording.
static uint64_t box_with_result(const job_record_t *job) {
    char what[512];
    if (!job->has_result) {
        snprintf(what, sizeof(what), "the job `%.*s` made a value of a type that a tape cannot hold", (int)job->name_len, job->name);
        finish(UNREADABLE, what, NULL, NULL);
    }
    g_play.job_result = job->result;
    g_play.job_result_len = job->result_len;
    const uint64_t box = ask_for_job(GDBLOOD_JOB_LOAD_RESULT, job->function, 0);
    g_play.job_result = NULL;
    if (!box) {
        snprintf(what, sizeof(what), "this build has no job `%.*s`, or it makes something else than in the recording",
            (int)job->name_len, job->name);
        finish(PARTED, what, NULL, NULL);
    }
    return box;
}

static void find_names_of_this_build(void) {
    ask_blood(GDBLOOD_EVENT_LOAD, 0, 0, 0);
    for (int64_t class_id = 1; class_id < GDBLOOD_MAX_CLASSES; ++class_id) {
        for (int sign = 1; g_play.now[class_id].name && sign >= -1; sign -= 2) {
            for (int64_t i = 1;; ++i) {
                g_play.explained[0] = 0;
                ask_blood(GDBLOOD_EVENT_DESCRIBE, class_id, sign * i, 0);
                if (!g_play.explained[0]) {
                    break;
                }
                add_name(g_play.now, class_id, sign * i, g_play.explained);
            }
        }
    }
    g_play.explained[0] = 0;
}

// The number that a class or a member of the recording has in this build; 0 if it is gone.
static int64_t class_now(int64_t recorded) {
    const char *name = recorded > 0 && recorded < GDBLOOD_MAX_CLASSES ? g_play.recorded[recorded].name : NULL;
    if (name && g_play.now[recorded].name && strcmp(g_play.now[recorded].name, name) == 0) {
        return recorded;
    }
    for (int64_t i = 1; name && i < GDBLOOD_MAX_CLASSES; ++i) {
        if (g_play.now[i].name && strcmp(g_play.now[i].name, name) == 0) {
            return i;
        }
    }
    return 0;
}

static int64_t member_now(int64_t recorded_class, int64_t class_id, int64_t recorded) {
    const char *name = recorded_member_name(recorded_class, recorded);
    const int side = recorded < 0;
    const class_names_t *names = &g_play.now[class_id];
    const size_t index = (size_t)(side ? -recorded : recorded);
    if (name && index <= names->member_count[side] && strcmp(names->members[side][index - 1], name) == 0) {
        return recorded;
    }
    for (size_t i = 0; name && i < names->member_count[side]; ++i) {
        if (strcmp(names->members[side][i], name) == 0) {
            return side ? -(int64_t)(i + 1) : (int64_t)(i + 1);
        }
    }
    return 0;
}

static uint8_t has_trapped(void) { return blood_cdylib_last_trap && blood_last_trap_msg && blood_cdylib_last_trap() != 0; }

// The message Godot's log had: see gdblood_trap_message in gdextension_dispatch.c.
static char *trap_text(void) {
    char *raw = strdup(blood_last_trap_msg());
    if (g_play.explained[0]) {
        free(raw);
        return strdup(g_play.explained);
    }
    const char *index = strstr(raw, " out of bounds for len 0") ? strstr(raw, ": index ") : NULL;
    if (index) {
        ask_blood(GDBLOOD_EVENT_EXPLAIN, class_now(g_play.recorded_class), 0, strtoull(index + 8, NULL, 10));
        if (g_play.explained[0]) {
            free(raw);
            raw = strdup(g_play.explained);
        }
    }
    return raw;
}

// A value as Blood wrote it: a number or a short text, or how large it is.
static void add_value(text_t *t, const uint8_t *value, size_t len) {
    const uint32_t count = gdblood_tape_part_count(value, len);
    int64_t number;
    double fraction;
    uint32_t length;
    switch (len > 0 ? value[0] : 0) {
        case 0: add(t, "nothing"); return;
        case 1: add(t, value[1] ? "true" : "false"); return;
        case 2: memcpy(&number, value + 1, 8); add(t, "%lld", (long long)number); return;
        case 3: memcpy(&fraction, value + 1, 8); add(t, "%.17g", fraction); return;
        case 4:
        case 21:
            add(t, "\"");
            add_text(t, (const char *)value + 5, len - 5 < 200 ? len - 5 : 200, 0);
            add(t, len - 5 > 200 ? "...\"" : "\"");
            return;
        case 27: add(t, "a value with %u part%s", count, plural(count)); return;
        case 28: add(t, "a list of %u", count); return;
        case 23: case 24: case 25: case 26: memcpy(&number, value + 1, 8); add(t, "#%llu", (unsigned long long)number); return;
        default:
            if (len >= 5 && value[0] >= 29) {
                memcpy(&length, value + 1, 4);
                add(t, "a list of %u", length);
            } else {
                add(t, "%zu bytes", len - 1);
            }
            return;
    }
}

static void add_step(text_t *path, const gdblood_tape_part_t *part, uint32_t index) {
    if (!part->key_len) {
        add(path, "[%u]", index);
    } else if (part->key[0] == 0) {
        // The name of a variant.
    } else if (part->key[0] == 4 || part->key[0] == 21) {
        add(path, path->len ? "." : "");
        add_text(path, (const char *)part->key + 5, part->key_len - 5, 0);
    } else {
        add(path, "[");
        add_value(path, part->key, part->key_len);
        add(path, "]");
    }
}

// In a list of numbers, the first that differs.
static uint8_t find_number(text_t *path, const uint8_t *now, const uint8_t *then, size_t len, text_t *now_text, text_t *then_text) {
    static const char letters[] = {'b', 'i', 'l', 'f', 'd'};
    const uint8_t type = now[0] >= 29 && now[0] - 29u < sizeof(letters) && now[0] == then[0] ? now[0] - 29 : 255;
    if (type == 255 || memcmp(now + 1, then + 1, 4) != 0) {
        return 0;
    }
    const size_t size = size_of_letter(letters[type]);
    for (size_t at = 5; at + size <= len; at += size) {
        if (memcmp(now + at, then + at, size) != 0) {
            add(path, "[%zu]", (at - 5) / size);
            add_number(now_text, letters[type], now + at);
            add_number(then_text, letters[type], then + at);
            return 1;
        }
    }
    return 0;
}

// Reads the objects at the beginning of a segment into g_play.snapshots.
static void take_snapshot(stream_t *in) {
    g_play.snapshot_count = 0;
    in->at = 0;
    while (in->at < in->len && in->bytes[in->at] == GDBLOOD_TAPE_RECORD_OBJECT) {
        uint16_t recorded = 0;
        in->at++;
        g_play.snapshots = (snapshot_t *)grow(g_play.snapshots, (g_play.snapshot_count + 1) * sizeof(snapshot_t));
        snapshot_t *object = &g_play.snapshots[g_play.snapshot_count++];
        take_object(in, &recorded, object);
        object->class_id = class_now(recorded);
        if (!object->class_id) {
            fprintf(stderr, "gdblood: the class `%s` of the tape is not in this build\n",
                recorded < GDBLOOD_MAX_CLASSES && g_play.recorded[recorded].name ? g_play.recorded[recorded].name : "?");
            _Exit(UNREADABLE);
        }
    }
}

// The fields of an object as a dictionary, which the caller frees.
static uint8_t *as_dictionary(const uint8_t *fields, size_t len, size_t *size) {
    uint8_t *all = (uint8_t *)grow(NULL, len + 1);
    all[0] = 27;
    memcpy(all + 1, fields, len);
    *size = len + 1;
    if (gdblood_tape_value_size(all, *size) != *size) {
        fail_to_read("the state of an object is damaged");
    }
    return all;
}

static uint8_t is_text(const uint8_t *value, size_t len) { return len >= 5 && (value[0] == 4 || value[0] == 21); }

// What save_nothing in state_saving.blood stands for.
static uint8_t is_not_kept(const uint8_t *value, size_t len) {
    static const char says[] = "not kept";
    return len == 5 + sizeof(says) - 1 && value[0] == 21 && memcmp(value + 5, says, sizeof(says) - 1) == 0;
}

static void note_unchecked_field(const text_t *path) {
    // The same field of many elements of a list is one.
    text_t name = {0}, whole = {0};
    add(&name, "`");
    for (size_t i = 0; i < path->len; ++i) {
        const size_t digits = path->text[i] == '[' ? strspn(path->text + i + 1, "0123456789") : 0;
        if (digits && path->text[i + 1 + digits] == ']') {
            add(&name, "[..]");
            i += digits + 1;
        } else {
            add_bytes(&name, path->text + i, 1);
        }
    }
    add(&name, "`");
    if (!strstr(text_of(&g_play.unchecked_names), name.text)) {
        g_play.unchecked_fields++;
        if (g_play.unchecked_fields <= MOST_TRAPS_SHOWN) {
            add(&whole, "%s", g_play.unchecked_names.len ? ", " : "");
            add_bytes(&whole, name.text, name.len);
            add_bytes(&g_play.unchecked_names, whole.text, whole.len);
        }
    }
    free(name.text);
    free(whole.text);
}

// The entry with this key, which is mostly the next one.
static uint8_t find_entry(const uint8_t *value, size_t len, size_t *next, const gdblood_tape_part_t *wanted, gdblood_tape_part_t *found) {
    const uint32_t count = gdblood_tape_part_count(value, len);
    for (uint32_t i = 0; i <= count; ++i) {
        if (*next >= len) {
            *next = 0;
        }
        if (!gdblood_tape_next_part(value, len, next, found)) {
            return 0;
        }
        // Godot keeps an exported field, which has another type of text as its key.
        const uint8_t is_same = is_text(wanted->key, wanted->key_len) && is_text(found->key, found->key_len)
            ? wanted->key_len == found->key_len && memcmp(wanted->key + 5, found->key + 5, wanted->key_len - 5) == 0
            : wanted->key[0] == 0 && found->key[0] == 0;
        if (is_same) {
            return 1;
        }
    }
    return 0;
}

// Whether this is a struct or an enum rather than a dictionary: save_struct and save_variant put this entry last.
static uint8_t is_shape(const uint8_t *value, size_t len) {
    static const gdblood_tape_part_t mark = {.key = (const uint8_t *)"", .key_len = 1};
    gdblood_tape_part_t found;
    size_t next = 0;
    return value[0] == 27 && gdblood_tape_part_count(value, len) && find_entry(value, len, &next, &mark, &found);
}

// Compares two values that Blood wrote. If they differ, `path` says where, and the texts what is there.
static uint8_t is_value_same(text_t *path, const uint8_t *now, size_t now_len, const uint8_t *then, size_t then_len, uint8_t is_object, text_t *now_text,
    text_t *then_text) {
    if (is_not_kept(now, now_len) || is_not_kept(then, then_len)) {
        note_unchecked_field(path);
        return 1;
    }
    const size_t path_len = path->len;
    gdblood_tape_part_t a, b;
    size_t at_now = 0, at_then = 0;
    const uint32_t count = gdblood_tape_part_count(then, then_len);
    if (is_object || (is_shape(now, now_len) && is_shape(then, then_len))) {
        for (uint32_t i = 0; i < count && gdblood_tape_next_part(then, then_len, &at_then, &b); ++i) {
            const uint8_t is_mark = b.key[0] == 0;
            if (!is_mark) {
                add_step(path, &b, i);
            }
            if (!find_entry(now, now_len, &at_now, &b, &a)) {
                note_unchecked_field(path);
                at_now = 0;
            } else if (!is_value_same(path, a.value, a.value_len, b.value, b.value_len, 0, now_text, then_text)) {
                return 0;
            }
            path->len = path_len;
            path->text[path_len] = 0;
        }
        return 1;
    }
    if (count && now[0] == then[0] && gdblood_tape_part_count(now, now_len) == count) {
        for (uint32_t i = 0; i < count; ++i) {
            if (!gdblood_tape_next_part(now, now_len, &at_now, &a) || !gdblood_tape_next_part(then, then_len, &at_then, &b)) {
                return 0;
            }
            add_step(path, &b, i);
            if (a.key_len != b.key_len || (a.key_len && memcmp(a.key, b.key, a.key_len) != 0)) {
                add(now_text, "another key: ");
                add_value(now_text, a.key, a.key_len);
                return 0;
            }
            if (!is_value_same(path, a.value, a.value_len, b.value, b.value_len, 0, now_text, then_text)) {
                return 0;
            }
            path->len = path_len;
            path->text[path_len] = 0;
        }
        return 1;
    }
    if (now_len == then_len && memcmp(now, then, now_len) == 0) {
        return 1;
    }
    if (now_len != then_len || !find_number(path, now, then, now_len, now_text, then_text)) {
        add_value(now_text, now, now_len);
        add_value(then_text, then, then_len);
    }
    return 0;
}

// Compares an object with what this build has for it now.
static uint8_t is_object_same(const snapshot_t *then, text_t *path, text_t *now_text, text_t *then_text) {
    gdblood_tape_thread_t *t = &gdblood_tape_this;
    const gdblood_tape_live_t *live = gdblood_tape_find(&g_play.objects, then->object_id);
    const char *name = g_play.now[then->class_id].name;
    add(path, "%s", name);
    if (!live || live->class_id != then->class_id) {
        add(now_text, live ? "an object of `%s`" : "there is no such object", live ? g_play.now[live->class_id].name : "");
        add(then_text, "an object of `%s`", name);
        return 0;
    }
    t->catches = 1;
    t->caught = NULL;
    t->caught_len = 0;
    g_play.object = then->object_id;
    ask_blood(GDBLOOD_EVENT_SNAPSHOT, live->class_id, 0, live->handle);
    t->catches = 0;
    if (!t->caught || has_trapped()) {
        fail_to_read("the state of an object cannot be asked for");
    }
    size_t now_len, then_len;
    uint8_t *now = as_dictionary(t->caught, t->caught_len, &now_len);
    uint8_t *before = as_dictionary(then->fields, then->len, &then_len);
    free(t->caught);
    t->caught = NULL;
    const uint8_t is_same = is_value_same(path, now, now_len, before, then_len, 1, now_text, then_text);
    free(now);
    free(before);
    return is_same;
}

// Makes every object again as it was when the first segment of the tape began.
static void restore_snapshot(stream_t *in) {
    take_snapshot(in);
    // All of them first, because one can hold another.
    for (size_t i = 0; i < g_play.snapshot_count; ++i) {
        const snapshot_t *object = &g_play.snapshots[i];
        g_play.object = object->object_id;
        const uint64_t made = (uint64_t)ask_blood(GDBLOOD_EVENT_CREATE, object->class_id, 0, 0);
        if (!made || has_trapped()) {
            fail_to_read("an object that was alive when it begins cannot be made");
        }
        gdblood_tape_add(&g_play.objects, (gdblood_tape_live_t){object->object_id, made, object->class_id});
    }
    for (size_t i = 0; i < g_play.snapshot_count; ++i) {
        const snapshot_t *object = g_play.snapshot = &g_play.snapshots[i];
        g_play.object = object->object_id;
        ask_blood(GDBLOOD_EVENT_REBUILD, object->class_id, 0, gdblood_tape_play_handle(object->object_id));
        if (has_trapped()) {
            fprintf(stderr, "gdblood: %s\n", blood_last_trap_msg());
            fail_to_read("the state of an object that was alive when it begins cannot be set");
        }
    }
    g_play.snapshot = NULL;
    // Whatever did not come out as it was is no fault of the author's.
    for (size_t i = 0; i < g_play.snapshot_count; ++i) {
        text_t path = {0}, now = {0}, then = {0}, note = {0};
        if (!is_object_same(&g_play.snapshots[i], &path, &now, &then)) {
            add(&note, "`%s` starts with %s, and was %s", path.text, text_of(&now), text_of(&then));
            gdblood_tape_note((const uint8_t *)note.text, note.len);
        }
        free(path.text);
        free(now.text);
        free(then.text);
        free(note.text);
        use(GDBLOOD_TAPE_RECORD_OBJECT);
    }
}

// Each later segment says how every object was, which is where a wrong state shows before a call into Godot does.
static void compare_snapshot(stream_t *in, uint32_t minute) {
    take_snapshot(in);
    text_t what = {0}, first_now = {0}, first_then = {0};
    size_t different = 0;
    uint64_t first_object = 0;
    for (size_t i = 0; i < g_play.snapshot_count; ++i) {
        text_t path = {0}, now = {0}, then = {0};
        const snapshot_t *object = &g_play.snapshots[i];
        if (!is_object_same(object, &path, &now, &then) && ++different == 1) {
            g_play.field = path;
            first_object = object->object_id;
            first_now = now;
            first_then = then;
            add(&what, "`%s` of object #%llu is not as in the recording", path.text, (unsigned long long)object->object_id);
        } else {
            free(path.text);
            free(now.text);
            free(then.text);
        }
        use(GDBLOOD_TAPE_RECORD_OBJECT);
    }
    // The tape has all that were alive.
    for (size_t i = 0; !different && g_play.objects.count > g_play.snapshot_count && i < g_play.objects.capacity; ++i) {
        const gdblood_tape_live_t *live = &g_play.objects.items[i];
        size_t k = 0;
        while (live->object_id && k < g_play.snapshot_count && g_play.snapshots[k].object_id != live->object_id) {
            k++;
        }
        if (live->object_id && k == g_play.snapshot_count) {
            different++;
            first_object = live->object_id;
            add(&g_play.field, "%s", g_play.now[live->class_id].name);
            add(&what, "object #%llu of `%s` is alive, and was not in the recording", (unsigned long long)live->object_id,
                g_play.now[live->class_id].name);
        }
    }
    if (different) {
        if (different > 1) {
            add(&what, ", nor are %zu other object%s", different - 1, plural(different - 1));
        }
        add(&what, ". An event after %llu changed it in another way", (unsigned long long)g_play.minute_before);
        g_play.minute = minute;
        g_play.object = first_object;
        finish(PARTED, what.text, first_now.text, first_then.text);
    }
    g_play.minute_before = g_play.events;
}

// ---------------------------------------------------------------------------
// Playing
// ---------------------------------------------------------------------------

void gdblood_tape_note(const uint8_t *utf8, size_t len) {
    char text[1024];
    snprintf(text, sizeof(text), "%.*s", (int)len, (const char *)utf8);
    if (strstr(text_of(&g_play.notes), text)) {
        return;
    }
    g_play.note_count++;
    if (g_play.json) {
        add_bytes(&g_play.notes, ", ", g_play.notes.len ? 2 : 0);
        add_json(&g_play.notes, text);
    } else {
        add(&g_play.notes, "    ");
        add_text(&g_play.notes, text, strlen(text), 0);
        add(&g_play.notes, "\n");
    }
}

void gdblood_tape_name_method(
    gdblood_tape_thread_t *t, const void *method, const uint8_t *class_name, size_t class_len, const uint8_t *name, size_t len) {
    const uint64_t key = (uint64_t)(uintptr_t)method;
    if (!t->plays || g_play.answers_itself || !key || name_of_method(key)) {
        return;
    }
    char text[300];
    snprintf(text, sizeof(text), "%.*s%s%.*s", (int)class_len, class_name ? (const char *)class_name : "", class_name ? "." : "",
        (int)len, (const char *)name);
    g_play.methods = grow(g_play.methods, (g_play.method_count + 1) * sizeof(g_play.methods[0]));
    g_play.methods[g_play.method_count].method = key;
    g_play.methods[g_play.method_count++].name = strdup(text);
}

// Whether the thread that is played had a stack overflow, and its event is the one that this ended.
static uint8_t overflows_here(void) {
    return g_play.overflowed && g_play.stream && g_play.stream->thread == g_play.overflowed && g_play.outer &&
        g_play.outer->end == UINT64_MAX;
}

// Gives the event that ended in a stack overflow enough stack to get to its last call here too.
static void set_stack_room(void) {
    g_play.has_stack_room = 0;
    gdblood_tape_thread_t *t = &gdblood_tape_this;
    pthread_attr_t attributes;
    void *low = NULL;
    size_t size = 0;
    struct rlimit limit;
    if (pthread_getattr_np(pthread_self(), &attributes) != 0) {
        return;
    }
    pthread_attr_getstack(&attributes, &low, &size);
    pthread_attr_destroy(&attributes);
    const uintptr_t top = (uintptr_t)low + size, here = (uintptr_t)__builtin_frame_address(0);
    size_t wanted = ((top - here + (size_t)MORE_STACK * g_play.stack_room) + 4095) & ~(size_t)4095;
    wanted = wanted < MOST_STACK ? wanted : MOST_STACK;
    if (getrlimit(RLIMIT_STACK, &limit) == 0 && wanted <= limit.rlim_max) {
        limit.rlim_cur = wanted;
        if (setrlimit(RLIMIT_STACK, &limit) == 0) {
            t->stack_low = top - wanted;
            t->event_at = here;
            g_play.has_stack_room = here - t->stack_low >= g_play.stack_room;
        }
    }
}

static void play_event(void);

// The event that comes next, of those that had ended by `end` or had begun to edit an object before `edit`. An event
// that the recording stops in comes last.
static outer_event_t *next_event(uint64_t end, uint64_t edit) {
    outer_event_t *next = NULL;
    uint64_t next_when = 0;
    for (size_t i = 0; i < g_play.segment->stream_count; ++i) {
        const stream_t *in = &g_play.segment->streams[i];
        if (in->is_playing || in->played == in->event_count) {
            continue;
        }
        outer_event_t *event = &g_play.segment->events[in->first_event + in->played];
        const uint64_t when = event->end == UINT64_MAX ? UINT64_MAX : event->when;
        if ((event->end <= end || event->first_edit < edit) &&
            (!next || when < next_when || (when == next_when && event->begin < next->begin))) {
            next = event;
            next_when = when;
        }
    }
    return next;
}

static void play_outer_event(outer_event_t *event) {
    stream_t *stream = g_play.stream;
    outer_event_t *outer = g_play.outer;
    stream_t *in = event->stream;
    in->is_playing = 1;
    do {
        g_play.outer = event;
        g_play.stream = in;
        in->at = event->at;
        in->played++;
        if (overflows_here()) {
            set_stack_room();
        }
        play_event();
        event++;
    } while (in->played < in->event_count && event->recovers);
    in->is_playing = 0;
    g_play.stream = stream;
    g_play.outer = outer;
}

// Events of other threads, as for next_event.
static void play_others(uint64_t end, uint64_t edit) {
    for (outer_event_t *event; (event = next_event(end, edit));) {
        play_outer_event(event);
    }
}

static uint64_t end_of_edit(const stream_t *in, size_t at) {
    size_t low = 0, high = in->edit_count;
    while (low < high) {
        const size_t middle = (low + high) / 2;
        if (in->edits[middle].at < at) {
            low = middle + 1;
        } else {
            high = middle;
        }
    }
    return low < in->edit_count && in->edits[low].at == at ? in->edits[low].done : 0;
}

// Blood is about to edit an object, and has nothing open yet. Others who had it before come first.
static void play_edits_before(stream_t *in) {
    while (in->at < in->len && in->bytes[in->at] == 'H') {
        uint64_t when = 0;
        // An event that ended during the edit saw the object as it was before.
        const uint64_t done = end_of_edit(in, in->at);
        in->at++;
        take_into(in, &when, 8);
        play_others(done, when);
    }
}

// What Blood did last when the tape has no more of it.
typedef enum { BEFORE_CALL, IN_CALL, AFTER_EVENT } end_t;

__attribute__((noreturn)) static void finish_at_end_of_tape(end_t end) {
    // Only an overflow of the replay itself, in `crash`, is the same as that of the game. A replay has more stack. So it
    // also gets here if a function calls into Godot at every level, but then the last call was deep in the stack too.
    if (overflows_here()) {
        const size_t deep = g_play.stack_room / MORE_STACK;
        if (end == AFTER_EVENT || g_play.last_call_depth < deep) {
            finish(PAST_TRAP, "the stack overflow that ended the game did not come", end == AFTER_EVENT ? "the function returned"
                : end == IN_CALL ? "it is not deep in the stack" : "it makes another call into Godot", "the stack overflowed");
        }
        g_play.unchecked_overflow = "The stack of the game overflowed here. A replay has more stack, so it cannot tell whether that still happens.";
    }
    const uint8_t in_call = end == IN_CALL;
    finish(SAME, g_play.ended ? "the tape ends here, but the game went on"
        : overflows_here() ? "the recording ends here, where the stack overflowed: a function calls itself without an end"
        : g_play.is_closed ? "the recording ends here, as the game closed while another thread ran this"
        : in_call ? "the recording ends in the last of these calls. The game died there, or was killed"
        : "the recording ends here. The game died in Blood code, or was killed", NULL, NULL);
}

static void skip_input(stream_t *in) {
    input_record_t input;
    if (in->at < in->len && in->bytes[in->at] == GDBLOOD_TAPE_RECORD_INPUT) {
        in->at++;
        take_input(in, &input);
    }
}

// What the recording has between two calls. An edit that was added or taken away since changes nothing for Godot.
static void go_past_marks(stream_t *in) {
    while (in->at < in->len && strchr("EHG", in->bytes[in->at]) && in->bytes[in->at]) {
        if (in->bytes[in->at] == 'E') {
            play_event();
        } else {
            in->at++;
            take(in, 8);
        }
    }
}

// An edit is done, and the next one may begin.
void gdblood_tape_play_edited(void) {
    stream_t *in = g_play.stream;
    if (g_play.answers_itself) {
        return;
    }
    if (in->at < in->len && in->bytes[in->at] == 'G') {
        in->at++;
        take(in, 8);
    }
    play_edits_before(in);
}

// The object let go of others, and some of them were freed.
void gdblood_tape_play_dropped(void) {
    stream_t *in = g_play.stream;
    while (!g_play.answers_itself && in->at < in->len && in->bytes[in->at] == 'E') {
        play_event();
    }
    if (!g_play.answers_itself) {
        play_edits_before(in);
    }
}

uint8_t gdblood_tape_play_ask(gdblood_tape_thread_t *t) {
    if (g_play.answers_itself) {
        answer_itself(t);
        return 0;
    }
    stream_t *in = g_play.stream;
    const gdblood_tape_thread_t asked = *t;
    go_past_marks(in);
    *t = asked;  // An event that just ran made calls of its own.
    if (in->at >= in->len) {
        finish_at_end_of_tape(BEFORE_CALL);
    }
    // What gdblood_tape_play_input has compared, or if this is another call, what nobody will.
    skip_input(in);
    if (in->at >= in->len) {
        finish_at_end_of_tape(BEFORE_CALL);
    }
    const uint8_t letter = in->bytes[in->at];
    text_t now = {0}, then = {0};
    if (letter != 'C') {
        add_call(&now, t->call, t->takes, t->takes_len);
        stream_t at = *in;
        result_record_t ended;
        at.at++;
        if ((letter & ~GDBLOOD_TAPE_OUTER) == 'R' && take_result(&at, letter & GDBLOOD_TAPE_OUTER, &ended) && ended.trapped) {
            (void)take_reason(&at, &ended);
            add(&then, "%.*s", (int)(ended.explained ? ended.explained_len : ended.trap_len), ended.explained ? ended.explained : ended.trap);
            finish(PAST_TRAP, "the trap that ended it in the recording did not come. The tape has no answers after it", now.text, then.text);
        }
        finish(PARTED, "it makes a call where it was done in the recording", now.text, "the function returned");
    }
    const size_t begin = ++in->at;
    uint16_t call = 0;
    take_into(in, &call, 2);
    const uint8_t *takes = in->bytes + in->at;
    skip_values(in, gdblood_tape_calls[call].takes, 1);
    const size_t len = in->at - begin - 2;
    if (call != t->call || len != t->takes_len || memcmp(takes, t->takes, len) != 0) {
        add_call(&now, t->call, t->takes, t->takes_len);
        add_call(&then, call, takes, len);
        finish(PARTED, call == t->call ? "a call has other values" : "it makes another call", now.text, then.text);
    }
    g_play.calls++;
    use(GDBLOOD_TAPE_RECORD_CALL);
    g_play.last_call_depth = t->event_at - (uintptr_t)__builtin_frame_address(0);
    const size_t slot = g_play.calls % RECENT_CALLS;
    g_play.recent[slot].stream = in;
    g_play.recent[slot].at = begin;
    g_play.recent[slot].event = g_play.number;
    if (call == GDBLOOD_TAPE_FRAME_EXPLAIN) {
        text_at(t, 0, g_play.explained, sizeof(g_play.explained));
    }
    if (g_play.trace > 1 && g_play.is_listed && !is_bookkeeping(call)) {
        print_trace(NULL);
        if (g_play.json) {
            text_t line = {0};
            add_call(&line, call, takes, len);
            add(&g_play.pending, "{\"call\": ");
            add_json(&g_play.pending, line.text);
            add(&g_play.pending, "}");
            free(line.text);
        } else {
            add(&g_play.pending, "%*s", (int)(4 * t->depth), "");
            add_call(&g_play.pending, call, takes, len);
        }
    }
    return 0;
}

void gdblood_tape_play_answers(gdblood_tape_thread_t *t) {
    if (g_play.answers_itself) {
        return;
    }
    stream_t *in = g_play.stream;
    // What Godot did before it answered: it called Blood again, on this thread or on another one.
    while (in->at < in->len && in->bytes[in->at] != 'A') {
        if (in->bytes[in->at] == 'T') {
            uint64_t end = 0;
            in->at++;
            take_into(in, &end, 8);
            play_others(end, 0);
        } else {
            play_event();
        }
    }
    if (in->at >= in->len) {
        finish_at_end_of_tape(IN_CALL);
    }
    in->at++;
    use(GDBLOOD_TAPE_RECORD_ANSWER);
    const char *answers = gdblood_tape_calls[t->call].answers;
    if (g_play.trace > 1 && *answers && g_play.pending.len) {
        text_t line = {0};
        add_values(&line, answers, in->bytes + in->at, in->len - in->at, NULL, NULL);
        if (g_play.json) {
            g_play.pending.len--;  // The bracket.
            add(&g_play.pending, ", \"answer\": ");
            add_json(&g_play.pending, line.text);
            add(&g_play.pending, "}");
        } else {
            add(&g_play.pending, " -> %s", text_of(&line));
        }
        free(line.text);
    }
}

void gdblood_tape_play_answer(gdblood_tape_thread_t *t, void *value, size_t size) {
    if (g_play.answers_itself) {
        memset(value, 0, size);
        memcpy(value, &g_play.own_answer, size < 8 ? size : 8);
        g_play.own_answer = 0;
        return;
    }
    take_into(g_play.stream, value, size);
    // Another run has the result of a job in another box.
    if (g_play.box && t->call == GDBLOOD_TAPE_FRAME_ARG_I64 && word_at(t->takes) == 0 && word_at((const uint8_t *)value) == g_play.recorded_box) {
        memcpy(value, &g_play.box, size);
    }
}

void gdblood_tape_play_answer_bytes(gdblood_tape_thread_t *t, void *bytes, size_t size) {
    (void)t;
    if (g_play.answers_itself) {
        memset(bytes, 0, size);
        return;
    }
    uint32_t len = 0;
    take_into(g_play.stream, &len, 4);
    const uint8_t *from = take(g_play.stream, len);
    if (from && len > 0) {
        memcpy(bytes, from, len < size ? len : size);
    }
}

void gdblood_tape_play_answered(gdblood_tape_thread_t *t) {
    (void)t;
    if (!g_play.answers_itself) {
        play_edits_before(g_play.stream);
    }
}

// ---------------------------------------------------------------------------
// The input of a background job
// ---------------------------------------------------------------------------

// Goes down to the first value that differs, and says which one it is.
static void find_difference(text_t *path, const uint8_t **now, size_t *now_len, const uint8_t **then, size_t *then_len) {
    for (;;) {
        const uint32_t count = gdblood_tape_part_count(*now, *now_len);
        if (!count || (*now)[0] != (*then)[0] || gdblood_tape_part_count(*then, *then_len) != count) {
            return;
        }
        size_t at_now = 0, at_then = 0;
        gdblood_tape_part_t a, b;
        uint32_t i = 0;
        for (; i < count; ++i) {
            if (!gdblood_tape_next_part(*now, *now_len, &at_now, &a) || !gdblood_tape_next_part(*then, *then_len, &at_then, &b) ||
                a.key_len != b.key_len || (a.key_len && memcmp(a.key, b.key, a.key_len) != 0)) {
                return;
            }
            if (a.value_len != b.value_len || memcmp(a.value, b.value, a.value_len) != 0) {
                break;
            }
        }
        if (i == count) {
            return;
        }
        add_step(path, &a, i);
        *now = a.value;
        *now_len = a.value_len;
        *then = b.value;
        *then_len = b.value_len;
    }
}

static uint8_t has_hashes(const uint8_t *now, size_t len, const input_record_t *then) {
    uint64_t hashes[GDBLOOD_TAPE_MOST_HASHES];
    const size_t size = gdblood_tape_part_hashes(now, len, hashes) * sizeof(hashes[0]);
    return size == then->hashes_len && memcmp(hashes, then->hashes, size) == 0;
}

// The same for an input of which the tape only has hashes.
static void find_part_that_differs(text_t *path, const uint8_t *now, size_t len, const input_record_t *then) {
    uint64_t hashes[GDBLOOD_TAPE_MOST_HASHES];
    const uint32_t count = gdblood_tape_part_hashes(now, len, hashes);
    const uint32_t group = gdblood_tape_group(gdblood_tape_part_count(now, len));
    if (count * sizeof(hashes[0]) != then->hashes_len) {
        return;
    }
    size_t at = 0;
    gdblood_tape_part_t part;
    for (uint32_t i = 0; i < count; ++i) {
        for (uint32_t k = 0; k < group && gdblood_tape_next_part(now, len, &at, &part); ++k) {
            if (k == 0 && hashes[i] != word_at(then->hashes + 8 * i)) {
                add_step(path, &part, i * group);
                if (group > 1) {
                    add(path, " or one of the next %u", group - 1);
                }
                return;
            }
        }
    }
}

// The job does not run, and its result is that of the recording. So this is the only moment to notice that it would
// get something else now.
void gdblood_tape_play_input(gdblood_tape_thread_t *t, uint64_t function, uint64_t *input, const uint8_t *name, size_t len) {
    stream_t *in = g_play.stream;
    if (g_play.answers_itself) {
        return;
    }
    go_past_marks(in);
    stream_t ahead = *in;
    input_record_t then;
    uint16_t call = 0;
    uint64_t recorded_function = 0;
    if (ahead.at >= ahead.len || ahead.bytes[ahead.at++] != 'I' || !take_input(&ahead, &then)) {
        return;  // It starts none in the recording, as gdblood_tape_play_ask will find.
    }
    ahead.at++;
    if (!take_into(&ahead, &call, 2) || call != GDBLOOD_TAPE_JOB_START || !take_into(&ahead, &recorded_function, 8) ||
        recorded_function != function) {
        return;  // Nor this one.
    }
    text_t job = {0}, what = {0}, path = {0}, now = {0}, recorded = {0};
    add_text(&job, (const char *)name, len, 0);
    use(GDBLOOD_TAPE_RECORD_INPUT);
    if (then.kind == 0) {
        g_play.unchecked_inputs++;
        add(&what, "`%s`", job.text);
        if (!strstr(text_of(&g_play.unchecked_jobs), what.text)) {
            add(&g_play.unchecked_jobs, "%s%s", g_play.unchecked_jobs.len ? ", " : "", what.text);
        }
        free(job.text);
        free(what.text);
        return;
    }
    *input = ask_for_job(GDBLOOD_JOB_SAVE_INPUT, function, *input);
    if (!t->caught) {
        add(&what, "the job `%s` gets an input of a type that a tape cannot hold, and did not in the recording", job.text);
        finish(PARTED, what.text, NULL, NULL);
    }
    const uint8_t *a = t->caught, *b = then.bytes;
    size_t a_len = t->caught_len, b_len = then.len;
    const uint8_t is_same = a_len == b_len &&
        (then.kind == 1 ? memcmp(a, b, a_len) == 0 : gdblood_tape_hash(a, a_len) == then.hash);
    if (!is_same) {
        if (then.kind == 1) {
            find_difference(&path, &a, &a_len, &b, &b_len);
            if (a_len != b_len || !find_number(&path, a, b, a_len, &now, &recorded)) {
                add_value(&recorded, b, b_len);
                add_value(&now, a, a_len);
            }
        } else {
            find_part_that_differs(&path, a, a_len, &then);
            add(&recorded, "%u bytes, of which the tape only has hashes", then.len);
            add(&now, "%zu bytes", a_len);
        }
        add(&what, "the job `%s` gets another input", job.text);
        if (path.len) {
            add(&what, ", which differs in `");
            add_bytes(&what, path.text, path.len);
            add(&what, "`");
        }
        finish(PARTED, what.text, now.text, recorded.text);
    }
    if (then.kind == 2 && !has_hashes(a, a_len, &then)) {
        fail_to_read("the file is damaged");
    }
    free(job.text);
    free(t->caught);
    t->caught = NULL;
}

// Splits a trap into what it says and the functions it was in, a line for each, which is empty if it names none. The file
// and the line are left out: they move as the author edits the file.
static void split_trap(const char *text, size_t len, text_t *says, text_t *functions) {
    char *all = strndup(text, len);
    const char *from = all;
    for (char *file; (file = strstr(from, ".blood:"));) {
        // " in FUNCTION at FILE.blood:LINE" with or without the function and a column.
        char *end = file + strlen(".blood:"), *begin = file;
        while (begin > from && begin[-1] != ' ' && begin[-1] != '\n') {
            begin--;
        }
        for (; (*end >= '0' && *end <= '9') || (*end == ':' && end[1] >= '0' && end[1] <= '9'); ++end) {
        }
        if (begin - from >= 4 && memcmp(begin - 4, " at ", 4) == 0) {
            begin -= 4;
            for (char *in = begin; in - from >= 4 && *in != '\n'; --in) {
                if (memcmp(in - 4, " in ", 4) == 0) {
                    add_bytes(functions, in, (size_t)(begin - in));
                    begin = in - 4;
                    break;
                }
            }
        }
        add_bytes(functions, "\n", 1);
        add_bytes(says, from, (size_t)(begin - from));
        from = end;
    }
    add_bytes(says, from, strlen(from));
    free(all);
}

// An optimized build names some generic functions by a hash, and the one that a replay runs by their name.
static uint8_t is_hash(const char *name, size_t len) { return len > 64 && name[0] == 's' && strspn(name + 1, "0123456789abcdef") == 64; }

// Whether each trap was in the same function. If that cannot be said, it is counted.
static uint8_t are_functions_same(const text_t *now, const text_t *then) {
    const char *a = text_of(now), *b = text_of(then);
    uint8_t is_unknown = 0;
    while (*a && *b) {
        const size_t a_len = strcspn(a, "\n"), b_len = strcspn(b, "\n");
        if (a_len != b_len || memcmp(a, b, a_len) != 0) {
            if (a_len && b_len && !is_hash(a, a_len) && !is_hash(b, b_len)) {
                return 0;
            }
            is_unknown = 1;
        }
        a += a_len + 1;
        b += b_len + 1;
    }
    g_play.unchecked_traps += is_unknown || *a || *b;
    return 1;
}

// Blood's own words for a trap that needs an explanation. The function is one of gdblood's, and one number is another in
// every run: see trap_text.
static void add_own_words(text_t *t, const char *text, size_t len) {
    text_t says = {0}, functions = {0};
    split_trap(text, len, &says, &functions);
    char *index = strstr(says.text, " out of bounds for len 0") ? strstr(says.text, ": index ") : NULL;
    if (index) {
        index += strlen(": index ");
        add_bytes(t, says.text, (size_t)(index - says.text));
        add(t, "%s", index + strspn(index, "0123456789"));
    } else {
        add_bytes(t, says.text, says.len);
    }
    free(says.text);
    free(functions.text);
}

static void compare_trap(const char *now, const char *then, size_t then_len) {
    text_t says[2] = {{0}}, functions[2] = {{0}};
    split_trap(now, strlen(now), &says[0], &functions[0]);
    split_trap(then, then_len, &says[1], &functions[1]);
    if (strcmp(says[0].text, says[1].text) != 0) {
        finish(PARTED, "it traps for another reason than in the recording", now, strndup(then, then_len));
    }
    if (!are_functions_same(&functions[0], &functions[1])) {
        finish(PARTED, "it traps in another function than in the recording", now, strndup(then, then_len));
    }
    for (int i = 0; i < 2; ++i) {
        free(says[i].text);
        free(functions[i].text);
    }
}

static void note_trap(const result_record_t *ended) {
    char *own = strdup(blood_last_trap_msg());
    char *text = trap_text();
    text_t name = {0};
    add_event_name(&name, g_event_kind, g_play.recorded_class, g_play.recorded_member);
    if (!ended) {
        finish(PARTED, "it traps, and did not in the recording", text, NULL);
    }
    if (ended->explained) {
        text_t now = {0}, then = {0};
        add_own_words(&now, own, strlen(own));
        add_own_words(&then, ended->trap, ended->trap_len);
        if (strcmp(now.text, then.text) != 0) {
            finish(PARTED, "it traps for another reason than in the recording", own, strndup(ended->trap, ended->trap_len));
        }
        free(now.text);
        free(then.text);
        compare_trap(text, ended->explained, ended->explained_len);
    } else {
        compare_trap(text, ended->trap, ended->trap_len);
    }
    free(own);
    g_play.trap_count++;
    if (g_play.json) {
        if (g_play.trap_count <= MOST_TRAPS_SHOWN) {
            text_t calls = {0};
            add_recent_calls(&calls);
            add_bytes(&g_play.traps, ", ", g_play.traps.len ? 2 : 0);
            add(&g_play.traps, "{\"event\": %llu, \"function\": ", (unsigned long long)g_play.number);
            add_json(&g_play.traps, name.text);
            add(&g_play.traps, ", \"object\": %llu, \"trap\": ", (unsigned long long)g_play.object);
            add_json(&g_play.traps, text);
            add(&g_play.traps, ", \"calls_before\": [");
            add_bytes(&g_play.traps, text_of(&calls), calls.len);
            add(&g_play.traps, "]}");
            free(calls.text);
        }
    } else if (g_play.number < g_play.from) {
        // The author has seen it.
    } else if (g_play.trap_count <= MOST_TRAPS_SHOWN) {
        text_t calls = {0};
        add_recent_calls(&calls);
        text_t shown = {0};
        add_lines(&shown, text, strlen(text));
        print_trace("Trap in event %llu, %s of object #%llu, as in the recording:\n  %s", (unsigned long long)g_play.number,
            name.text, (unsigned long long)g_play.object, text_of(&shown));
        if (calls.len) {
            printf("  its last calls before that:\n%s", calls.text);
        }
        free(shown.text);
        free(calls.text);
    } else if (g_play.trap_count == MOST_TRAPS_SHOWN + 1) {
        print_trace("More traps follow, which are not shown.");
    }
    free(name.text);
    free(text);
}

// Plays the event whose record comes next in the stream, with everything that happened in it.
static void play_event(void) {
    stream_t *in = g_play.stream;
    gdblood_tape_thread_t *t = &gdblood_tape_this;
    const uint8_t letter = in->bytes[in->at++];
    event_record_t started;
    if ((letter & ~GDBLOOD_TAPE_OUTER) != 'E' || !take_event(in, letter & GDBLOOD_TAPE_OUTER, &started)) {
        fail_to_read("the file is damaged");
    }
    job_record_t job = {0};
    use(GDBLOOD_TAPE_RECORD_EVENT);
    if (in->at < in->len && in->bytes[in->at] == GDBLOOD_TAPE_RECORD_JOB) {
        in->at++;
        take_job(in, &job);
        use(GDBLOOD_TAPE_RECORD_JOB);
        // See job_id in member_lists.blood.
        if (gdblood_tape_hash((const uint8_t *)job.name, job.name_len) != job.function || (job.has_result && !job.box)) {
            fail_to_read("the file is damaged: it names another job");
        }
    }
    const uint64_t outer_recorded_box = g_play.recorded_box, outer_box = g_play.box;
    const uint8_t outer_kind = g_event_kind;
    const uint64_t outer_number = g_play.number, outer_object = g_play.object;
    const int64_t outer_class = g_play.recorded_class, outer_member = g_play.recorded_member;
    const uint16_t outer_call = t->call;
    g_event_kind = started.event;
    g_play.number = ++g_play.events;
    g_play.object = started.object;
    g_play.recorded_class = started.class_id;
    g_play.recorded_member = started.member;
    g_play.explained[0] = 0;
    if (g_play.until && g_play.number >= g_play.until) {
        g_play.events--;
        g_play.used[GDBLOOD_TAPE_RECORD_EVENT]--;
        g_play.used[GDBLOOD_TAPE_RECORD_JOB] -= job.name != NULL;
        finish(SAME, "before it, as asked", NULL, NULL);
    }
    text_t name = {0};
    add_event_name(&name, started.event, started.class_id, started.member);
    if (g_play.errors > 0 && g_play.number >= g_play.from) {
        show_errors();
    }
    const uint8_t outer_listed = g_play.is_listed;
    g_play.is_listed = g_play.trace > 0 && g_play.number >= g_play.from &&
        (!g_play.function[0] || strcmp(g_play.function, name.text) == 0);
    if (g_play.is_listed) {
        text_t ended = {0};
        if (job.name && g_play.json) {
            text_t part = {0};
            add(&part, "%.*s", (int)job.name_len, job.name);
            add(&ended, ", \"job\": ");
            add_json(&ended, part.text);
            part.len = 0;
            add(&part, "%.*s", (int)job.problem_len, job.problem);
            if (part.len) {
                add(&ended, ", \"job_problem\": ");
                add_json(&ended, part.text);
            }
            free(part.text);
        } else if (job.name) {
            add(&ended, ", told that the job `");
            add_text(&ended, job.name, job.name_len, 0);
            add(&ended, "` ended%s", job.problem_len ? ": " : "");
            add_lines(&ended, job.problem, job.problem_len);
        }
        if (g_play.json) {
            text_t function = {0};
            add_json(&function, name.text);
            print_trace("{\"event\": %llu, \"function\": %s, \"object\": %llu, \"depth\": %u, \"thread\": %u%s}",
                (unsigned long long)g_play.number, function.text, (unsigned long long)started.object, t->depth, in->thread, text_of(&ended));
            free(function.text);
        } else {
            print_trace("%*sevent %llu: %s of object #%llu%s%s", (int)(4 * t->depth), "", (unsigned long long)g_play.number, name.text,
                (unsigned long long)started.object, in->thread == g_play.segments[0].streams[0].thread ? "" : " on another thread",
                text_of(&ended));
        }
        free(ended.text);
    }
    const int64_t class_id = class_now(started.class_id);
    const int64_t member = started.member ? member_now(started.class_id, class_id, started.member) : 0;
    if (!class_id || (started.member && !member)) {
        finish(PARTED, "this build has no such class or function", NULL, NULL);
    }
    free(name.text);

    if ((started.event == GDBLOOD_TAPE_RUNS) != (started.member != 0) && started.event != GDBLOOD_TAPE_RECOVERS) {
        fail_to_read("the file is damaged");
    }
    if ((started.event == GDBLOOD_TAPE_CREATES) == (gdblood_tape_find(&g_play.objects, started.object) != NULL) &&
        !gdblood_tape_find(&g_play.never_made, started.object)) {
        fail_to_read(started.event == GDBLOOD_TAPE_CREATES ? "the file is damaged: an object is made twice"
            : "it has an event of an object that it does not know");
    }

    play_edits_before(in);
    static const int32_t events[] = {0, GDBLOOD_EVENT_CREATE, GDBLOOD_EVENT_FREE, GDBLOOD_EVENT_CALL, GDBLOOD_EVENT_RECOVER};
    if (started.event == 0 || started.event >= sizeof(events) / sizeof(events[0])) {
        fail_to_read("the file is damaged");
    }
    g_play.recorded_box = job.box;
    g_play.box = job.box ? box_with_result(&job) : 0;
    const uint64_t box = g_play.box;
    const uint64_t handle = started.event == GDBLOOD_TAPE_CREATES ? 0 : gdblood_tape_play_handle(started.object);
    t->depth++;
    int64_t result = gdblood_dispatch(events[started.event], class_id, member, handle, started.object);
    t->depth--;
    const uint8_t trapped = has_trapped();
    if (!trapped) {
        go_past_marks(in);
    }
    while (trapped && in->at < in->len && (in->bytes[in->at] == 'H' || in->bytes[in->at] == 'G')) {
        in->at++;
        take(in, 8);
    }
    if (started.event == GDBLOOD_TAPE_FREES) {
        gdblood_tape_drop(&g_play.objects, started.object);
    } else if (started.event == GDBLOOD_TAPE_CREATES && result && !trapped) {
        gdblood_tape_add(&g_play.objects, (gdblood_tape_live_t){started.object, (uint64_t)result, class_id});
    }
    if (started.event == GDBLOOD_TAPE_CREATES) {
        result = result != 0;
        if (!result) {
            gdblood_tape_add(&g_play.never_made, (gdblood_tape_live_t){started.object, 0, class_id});
        }
    }

    if (in->at >= in->len) {
        if (trapped) {
            note_trap(NULL);
        }
        finish_at_end_of_tape(AFTER_EVENT);
    }
    skip_input(in);
    if (in->at >= in->len) {
        finish_at_end_of_tape(AFTER_EVENT);
    }
    const uint8_t next = in->bytes[in->at];
    if ((next & ~GDBLOOD_TAPE_OUTER) != 'R') {
        if (trapped) {
            note_trap(NULL);
        }
        text_t then = {0};
        stream_t at = *in;
        uint16_t call = 0;
        at.at++;
        take_into(&at, &call, 2);
        add_call(&then, call, at.bytes + at.at, at.len - at.at);
        finish(PARTED, "it is done, and made another call in the recording", "the function returned", then.text);
    }
    in->at++;
    result_record_t ended;
    take_result(in, next & GDBLOOD_TAPE_OUTER, &ended);
    use(GDBLOOD_TAPE_RECORD_RESULT);
    if (take_reason(in, &ended)) {
        use(GDBLOOD_TAPE_RECORD_EXPLANATION);
        if (!ended.trapped) {
            fail_to_read("the file is damaged");
        }
    }
    if (ended.trapped && !trapped) {
        char then[1024];
        snprintf(then, sizeof(then), "%.*s", (int)(ended.explained ? ended.explained_len : ended.trap_len),
            ended.explained ? ended.explained : ended.trap);
        finish(PAST_TRAP, "the trap that ended it in the recording did not come", "the function returned", then);
    }
    if (trapped) {
        note_trap(ended.trapped ? &ended : NULL);
    }
    if (result != ended.result) {
        finish(PARTED, "it has another result", NULL, NULL);
    }
    if (box) {
        ask_for_job(GDBLOOD_JOB_DROP_RESULT, job.function, box);  // Unless the handler took it.
    }
    g_play.recorded_box = outer_recorded_box;
    g_play.box = outer_box;
    g_event_kind = outer_kind;
    g_play.number = outer_number;
    g_play.object = outer_object;
    g_play.recorded_class = outer_class;
    g_play.recorded_member = outer_member;
    g_play.explained[0] = 0;
    g_play.is_listed = outer_listed;
    t->call = outer_call;
}

// Whether the running event used all that the tape has of it.
static uint8_t is_at_end_of_tape(void) {
    stream_t in = *g_play.stream;
    while (in.at < in.len && (in.bytes[in.at] == GDBLOOD_TAPE_RECORD_EDIT_BEGINS || in.bytes[in.at] == GDBLOOD_TAPE_RECORD_EDIT_ENDS)) {
        in.at++;
        take(&in, 8);
    }
    return in.at >= in.len;
}

static void give_up_on_crash(int signal_number) {
    (void)signal_number;
    _Exit(CRASHED);
}

static void crash(int signal_number, siginfo_t *info, void *context) {
    (void)context;
    // What follows is not safe in general. This program has nothing left to lose but the message, and if the
    // crash was in the middle of `malloc` it waits for itself.
    signal(signal_number, SIG_DFL);
    signal(SIGALRM, give_up_on_crash);
    alarm(10);
    sigset_t alarms;
    sigemptyset(&alarms);
    sigaddset(&alarms, SIGALRM);
    pthread_sigmask(SIG_UNBLOCK, &alarms, NULL);
    if ((signal_number != SIGSEGV && signal_number != SIGBUS) || !gdblood_tape_is_overflow(&gdblood_tape_this, (uintptr_t)info->si_addr)) {
        finish(CRASHED, strsignal(signal_number), NULL, NULL);
    }
    if (overflows_here() && is_at_end_of_tape()) {
        if (!g_play.has_stack_room) {
            g_play.unchecked_overflow = "The replay had less stack than the game, so it cannot tell whether that still happens.";
        }
        finish(SAME, "the stack overflows, as in the recording: a function calls itself without an end", NULL, NULL);
    }
    finish(CRASHED, overflows_here()
        ? "the stack overflows before the event gets to where it did in the recording: a function calls itself without an end"
        : "the stack overflows, and did not in the recording: a function calls itself without an end", NULL, NULL);
}

static uint64_t option(const char *name) {
    const char *value = getenv(name);
    return value ? strtoull(value, NULL, 10) : 0;
}

int gdblood_tape_play(const char *path) {
    g_play.json = option("GDBLOOD_REPLAY_JSON") != 0;
    g_play.trace = (int)option("GDBLOOD_REPLAY_TRACE");
    g_play.until = option("GDBLOOD_REPLAY_UNTIL");
    g_play.from = option("GDBLOOD_REPLAY_FROM");
    g_play.function = getenv("GDBLOOD_REPLAY_FUNCTION") ? getenv("GDBLOOD_REPLAY_FUNCTION") : "";
    gdblood_tape_this.plays = 1;
    gdblood_tape_prepare_stack(&gdblood_tape_this);
    static const int signals[] = {SIGSEGV, SIGBUS, SIGFPE, SIGILL, SIGABRT};
    for (size_t i = 0; i < sizeof(signals) / sizeof(signals[0]); ++i) {
        struct sigaction now;
        if (sigaction(signals[i], NULL, &now) == 0 && now.sa_handler == SIG_DFL) {
            memset(&now, 0, sizeof(now));
            now.sa_sigaction = crash;
            now.sa_flags = SA_SIGINFO | SA_ONSTACK;
            sigemptyset(&now.sa_mask);
            sigaction(signals[i], &now, NULL);
        }
    }
    read_tape(path);
    if (g_play.segment_count == 0 || !gdblood_dispatch) {
        fail_to_read(g_play.ended == GDBLOOD_TAPE_ENDED_NO_ROOM ? "there was no room on the disk for its events" : "it has no events");
    }
    find_names_of_this_build();
    if (g_play.from > 1) {
        hide_errors();
    }

    size_t total = 0;
    for (size_t i = 0; i < g_play.segment_count; ++i) {
        total += g_play.segments[i].event_count;
    }
    if (!g_play.json) {
        printf("%s, recorded %s with Godot %s. %s\n", g_play.game, g_play.began, g_play.godot,
            g_play.segments[0].number == 1 && g_play.ended ? "The tape has the beginning of the session."
            : g_play.segments[0].number == 1 ? "The tape has the whole session." : "The tape has the last minutes of the session.");
        fflush(stdout);
    }
    if (total == 0) {
        finish(SAME, NULL, NULL, NULL);
    }

    for (size_t i = 0; i < g_play.segment_count; ++i) {
        segment_t *segment = g_play.segment = &g_play.segments[i];
        for (size_t s = 0; s < segment->stream_count; ++s) {
            if (begins_with_snapshot(&segment->streams[s])) {
                if (i == 0) {
                    restore_snapshot(&segment->streams[s]);
                } else {
                    compare_snapshot(&segment->streams[s], segment->number);
                }
            }
        }
        play_others(UINT64_MAX, 0);
    }
    print_trace(NULL);
    finish(SAME, NULL, NULL, NULL);
}

#else

typedef int gdblood_call_tape_player_is_left_out_t;

#endif
