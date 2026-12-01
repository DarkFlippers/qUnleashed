// The two counterfeit generators, shared between the search and its self-test.
//
// Internal to this library: nothing outside it has a reason to step an LFSR, and
// the ABI in `ulcbrute.h` deliberately exposes only which one a card uses.
//
// In a header as `static inline` rather than in `ulcbrute.c` so the self-test
// exercises *these* definitions. A test holding its own copy of a recurrence
// proves the two copies agree and nothing else, which is the failure mode worth
// avoiding here: both would be wrong together.
//
// The predicates are the reference implementation's (Proxmark3
// `tools/mfulc_des_brute`, noproto & doegox - see `ulcbrute.h` for the full
// credit), with one change. That tool reads its DES output as a `uint64_t`
// through a pointer cast and byte-swaps it, which is correct only on a
// little-endian host; everything here works on `ulc_get_be64` of the plaintext
// bytes, which is the same value on every target.
#ifndef QUNLEASHED_ULCBRUTE_I_H
#define QUNLEASHED_ULCBRUTE_I_H

#include <stdbool.h>
#include <stdint.h>

#include "ulcbrute.h"

// Both cards step a 16-bit LFSR between the words of a nonce, so a correctly
// decrypted nonce is four 16-bit words each derived from the one before. A wrong
// candidate key gives unrelated words, and a random 64-bit block satisfies three
// 16-bit relations with probability 2^-48 - which is what makes one match an
// answer rather than a lead.

// One step of the ULCG recurrence (Giantec GT23SC4489), as upstream writes it.
//
// The narrowing is load-bearing, and is why this takes and returns `uint16_t`:
// `x << 15` promotes to `int`, so everything but bit 0 of `x` lands above bit 15
// and the return to 16 bits discards it. What survives is bit 0 moved to bit 15,
// the LFSR's new top bit. Written as an explicit cast rather than left to an
// implicit conversion, because an implicit one is a compiler warning away from
// being "fixed" into something that no longer matches the card.
static inline uint16_t ulc_lfsr_step_ulcg(uint16_t x) {
    return (uint16_t)(x << 15 | ((x >> 1) ^ ((x >> 3 ^ x >> 4 ^ x >> 6) & 1)));
}

// One step of the MIFARE Classic recurrence (USCUID-UL, Feiju FJ8010). Here it
// is the feedback term that narrows: `(...) << 15` keeps only its bit 0.
static inline uint16_t ulc_lfsr_step_mfc(uint16_t x) {
    return (uint16_t)(x >> 1 | (x ^ x >> 2 ^ x >> 3 ^ x >> 5) << 15);
}

// Does [block] read as a ULCG run? The most significant word comes first, and
// each later word is one step on from the one before.
static inline bool ulc_valid_lfsr_ulcg(uint64_t block) {
    uint16_t x = (uint16_t)(block >> 48);
    for (int shift = 32; shift >= 0; shift -= 16) {
        x = ulc_lfsr_step_ulcg(x);
        if (x != (uint16_t)(block >> shift)) {
            return false;
        }
    }
    return true;
}

// Does [block] read as a MIFARE Classic run? The other way up: the *least*
// significant word comes first, and each later word is sixteen steps on, because
// the card clocks the generator a full word between nonce words.
//
// The reference form. Sixteen steps before the first comparison can reject makes
// this the most expensive predicate in the file, so the sweep uses
// [ulc_valid_lfsr_mfc_fast] instead and the self-test holds the two to the same
// answers.
static inline bool ulc_valid_lfsr_mfc(uint64_t block) {
    uint16_t x = (uint16_t)block;
    for (int shift = 16; shift <= 48; shift += 16) {
        for (int i = 0; i < 16; i++) {
            x = ulc_lfsr_step_mfc(x);
        }
        if (x != (uint16_t)(block >> shift)) {
            return false;
        }
    }
    return true;
}

// Sixteen MIFARE Classic steps as two byte tables: `lo[x & 0xFF] ^ hi[x >> 8]`.
//
// The recurrence is linear over GF(2) in the state - a shift, and an XOR of
// selected bits - so sixteen of it is too, and a linear map on sixteen bits is
// the XOR of its action on the bits that are set. Two 256-entry tables index
// that by byte: 1 KB and two L1 loads, against sixteen dependent iterations.
struct ulc_mfc_step16 {
    uint16_t lo[256];
    uint16_t hi[256];
};

// Fills [table]. Microseconds, once per worker.
static inline void ulc_mfc_step16_init(struct ulc_mfc_step16 *table) {
    uint16_t basis[16];
    for (int bit = 0; bit < 16; bit++) {
        uint16_t x = (uint16_t)(1u << bit);
        for (int i = 0; i < 16; i++) {
            x = ulc_lfsr_step_mfc(x);
        }
        basis[bit] = x;
    }
    table->lo[0] = 0;
    table->hi[0] = 0;
    for (unsigned i = 1; i < 256; i++) {
        // The lowest set bit, plus the rest - which is already filled, because
        // clearing a bit makes a smaller index.
        const unsigned low = i & (unsigned)(-(int)i);
        unsigned bit = 0;
        while ((low >> bit) != 1u) {
            bit++;
        }
        table->lo[i] = (uint16_t)(basis[bit] ^ table->lo[i & (i - 1)]);
        table->hi[i] = (uint16_t)(basis[bit + 8] ^ table->hi[i & (i - 1)]);
    }
}

static inline uint16_t ulc_mfc_step16(
    const struct ulc_mfc_step16 *table,
    uint16_t x) {
    return (uint16_t)(table->lo[x & 0xFF] ^ table->hi[x >> 8]);
}

// [ulc_valid_lfsr_mfc] with the stepping taken from [table].
static inline bool ulc_valid_lfsr_mfc_fast(
    uint64_t block,
    const struct ulc_mfc_step16 *table) {
    uint16_t x = (uint16_t)block;
    for (int shift = 16; shift <= 48; shift += 16) {
        x = ulc_mfc_step16(table, x);
        if (x != (uint16_t)(block >> shift)) {
            return false;
        }
    }
    return true;
}

static inline bool ulc_valid_lfsr(uint64_t block, int lfsr) {
    switch (lfsr) {
        case ULCBRUTE_LFSR_ULCG:
            return ulc_valid_lfsr_ulcg(block);
        case ULCBRUTE_LFSR_MFC:
            return ulc_valid_lfsr_mfc(block);
        default:
            return false;
    }
}

// [ulc_valid_lfsr] with the MIFARE Classic stepping taken from [table], which
// is what a sweep calls. [table] may be null when [lfsr] is not
// ULCBRUTE_LFSR_MFC, since nothing else reads it.
static inline bool ulc_valid_lfsr_fast(
    uint64_t block,
    int lfsr,
    const struct ulc_mfc_step16 *table) {
    switch (lfsr) {
        case ULCBRUTE_LFSR_ULCG:
            return ulc_valid_lfsr_ulcg(block);
        case ULCBRUTE_LFSR_MFC:
            return ulc_valid_lfsr_mfc_fast(block, table);
        default:
            return false;
    }
}

// Builds the block a card with generator [lfsr] and LFSR state [seed] would have
// produced, i.e. the inverse of the predicates above.
//
// Only the self-test needs this - a search never runs a generator forwards - but
// it belongs beside the predicates, because the two have to agree about which
// end of the block the run starts at and that is the detail most likely to be
// got wrong in one place.
static inline uint64_t ulc_lfsr_run(uint16_t seed, int lfsr) {
    uint64_t block = 0;
    uint16_t x = seed;
    if (lfsr == ULCBRUTE_LFSR_ULCG) {
        block = (uint64_t)x << 48;
        for (int shift = 32; shift >= 0; shift -= 16) {
            x = ulc_lfsr_step_ulcg(x);
            block |= (uint64_t)x << shift;
        }
        return block;
    }
    block = (uint64_t)x;
    for (int shift = 16; shift <= 48; shift += 16) {
        for (int i = 0; i < 16; i++) {
            x = ulc_lfsr_step_mfc(x);
        }
        block |= (uint64_t)x << shift;
    }
    return block;
}

// Spreads a 28-bit candidate index over four key bytes, one seven-bit chunk
// each, with the low bit of every byte left clear.
//
// Not a shortcut: DES's PC-1 does not select those bits, so a key with any of
// them set is indistinguishable from this one to the card. See
// ULCBRUTE_CANDIDATES. Shared with the self-test so a planted key can be placed
// at a known index.
static inline void ulc_candidate_bytes(uint32_t idx, uint8_t out[ULCBRUTE_SEGMENT_SIZE]) {
    out[0] = (uint8_t)((idx & 0x7F) << 1);
    out[1] = (uint8_t)(((idx >> 7) & 0x7F) << 1);
    out[2] = (uint8_t)(((idx >> 14) & 0x7F) << 1);
    out[3] = (uint8_t)(((idx >> 21) & 0x7F) << 1);
}

#endif // QUNLEASHED_ULCBRUTE_I_H
