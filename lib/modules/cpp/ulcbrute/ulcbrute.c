// Ultralight-C counterfeit key recovery: the search.
//
// `ulcbrute.h` carries the attack, the credit and the ABI; `ulcbrute_i.h` the
// two generators. This file is the work pool, the threading and the
// per-candidate inner loop.
#include "ulcbrute.h"

#include <stdbool.h>
#include <string.h>

#include "ulc_des.h"
#include "ulcbrute_i.h"

// hardnested's shim, shared rather than copied, the same way faaccrack's build
// shares it. On Linux, Android, Apple and MinGW this include resolves to the
// real <pthread.h>; the shim only stands in for clang-cl and MSVC, which ship
// none. The include path comes from this library's CMakeLists and its podspec.
#if defined(_WIN32) && !defined(__MINGW32__)
#include "pthread_shim.h"
#else
#include <pthread.h>
#endif

// For qunleashed_ulc_cpu_count, and nothing else in this file.
#if defined(_WIN32)
#include <windows.h>
#else
#include <unistd.h>
#endif

// Candidates one worker claims at a time.
//
// Large enough that the mutex around the counter costs nothing - a slot is tens
// of milliseconds of DES - and small enough that 2^28 splits into a few thousand
// of them, so threads that finish at different speeds still even out and
// `permille` moves often enough to look alive.
#define ULCBRUTE_SLOT_SIZE (1u << 16)

#define ULCBRUTE_SLOTS (ULCBRUTE_CANDIDATES / ULCBRUTE_SLOT_SIZE)
_Static_assert(
    ULCBRUTE_CANDIDATES % ULCBRUTE_SLOT_SIZE == 0,
    "slot size must divide the candidate space, or the last slot is short");

// How often a worker looks at `abort` inside a slot. A slot is 2^16 candidates
// and a stop should not wait for one, so it is checked every 4096 - about a
// millisecond - and a volatile read costs far less than the DES applications in
// between it.
#define ULCBRUTE_ABORT_STRIDE 4096

QUNLEASHED_EXPORT int qunleashed_ulc_detect_lfsr(const uint8_t *nonce) {
    if (nonce == NULL) {
        return ULCBRUTE_LFSR_NONE;
    }

    // With the key fully erased the card encrypts under all zeros, and 2TDEA
    // with K1 = K2 = 0 collapses to a single DES pass: E_0(D_0(E_0(m))) = E_0(m).
    // So one decryption under the zero key recovers the generator's own output,
    // with no key knowledge at all.
    static const uint8_t zero_key[ULC_DES_KEY_SIZE] = {0};
    uint32_t sk[ULC_DES_SUBKEYS];
    ulc_des_setkey_dec(sk, zero_key);

    uint8_t plain[ULC_DES_BLOCK_SIZE];
    ulc_des_crypt_block(sk, nonce, plain);

    const uint64_t block = ulc_get_be64(plain);
    if (ulc_valid_lfsr_ulcg(block)) {
        return ULCBRUTE_LFSR_ULCG;
    }
    if (ulc_valid_lfsr_mfc(block)) {
        return ULCBRUTE_LFSR_MFC;
    }
    return ULCBRUTE_LFSR_NONE;
}

QUNLEASHED_EXPORT uint32_t qunleashed_ulc_cpu_count(void) {
#if defined(_WIN32)
    SYSTEM_INFO info;
    GetSystemInfo(&info);
    return (uint32_t)info.dwNumberOfProcessors;
#elif defined(_SC_NPROCESSORS_ONLN)
    const long count = sysconf(_SC_NPROCESSORS_ONLN);
    return count > 0 ? (uint32_t)count : 0u;
#else
    return 0u;
#endif
}

QUNLEASHED_EXPORT uint32_t qunleashed_ulc_progress_size(void) {
    return (uint32_t)sizeof(struct ulcbrute_progress);
}

// ---- the work pool ---------------------------------------------------------

// Shared between the workers of one search. Slots are claimed rather than split
// up front, so a thread that never started, or one the OS schedules badly, costs
// throughput and not coverage.
struct work_pool {
    pthread_mutex_t lock;
    uint32_t next_slot; // slots handed out, which is also what `permille` is

    // Latched by the first worker to match. Read without the lock on the hot
    // path, which is why it is volatile: a worker may see it one slot late, but
    // not never, and a slot of wasted DES is cheaper than a lock per candidate.
    volatile uint32_t found;

    // Written once, under the lock, by the worker that matched.
    uint8_t found_key[ULCBRUTE_KEY_SIZE];

    struct ulcbrute_progress *progress;
};

struct worker_args {
    struct work_pool *pool;

    // The nonce this search is against, and the key as far as it is known.
    const uint8_t *nonce;
    const uint8_t *base_key;

    int segment;
    int lfsr;
};

// Hands out the next slot, or false when the space is exhausted or the search is
// over. Publishes `permille` while it holds the lock, so the figure is always
// one coherent read rather than two threads' arithmetic interleaved.
static bool claim_slot(struct work_pool *pool, uint32_t *slot) {
    bool got = false;
    pthread_mutex_lock(&pool->lock);
    if (pool->next_slot < ULCBRUTE_SLOTS) {
        *slot = pool->next_slot++;
        if (pool->progress != NULL) {
            pool->progress->permille = (uint32_t)((uint64_t)pool->next_slot * 1000u / ULCBRUTE_SLOTS);
        }
        got = true;
    }
    pthread_mutex_unlock(&pool->lock);
    return got;
}

static void publish_key(struct work_pool *pool, const uint8_t key[ULCBRUTE_KEY_SIZE]) {
    pthread_mutex_lock(&pool->lock);
    // First writer wins. Two candidates satisfying three 16-bit relations in one
    // sweep is a 2^-48 event per candidate, so this is a formality - but the
    // alternative is two workers interleaving bytes into one buffer, and the
    // result would be a key that is neither of theirs.
    if (!pool->found) {
        memcpy(pool->found_key, key, ULCBRUTE_KEY_SIZE);
        pool->found = 1;
    }
    pthread_mutex_unlock(&pool->lock);
}

// ---- the candidate schedule, built once per slot ---------------------------

// Candidate bits, i.e. log2(ULCBRUTE_CANDIDATES): seven per key byte, four
// bytes.
#define ULCBRUTE_CANDIDATE_BITS 28

_Static_assert(
    (1u << ULCBRUTE_CANDIDATE_BITS) == ULCBRUTE_CANDIDATES,
    "candidate bits must match the candidate space");

// Where candidate bit [b] sits in the moving half: a byte index and a mask.
//
// Seven bits per byte, one above the bottom - DES's PC-1 does not select the low
// bit of a key byte, so a candidate never sets it. Must agree with
// `ulc_candidate_bytes`, and the self-test checks that it does.
static void ulc_candidate_bit(
    size_t half_offset,
    int b,
    size_t *byte,
    uint8_t *mask) {
    *byte = half_offset + (size_t)(b / 7);
    *mask = (uint8_t)(1u << ((b % 7) + 1));
}

// The schedule of a key that is zero except for candidate bit [b].
//
// The DES key schedule is PC-1, two rotations a round and PC-2 - bit selections,
// every one of them - so it is linear over GF(2) in the key bits: sk(k ^ d) is
// sk(k) ^ sk(d), and sk(0) is zero. That is what lets the sweep below flip one
// key bit and XOR one precomputed word set in, instead of building all
// ULC_DES_SUBKEYS words again for every candidate. The self-test asserts the
// identity rather than trusting this comment.
static void ulc_schedule_deltas(
    size_t half_offset,
    bool decrypting,
    uint32_t deltas[ULCBRUTE_CANDIDATE_BITS][ULC_DES_SUBKEYS]) {
    for (int b = 0; b < ULCBRUTE_CANDIDATE_BITS; b++) {
        uint8_t key[ULC_DES_KEY_SIZE];
        memset(key, 0, sizeof(key));
        size_t byte;
        uint8_t mask;
        ulc_candidate_bit(half_offset, b, &byte, &mask);
        key[byte] = mask;
        if (decrypting) {
            ulc_des_setkey_dec(deltas[b], key);
        } else {
            ulc_des_setkey_enc(deltas[b], key);
        }
    }
}

// The Gray code, whose consecutive values differ in exactly one bit: that bit is
// `ctz(i + 1)`, which is what makes one XOR enough to carry the schedule from
// one candidate to the next.
//
// A slot still covers the same set of indices it always did, and the slots still
// partition ULCBRUTE_CANDIDATES - the Gray code is a bijection, so every
// candidate is still visited exactly once. What changes is the order inside a
// slot, which nothing depends on.
static inline uint32_t ulc_gray(uint32_t i) {
    return i ^ (i >> 1);
}

static inline int ulc_ctz32(uint32_t v) {
#if defined(__GNUC__) || defined(__clang__)
    return __builtin_ctz(v);
#else
    int n = 0;
    while ((v & 1u) == 0u) {
        v >>= 1;
        n++;
    }
    return n;
#endif
}

static void *worker(void *raw) {
    struct worker_args *args = (struct worker_args *)raw;
    struct work_pool *pool = args->pool;
    volatile uint32_t *abort_flag = pool->progress ? &pool->progress->abort : NULL;

    // Which half of the key the candidate sits in, and where inside that half.
    //
    // 2TDEA decryption is D_K1(E_K2(D_K1(c))), so K1 is applied twice and K2
    // once. Segments 0 and 1 are K1, segments 2 and 3 are K2 - and that
    // asymmetry is worth exploiting rather than hiding, which is what the two
    // branches of the inner loop do.
    const bool in_k1 = args->segment < 2;
    const size_t half_offset = (size_t)(args->segment % 2) * ULCBRUTE_SEGMENT_SIZE;

    // The half that does not move for this search, and its two schedules. Only
    // one of the two is used, depending on `in_k1`, but building both costs two
    // microseconds once per worker and removes a branch from the setup.
    uint8_t fixed_half[ULC_DES_KEY_SIZE];
    memcpy(fixed_half, args->base_key + (in_k1 ? ULC_DES_KEY_SIZE : 0), ULC_DES_KEY_SIZE);
    uint32_t fixed_enc[ULC_DES_SUBKEYS];
    uint32_t fixed_dec[ULC_DES_SUBKEYS];
    ulc_des_setkey_enc(fixed_enc, fixed_half);
    ulc_des_setkey_dec(fixed_dec, fixed_half);

    // The half the candidate goes into, with the bytes that are already known
    // left in place: for the second and later segments of a half, four of its
    // eight bytes are a previously recovered answer.
    uint8_t candidate_half[ULC_DES_KEY_SIZE];
    memcpy(candidate_half, args->base_key + (in_k1 ? 0 : ULC_DES_KEY_SIZE), ULC_DES_KEY_SIZE);

    // One word set per candidate bit, so a one-bit step costs an XOR rather than
    // a whole key schedule. 3.5 KB, next to the 2 KB of S-boxes the cipher
    // already keeps, and independent of the base key.
    uint32_t cand_delta[ULCBRUTE_CANDIDATE_BITS][ULC_DES_SUBKEYS];
    ulc_schedule_deltas(half_offset, in_k1, cand_delta);

    // The MIFARE Classic predicate's sixteen steps, as a table. Built whatever
    // the generator is: 1 KB and microseconds, against a branch in the setup.
    struct ulc_mfc_step16 step16;
    ulc_mfc_step16_init(&step16);

    // When the candidate is in K2 the innermost application uses the fixed half,
    // so its output does not depend on the candidate at all. Hoisted out of the
    // loop: it turns three DES applications per candidate into two, which is a
    // third off the cost of segments 2 and 3.
    uint8_t inner[ULC_DES_BLOCK_SIZE];
    if (!in_k1) {
        ulc_des_crypt_block(fixed_dec, args->nonce, inner);
    }

    uint32_t slot;
    while (!pool->found && claim_slot(pool, &slot)) {
        const uint32_t start = slot * ULCBRUTE_SLOT_SIZE;
        const uint32_t end = start + ULCBRUTE_SLOT_SIZE;

        // One full schedule per slot - 65536 candidates - and then a bit at a
        // time. This is the only place the candidate bytes are written into the
        // half; after it, `cand` is the candidate and the schedule is carried.
        uint32_t cand = ulc_gray(start);
        uint8_t bytes[ULCBRUTE_SEGMENT_SIZE];
        ulc_candidate_bytes(cand, bytes);
        memcpy(candidate_half + half_offset, bytes, ULCBRUTE_SEGMENT_SIZE);
        uint32_t cand_sched[ULC_DES_SUBKEYS];
        if (in_k1) {
            ulc_des_setkey_dec(cand_sched, candidate_half);
        } else {
            ulc_des_setkey_enc(cand_sched, candidate_half);
        }

        for (uint32_t i = start;; i++) {
            if ((i % ULCBRUTE_ABORT_STRIDE) == 0) {
                if (pool->found || (abort_flag != NULL && *abort_flag != 0)) {
                    return NULL;
                }
            }

            uint8_t plain[ULC_DES_BLOCK_SIZE];
            if (in_k1) {
                // D_cand(E_fixed(D_cand(nonce))).
                ulc_des_crypt_block(cand_sched, args->nonce, plain);
                ulc_des_crypt_block(fixed_enc, plain, plain);
                ulc_des_crypt_block(cand_sched, plain, plain);
            } else {
                // D_fixed(E_cand(D_fixed(nonce))), with the inner application
                // already done above.
                ulc_des_crypt_block(cand_sched, inner, plain);
                ulc_des_crypt_block(fixed_dec, plain, plain);
            }

            if (ulc_valid_lfsr_fast(ulc_get_be64(plain), args->lfsr, &step16)) {
                uint8_t key[ULCBRUTE_KEY_SIZE];
                memcpy(key, args->base_key, ULCBRUTE_KEY_SIZE);
                // From `cand` rather than from `bytes`, which has not been
                // rewritten since the slot started.
                ulc_candidate_bytes(cand, bytes);
                memcpy(
                    key + (size_t)args->segment * ULCBRUTE_SEGMENT_SIZE,
                    bytes,
                    ULCBRUTE_SEGMENT_SIZE);
                publish_key(pool, key);
                return NULL;
            }

            if (i + 1 == end) {
                break;
            }
            // One bit of the candidate, and the same bit of the schedule.
            const int b = ulc_ctz32(i + 1);
            cand ^= 1u << b;
            for (int w = 0; w < ULC_DES_SUBKEYS; w++) {
                cand_sched[w] ^= cand_delta[b][w];
            }
        }
    }
    return NULL;
}

// ---- the search ------------------------------------------------------------

// There is deliberately no one-search-at-a-time gate here, and ULCBRUTE_BUSY is
// never returned. Every piece of a search's state - the work pool, the slot
// counter, the found-key latch, its mutex - is a local of the function below,
// so two concurrent searches are correct and merely share cores.
//
// A process-wide flag was worse than the problem it solved. The caller runs
// each search in a spawned isolate, and an isolate can die without unwinding:
// Android's low-memory killer takes one mid-sweep and nothing in this library
// ever runs the release. The flag then stays set for the life of the process
// and every later recovery is refused as busy, with no way out of it from the
// UI and no way for the library to tell a dead search from a running one.

QUNLEASHED_EXPORT int qunleashed_ulc_recover_segment(
    const uint8_t *nonce,
    const uint8_t *base_key,
    int segment,
    int lfsr,
    int threads,
    struct ulcbrute_progress *progress,
    uint8_t *out_key) {
    if (nonce == NULL || base_key == NULL || out_key == NULL) {
        return ULCBRUTE_BAD_ARGS;
    }
    if (segment < 0 || segment >= ULCBRUTE_SEGMENTS) {
        return ULCBRUTE_BAD_ARGS;
    }
    if (lfsr != ULCBRUTE_LFSR_ULCG && lfsr != ULCBRUTE_LFSR_MFC) {
        return ULCBRUTE_BAD_ARGS;
    }
    if (threads < 1) {
        return ULCBRUTE_BAD_ARGS;
    }
    if (threads > ULCBRUTE_MAX_THREADS) {
        threads = ULCBRUTE_MAX_THREADS;
    }

    // Checked before anything is started, so a channel left with `abort` set
    // from a previous stop refuses immediately rather than sweeping a slot
    // first. The caller is told to zero this per search; this is what makes
    // forgetting safe rather than silent.
    if (progress != NULL && progress->abort != 0) {
        return ULCBRUTE_STOPPED;
    }

    struct work_pool pool;
    memset(&pool, 0, sizeof(pool));
    pthread_mutex_init(&pool.lock, NULL);
    pool.progress = progress;

    struct worker_args args = {
        .pool = &pool,
        .nonce = nonce,
        .base_key = base_key,
        .segment = segment,
        .lfsr = lfsr,
    };

    // One fewer thread is created than asked for, because this thread sweeps
    // too: a caller asking for the core count would otherwise oversubscribe by
    // one, and asking for 1 would park this thread on a join while a single
    // worker did the work.
    pthread_t workers[ULCBRUTE_MAX_THREADS];
    int started = 0;
    for (int i = 0; i < threads - 1; i++) {
        if (pthread_create(&workers[started], NULL, worker, &args) != 0) {
            // Survivable: slots are claimed, not split. What is not acceptable
            // is being silent about it, because the caller sized its estimate on
            // the number it asked for.
            break;
        }
        started++;
    }

    if (progress != NULL) {
        progress->threads_started = (uint32_t)(started + 1);
        progress->started = 1;
    }

    worker(&args);

    for (int i = 0; i < started; i++) {
        pthread_join(workers[i], NULL);
    }

    const bool found = pool.found != 0;
    if (found) {
        memcpy(out_key, pool.found_key, ULCBRUTE_KEY_SIZE);
    }
    const bool stopped = progress != NULL && progress->abort != 0;

    pthread_mutex_destroy(&pool.lock);

    // A key that came back before the stop was noticed is still a key, so the
    // order matters: found beats stopped.
    if (found) {
        return ULCBRUTE_OK;
    }
    return stopped ? ULCBRUTE_STOPPED : ULCBRUTE_NOT_FOUND;
}
