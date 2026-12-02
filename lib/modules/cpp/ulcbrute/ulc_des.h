// DES, cut down to what a 2TDEA brute force needs.
//
// The implementation is Mbed TLS's, assembled by `tool/gen_ulc_des.py`; see the
// head of `ulc_des.c` for what was dropped and why. This header is written by
// hand and is the whole of the interface.
//
// A schedule is a plain `uint32_t[32]` rather than a context, because the
// search builds one per candidate key: 2^28 of them per key segment, so an
// allocation or an init/free pair per candidate would cost more than the cipher.
// That also means nothing here allocates, nothing fails, and no call returns a
// status.
//
// Single-block ECB only. Three applications of it make a 2TDEA block, which is
// what `ulcbrute.c` assembles - and it assembles them by hand rather than
// through a 3DES wrapper, because two of the three schedules are fixed across a
// whole search and only the third changes per candidate.
#ifndef QUNLEASHED_ULC_DES_H
#define QUNLEASHED_ULC_DES_H

#include <stdint.h>

// DES block and single-key size, both 8 bytes. Two names because the two things
// are only incidentally equal, and a brute force mixes them freely.
#define ULC_DES_BLOCK_SIZE 8
#define ULC_DES_KEY_SIZE   8

// Words in a key schedule: 16 rounds, two words each.
#define ULC_DES_SUBKEYS 32

// Builds the encryption schedule for [key] into [sk].
//
// Parity bits are ignored, as they are in the standard: PC-1 does not select
// them. Every key this search tries has its low bits cleared, so a parity check
// would reject all of them - there is deliberately none here, and none upstream
// in the equivalent call either.
void ulc_des_setkey_enc(uint32_t sk[ULC_DES_SUBKEYS], const uint8_t key[ULC_DES_KEY_SIZE]);

// Builds the decryption schedule for [key] into [sk]: the same 32 words in
// reverse round order.
void ulc_des_setkey_dec(uint32_t sk[ULC_DES_SUBKEYS], const uint8_t key[ULC_DES_KEY_SIZE]);

// Runs one block through the schedule. Whether that encrypts or decrypts is
// decided by which of the two calls above built [sk]; the block function itself
// has no direction.
//
// [input] and [output] may be the same buffer.
void ulc_des_crypt_block(
    const uint32_t sk[ULC_DES_SUBKEYS],
    const uint8_t input[ULC_DES_BLOCK_SIZE],
    uint8_t output[ULC_DES_BLOCK_SIZE]);

// Big-endian word access, so nothing in this module depends on the host's byte
// order.
//
// The reference implementation of this attack reads its DES output as a
// `uint64_t` through a cast and byte-swaps it, which is correct only on a
// little-endian host. Every LFSR test here works on a big-endian reading of the
// plaintext bytes instead, which is what the card's numbering means and what
// these two helpers produce on any target.
static inline uint32_t ulc_get_be32(const uint8_t* p) {
    return ((uint32_t)p[0] << 24) | ((uint32_t)p[1] << 16) | ((uint32_t)p[2] << 8) |
           (uint32_t)p[3];
}

static inline void ulc_put_be32(uint32_t v, uint8_t* p) {
    p[0] = (uint8_t)(v >> 24);
    p[1] = (uint8_t)(v >> 16);
    p[2] = (uint8_t)(v >> 8);
    p[3] = (uint8_t)v;
}

static inline uint64_t ulc_get_be64(const uint8_t* p) {
    return ((uint64_t)ulc_get_be32(p) << 32) | (uint64_t)ulc_get_be32(p + 4);
}

#endif // QUNLEASHED_ULC_DES_H
