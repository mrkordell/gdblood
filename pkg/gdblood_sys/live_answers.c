// Copyright 2026 gdblood authors.
// How a game that `gdblood watch` started hears of changes, and says what became of them.
//
// `GDBLOOD_LIVE` names the file for the answers, and `GDBLOOD_LIVE_LIBRARY` the library that gives them, since a
// project can have several extensions and `watch` builds one. Everything else lies beside the answers.

#ifdef __linux__
#define _GNU_SOURCE
#endif

#include "gdextension_dispatch.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#ifndef __linux__

void gdblood_answers_begin(void) {}

#else

static char g_answer_path[4096];

// `watch` compares this with the library that is there now, whoever made that.
static void gdblood_say_what_runs(void) {
    char path[4200];
    char next[4200];
    snprintf(path, sizeof(path), "%s-running", g_answer_path);
    snprintf(next, sizeof(next), "%s-running.next", g_answer_path);
    FILE *out = fopen(next, "w");
    if (out) {
        fprintf(out, "%llu\n", (unsigned long long)gdblood_running_file());
        fclose(out);
        rename(next, path);
    }
}

void gdblood_answers_begin(void) {
    const char *path = getenv("GDBLOOD_LIVE");
    const char *wanted = getenv("GDBLOOD_LIVE_LIBRARY");
    struct stat file;
    struct stat ours;
    if (!path || !path[0] || strlen(path) >= sizeof(g_answer_path) || !gdblood_first_build_path()[0] || !wanted ||
        stat(wanted, &file) != 0 || stat(gdblood_first_build_path(), &ours) != 0 || file.st_ino != ours.st_ino ||
        file.st_dev != ours.st_dev) {
        return;
    }
    strcpy(g_answer_path, path);
    // A second game that this one starts would answer in its place.
    unsetenv("GDBLOOD_LIVE");
    unsetenv("GDBLOOD_LIVE_LIBRARY");
    gdblood_resources_begin();
    gdblood_say_what_runs();
}

uint8_t gdblood_live_file(const char *suffix, char *path, size_t capacity, struct stat *out) {
    snprintf(path, capacity, "%s%s", g_answer_path, suffix);
    return stat(path, out) == 0;
}

uint8_t gdblood_is_same_state(const struct stat *a, const struct stat *b) {
    return a->st_ino == b->st_ino && a->st_size == b->st_size && a->st_ctim.tv_sec == b->st_ctim.tv_sec &&
        a->st_ctim.tv_nsec == b->st_ctim.tv_nsec;
}

void gdblood_answer(const struct stat *file, const char *verdict, const char *detail) {
    char path[4200];
    snprintf(path, sizeof(path), "%s.next", g_answer_path);
    FILE *out = fopen(path, "w");
    if (out) {
        fprintf(out, "%llu %s %s\n", (unsigned long long)file->st_ino, verdict, detail);
        fclose(out);
        rename(path, g_answer_path);
    }
}

#endif
