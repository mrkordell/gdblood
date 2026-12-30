// Contract between a game's Blood extension library and the lightweight C script host.
#ifndef GDBLOOD_SCRIPT_BEHAVIOUR_H
#define GDBLOOD_SCRIPT_BEHAVIOUR_H

#include <stdint.h>

// Increment whenever the struct layout or semantics change.
#define GDBLOOD_SCRIPT_VERSION 2
#define GDBLOOD_SCRIPT_META "gdblood_script_behaviour"
#define GDBLOOD_SCRIPT_GEN_META "gdblood_script_generation"
#define GDBLOOD_SCRIPT_UNLOAD_META "gdblood_script_on_unload"

typedef void (*gdblood_script_on_unload_fn)(uint64_t generation);

enum {
    GDBLOOD_SCRIPT_METHOD = 0,
    GDBLOOD_SCRIPT_SETTER = 1,
    GDBLOOD_SCRIPT_GETTER = 2,
};

typedef struct {
    int64_t version;
    uint64_t generation;
    int64_t (*find_class)(const char *name);  // 0 if there is none.
    const char *(*base_of)(int64_t class_id);
    int64_t (*find_member)(int64_t class_id, const char *name, int32_t kind);  // 0 if there is none.
    void *(*attach)(int64_t class_id, void *object);
    void (*detach)(void *instance, void *object);
    // Variants in and out. Returns a GDExtensionCallErrorType.
    int32_t (*call)(
        void *instance,
        int64_t member,
        const void *const *args,
        int64_t count,
        void *ret,
        int32_t *argument,
        int32_t *expected);
    void (*notification)(void *instance, int32_t what, uint8_t reversed);
} gdblood_script_behaviour_t;

#endif
