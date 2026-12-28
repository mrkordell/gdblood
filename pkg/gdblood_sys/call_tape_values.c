// Copyright 2026 gdblood authors.
// Finds its way in a value that Blood wrote for a tape (put_variant in state_snapshot.blood), for the inputs of
// background jobs: a long one is on the tape as the hashes of its parts, and a replay names the part that differs.

#ifdef GDBLOOD_RECORDER

#include "call_tape.h"

#include <string.h>

// The numbers of Godot's types.
enum { TEXT = 4, STRING_NAME = 21, NODE_PATH = 22, CALLABLE = 25, SIGNAL = 26, DICTIONARY = 27, ARRAY = 28, TEXTS = 34 };

// What is deeper than this is taken for damaged.
#define MOST_DEPTH 1000

static uint32_t count_at(const uint8_t *bytes) {
    uint32_t count;
    memcpy(&count, bytes, sizeof(count));
    return count;
}

static size_t size_of(const uint8_t *bytes, size_t len, int depth) {
    // Bytes after the tag, and for the packed arrays of each element.
    static const uint8_t fixed[] = {0, 1, 8, 8, 0, 8, 8, 16, 16, 12, 12, 24, 16, 16, 16, 16, 24, 36, 48, 64, 16, 0, 0, 8, 8};
    static const uint8_t each[] = {1, 4, 8, 4, 8, 0, 8, 12, 16, 16};
    if (len < 1 || depth > MOST_DEPTH || bytes[0] >= 29 + sizeof(each)) {
        return 0;
    }
    const uint8_t tag = bytes[0];
    size_t at = 1;
    if (tag < sizeof(fixed) && tag != TEXT && tag != STRING_NAME && tag != NODE_PATH) {
        at += fixed[tag];
        return at <= len ? at : 0;
    }
    if (tag == CALLABLE || tag == SIGNAL) {
        at += 8;
    }
    if (tag <= SIGNAL) {
        if (at + 4 > len || count_at(bytes + at) > len - at - 4) {
            return 0;
        }
        at += 4 + (size_t)count_at(bytes + at);
        if (tag != CALLABLE) {
            return at;
        }
    }
    if (at + 4 > len) {
        return 0;
    }
    const uint32_t count = count_at(bytes + at);
    at += 4;
    if (tag >= 29 && tag != TEXTS) {
        const uint64_t size = (uint64_t)count * each[tag - 29];
        return size <= len - at ? at + (size_t)size : 0;
    }
    const uint64_t values = tag == DICTIONARY ? 2 * (uint64_t)count : count;
    for (uint64_t i = 0; i < values; ++i) {
        size_t size;
        if (tag == TEXTS) {
            size = at + 4 <= len && count_at(bytes + at) <= len - at - 4 ? 4 + (size_t)count_at(bytes + at) : 0;
        } else {
            size = size_of(bytes + at, len - at, depth + 1);
        }
        if (!size) {
            return 0;
        }
        at += size;
    }
    return at;
}

size_t gdblood_tape_value_size(const uint8_t *bytes, size_t len) { return size_of(bytes, len, 0); }

uint32_t gdblood_tape_part_count(const uint8_t *bytes, size_t len) {
    return len >= 5 && (bytes[0] == DICTIONARY || bytes[0] == ARRAY) ? count_at(bytes + 1) : 0;
}

uint8_t gdblood_tape_next_part(const uint8_t *bytes, size_t len, size_t *at, gdblood_tape_part_t *part) {
    memset(part, 0, sizeof(*part));
    *at = *at ? *at : 5;
    if (bytes[0] == DICTIONARY) {
        part->key = bytes + *at;
        part->key_len = gdblood_tape_value_size(part->key, len - *at);
        *at += part->key_len;
        if (!part->key_len) {
            return 0;
        }
    }
    part->value = bytes + *at;
    part->value_len = gdblood_tape_value_size(part->value, len - *at);
    *at += part->value_len;
    return part->value_len != 0;
}

uint32_t gdblood_tape_part_hashes(const uint8_t *bytes, size_t len, uint64_t *hashes) {
    const uint32_t count = gdblood_tape_part_count(bytes, len);
    const uint32_t group = gdblood_tape_group(count);
    uint32_t used = 0;
    size_t at = 0;
    for (uint32_t i = 0; i < count; ++i) {
        gdblood_tape_part_t part;
        if (!gdblood_tape_next_part(bytes, len, &at, &part)) {
            break;
        }
        const uint64_t before = i % group ? hashes[used - 1] : 0;
        used += i % group == 0;
        const uint64_t both[3] = {before, gdblood_tape_hash(part.key, part.key_len), gdblood_tape_hash(part.value, part.value_len)};
        hashes[used - 1] = gdblood_tape_hash((const uint8_t *)both, sizeof(both));
    }
    return used;
}

#else

typedef int gdblood_call_tape_values_are_left_out_t;

#endif
