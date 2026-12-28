// Copyright 2026 gdblood authors.
// The tape: everything Blood hears from Godot, written down so that the same can be played again without
// Godot (docs/REPLAY.md).
//
// Blood keeps no state that Godot does not cause. It is only ever called through the export `gdblood_dispatch`, and
// asks for everything else through the `gdblood_sys_*` functions, which its effects declare. So a tape has each
// event, and in it each call with what it was answered. Playing calls the same events, checks that Blood asks the
// same, and answers from the tape.
//
// All of this is only compiled with GDBLOOD_RECORDER. Without it the wrappers do not exist and Blood
// calls the C layer directly.

#ifndef GDBLOOD_SYS_CALL_TAPE_H_
#define GDBLOOD_SYS_CALL_TAPE_H_

#include <stddef.h>
#include <stdint.h>

#include "generated/call_tape_calls.h"

// A letter for each value of a call: b u8, i i32, u u32, l i64, q u64, f float, d double, p pointer, m a method of
// Godot's, o object id, h the state of a Blood object, H a hash that only Godot cares about. After a size in bytes:
// T text, M the name of the method that is called, X bytes, I i32, L i64, Q u64, F floats, D doubles.
typedef struct {
    const char *name;
    const char *takes;
    const char *answers;
} gdblood_tape_call_t;
extern const gdblood_tape_call_t gdblood_tape_calls[GDBLOOD_TAPE_CALL_COUNT];

// What is longer in a call is on the tape as its beginning and a hash.
#define GDBLOOD_TAPE_LONG_BYTES 256u
// So this is enough for what any call takes.
#define GDBLOOD_TAPE_MOST_TAKEN 2048u

// A thread that runs a recorded or a played event.
typedef struct {
    uint32_t depth;   // Events that run inside each other.
    uint32_t paused;  // Above 0 while Blood is asked for something that is no part of the game.
    uint8_t plays;
    uint8_t tells_of_job;  // The next event of its object is the handler of a job.
    uint8_t trapped;  // The last event that was recorded, if nothing says why yet.
    // The call that is being put together.
    uint16_t call;
    uint8_t takes[GDBLOOD_TAPE_MOST_TAKEN];
    size_t takes_len;
    // Between two calls of `gdblood_tape_catch`: what Blood handed over.
    uint8_t catches;
    uint8_t *caught;
    uint32_t caught_len;
    // The lowest address of its stack, once the thread has another one for the handler of a stack overflow.
    uintptr_t stack_low;
    uintptr_t event_at;  // Where on the stack its outer event began.
    // Recording: the piece of the file this thread writes to, and the last end of another thread's event it knows of.
    uint8_t *piece;
    uint32_t piece_at;
    uint32_t piece_sum;
    uint32_t piece_number;
    uint32_t segment;
    uint32_t part;
    uint32_t number;
    uint64_t seen_end;
} gdblood_tape_thread_t;

extern _Thread_local gdblood_tape_thread_t gdblood_tape_this;

// Whether the call that Blood is making belongs to an event of the tape.
static inline gdblood_tape_thread_t *gdblood_tape_on(void) {
    gdblood_tape_thread_t *t = &gdblood_tape_this;
    return t->depth && !t->paused ? t : NULL;
}

// Whether a fault at `at` is that of a stack that is full. The kernel keeps a gap below it, and a large frame can
// reach far into it.
static inline uint8_t gdblood_tape_is_overflow(const gdblood_tape_thread_t *t, uintptr_t at) {
    return t->stack_low > 1 && at < t->stack_low + 64 * 1024 && at + 2 * 1024 * 1024 > t->stack_low;
}

// The steps of a wrapper. `ask` says whether the real function has to run.
void gdblood_tape_call(gdblood_tape_thread_t *t, uint16_t call);
void gdblood_tape_value(gdblood_tape_thread_t *t, const void *value, size_t size);
void gdblood_tape_bytes(gdblood_tape_thread_t *t, const void *bytes, size_t size);
uint8_t gdblood_tape_ask(gdblood_tape_thread_t *t);
void gdblood_tape_answers(gdblood_tape_thread_t *t);
void gdblood_tape_answer(gdblood_tape_thread_t *t, void *value, size_t size);
void gdblood_tape_answer_bytes(gdblood_tape_thread_t *t, void *bytes, size_t size);
// On the tape there is only whether the object has a state. Where that is differs in every run.
void gdblood_tape_answer_handle(gdblood_tape_thread_t *t, uint64_t object_id, uint64_t *handle);
void gdblood_tape_answered(gdblood_tape_thread_t *t);
// An edit of an object begins, which others then wait for, or it is done.
void gdblood_tape_edit(gdblood_tape_thread_t *t, uint8_t begins);
// While playing: how to call the pointer that Godot found a method under, and a loss that Blood reports.
void gdblood_tape_name_method(
    gdblood_tape_thread_t *t, const void *method, const uint8_t *class_name, size_t class_len, const uint8_t *name, size_t len);
void gdblood_tape_note(const uint8_t *utf8, size_t len);

// Everything that a tape holds: the records, and below them the numbers in its head. `gdblood replay` only says that all
// is as in the recording if it used every record of each kind (`use` in call_tape_player.c). What it did with each value
// is said here, as a mark:
//   =  compared, or refused if it is not what it has to be: a change of it never goes unnoticed
//   <  given to Blood, or used to put the events in order. With another value Blood may do the same: another function can make
//      the same calls
//   ?  only told to the author
// scripts/tape_records_test.py reads these lists, changes each value on real tapes, and fails if the replay does not
// do what the mark says. It also fails if no tape has a record. So a new one cannot be forgotten.
//
//   RECORD(letter, KIND, "what the author calls them", "name type mark[ if condition]; ...")
// Types: b u8, h u16, i i32, u u32, l i64, q u64, T a length and bytes, and * what the numbered call takes or answers.
//
// E  an event begins: what happens, to which object. Then the calls that its code makes
// C  a call, A  what it is answered. An event can come between them
// J  after the E of the handler that is told that this background job ended. The job itself is not on the tape
// I  what the job that the next call starts gets: 0 cannot be saved, 1 all of it, 2 hashes, of all and of its parts
// T  events of other threads up to this one have ended by now
// H  the edit of an object begins, G  it is done
// R  the event before it ended
// X  what its trap means, where Blood's own words do not say it. The function in those is then gdblood's, and not compared
// O  how an object was when the segment began, up to Z. The first segment has none
//
// An object goes by the number that Godot gave it, which no other object ever gets. How gdblood keeps its state is
// not on the tape, so that this can change.
#define GDBLOOD_TAPE_RECORDS(RECORD) \
    RECORD('E', EVENT, "events", "what b <; class h <; member i <; object q <; begin q = if outer") \
    RECORD('C', CALL, "calls", "call h =; takes * =") \
    RECORD('A', ANSWER, "answers", "answers * <") \
    RECORD('J', JOB, "ends of jobs", \
        "name T =; function q =; box q <; problem T ?; has_result b =; result T < if has_result") \
    RECORD('I', INPUT, "inputs of jobs", \
        "kind b =; all T = if kind 1; len u = if kind 2; hash q = if kind 2; hashes T = if kind 2") \
    RECORD('T', OTHERS_ENDED, "marks of other threads", "end q <") \
    RECORD('H', EDIT_BEGINS, "beginnings of edits", "when q =") \
    RECORD('G', EDIT_ENDS, "ends of edits", "when q =") \
    RECORD('R', RESULT, "results", "trapped b =; result l =; trap T = if trapped; end q = if outer") \
    RECORD('X', EXPLANATION, "explanations of traps", "text T =") \
    RECORD('O', OBJECT, "states of objects", "class h =; object q =; fields T =") \
    RECORD('Z', SNAPSHOT, "beginnings of minutes", "stamp q =")

typedef enum {
#define GDBLOOD_TAPE_LETTER(letter, kind, name, values) GDBLOOD_TAPE_RECORD_##kind = letter,
    GDBLOOD_TAPE_RECORDS(GDBLOOD_TAPE_LETTER)
#undef GDBLOOD_TAPE_LETTER
} gdblood_tape_record_t;

#define GDBLOOD_TAPE_OUTER 0x80  // Added to E and R of an event that is in no other.

// What happens in an event. The numbers of GDBLOOD_EVENT_* may change.
enum {
    GDBLOOD_TAPE_CREATES = 1,
    GDBLOOD_TAPE_FREES = 2,
    GDBLOOD_TAPE_RUNS = 3,
    GDBLOOD_TAPE_RECOVERS = 4,
};

// The Blood objects that are alive, by Godot's number: where their state is now, and their class.
typedef struct {
    uint64_t object_id;
    uint64_t handle;
    int64_t class_id;
} gdblood_tape_live_t;

typedef struct {
    gdblood_tape_live_t *items;  // Open addressing; one without a number is free.
    size_t capacity;
    size_t count;
} gdblood_tape_objects_t;

gdblood_tape_live_t *gdblood_tape_find(const gdblood_tape_objects_t *objects, uint64_t object_id);
void gdblood_tape_add(gdblood_tape_objects_t *objects, gdblood_tape_live_t live);
void gdblood_tape_drop(gdblood_tape_objects_t *objects, uint64_t object_id);

// The file is in pieces of this size. The first says what the file is. A piece belongs to a thread and to a
// segment, of which the oldest is given up when there are enough: each begins with all objects as they were.
#define GDBLOOD_TAPE_PIECE_BYTES (256u * 1024u)
#define GDBLOOD_TAPE_TEXT_BYTES 4096u
#define GDBLOOD_TAPE_MAGIC 0x32706174646f6c62ULL  // "blodtap2"
#define GDBLOOD_TAPE_NAMES 0xffffffffu  // The segment with the names of classes and functions, which is never given up.

// The numbers in the head of the file, with marks as above. All but `stamp` are written with gdblood_tape_twice, or are
// still 0.
//   first_segment  the oldest that is whole
//   closed         1: the game ended by itself
//   ended          why the tape ends before the game did, one of GDBLOOD_TAPE_ENDED_*
//   overflowed     the thread whose stack overflowed, which ended the game
//   stack_room     how many bytes that thread had left when its outer event began
//   stamp          the last one. Beginnings and ends of events and of edits have one each, so none can go missing unseen
#define GDBLOOD_TAPE_HEAD(NUMBER) \
    NUMBER(first_segment, "=") \
    NUMBER(closed, "?") \
    NUMBER(ended, "=") \
    NUMBER(overflowed, "=") \
    NUMBER(stack_room, "<") \
    NUMBER(stamp, "=")

typedef struct {
    uint64_t magic;
    uint32_t version;
    uint32_t reserved;
#define GDBLOOD_TAPE_NUMBER(name, mark) _Atomic uint64_t name;
    GDBLOOD_TAPE_HEAD(GDBLOOD_TAPE_NUMBER)
#undef GDBLOOD_TAPE_NUMBER
} gdblood_tape_head_t;  // After GDBLOOD_TAPE_TEXT_BYTES of text for whoever opens the file.

// The first words of the lines of GDBLOOD_TAPE_NAMES, with marks as above. A class or a member that no event of the tape
// is of can have any name.
#define GDBLOOD_TAPE_LINES(LINE) LINE(game, "?") LINE(godot, "?") LINE(began, "?") LINE(class, "<") LINE(member, "<")

// With its complement above it, so that a damaged number is noticed.
static inline uint64_t gdblood_tape_twice(uint32_t value) { return (uint64_t)~value << 32 | value; }

enum {
    GDBLOOD_TAPE_ENDED_NO_ROOM = 1,
    GDBLOOD_TAPE_ENDED_FULL = 2,
};

typedef struct {
    _Atomic uint32_t segment;  // 0 while nobody has the piece.
    uint32_t thread;
    uint32_t part;
    uint32_t reserved;
    // How many bytes are used, with this, and above that their checksum. One store, which a crash cannot cut in two.
    _Atomic uint64_t used_and_sum;
} gdblood_tape_piece_t;

static inline uint32_t gdblood_tape_sum(uint32_t sum, const void *bytes, size_t size) {
    for (const uint8_t *at = (const uint8_t *)bytes, *end = at + size; at < end; ++at) {
        sum = (sum ^ *at) * 16777619u;
    }
    return sum;
}

// The checksum of a piece without content.
static inline uint32_t gdblood_tape_first_sum(const gdblood_tape_piece_t *piece, uint32_t segment) {
    const uint32_t head[3] = {segment, piece->thread, piece->part};
    return gdblood_tape_sum(2166136261u, head, sizeof(head));
}

// For gdextension_dispatch.c.
typedef struct {
    // Has Blood call gdblood_sys_snapshot_state for an object.
    void (*ask_state)(int64_t class_id, uint64_t handle, uint64_t object_id);
    // The name of a member, which the caller frees, or NULL if there is none.
    char *(*describe)(int64_t class_id, int64_t member);
    const char *(*class_name)(int64_t class_id);
    uint8_t (*is_quiet)(void);  // On Godot's main thread, and not in a reload.
    void (*report)(const char *message);
} gdblood_tape_host_t;

void gdblood_tape_start(const gdblood_tape_host_t *host, const char *folder, const char *game, const char *godot);
void gdblood_tape_stop(void);
// Gives the thread a stack for the handler of a stack overflow.
void gdblood_tape_prepare_stack(gdblood_tape_thread_t *t);
// After an event that trapped.
void gdblood_tape_explain_trap(const char *message);
// Around the call of a job's handler. Without a `box` or in one that is 0 there is no result. It can change the box.
void gdblood_tape_job_ends(uint64_t object_id, const char *name, uint64_t function, uint64_t *box, const char *problem);
void gdblood_tape_job_answered(void);
// A job is about to start with the value in the box `input`, which moves to another box.
void gdblood_tape_job_input(gdblood_tape_thread_t *t, uint64_t function, uint64_t *input, const uint8_t *name, size_t len);
// Has Blood write down the value in a box: `t->caught`, which the caller frees, is NULL if its type cannot be. Returns
// the box that has it now.
uint64_t gdblood_tape_catch(gdblood_tape_thread_t *t, int32_t request, uint64_t function, uint64_t box);
// What is longer is on the tape as a hash.
#define GDBLOOD_TAPE_LONG_INPUT (64u * 1024u)
static inline uint64_t gdblood_tape_hash(const uint8_t *bytes, size_t size) {
    uint64_t hash = 14695981039346656037ULL;
    for (size_t i = 0; i < size; ++i) {
        hash = (hash ^ bytes[i]) * 1099511628211ULL;
    }
    return hash;
}
// A value that Blood wrote, in parts: the fields of a struct with their names as keys, or the elements of a list.
typedef struct {
    const uint8_t *key, *value;
    size_t key_len, value_len;
} gdblood_tape_part_t;
size_t gdblood_tape_value_size(const uint8_t *bytes, size_t len);  // 0 if it is damaged.
uint32_t gdblood_tape_part_count(const uint8_t *bytes, size_t len);
// Begins with an `at` of 0. Answers 0 if the value is damaged.
uint8_t gdblood_tape_next_part(const uint8_t *bytes, size_t len, size_t *at, gdblood_tape_part_t *part);
// Of many parts, this many share a hash.
#define GDBLOOD_TAPE_MOST_HASHES 1024u
static inline uint32_t gdblood_tape_group(uint32_t count) { return count / GDBLOOD_TAPE_MOST_HASHES + 1; }
uint32_t gdblood_tape_part_hashes(const uint8_t *bytes, size_t len, uint64_t *hashes);
// While playing: the job is not run, so nobody else takes its input.
void gdblood_tape_drop_input(gdblood_tape_thread_t *t, uint64_t function, uint64_t input);
// What Blood was asked for: the state of an object, or what a job made.
void gdblood_tape_fields(const uint8_t *fields, size_t len);
// Between these two Blood is asked for something that is no part of the game.
void gdblood_tape_pause(void);
void gdblood_tape_resume(void);

// Between the two files of the tape.
uint8_t gdblood_tape_play_ask(gdblood_tape_thread_t *t);
void gdblood_tape_play_answers(gdblood_tape_thread_t *t);
void gdblood_tape_play_answer(gdblood_tape_thread_t *t, void *value, size_t size);
void gdblood_tape_play_answer_bytes(gdblood_tape_thread_t *t, void *bytes, size_t size);
void gdblood_tape_play_answered(gdblood_tape_thread_t *t);
uint64_t gdblood_tape_play_handle(uint64_t object_id);
void gdblood_tape_play_input(gdblood_tape_thread_t *t, uint64_t function, uint64_t *input, const uint8_t *name, size_t len);
void gdblood_tape_play_edited(void);
void gdblood_tape_play_dropped(void);
uint64_t gdblood_tape_play_object(void);
int64_t gdblood_tape_play_fields(uint8_t *out, size_t max_len);
int gdblood_tape_play(const char *path);

#endif  // GDBLOOD_SYS_CALL_TAPE_H_
