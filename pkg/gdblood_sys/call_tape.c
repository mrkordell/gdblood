// Copyright 2026 gdblood authors.
// Writes a tape while a game runs; see call_tape.h.
//
// The file is mapped into memory, and a record is a few stores. What was stored survives the process however it
// dies, so the tape has the event that a crash ended, up to its last call.

#ifdef GDBLOOD_RECORDER

#define _GNU_SOURCE
#include "call_tape.h"

#include <dirent.h>
#include <fcntl.h>
#include <pthread.h>
#include <sched.h>
#include <signal.h>
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

#include "gdextension_dispatch.h"

extern int64_t gdblood_dispatch(int32_t event, int64_t class_id, int64_t member, uint64_t instance, uint64_t object)
    __attribute__((weak));
extern uint64_t gdblood_background(int32_t request, uint64_t function, uint64_t job, uint64_t box) __attribute__((weak));
extern int32_t blood_cdylib_last_trap(void) __attribute__((weak));
extern const char *blood_last_trap_msg(void) __attribute__((weak));
uint8_t real_gdblood_sys_state_is_moving(void);
uint8_t real_gdblood_sys_library_init(void *get_proc_address, void *library, void *r_initialization);

// A tape has the last four to five of these. A segment ends once it is this old or this large, when no Blood code runs.
#define SEGMENT_SECONDS 60
#define SEGMENT_PIECES 128u  // 32 MiB
#define KEPT_SEGMENTS 5u
#define MOST_PIECES 640u     // 160 MiB
// Writing down every object costs time, so there is at least this many times as long between two of them.
#define SHARE_OF_TIME 50
#define KEPT_TAPES 5
#define TAPE_SUFFIX ".tape"

_Thread_local gdblood_tape_thread_t gdblood_tape_this;

static struct {
    int file;
    char path[4096];
    gdblood_tape_host_t host;
    gdblood_tape_head_t *head;
    atomic_uchar on;
    _Atomic uint32_t segment;
    atomic_uint threads;
    _Atomic uint64_t last_end;
    // Outer events that run now, and whether new ones have to wait.
    atomic_uint running;
    atomic_uchar holds;
    // Under the lock.
    pthread_mutex_t lock;
    uint8_t *pieces[MOST_PIECES * 2];  // Mapped.
    uint32_t segment_of[MOST_PIECES * 2];
    uint32_t piece_count;
    uint32_t segment_pieces;
    gdblood_tape_objects_t objects;
    uint8_t watches, watches_again;  // For a stack overflow.
    // Only on the main thread.
    int64_t segment_began_ns;
    int64_t snapshot_ns;
    uint64_t segment_events;
    uint64_t events_wanted;  // For tests: a new segment after this many events.
    uint32_t most_pieces;
    uint8_t cannot_snapshot;
    const gdblood_tape_live_t *asked;  // The object whose state comes next.
    // The job that ended, until its handler begins.
    struct {
        uint64_t object_id;  // 0 if there is none.
        const char *name;
        const char *problem;
        uint64_t function;
        uint64_t box;
        uint8_t *result;  // NULL if it cannot be saved.
        uint32_t result_len;
    } job;
} g_tape = {.file = -1, .most_pieces = MOST_PIECES * 2, .lock = PTHREAD_MUTEX_INITIALIZER};

static int64_t now_ns(void) {
    struct timespec now;
    clock_gettime(CLOCK_MONOTONIC, &now);
    return (int64_t)now.tv_sec * 1000000000 + now.tv_nsec;
}

static void give_up(uint32_t reason, const char *why) {
    if (atomic_exchange(&g_tape.on, 0)) {
        // The first piece has had room for this since the game began.
        atomic_store(&g_tape.head->ended, gdblood_tape_twice(reason));
        char text[4400];
        snprintf(text, sizeof(text), "The tape %s ends here: %s. The game goes on without one.", g_tape.path, why);
        g_tape.host.report(text);
    }
}

// ---------------------------------------------------------------------------
// The file
// ---------------------------------------------------------------------------

// Writes zeros first: a page that a full disk has no room for would end the game when it is touched.
static uint8_t *map_piece(uint32_t number, uint8_t is_new) {
    static const uint8_t zeros[64 * 1024];
    const off_t at = (off_t)number * GDBLOOD_TAPE_PIECE_BYTES;
    for (size_t done = 0; is_new && done < GDBLOOD_TAPE_PIECE_BYTES;) {
        ssize_t written = pwrite(g_tape.file, zeros, sizeof(zeros), at + (off_t)done);
        if (written <= 0) {
            return NULL;
        }
        done += (size_t)written;
    }
    void *mapped = mmap(NULL, GDBLOOD_TAPE_PIECE_BYTES, PROT_READ | PROT_WRITE, MAP_SHARED, g_tape.file, at);
    return mapped == MAP_FAILED ? NULL : (uint8_t *)mapped;
}

// A piece that nobody has: one of a segment that was given up, or a new one at the end.
static uint8_t take_piece(gdblood_tape_thread_t *t, uint32_t segment) {
    pthread_mutex_lock(&g_tape.lock);
    uint32_t number = 1;
    while (number < g_tape.piece_count && g_tape.segment_of[number] != 0) {
        number++;
    }
    uint8_t *mapped = number < g_tape.most_pieces ? map_piece(number, number >= g_tape.piece_count) : NULL;
    if (mapped) {
        g_tape.pieces[number] = mapped;
        g_tape.segment_of[number] = segment;
        g_tape.piece_count = number >= g_tape.piece_count ? number + 1 : g_tape.piece_count;
        g_tape.segment_pieces += segment != GDBLOOD_TAPE_NAMES;
    }
    pthread_mutex_unlock(&g_tape.lock);
    if (!mapped) {
        if (number < g_tape.most_pieces) {
            give_up(GDBLOOD_TAPE_ENDED_NO_ROOM, "there is no room on the disk");
        } else {
            give_up(GDBLOOD_TAPE_ENDED_FULL, "it is full, and there was no moment to write down all objects and drop the oldest minute");
        }
        return 0;
    }
    if (t->segment != segment) {
        t->segment = segment;
        t->part = 0;
    }
    if (!t->number) {
        t->number = atomic_fetch_add(&g_tape.threads, 1) + 1;
    }
    gdblood_tape_piece_t *head = (gdblood_tape_piece_t *)mapped;
    head->thread = t->number;
    head->part = t->part++;
    t->piece_sum = gdblood_tape_first_sum(head, segment);
    atomic_store(&head->used_and_sum, (uint64_t)t->piece_sum << 32 | sizeof(*head));
    atomic_store(&head->segment, segment);
    t->piece = mapped;
    t->piece_number = number;
    t->piece_at = sizeof(*head);
    return 1;
}

// Makes what was written so far part of the tape.
static void finish_record(gdblood_tape_thread_t *t) {
    if (t->piece) {
        atomic_store_explicit(&((gdblood_tape_piece_t *)t->piece)->used_and_sum, (uint64_t)t->piece_sum << 32 | t->piece_at,
            memory_order_release);
    }
}

static void write_bytes(gdblood_tape_thread_t *t, const void *bytes, size_t size) {
    const uint8_t *from = (const uint8_t *)bytes;
    while (size > 0 && t->piece) {
        size_t room = GDBLOOD_TAPE_PIECE_BYTES - t->piece_at;
        if (room == 0) {
            finish_record(t);
            uint32_t segment = t->segment;
            t->piece = NULL;
            if (!take_piece(t, segment)) {
                return;
            }
            continue;
        }
        size_t part = size < room ? size : room;
        memcpy(t->piece + t->piece_at, from, part);
        t->piece_sum = gdblood_tape_sum(t->piece_sum, from, part);
        t->piece_at += (uint32_t)part;
        from += part;
        size -= part;
    }
}

// `outer` is GDBLOOD_TAPE_OUTER or 0.
static void write_letter(gdblood_tape_thread_t *t, gdblood_tape_record_t record, uint8_t outer) {
    const uint8_t letter = (uint8_t)record | outer;
    write_bytes(t, &letter, 1);
}

// Lets go of the pieces of a segment that is over, and with `forget` of the segment itself.
static void leave_segment(uint32_t segment, uint8_t forget) {
    pthread_mutex_lock(&g_tape.lock);
    for (uint32_t i = 1; i < g_tape.piece_count; ++i) {
        if (g_tape.segment_of[i] != segment) {
            continue;
        }
        if (forget && !g_tape.pieces[i]) {
            g_tape.pieces[i] = map_piece(i, 0);
        }
        if (g_tape.pieces[i]) {
            if (forget) {
                // A reader takes a piece with content that belongs to nobody for damaged, if it is of a segment that counts.
                atomic_store(&((gdblood_tape_piece_t *)g_tape.pieces[i])->segment, 0);
                atomic_store(&((gdblood_tape_piece_t *)g_tape.pieces[i])->used_and_sum, 0);
            }
            munmap(g_tape.pieces[i], GDBLOOD_TAPE_PIECE_BYTES);
            g_tape.pieces[i] = NULL;
        }
        if (forget) {
            g_tape.segment_of[i] = 0;
        }
    }
    pthread_mutex_unlock(&g_tape.lock);
}

// ---------------------------------------------------------------------------
// Calls
// ---------------------------------------------------------------------------

static void put(gdblood_tape_thread_t *t, const void *bytes, size_t size) {
    if (t->takes_len + size > sizeof(t->takes)) {
        abort();  // GDBLOOD_TAPE_MOST_TAKEN is too small for a new call.
    }
    if (size > 0) {
        memcpy(t->takes + t->takes_len, bytes, size);
    }
    t->takes_len += size;
}

void gdblood_tape_call(gdblood_tape_thread_t *t, uint16_t call) {
    t->call = call;
    t->takes_len = 0;
}

void gdblood_tape_value(gdblood_tape_thread_t *t, const void *value, size_t size) { put(t, value, size); }

void gdblood_tape_bytes(gdblood_tape_thread_t *t, const void *bytes, size_t size) {
    // Long ones are only compared: their beginning, and a hash of all.
    const uint32_t len = (uint32_t)size;
    put(t, &len, sizeof(len));
    if (size <= GDBLOOD_TAPE_LONG_BYTES) {
        put(t, bytes, size);
        return;
    }
    const uint64_t hash = gdblood_tape_hash((const uint8_t *)bytes, size);
    put(t, bytes, GDBLOOD_TAPE_LONG_BYTES - sizeof(hash));
    put(t, &hash, sizeof(hash));
}

uint8_t gdblood_tape_ask(gdblood_tape_thread_t *t) {
    if (t->plays) {
        return gdblood_tape_play_ask(t);
    }
    write_letter(t, GDBLOOD_TAPE_RECORD_CALL, 0);
    write_bytes(t, &t->call, sizeof(t->call));
    write_bytes(t, t->takes, t->takes_len);
    finish_record(t);
    return 1;
}

void gdblood_tape_answers(gdblood_tape_thread_t *t) {
    if (t->plays) {
        gdblood_tape_play_answers(t);
        return;
    }
    const uint64_t end = atomic_load_explicit(&g_tape.last_end, memory_order_acquire);
    if (end > t->seen_end) {
        t->seen_end = end;
        write_letter(t, GDBLOOD_TAPE_RECORD_OTHERS_ENDED, 0);
        write_bytes(t, &end, sizeof(end));
    }
    write_letter(t, GDBLOOD_TAPE_RECORD_ANSWER, 0);
}

void gdblood_tape_answer(gdblood_tape_thread_t *t, void *value, size_t size) {
    if (t->plays) {
        gdblood_tape_play_answer(t, value, size);
    } else {
        write_bytes(t, value, size);
    }
}

void gdblood_tape_answer_bytes(gdblood_tape_thread_t *t, void *bytes, size_t size) {
    if (t->plays) {
        gdblood_tape_play_answer_bytes(t, bytes, size);
        return;
    }
    const uint32_t len = (uint32_t)size;
    write_bytes(t, &len, sizeof(len));
    write_bytes(t, bytes, size);
}

void gdblood_tape_answer_handle(gdblood_tape_thread_t *t, uint64_t object_id, uint64_t *handle) {
    uint8_t has_state = *handle != 0;
    gdblood_tape_answer(t, &has_state, sizeof(has_state));
    if (t->plays) {
        *handle = has_state ? gdblood_tape_play_handle(object_id) : 0;
    }
}

void gdblood_tape_edit(gdblood_tape_thread_t *t, uint8_t begins) {
    if (t->plays) {
        if (!begins) {
            gdblood_tape_play_edited();
        }
        return;
    }
    // Nobody else can edit the object at this moment, so the stamps give the true order of its edits.
    const uint64_t when = atomic_fetch_add(&g_tape.head->stamp, 1) + 1;
    write_letter(t, begins ? GDBLOOD_TAPE_RECORD_EDIT_BEGINS : GDBLOOD_TAPE_RECORD_EDIT_ENDS, 0);
    write_bytes(t, &when, sizeof(when));
    finish_record(t);
}

void gdblood_tape_answered(gdblood_tape_thread_t *t) {
    if (t->plays) {
        gdblood_tape_play_answered(t);
    } else {
        finish_record(t);
    }
}

void gdblood_tape_pause(void) { gdblood_tape_this.paused++; }
void gdblood_tape_resume(void) { gdblood_tape_this.paused--; }

// ---------------------------------------------------------------------------
// Segments
// ---------------------------------------------------------------------------

static size_t slot_of(const gdblood_tape_objects_t *objects, uint64_t object_id) {
    size_t i = (size_t)((object_id * 0x9E3779B97F4A7C15ULL) >> 20) & (objects->capacity - 1);
    while (objects->items[i].object_id && objects->items[i].object_id != object_id) {
        i = (i + 1) & (objects->capacity - 1);
    }
    return i;
}

gdblood_tape_live_t *gdblood_tape_find(const gdblood_tape_objects_t *objects, uint64_t object_id) {
    if (!objects->capacity || !object_id) {
        return NULL;
    }
    gdblood_tape_live_t *found = &objects->items[slot_of(objects, object_id)];
    return found->object_id ? found : NULL;
}

void gdblood_tape_add(gdblood_tape_objects_t *objects, gdblood_tape_live_t live) {
    if (!live.object_id) {
        return;
    }
    if (2 * (objects->count + 1) > objects->capacity) {
        const gdblood_tape_objects_t old = *objects;
        objects->capacity = old.capacity ? 2 * old.capacity : 1024;
        objects->items = (gdblood_tape_live_t *)calloc(objects->capacity, sizeof(objects->items[0]));
        if (!objects->items) {
            abort();
        }
        for (size_t i = 0; i < old.capacity; ++i) {
            if (old.items[i].object_id) {
                objects->items[slot_of(objects, old.items[i].object_id)] = old.items[i];
            }
        }
        free(old.items);
    }
    gdblood_tape_live_t *slot = &objects->items[slot_of(objects, live.object_id)];
    objects->count += slot->object_id == 0;
    *slot = live;
}

void gdblood_tape_drop(gdblood_tape_objects_t *objects, uint64_t object_id) {
    gdblood_tape_live_t *found = gdblood_tape_find(objects, object_id);
    if (!found) {
        return;
    }
    size_t hole = (size_t)(found - objects->items);
    objects->count--;
    objects->items[hole].object_id = 0;
    // Those after it may have looked for a place here.
    for (size_t i = (hole + 1) & (objects->capacity - 1); objects->items[i].object_id; i = (i + 1) & (objects->capacity - 1)) {
        const gdblood_tape_live_t moved = objects->items[i];
        objects->items[i].object_id = 0;
        objects->items[slot_of(objects, moved.object_id)] = moved;
    }
}

void gdblood_tape_fields(const uint8_t *fields, size_t len) {
    gdblood_tape_thread_t *t = &gdblood_tape_this;
    if (t->catches) {
        free(t->caught);
        t->caught = (uint8_t *)malloc(len > 0 ? len : 1);
        t->caught_len = (uint32_t)len;
        if (t->caught) {
            memcpy(t->caught, fields, len);
        }
        return;
    }
    if (!g_tape.asked) {
        return;
    }
    const uint16_t class_number = (uint16_t)g_tape.asked->class_id;
    const uint32_t size = (uint32_t)len;
    write_letter(t, GDBLOOD_TAPE_RECORD_OBJECT, 0);
    write_bytes(t, &class_number, sizeof(class_number));
    write_bytes(t, &g_tape.asked->object_id, sizeof(g_tape.asked->object_id));
    write_bytes(t, &size, sizeof(size));
    write_bytes(t, fields, len);
    g_tape.asked = NULL;
}

// 0 if an object could not be asked. No event runs, so nobody changes the list.
static uint8_t write_objects(void) {
    for (size_t i = 0; i < g_tape.objects.capacity; ++i) {
        const gdblood_tape_live_t *live = &g_tape.objects.items[i];
        if (live->object_id) {
            g_tape.asked = live;
            g_tape.host.ask_state(live->class_id, live->handle, live->object_id);
            if (g_tape.asked) {
                g_tape.asked = NULL;
                return 0;
            }
        }
    }
    return 1;
}

static uint32_t count_used_pieces(void) {
    uint32_t used = 0;
    pthread_mutex_lock(&g_tape.lock);
    for (uint32_t i = 1; i < g_tape.piece_count; ++i) {
        used += g_tape.segment_of[i] != 0;
    }
    pthread_mutex_unlock(&g_tape.lock);
    return used;
}

// Begins a segment with every object as it is now. No Blood code runs on any thread.
static void begin_segment(void) {
    gdblood_tape_thread_t *t = &gdblood_tape_this;
    const uint32_t old = atomic_load(&g_tape.segment);
    const int64_t begin = now_ns();
    pthread_mutex_lock(&g_tape.lock);
    const uint32_t old_pieces = g_tape.segment_pieces;
    g_tape.segment_pieces = 0;
    pthread_mutex_unlock(&g_tape.lock);
    const gdblood_tape_thread_t before = *t;
    if (!take_piece(t, old + 1)) {
        return;
    }
    if (!write_objects()) {
        // The old segment goes on until the file is full.
        leave_segment(old + 1, 1);
        *t = before;
        g_tape.segment_pieces = old_pieces;
        g_tape.cannot_snapshot = 1;
        return;
    }
    const uint64_t stamp = atomic_load(&g_tape.head->stamp);
    write_letter(t, GDBLOOD_TAPE_RECORD_SNAPSHOT, 0);
    write_bytes(t, &stamp, sizeof(stamp));
    finish_record(t);
    atomic_store(&g_tape.segment, old + 1);
    leave_segment(old, 0);
    uint32_t first = (uint32_t)atomic_load(&g_tape.head->first_segment);
    while (first < old && (old + 1 - first >= KEPT_SEGMENTS || count_used_pieces() + SEGMENT_PIECES > MOST_PIECES)) {
        // Before its pieces go, so that no reader takes a part for the whole.
        atomic_store(&g_tape.head->first_segment, gdblood_tape_twice(++first));
        leave_segment(first - 1, 1);
    }
    g_tape.segment_events = 0;
    g_tape.segment_began_ns = now_ns();
    g_tape.snapshot_ns = g_tape.segment_began_ns - begin;
}

static uint8_t is_segment_over(void) {
    g_tape.segment_events++;
    if (g_tape.cannot_snapshot) {
        return 0;
    }
    if (g_tape.events_wanted) {
        return g_tape.segment_events >= g_tape.events_wanted;
    }
    if (g_tape.segment_events % 64 != 0) {
        return 0;
    }
    const int64_t age = now_ns() - g_tape.segment_began_ns;
    return (age > SEGMENT_SECONDS * 1000000000LL || g_tape.segment_pieces > SEGMENT_PIECES) &&
        age > SHARE_OF_TIME * g_tape.snapshot_ns;
}

// ---------------------------------------------------------------------------
// Events
// ---------------------------------------------------------------------------

// What the event is on a tape; 0 if it is no part of the game.
static uint8_t kind_of(int32_t event) {
    switch (event) {
        case GDBLOOD_EVENT_CREATE: return GDBLOOD_TAPE_CREATES;
        // A tool that reads the fields of an object, or a reload, asks for the state this way and frees nothing.
        case GDBLOOD_EVENT_FREE: return real_gdblood_sys_state_is_moving() ? 0 : GDBLOOD_TAPE_FREES;
        case GDBLOOD_EVENT_CALL: return GDBLOOD_TAPE_RUNS;
        case GDBLOOD_EVENT_RECOVER: return GDBLOOD_TAPE_RECOVERS;
        default: return 0;
    }
}

// Blood can only look at a value in a box by taking it out, so it comes back in another one.
uint64_t gdblood_tape_catch(gdblood_tape_thread_t *t, int32_t request, uint64_t function, uint64_t box) {
    t->catches = 1;
    t->caught = NULL;
    t->caught_len = 0;
    const uint64_t answer = gdblood_background(request, function, 0, box);
    t->catches = 0;
    return answer;
}

void gdblood_tape_job_input(gdblood_tape_thread_t *t, uint64_t function, uint64_t *input, const uint8_t *name, size_t len) {
    if (t->plays) {
        gdblood_tape_play_input(t, function, input, name, len);
        return;
    }
    *input = gdblood_tape_catch(t, GDBLOOD_JOB_SAVE_INPUT, function, *input);
    const uint8_t kind = !t->caught ? 0 : t->caught_len <= GDBLOOD_TAPE_LONG_INPUT ? 1 : 2;
    write_letter(t, GDBLOOD_TAPE_RECORD_INPUT, 0);
    write_bytes(t, &kind, sizeof(kind));
    if (kind) {
        write_bytes(t, &t->caught_len, sizeof(t->caught_len));
    }
    if (kind == 1) {
        write_bytes(t, t->caught, t->caught_len);
    } else if (kind == 2) {
        const uint64_t hash = gdblood_tape_hash(t->caught, t->caught_len);
        uint64_t hashes[GDBLOOD_TAPE_MOST_HASHES];
        const uint32_t size = gdblood_tape_part_hashes(t->caught, t->caught_len, hashes) * (uint32_t)sizeof(hashes[0]);
        write_bytes(t, &hash, sizeof(hash));
        write_bytes(t, &size, sizeof(size));
        write_bytes(t, hashes, size);
    }
    finish_record(t);
    free(t->caught);
    t->caught = NULL;
}

void gdblood_tape_job_ends(uint64_t object_id, const char *name, uint64_t function, uint64_t *box, const char *problem) {
    if (!atomic_load(&g_tape.on)) {
        return;
    }
    g_tape.job.name = name;
    g_tape.job.problem = problem ? problem : "";
    g_tape.job.function = function;
    if (box && *box) {
        gdblood_tape_thread_t *t = &gdblood_tape_this;
        *box = gdblood_tape_catch(t, GDBLOOD_JOB_SAVE_RESULT, function, *box);
        g_tape.job.box = *box;
        g_tape.job.result = t->caught;
        g_tape.job.result_len = t->caught_len;
        t->caught = NULL;
    }
    g_tape.job.object_id = object_id;
    gdblood_tape_this.tells_of_job = 1;
}

void gdblood_tape_job_answered(void) {
    free(g_tape.job.result);
    memset(&g_tape.job, 0, sizeof(g_tape.job));
    gdblood_tape_this.tells_of_job = 0;
}

static void write_text(gdblood_tape_thread_t *t, const void *text, uint32_t len) {
    write_bytes(t, &len, sizeof(len));
    write_bytes(t, text, len);
}

static void write_job(gdblood_tape_thread_t *t) {
    write_letter(t, GDBLOOD_TAPE_RECORD_JOB, 0);
    write_text(t, g_tape.job.name, (uint32_t)strlen(g_tape.job.name));
    write_bytes(t, &g_tape.job.function, sizeof(g_tape.job.function));
    write_bytes(t, &g_tape.job.box, sizeof(g_tape.job.box));
    write_text(t, g_tape.job.problem, (uint32_t)strlen(g_tape.job.problem));
    const uint8_t has_result = g_tape.job.result != NULL;
    write_bytes(t, &has_result, sizeof(has_result));
    if (has_result) {
        write_text(t, g_tape.job.result, g_tape.job.result_len);
    }
    t->tells_of_job = 0;  // What the handler calls is not told of it again.
}

// ---------------------------------------------------------------------------
// A stack overflow
//
// Whoever handles this signal needs another stack. So each thread that runs an event gets one, and the tape says what
// ended the game. Every other fault goes to the handler that was there before.
// ---------------------------------------------------------------------------

#define SIGNAL_STACK_BYTES (256u * 1024u)

// Who handled these before.
typedef struct {
    struct sigaction before_segv, before_bus;
} before_t;

static before_t g_first, g_again;
static pthread_key_t g_signal_stacks;

static void free_signal_stack(void *stack) {
    const stack_t none = {.ss_flags = SS_DISABLE};
    stack_t now;
    if (sigaltstack(NULL, &now) == 0 && now.ss_sp == stack) {
        sigaltstack(&none, NULL);
    }
    free(stack);
}

void gdblood_tape_prepare_stack(gdblood_tape_thread_t *t) {
    pthread_attr_t attributes;
    void *low = NULL;
    size_t size = 0;
    t->stack_low = 1;
    if (pthread_getattr_np(pthread_self(), &attributes) == 0) {
        pthread_attr_getstack(&attributes, &low, &size);
        pthread_attr_destroy(&attributes);
        t->stack_low = (uintptr_t)low;
    }
    stack_t now;
    if (sigaltstack(NULL, &now) == 0 && (now.ss_flags & SS_DISABLE)) {
        const stack_t own = {.ss_sp = malloc(SIGNAL_STACK_BYTES), .ss_size = SIGNAL_STACK_BYTES};
        if (own.ss_sp && sigaltstack(&own, NULL) == 0) {
            if (!t->plays) {
                pthread_setspecific(g_signal_stacks, own.ss_sp);
            }
        } else {
            free(own.ss_sp);
        }
    }
}

static void note_overflow(const siginfo_t *info) {
    const gdblood_tape_thread_t *t = &gdblood_tape_this;
    if (!t->depth || !gdblood_tape_is_overflow(t, (uintptr_t)info->si_addr)) {
        return;
    }
    static const char text[] = "gdblood: the stack overflowed: a function calls itself without an end. "
        "`gdblood replay` says which one, with the tape ";
    atomic_store(&g_tape.head->stack_room, gdblood_tape_twice((uint32_t)(t->event_at - t->stack_low)));
    atomic_store(&g_tape.head->overflowed, gdblood_tape_twice(t->number));
    ssize_t ignored = write(STDERR_FILENO, text, sizeof(text) - 1);
    ignored = write(STDERR_FILENO, g_tape.path, strlen(g_tape.path));
    ignored = write(STDERR_FILENO, "\n", 1);
    (void)ignored;
}

static void pass_on(const struct sigaction *before, int number, siginfo_t *info, void *context) {
    if (before->sa_flags & SA_SIGINFO) {
        before->sa_sigaction(number, info, context);
    } else if (before->sa_handler == SIG_DFL || before->sa_handler == SIG_IGN) {
        // The same fault comes again, and ends the game.
        signal(number, SIG_DFL);
    } else {
        before->sa_handler(number);
    }
}

// Two functions, so that whoever came in between can pass a fault on to the first without being asked again.
static void on_fault(int number, siginfo_t *info, void *context) {
    note_overflow(info);
    pass_on(number == SIGBUS ? &g_first.before_bus : &g_first.before_segv, number, info, context);
}

static void on_fault_again(int number, siginfo_t *info, void *context) {
    note_overflow(info);
    pass_on(number == SIGBUS ? &g_again.before_bus : &g_again.before_segv, number, info, context);
}

static void handle_faults(before_t *before, void (*handler)(int, siginfo_t *, void *)) {
    struct sigaction ours;
    memset(&ours, 0, sizeof(ours));
    ours.sa_sigaction = handler;
    static const int numbers[] = {SIGSEGV, SIGBUS};
    struct sigaction *const all[] = {&before->before_segv, &before->before_bus};
    for (int i = 0; i < 2; ++i) {
        // As whoever was there before wants to be called: .NET turns some of these into exceptions.
        sigaction(numbers[i], NULL, all[i]);
        ours.sa_mask = all[i]->sa_mask;
        ours.sa_flags = SA_SIGINFO | SA_ONSTACK | (all[i]->sa_flags & (SA_NODEFER | SA_RESTART));
        sigaction(numbers[i], &ours, NULL);
    }
}

static void watch_for_overflow(void) {
    g_tape.watches = pthread_key_create(&g_signal_stacks, free_signal_stack) == 0;
    if (g_tape.watches) {
        handle_faults(&g_first, on_fault);
    }
}

// Godot starts .NET after it has loaded this library. For .NET a stack overflow is the end, and it tells nobody. So
// this handler has to be in front of that one too, by the time an event runs.
static void watch_again(void) {
    struct sigaction now;
    pthread_mutex_lock(&g_tape.lock);
    if (g_tape.watches && !g_tape.watches_again && sigaction(SIGSEGV, NULL, &now) == 0 &&
        !((now.sa_flags & SA_SIGINFO) && now.sa_sigaction == on_fault)) {
        g_tape.watches_again = 1;
        handle_faults(&g_again, on_fault_again);
    }
    pthread_mutex_unlock(&g_tape.lock);
}

static void enter_outer_event(gdblood_tape_thread_t *t, int32_t event) {
    if (!t->stack_low) {
        gdblood_tape_prepare_stack(t);
        watch_again();
    }
    t->event_at = (uintptr_t)__builtin_frame_address(0);
    // On the main thread and between two events is the one moment when every object can be looked at.
    if (event == GDBLOOD_EVENT_CALL && g_tape.host.is_quiet() && is_segment_over()) {
        atomic_store(&g_tape.holds, 1);
        if (atomic_load(&g_tape.running) == 0) {
            t->paused++;
            begin_segment();
            t->paused--;
        }
        atomic_store(&g_tape.holds, 0);
    }
    for (;;) {
        atomic_fetch_add(&g_tape.running, 1);
        if (!atomic_load(&g_tape.holds)) {
            break;
        }
        atomic_fetch_sub(&g_tape.running, 1);
        while (atomic_load(&g_tape.holds)) {
            sched_yield();
        }
    }
    const uint32_t segment = atomic_load(&g_tape.segment);
    if (t->segment != segment || !t->piece) {
        t->piece = NULL;
        take_piece(t, segment);
    }
}

int64_t gdblood_tape_dispatch(int32_t event, int64_t class_id, int64_t member, uint64_t instance, uint64_t object) {
    gdblood_tape_thread_t *t = &gdblood_tape_this;
    const uint8_t is_outer = t->depth == 0;
    const uint8_t kind = kind_of(event);
    if (t->paused || !kind || (is_outer && !atomic_load_explicit(&g_tape.on, memory_order_relaxed))) {
        gdblood_tape_pause();
        int64_t result = gdblood_dispatch(event, class_id, member, instance, object);
        gdblood_tape_resume();
        return result;
    }
    const uint8_t outer = is_outer ? GDBLOOD_TAPE_OUTER : 0;
    if (is_outer) {
        enter_outer_event(t, event);
    }
    const uint16_t class_number = (uint16_t)class_id;
    const int32_t member_number = (int32_t)member;
    write_letter(t, GDBLOOD_TAPE_RECORD_EVENT, outer);
    write_bytes(t, &kind, sizeof(kind));
    write_bytes(t, &class_number, sizeof(class_number));
    write_bytes(t, &member_number, sizeof(member_number));
    write_bytes(t, &object, sizeof(object));
    if (is_outer) {
        const uint64_t begin = atomic_fetch_add(&g_tape.head->stamp, 1) + 1;
        write_bytes(t, &begin, sizeof(begin));
        t->seen_end = atomic_load(&g_tape.last_end);
    }
    // Other threads run events of the same object meanwhile, and only the main one tells of jobs.
    if (kind == GDBLOOD_TAPE_RUNS && t->tells_of_job && object == g_tape.job.object_id) {
        write_job(t);
    }
    finish_record(t);

    t->depth++;
    const int64_t result = gdblood_dispatch(event, class_id, member, instance, object);
    t->depth--;

    const uint8_t trapped = blood_cdylib_last_trap && blood_last_trap_msg && blood_cdylib_last_trap() != 0;
    if (kind == GDBLOOD_TAPE_CREATES || kind == GDBLOOD_TAPE_FREES) {
        pthread_mutex_lock(&g_tape.lock);
        if (kind == GDBLOOD_TAPE_FREES) {
            gdblood_tape_drop(&g_tape.objects, object);
        } else if (result && !trapped) {
            gdblood_tape_add(&g_tape.objects, (gdblood_tape_live_t){object, (uint64_t)result, class_id});
        }
        pthread_mutex_unlock(&g_tape.lock);
    }
    // Where a new state is means nothing in another run.
    const int64_t told = kind == GDBLOOD_TAPE_CREATES ? result != 0 : result;
    t->trapped = trapped;
    write_letter(t, GDBLOOD_TAPE_RECORD_RESULT, outer);
    write_bytes(t, &trapped, sizeof(trapped));
    write_bytes(t, &told, sizeof(told));
    if (trapped) {
        const char *text = blood_last_trap_msg();
        const uint32_t len = (uint32_t)strlen(text);
        write_bytes(t, &len, sizeof(len));
        write_bytes(t, text, len);
    }
    if (is_outer) {
        const uint64_t end = atomic_fetch_add(&g_tape.head->stamp, 1) + 1;
        write_bytes(t, &end, sizeof(end));
        finish_record(t);
        uint64_t last = atomic_load(&g_tape.last_end);
        while (last < end && !atomic_compare_exchange_weak(&g_tape.last_end, &last, end)) {
        }
        atomic_fetch_sub(&g_tape.running, 1);
    } else {
        finish_record(t);
    }
    return result;
}

void gdblood_tape_explain_trap(const char *message) {
    gdblood_tape_thread_t *t = &gdblood_tape_this;
    if (!t->trapped || t->paused || !message) {
        return;
    }
    t->trapped = 0;
    if (strcmp(message, blood_last_trap_msg()) != 0) {
        write_letter(t, GDBLOOD_TAPE_RECORD_EXPLANATION, 0);
        gdblood_tape_answer_bytes(t, (void *)(uintptr_t)message, strlen(message));
        finish_record(t);
    }
}

// ---------------------------------------------------------------------------
// Beginning and end
// ---------------------------------------------------------------------------

static int compare_names(const void *a, const void *b) { return strcmp((const char *)a, (const char *)b); }

// Deletes all but the last tapes in `folder`, whose names sort by time.
static void delete_old_tapes(const char *folder) {
    enum { MOST_LISTED = 256, NAME_BYTES = 64 };
    char names[MOST_LISTED][NAME_BYTES];
    size_t count = 0;
    DIR *listed = opendir(folder);
    for (struct dirent *entry; listed && count < MOST_LISTED && (entry = readdir(listed));) {
        const size_t len = strlen(entry->d_name);
        if (len > strlen(TAPE_SUFFIX) && len < NAME_BYTES && entry->d_name[0] >= '0' && entry->d_name[0] <= '9' &&
            strcmp(entry->d_name + len - strlen(TAPE_SUFFIX), TAPE_SUFFIX) == 0) {
            strcpy(names[count++], entry->d_name);
        }
    }
    if (listed) {
        closedir(listed);
    }
    qsort(names, count, sizeof(names[0]), compare_names);
    for (size_t i = 0; i + KEPT_TAPES <= count; ++i) {
        char path[4096 + NAME_BYTES + 1];
        snprintf(path, sizeof(path), "%s/%s", folder, names[i]);
        unlink(path);
    }
}

// Nobody but the player can read the file.
static uint8_t open_file(const char *folder) {
    const char *wanted = getenv("GDBLOOD_RECORD");
    if (wanted && *wanted) {
        snprintf(g_tape.path, sizeof(g_tape.path), "%s", wanted);
        g_tape.file = open(g_tape.path, O_RDWR | O_CREAT | O_TRUNC | O_CLOEXEC, 0600);
        return g_tape.file >= 0;
    }
    if (!folder || !*folder) {
        return 0;
    }
    char tapes[4000];
    snprintf(tapes, sizeof(tapes), "%s/tapes", folder);
    mkdir(folder, 0700);
    mkdir(tapes, 0700);
    delete_old_tapes(tapes);
    time_t now = time(NULL);
    struct tm local;
    char when[32];
    localtime_r(&now, &local);
    strftime(when, sizeof(when), "%Y-%m-%d_%H-%M-%S", &local);
    for (int i = 1; i < 100 && g_tape.file < 0; ++i) {
        char again[8] = "";
        if (i > 1) {
            snprintf(again, sizeof(again), "_%d", i);
        }
        snprintf(g_tape.path, sizeof(g_tape.path), "%s/%s%s" TAPE_SUFFIX, tapes, when, again);
        g_tape.file = open(g_tape.path, O_RDWR | O_CREAT | O_EXCL | O_CLOEXEC, 0600);
    }
    return g_tape.file >= 0;
}

static void write_line(gdblood_tape_thread_t *t, const char *line) { write_bytes(t, line, strlen(line)); }

// The numbers of classes and members change whenever one is added, so a tape says what they mean.
static void write_names(gdblood_tape_thread_t *t, const char *game, const char *godot) {
    char line[1024];
    time_t now = time(NULL);
    struct tm local;
    char when[32];
    localtime_r(&now, &local);
    strftime(when, sizeof(when), "%Y-%m-%d %H:%M:%S", &local);
    snprintf(line, sizeof(line), "game\t%s\ngodot\t%s\nbegan\t%s\n", game, godot, when);
    write_line(t, line);
    for (int64_t class_id = 1; class_id < GDBLOOD_MAX_CLASSES; ++class_id) {
        const char *class_name = g_tape.host.class_name(class_id);
        if (!class_name) {
            continue;
        }
        snprintf(line, sizeof(line), "class\t%lld\t%s\n", (long long)class_id, class_name);
        write_line(t, line);
        for (int sign = 1; sign >= -1; sign -= 2) {
            char *name;
            for (int64_t i = 1; (name = g_tape.host.describe(class_id, sign * i)); ++i) {
                snprintf(line, sizeof(line), "member\t%lld\t%lld\t%s\n", (long long)class_id, (long long)(sign * i), name);
                write_line(t, line);
                free(name);
            }
        }
    }
    finish_record(t);
}

void gdblood_tape_start(const gdblood_tape_host_t *host, const char *folder, const char *game, const char *godot) {
    const char *wanted = getenv("GDBLOOD_RECORD");
    if (g_tape.file >= 0 || (wanted && strcmp(wanted, "0") == 0)) {
        return;
    }
    g_tape.host = *host;
    struct stat file;
    uint8_t *first = NULL;
    if (open_file(folder) && fstat(g_tape.file, &file) == 0 && S_ISREG(file.st_mode)) {
        first = map_piece(0, 1);
    }
    if (!first) {
        char text[4400];
        snprintf(text, sizeof(text), "there is no tape of this game, because the file %s cannot be written", g_tape.path);
        host->report(text);
        return;
    }
    snprintf((char *)first, GDBLOOD_TAPE_TEXT_BYTES,
        "gdblood tape\n\n"
        "What the Blood code of the game \"%s\" was told by Godot in its last minutes, for its author to\n"
        "find a mistake with `gdblood replay FILE`.\n\n"
        "It holds what the game's own code asked for and was sent: keys, the text that was typed into the game, names\n"
        "and paths of files, and the values of the game's objects. It is not encrypted. gdblood sent it nowhere and never\n"
        "will. Whoever has the file can read all of this, so look at it before you give it to someone. You can delete it.\n",
        game);
    g_tape.head = (gdblood_tape_head_t *)(first + GDBLOOD_TAPE_TEXT_BYTES);
    g_tape.head->version = GDBLOOD_TAPE_VERSION;
    atomic_store(&g_tape.head->first_segment, gdblood_tape_twice(1));
    g_tape.piece_count = 1;
    atomic_store(&g_tape.segment, 1);
    const char *events = getenv("GDBLOOD_RECORD_SEGMENT_EVENTS");
    g_tape.events_wanted = events ? strtoull(events, NULL, 10) : 0;
    g_tape.segment_began_ns = now_ns();
    const char *pieces = getenv("GDBLOOD_RECORD_PIECES");
    g_tape.most_pieces = pieces ? (uint32_t)strtoul(pieces, NULL, 10) : g_tape.most_pieces;
    watch_for_overflow();

    gdblood_tape_thread_t *t = &gdblood_tape_this;
    atomic_store(&g_tape.on, 1);
    if (!take_piece(t, GDBLOOD_TAPE_NAMES)) {
        return;
    }
    write_names(t, game, godot);
    t->piece = NULL;
    // Last: without it the file is not a tape yet.
    g_tape.head->magic = GDBLOOD_TAPE_MAGIC;
    char text[4400];
    snprintf(text, sizeof(text), "gdblood: this debug build keeps a tape of its last minutes in %s", g_tape.path);
    gdblood_sys_print((const uint8_t *)text, strlen(text));
}

void gdblood_tape_stop(void) {
    if (atomic_exchange(&g_tape.on, 0)) {
        atomic_store(&g_tape.head->closed, gdblood_tape_twice(1));
    }
}

uint8_t gdblood_sys_library_init(void *get_proc_address, void *library, void *r_initialization) {
    const char *played = getenv("GDBLOOD_REPLAY");
    if (played) {
        const int status = gdblood_tape_play(played);
        fflush(stdout);
        _Exit(status);
    }
    return real_gdblood_sys_library_init(get_proc_address, library, r_initialization);
}

#else

typedef int gdblood_call_tape_is_left_out_t;

#endif
