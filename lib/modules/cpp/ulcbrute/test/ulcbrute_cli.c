// A command-line front end for this library, for the two things the app cannot
// do: run the self-test somewhere a failure is readable, and recover a key from
// a challenge file on a desktop before the Dart side exists.
//
//     cc -O2 -I.. -I../../hardnested ulcbrute_cli.c ../ulcbrute.c
//        ../ulcbrute_selftest.c ../ulc_des.c -lpthread -o ulcbrute_cli
//
//     ulcbrute_cli selftest
//     ulcbrute_cli recover <challenge file> [threads]
//     ulcbrute_cli bench [threads]
//
// Not part of any shipped target and not built by CMake. It parses the
// firmware's challenge file directly - `Challenge 100` down to `Challenge 0`,
// `Chip`, `Wiped pages` - so the file a Flipper writes can be cracked here
// without a phone in the loop, which is how this library was first checked
// against a real card.
//
// Reads a file whose contents came off a device, so every length is checked and
// nothing is sized from the file.
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

#include "ulcbrute.h"

#define LINE_MAX_LEN 256

// One nonce per erase step, keyed by how many pages were zeroed when it was
// taken - the same indexing the challenge file uses.
#define NONCE_SLOTS (ULCBRUTE_SEGMENTS + 1)

static const char *const kNonceKeys[NONCE_SLOTS] = {
    "Challenge 100", // 0 pages erased, key intact
    "Challenge 75",
    "Challenge 50",
    "Challenge 25",
    "Challenge 0", // all four erased; only good for generator detection
};

struct challenges {
    uint8_t nonce[NONCE_SLOTS][ULCBRUTE_NONCE_SIZE];
    bool have[NONCE_SLOTS];
    unsigned wiped;
    bool have_wiped;
};

// Reads "AA BB CC ..." into [out], and fails rather than short-filling.
static bool parse_hex_bytes(const char *text, uint8_t *out, size_t len) {
    size_t n = 0;
    while (*text != '\0' && n < len) {
        while (*text == ' ' || *text == '\t') {
            text++;
        }
        unsigned byte = 0;
        int consumed = 0;
        if (sscanf(text, "%2x%n", &byte, &consumed) != 1 || consumed == 0) {
            return false;
        }
        out[n++] = (uint8_t)byte;
        text += consumed;
    }
    while (*text == ' ' || *text == '\t' || *text == '\r' || *text == '\n') {
        text++;
    }
    return n == len && *text == '\0';
}

static bool load_challenges(const char *path, struct challenges *out) {
    FILE *f = fopen(path, "r");
    if (f == NULL) {
        fprintf(stderr, "cannot open %s\n", path);
        return false;
    }
    memset(out, 0, sizeof(*out));

    char line[LINE_MAX_LEN];
    while (fgets(line, sizeof(line), f) != NULL) {
        char *nl = strpbrk(line, "\r\n");
        if (nl != NULL) {
            *nl = '\0';
        }
        if (line[0] == '#' || line[0] == '\0') {
            continue;
        }
        char *colon = strchr(line, ':');
        if (colon == NULL) {
            continue;
        }
        *colon = '\0';
        const char *key = line;
        const char *value = colon + 1;
        while (*value == ' ') {
            value++;
        }

        if (strcmp(key, "Wiped pages") == 0) {
            out->wiped = (unsigned)strtoul(value, NULL, 10);
            out->have_wiped = true;
            continue;
        }
        for (int i = 0; i < NONCE_SLOTS; i++) {
            if (strcmp(key, kNonceKeys[i]) != 0) {
                continue;
            }
            if (!parse_hex_bytes(value, out->nonce[i], ULCBRUTE_NONCE_SIZE)) {
                fprintf(stderr, "%s: malformed\n", kNonceKeys[i]);
                fclose(f);
                return false;
            }
            out->have[i] = true;
        }
    }
    fclose(f);

    if (!out->have_wiped || out->wiped != ULCBRUTE_SEGMENTS) {
        fprintf(
            stderr,
            "this file records %u erased pages; a full recovery needs %d\n",
            out->wiped,
            ULCBRUTE_SEGMENTS);
        return false;
    }
    for (int i = 0; i < NONCE_SLOTS; i++) {
        if (!out->have[i]) {
            fprintf(stderr, "missing %s\n", kNonceKeys[i]);
            return false;
        }
    }
    return true;
}

// Wall clock, because `clock()` reports CPU time on some of these toolchains
// and process time on others - and a figure that silently multiplies by the
// thread count is worse than no figure when what it is used for is a wait
// estimate.
//
// Guarded the way faaccrack's probe guards its own: clang-cl and MSVC ship no
// `clock_gettime`, so the bare call is the one thing in this file that would
// fail to build there. MinGW has it, hence the `!defined(__MINGW32__)`.
#if defined(_WIN32) && !defined(__MINGW32__)
#include <windows.h>
static double now_seconds(void) {
    return (double)GetTickCount64() / 1000.0;
}
#else
static double now_seconds(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (double)ts.tv_sec + (double)ts.tv_nsec / 1e9;
}
#endif

static void print_key(const uint8_t key[ULCBRUTE_KEY_SIZE]) {
    for (int i = 0; i < ULCBRUTE_KEY_SIZE; i++) {
        printf("%02X", key[i]);
    }
}

static int recover(const char *path, int threads) {
    struct challenges ch;
    if (!load_challenges(path, &ch)) {
        return 1;
    }

    const int lfsr = qunleashed_ulc_detect_lfsr(ch.nonce[ULCBRUTE_SEGMENTS]);
    if (lfsr == ULCBRUTE_LFSR_NONE) {
        fprintf(
            stderr,
            "no known generator behind %s - a genuine card, a chip nobody has\n"
            "catalogued, or a nonce collected wrong\n",
            kNonceKeys[ULCBRUTE_SEGMENTS]);
        return 1;
    }
    printf("generator: %s\n", lfsr == ULCBRUTE_LFSR_ULCG ? "ULCG" : "MIFARE Classic");

    static const int segment_for_wiped[ULCBRUTE_SEGMENTS] = ULCBRUTE_SEGMENT_FOR_WIPED;
    uint8_t key[ULCBRUTE_KEY_SIZE];
    memset(key, 0, sizeof(key));

    // Downwards: the most-erased nonce is the only one with a single unknown
    // segment, and each answer unlocks the one before it.
    for (int wiped = ULCBRUTE_SEGMENTS - 1; wiped >= 0; wiped--) {
        const int segment = segment_for_wiped[wiped];
        printf("%s -> segment %d ... ", kNonceKeys[wiped], segment);
        fflush(stdout);

        struct ulcbrute_progress progress;
        memset(&progress, 0, sizeof(progress));
        const double started = now_seconds();
        const int status = qunleashed_ulc_recover_segment(
            ch.nonce[wiped], key, segment, lfsr, threads, &progress, key);
        const double seconds = now_seconds() - started;

        if (status != ULCBRUTE_OK) {
            printf("failed, status %d after %.1fs\n", status, seconds);
            return 1;
        }
        printf("%02X%02X%02X%02X  (%.1fs, %u threads)\n",
               key[segment * ULCBRUTE_SEGMENT_SIZE],
               key[segment * ULCBRUTE_SEGMENT_SIZE + 1],
               key[segment * ULCBRUTE_SEGMENT_SIZE + 2],
               key[segment * ULCBRUTE_SEGMENT_SIZE + 3],
               seconds,
               progress.threads_started);
    }

    printf("key: ");
    print_key(key);
    printf("\n");
    return 0;
}

// Times a full sweep, which is the figure a wait estimate needs: a recovery
// stops at whichever index the answer sits at, so a lucky run says nothing
// about the worst case.
//
// The nonce is 2TDEA-encrypted garbage, so no candidate can match and the sweep
// runs to the end. Segment 0 for the three-application branch, which is the
// slower of the two - the four real searches are two of each, so the whole job
// is about 3.5 of these and not 4.
static int bench(int threads) {
    static const uint8_t nonce[ULCBRUTE_NONCE_SIZE] = {
        0xDE, 0xAD, 0xBE, 0xEF, 0xDE, 0xAD, 0xBE, 0xEF};
    static const uint8_t base_key[ULCBRUTE_KEY_SIZE] = {0};
    struct ulcbrute_progress progress;
    memset(&progress, 0, sizeof(progress));
    uint8_t out_key[ULCBRUTE_KEY_SIZE];

    printf("sweeping %u candidates on %d threads ... ", ULCBRUTE_CANDIDATES, threads);
    fflush(stdout);
    const double started = now_seconds();
    const int status = qunleashed_ulc_recover_segment(
        nonce, base_key, 0, ULCBRUTE_LFSR_MFC, threads, &progress, out_key);
    const double seconds = now_seconds() - started;

    if (status != ULCBRUTE_NOT_FOUND) {
        printf("unexpected status %d\n", status);
        return 1;
    }
    printf(
        "%.1fs, %.1fM candidates/s, %u threads started\n",
        seconds,
        (double)ULCBRUTE_CANDIDATES / seconds / 1e6,
        progress.threads_started);
    printf("a four-segment recovery is about %.0fs at this rate\n", seconds * 3.5);
    return 0;
}

int main(int argc, char **argv) {
    if (argc >= 2 && strcmp(argv[1], "selftest") == 0) {
        const int rc = qunleashed_ulc_selftest();
        printf("selftest: %s (%d)\n", rc == 0 ? "pass" : "FAIL", rc);
        return rc == 0 ? 0 : 1;
    }
    if (argc >= 2 && strcmp(argv[1], "bench") == 0) {
        const int threads = argc >= 3 ? atoi(argv[2]) : 1;
        return bench(threads < 1 ? 1 : threads);
    }
    if (argc >= 3 && strcmp(argv[1], "recover") == 0) {
        const int threads = argc >= 4 ? atoi(argv[3]) : 1;
        return recover(argv[2], threads < 1 ? 1 : threads);
    }
    fprintf(
        stderr,
        "usage:\n"
        "  %s selftest\n"
        "  %s recover <challenge file> [threads]\n",
        argv[0],
        argv[0]);
    return 2;
}
