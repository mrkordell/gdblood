// Copyright 2026 gdblood authors.
// Plays a tape with no Godot in the process; see call_tape.h.
//
// `gdblood replay` loads the game's library in a program of its own and calls the entry symbol with
// GDBLOOD_REPLAY set. Everything here ends that program with one of these.

#ifdef GDBLOOD_RECORDER

#define _GNU_SOURCE
#include "call_tape.h"

#include <fcntl.h>
#include <signal.h>
#include <stdarg.h>
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#include "gdextension_dispatch.h"

enum {
    SAME = 0,      // Every event and every call was the same, to the end or to where it was asked to stop.
    UNREADABLE = 1,
    PARTED = 3,
    PAST_TRAP = 4,  // An event got past the trap that ended it in the recording.
    CRASHED = 5,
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

// An object as it was when the first segment began.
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

#define RECENT_CALLS 12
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
    // Methods that Godot found, by the pointer it gave.
    struct {
        uint64_t method;
        char *name;
    } *methods;
    size_t method_count;
    text_t traps;
    uint32_t trap_count;
    text_t notes;
    text_t pending;  // A line of the trace that waits for its answer.
} g_play;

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

// `text` as a string of JSON.
static void add_json(text_t *t, const char *text) {
    add_bytes(t, "\"", 1);
    for (const uint8_t *c = (const uint8_t *)(text ? text : ""); *c; ++c) {
        if (*c == '"' || *c == '\\') {
            add(t, "\\%c", *c);
        } else if (*c == '\n') {
            add_bytes(t, "\\n", 2);
        } else if (*c < 0x20) {
            add(t, "\\u%04x", *c);
        } else {
            add_bytes(t, (const char *)c, 1);
        }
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
            add_bytes(found, (const char *)value, stored);
            *name = found->text;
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
                add(t, "\"%.*s\"", (int)(shown < 200 ? shown : 200), (const char *)value);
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
    uint32_t trap_len;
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

static void fail_to_read(const char *why) {
    fprintf(stderr, "gdblood: this tape cannot be played: %s\n", why);
    _Exit(UNREADABLE);
}

// The reason of a trap whose record was just read.
static void take_reason(stream_t *in, result_record_t *trap) {
    uint32_t len = 0;
    if (in->at < in->len && in->bytes[in->at] == 'X') {
        in->at++;
        take_into(in, &len, 4);
        const uint8_t *text = take(in, len);
        trap->trap = text ? (const char *)text : trap->trap;
        trap->trap_len = text ? len : trap->trap_len;
    }
}

// Goes past the objects at the beginning of a segment. 0 if they are not all there.
static uint8_t skip_snapshot(stream_t *in) {
    while (in->at < in->len && in->bytes[in->at] == 'O') {
        uint32_t len = 0;
        in->at++;
        if (!take(in, 10) || !take_into(in, &len, 4) || !take(in, len)) {
            return 0;
        }
    }
    return in->at < in->len && in->bytes[in->at++] == 'Z';
}

static uint8_t begins_with_snapshot(const stream_t *in) {
    return in->len > 0 && (in->bytes[0] == 'O' || in->bytes[0] == 'Z');
}

// Lists the outer events of a stream.
static void find_events(segment_t *segment, stream_t *in) {
    uint16_t open[1024];  // Calls that are not answered yet, as an event can be in one.
    size_t open_count = 0;
    outer_event_t *event = NULL;
    size_t first_open = 0;  // Of the edits that the running outer event has not ended.
    uint64_t seen = 0;
    in->at = 0;
    in->first_event = segment->event_count;
    if (begins_with_snapshot(in) && !skip_snapshot(in)) {
        return;
    }
    while (in->at < in->len) {
        const size_t begin = in->at;
        const uint8_t letter = in->bytes[in->at++];
        event_record_t started;
        result_record_t ended;
        uint8_t is_whole = 1;
        switch (letter & ~GDBLOOD_TAPE_OUTER) {
            case 'E':
                is_whole = take_event(in, letter & GDBLOOD_TAPE_OUTER, &started);
                if (is_whole && (letter & GDBLOOD_TAPE_OUTER)) {
                    segment->events =
                        (outer_event_t *)grow(segment->events, (segment->event_count + 1) * sizeof(outer_event_t));
                    event = &segment->events[segment->event_count++];
                    *event = (outer_event_t){in, begin, started.begin, UINT64_MAX, UINT64_MAX, 0, started.event == GDBLOOD_TAPE_RECOVERS};
                    in->event_count++;
                }
                break;
            case 'R':
                is_whole = take_result(in, letter & GDBLOOD_TAPE_OUTER, &ended);
                if (is_whole && (letter & GDBLOOD_TAPE_OUTER) && event) {
                    event->end = ended.end;
                    // A trap ends an edit without a mark.
                    for (; first_open < in->edit_count; ++first_open) {
                        edit_t *edit = &in->edits[first_open];
                        edit->done = edit->done ? edit->done : ended.end;
                    }
                    event->when = event->when ? event->when : ended.end;
                }
                break;
            case 'C':
                is_whole = open_count < sizeof(open) / sizeof(open[0]) && take_into(in, &open[open_count], 2) &&
                    open[open_count] < GDBLOOD_TAPE_CALL_COUNT &&
                    skip_values(in, gdblood_tape_calls[open[open_count]].takes, 1);
                open_count += is_whole;
                break;
            case 'A':
                is_whole = open_count > 0 && skip_values(in, gdblood_tape_calls[open[open_count - 1]].answers, 0);
                open_count -= is_whole;
                break;
            case 'J': {
                job_record_t job;
                is_whole = take_job(in, &job);
                break;
            }
            case 'X': {
                uint32_t len = 0;
                is_whole = take_into(in, &len, 4) && take(in, len);
                break;
            }
            case 'T':
                is_whole = take_into(in, &seen, 8);
                break;
            case 'H':
            case 'G':
                is_whole = take_into(in, &seen, 8);
                if (is_whole && letter == 'H') {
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
                    event->when = letter == 'G' ? seen : event->when;
                }
                break;
            default:
                fail_to_read("the file is damaged");
        }
        // A record that the game did not finish.
        if (!is_whole) {
            in->len = begin;
        }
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

static void read_names(char *text) {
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

static void read_tape(const char *path) {
    FILE *file = fopen(path, "rb");
    if (!file) {
        fail_to_read("there is no such file, or it may not be read");
    }
    fseek(file, 0, SEEK_END);
    const long size = ftell(file);
    rewind(file);
    uint8_t *bytes = (uint8_t *)grow(NULL, (size_t)size + 1);
    const size_t len = fread(bytes, 1, (size_t)size, file);
    fclose(file);
    gdblood_tape_head_t head;
    if (len < GDBLOOD_TAPE_PIECE_BYTES) {
        fail_to_read("it is not a tape");
    }
    memcpy(&head, bytes + GDBLOOD_TAPE_TEXT_BYTES, sizeof(head));
    if (head.magic != GDBLOOD_TAPE_MAGIC) {
        fail_to_read("it is not a tape");
    }
    if (head.version != GDBLOOD_TAPE_VERSION) {
        fail_to_read("another version of gdblood recorded it, whose calls into Godot differ. Replay it with that version");
    }
    g_play.is_closed = head.closed != 0;

    const size_t most = len / GDBLOOD_TAPE_PIECE_BYTES;
    piece_t *pieces = (piece_t *)grow(NULL, most * sizeof(piece_t));
    size_t count = 0;
    for (size_t i = 1; i < most; ++i) {
        gdblood_tape_piece_t piece;
        const uint8_t *at = bytes + i * GDBLOOD_TAPE_PIECE_BYTES;
        memcpy(&piece, at, sizeof(piece));
        if (piece.segment >= head.first_segment && piece.used >= sizeof(piece) && piece.used <= GDBLOOD_TAPE_PIECE_BYTES) {
            pieces[count++] = (piece_t){at + sizeof(piece), piece.part, piece.used - (uint32_t)sizeof(piece), piece.thread, piece.segment};
        }
    }
    qsort(pieces, count, sizeof(pieces[0]), compare_pieces);
    text_t names = {0};
    for (size_t i = 0; i < count; ++i) {
        if (pieces[i].segment == GDBLOOD_TAPE_NAMES) {
            add_bytes(&names, (const char *)pieces[i].bytes, pieces[i].used);
            continue;
        }
        stream_t *stream = stream_in(segment_numbered(pieces[i].segment), pieces[i].thread);
        stream->bytes = (uint8_t *)grow(stream->bytes, stream->len + pieces[i].used);
        memcpy(stream->bytes + stream->len, pieces[i].bytes, pieces[i].used);
        stream->len += pieces[i].used;
    }
    free(pieces);
    free(bytes);
    if (names.text) {
        read_names(names.text);
    }
    free(names.text);
    qsort(g_play.segments, g_play.segment_count, sizeof(segment_t), compare_segments);
    // The game may have ended while it wrote down the objects for a new segment. The one before has everything.
    if (g_play.segment_count > 0) {
        segment_t *last = &g_play.segments[g_play.segment_count - 1];
        uint8_t is_whole = last->number == 1;
        for (size_t i = 0; i < last->stream_count; ++i) {
            last->streams[i].at = 0;
            is_whole |= begins_with_snapshot(&last->streams[i]) && skip_snapshot(&last->streams[i]);
        }
        g_play.segment_count -= !is_whole;
    }
    for (size_t i = 0; i < g_play.segment_count; ++i) {
        segment_t *segment = &g_play.segments[i];
        for (size_t s = 0; s < segment->stream_count; ++s) {
            find_events(segment, &segment->streams[s]);
        }
    }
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

__attribute__((noreturn)) static void finish(int status, const char *what, const char *now, const char *then) {
    static const char *const results[] = {"same", "unreadable", "", "parted", "past_trap", "crashed"};
    text_t event = {0}, out = {0}, calls = {0};
    print_trace(NULL);
    show_errors();
    if (g_play.number) {
        add_event_name(&event, g_event_kind, g_play.recorded_class, g_play.recorded_member);
    }
    if (status != SAME || what) {
        add_recent_calls(&calls);
    }
    const uint8_t shared = (status == PARTED || status == PAST_TRAP) && overlaps_another_thread();
    if (g_play.json) {
        add(&out, "{\"result\": \"%s\", \"events\": %llu, \"calls\": %llu", results[status],
            (unsigned long long)g_play.events, (unsigned long long)g_play.calls);
        add(&out, ", \"game_ended_by_itself\": %s", g_play.is_closed ? "true" : "false");
        if (what) {
            add(&out, ", \"what\": ");
            add_json(&out, what);
            add(&out, ", \"event\": %llu, \"function\": ", (unsigned long long)g_play.number);
            add_json(&out, text_of(&event));
            add(&out, ", \"object\": %llu, \"calls_before\": [%s]", (unsigned long long)g_play.object, text_of(&calls));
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
        add(&out, ", \"traps\": [%s], \"not_restored\": [%s]}\n", text_of(&g_play.traps), text_of(&g_play.notes));
    } else {
        if (status == SAME && !what) {
            add(&out, "Played %llu events and %llu calls into Godot, all as in the recording.\n%s",
                (unsigned long long)g_play.events, (unsigned long long)g_play.calls,
                g_play.is_closed ? "" : "The game did not end by itself: it crashed outside of Blood code, or was killed.\n");
        } else {
            add(&out, "%s in event %llu, %s of object #%llu, after %llu calls: %s\n",
                status == PARTED ? "The replay parts from the tape" : status == PAST_TRAP ? "Past the trap"
                : status == CRASHED ? "The replay crashed" : "Stopped",
                (unsigned long long)g_play.number, text_of(&event), (unsigned long long)g_play.object,
                (unsigned long long)g_play.calls, what);
            if (now) {
                add(&out, "  now:      %s\n", now);
            }
            if (then) {
                add(&out, "  recorded: %s\n", then);
            }
            if (calls.len) {
                add(&out, "  its last calls before that:\n%s", calls.text);
            }
            if (shared) {
                add(&out, "  Another thread ran Blood code at the same time. If both used one object, its order is not on the tape.\n");
            }
        }
        if (status == PARTED && g_play.notes.len) {
            add(&out, "  What the tape did not have for the objects it began with:\n%s", g_play.notes.text);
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
    const uint64_t answer = gdblood_background(request, function, 0, box);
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

// Makes every object again as it was when the first segment of the tape began.
static void restore_snapshot(stream_t *in) {
    in->at = 0;
    while (in->at < in->len && in->bytes[in->at] == 'O') {
        uint16_t recorded = 0;
        in->at++;
        g_play.snapshots = (snapshot_t *)grow(g_play.snapshots, (g_play.snapshot_count + 1) * sizeof(snapshot_t));
        snapshot_t *object = &g_play.snapshots[g_play.snapshot_count++];
        take_into(in, &recorded, 2);
        take_into(in, &object->object_id, 8);
        take_into(in, &object->len, 4);
        object->fields = take(in, object->len);
        object->class_id = class_now(recorded);
        if (!object->class_id) {
            fprintf(stderr, "gdblood: the class `%s` of the tape is not in this build\n",
                recorded < GDBLOOD_MAX_CLASSES && g_play.recorded[recorded].name ? g_play.recorded[recorded].name : "?");
            _Exit(UNREADABLE);
        }
    }
    in->at++;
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
    if (g_play.json) {
        add_bytes(&g_play.notes, ", ", g_play.notes.len ? 2 : 0);
        add_json(&g_play.notes, text);
    } else {
        add(&g_play.notes, "    %s\n", text);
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

__attribute__((noreturn)) static void finish_at_end_of_tape(uint8_t in_call) {
    finish(SAME, in_call ? "the recording ends in the last of these calls. The game died there, or was killed"
                         : "the recording ends here. The game died in Blood code, or was killed", NULL, NULL);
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
        finish_at_end_of_tape(0);
    }
    const uint8_t letter = in->bytes[in->at];
    text_t now = {0}, then = {0};
    if (letter != 'C') {
        add_call(&now, t->call, t->takes, t->takes_len);
        stream_t at = *in;
        result_record_t ended;
        at.at++;
        if ((letter & ~GDBLOOD_TAPE_OUTER) == 'R' && take_result(&at, letter & GDBLOOD_TAPE_OUTER, &ended) && ended.trapped) {
            take_reason(&at, &ended);
            add(&then, "%.*s", (int)ended.trap_len, ended.trap);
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
        finish_at_end_of_tape(1);
    }
    in->at++;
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

static void note_trap(const result_record_t *ended) {
    char *text = trap_text();
    text_t name = {0};
    add_event_name(&name, g_event_kind, g_play.recorded_class, g_play.recorded_member);
    if (!ended) {
        finish(PARTED, "it traps, and did not in the recording", text, NULL);
    }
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
        print_trace("Trap in event %llu, %s of object #%llu, as in the recording:\n  %s", (unsigned long long)g_play.number,
            name.text, (unsigned long long)g_play.object, text);
        if (calls.len) {
            printf("  its last calls before that:\n%s", calls.text);
        }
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
    if (in->at < in->len && in->bytes[in->at] == 'J') {
        in->at++;
        take_job(in, &job);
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
            add(&ended, ", told that the job `%.*s` ended%s%.*s", (int)job.name_len, job.name, job.problem_len ? ": " : "",
                (int)job.problem_len, job.problem);
        }
        if (g_play.json) {
            print_trace("{\"event\": %llu, \"function\": \"%s\", \"object\": %llu, \"depth\": %u, \"thread\": %u%s}",
                (unsigned long long)g_play.number, name.text, (unsigned long long)started.object, t->depth, in->thread, text_of(&ended));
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
        result = 1;
    }

    if (in->at >= in->len) {
        if (trapped) {
            note_trap(NULL);
        }
        finish_at_end_of_tape(0);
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
    take_reason(in, &ended);
    if (ended.trapped && !trapped) {
        char then[1024];
        snprintf(then, sizeof(then), "%.*s", (int)ended.trap_len, ended.trap);
        finish(PAST_TRAP, "the trap that ended it in the recording did not come", "the function returned", then);
    }
    if (trapped) {
        note_trap(ended.trapped ? &ended : NULL);
        result = 0;
    } else if (result != ended.result) {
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

static void crash(int signal_number) {
    // Not safe in general. This program has nothing left to lose but the message.
    signal(signal_number, SIG_DFL);
    finish(CRASHED, strsignal(signal_number), NULL, NULL);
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
    static const int signals[] = {SIGSEGV, SIGBUS, SIGFPE, SIGILL, SIGABRT};
    for (size_t i = 0; i < sizeof(signals) / sizeof(signals[0]); ++i) {
        struct sigaction now;
        if (sigaction(signals[i], NULL, &now) == 0 && now.sa_handler == SIG_DFL) {
            signal(signals[i], crash);
        }
    }
    read_tape(path);
    if (g_play.segment_count == 0 || !gdblood_dispatch) {
        fail_to_read("it has no events");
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
            g_play.segments[0].number == 1 ? "The tape has the whole session." : "The tape has the last minutes of the session.");
        fflush(stdout);
    }
    if (total == 0) {
        finish(SAME, NULL, NULL, NULL);
    }

    gdblood_tape_this.plays = 1;
    for (size_t i = 0; i < g_play.segment_count; ++i) {
        segment_t *segment = g_play.segment = &g_play.segments[i];
        for (size_t s = 0; i == 0 && s < segment->stream_count; ++s) {
            if (begins_with_snapshot(&segment->streams[s])) {
                restore_snapshot(&segment->streams[s]);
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
