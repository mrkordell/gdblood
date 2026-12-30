// The Clang that Blood starts on a Windows PC without Visual Studio: BLOOD_CC names this program, and it starts the Clang of
// llvm-mingw with arguments that fit. It does what ../windows_from_linux_clang.sh does, and says there why. It is a program
// because Windows has no bash, and Blood refuses to start a batch file.
//
// GDBLOOD_LLVM_MINGW names the unpacked llvm-mingw. BLOOD_WIN_DIRECT_LLD has to be 0, or Blood may ask for the libraries of a
// Visual Studio that is there after all, and link with those without asking this program.
//
//   clang -Os -municode gdblood_clang.c -o gdblood-clang.exe     (Blood wants a name that ends in `-clang`)
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define TARGET "--target=x86_64-w64-windows-gnu"

static char **g_out;
static int g_count;

static void *need(void *memory) {
    if (!memory) {
        fputs("gdblood-clang: out of memory\n", stderr);
        exit(1);
    }
    return memory;
}

static void add(const char *before, const char *text) {
    char *both = need(malloc(strlen(before) + strlen(text) + 1));
    g_out[g_count++] = strcat(strcpy(both, before), text);
}

static void add_for_linker(const char *before, const char *text) {
    add("-Xlinker", "");
    add(before, text);
}

static int starts(const char *text, const char *with) { return strncmp(text, with, strlen(with)) == 0; }

static int is_one_of(const char *text, const char *const *list) {
    for (; *list; ++list) {
        if (strcmp(text, *list) == 0) {
            return 1;
        }
    }
    return 0;
}

// `option` is in the words of Microsoft's linker.
static void add_linker_option(const char *option) {
    // What MinGW does anyway, or has no need of. `/PDB:` says where, so `/DEBUG` alone adds nothing.
    static const char *const needless[] = {"/DEBUG", "/MANIFEST:NO", "/INCREMENTAL:NO", NULL};
    if (is_one_of(option, needless) || starts(option, "/pdbaltpath:") || starts(option, "/NODEFAULTLIB:")) {
        return;
    }
    if (strcmp(option, "/Brepro") == 0) {
        add_for_linker("--no-insert-timestamp", "");
    } else if (strcmp(option, "/OPT:REF") == 0) {
        add_for_linker("--gc-sections", "");
    } else if (strcmp(option, "/OPT:SAFEICF") == 0) {
        add_for_linker("--icf=safe", "");
    } else if (strcmp(option, "/DEBUG:NONE") == 0) {
        add_for_linker("--strip-debug", "");
    } else if (starts(option, "/IMPLIB:")) {
        add_for_linker("--out-implib=", option + strlen("/IMPLIB:"));
    } else if (starts(option, "/PDB:")) {
        add_for_linker("--pdb=", option + strlen("/PDB:"));
    } else if (!starts(option, "/OPT:")) {
        // LLD takes any other in its own words.
        add_for_linker("-Xlink=", option);
    }
}

static void translate(int argc, char **argv) {
    int compiles = 0, links = 0, has_code_of_blood = 0;
    for (int i = 1; i < argc; ++i) {
        const size_t length = strlen(argv[i]);
        compiles |= strcmp(argv[i], "-c") == 0 || strcmp(argv[i], "-E") == 0 || strcmp(argv[i], "-S") == 0;
        links |= strcmp(argv[i], "-o") == 0;
        has_code_of_blood |= length > 3 && strcmp(argv[i] + length - 3, ".ll") == 0;
    }
    links = links && !compiles;  // Neither, if Blood asks for the version and the like.
    const int is_ours = compiles ? !has_code_of_blood : links;
    if (is_ours) {
        add(TARGET, "");
    }
    for (int i = 1; i < argc; ++i) {
        // The libraries of Visual Studio. MinGW's driver names its own.
        static const char *const foreign[] = {
            "-mno-incremental-linker-compatible", "-llegacy_stdio_definitions", "-lmsvcrt", "-lucrt", "-lvcruntime", NULL};
        const char *arg = argv[i];
        if (!is_ours) {
            add(arg, "");
        } else if (is_one_of(arg, foreign) || starts(arg, "-fms-runtime-lib=") || starts(arg, "--target=")) {
            continue;
        } else if (starts(arg, "-Wl,/")) {
            add_linker_option(arg + strlen("-Wl,"));
        } else if (strcmp(arg, "-Xlinker") == 0 && i + 1 < argc && argv[i + 1][0] == '/') {
            add_linker_option(argv[++i]);
        } else {
            add(arg, "");
        }
    }
    if (links) {
        add_for_linker("-Xlink=/alternatename:__chkstk=___chkstk_ms", "");
        add_for_linker("-Xlink=/alternatename:_fltused=___chkstk_ms", "");
    }
}

#ifdef _WIN32
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <shellapi.h>

static wchar_t *widen(const char *text) {
    const int size = MultiByteToWideChar(CP_UTF8, 0, text, -1, NULL, 0);
    wchar_t *wide = need(malloc((size_t)size * sizeof(wchar_t)));
    MultiByteToWideChar(CP_UTF8, 0, text, -1, wide, size);
    return wide;
}

static char *narrow(const wchar_t *wide) {
    const int size = WideCharToMultiByte(CP_UTF8, 0, wide, -1, NULL, 0, NULL, NULL);
    char *text = need(malloc((size_t)size));
    WideCharToMultiByte(CP_UTF8, 0, wide, -1, text, size, NULL, NULL);
    return text;
}

// Windows gives a program one line, and the program takes it apart. Backslashes count only in front of a quote.
static char *quote(char *to, const char *arg) {
    size_t backslashes = 0;
    *to++ = '"';
    for (; *arg; ++arg) {
        if (*arg == '"') {
            memset(to, '\\', backslashes + 1);
            to += backslashes + 1;
        }
        backslashes = *arg == '\\' ? backslashes + 1 : 0;
        *to++ = *arg;
    }
    memset(to, '\\', backslashes);
    to += backslashes;
    *to++ = '"';
    *to++ = ' ';
    return to;
}

static int start(char *program) {
    size_t size = 2 * strlen(program) + 4;
    for (int i = 0; i < g_count; ++i) {
        size += 2 * strlen(g_out[i]) + 4;
    }
    char *line = need(malloc(size));
    char *end = quote(line, program);
    for (int i = 0; i < g_count; ++i) {
        end = quote(end, g_out[i]);
    }
    end[-1] = '\0';
    STARTUPINFOW with = {.cb = sizeof(with)};
    PROCESS_INFORMATION clang;
    if (!CreateProcessW(widen(program), widen(line), NULL, NULL, TRUE, 0, NULL, NULL, &with, &clang)) {
        fprintf(stderr, "gdblood-clang: cannot start %s, error %lu\n", program, GetLastError());
        return 1;
    }
    DWORD code = 1;
    WaitForSingleObject(clang.hProcess, INFINITE);
    GetExitCodeProcess(clang.hProcess, &code);
    return (int)code;
}

int wmain(void) {
    int argc = 0;
    wchar_t **wide = need(CommandLineToArgvW(GetCommandLineW(), &argc));
    char **argv = need(calloc((size_t)argc + 1, sizeof(char *)));
    for (int i = 0; i < argc; ++i) {
        argv[i] = narrow(wide[i]);
    }
    const wchar_t *folder = _wgetenv(L"GDBLOOD_LLVM_MINGW");
    const char *mingw = folder ? narrow(folder) : NULL;
    const char *name = "\\bin\\clang.exe";
#else
// For trying it on Linux, where nothing else uses it.
#include <unistd.h>

static int start(char *program) {
    char **argv = need(calloc((size_t)g_count + 2, sizeof(char *)));
    argv[0] = program;
    memcpy(argv + 1, g_out, (size_t)g_count * sizeof(char *));
    execv(program, argv);
    perror(program);
    return 1;
}

int main(int argc, char **argv) {
    const char *mingw = getenv("GDBLOOD_LLVM_MINGW");
    const char *name = "/bin/clang";
#endif
    if (!mingw) {
        fputs("gdblood-clang: set GDBLOOD_LLVM_MINGW to an unpacked llvm-mingw (the ucrt one)\n", stderr);
        return 1;
    }
    // At most two for one, and the ones for the linker.
    g_out = need(calloc(2 * (size_t)argc + 8, sizeof(char *)));
    translate(argc, argv);
    char *program = need(malloc(strlen(mingw) + strlen(name) + 1));
    return start(strcat(strcpy(program, mingw), name));
}
