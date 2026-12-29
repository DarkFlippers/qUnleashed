// Known answers for nested key recovery, built and run by
// .github/scripts/check_mfkey32_engine.sh. Not part of the app.
//
// Each case makes two samples from a key with crypto1's forward direction - the
// relation nested_bridge.c inverts - and asks for every key that fits them. The
// key has to be among the answers, and every answer has to fit. In the first two
// cases another key fits as well, and the bridge used to answer with that one.
#include <inttypes.h>
#include <stdint.h>
#include <stdio.h>

#include "crapto1.h"

int32_t qunleashed_nested_recover_keys(uint32_t uid, uint32_t nt0, uint32_t ks0,
                                       uint32_t nt1, uint32_t ks1,
                                       uint64_t *out_keys, uint32_t capacity);

enum { ROOM = 4096, MADE_UP = 20 };

static uint32_t keystream(uint64_t key, uint32_t uid, uint32_t nt) {
  struct Crypto1State s;
  crypto1_init(&s, key);
  return crypto1_word(&s, uid ^ nt, 0);
}

static uint64_t next(uint64_t *x) {
  *x ^= *x << 13;
  *x ^= *x >> 7;
  *x ^= *x << 17;
  return *x;
}

// Returns how many keys fit, or 0 after printing what was wrong.
static int32_t check(uint32_t uid, uint64_t key, uint32_t nt0, uint32_t nt1) {
  static uint64_t keys[ROOM];
  const uint32_t ks0 = keystream(key, uid, nt0);
  const uint32_t ks1 = keystream(key, uid, nt1);
  const int32_t count =
      qunleashed_nested_recover_keys(uid, nt0, ks0, nt1, ks1, keys, ROOM);
  if (count < 1 || count > ROOM) {
    printf("key %012" PRIx64 ": %" PRId32 " keys fit\n", key, count);
    return 0;
  }
  int found = 0;
  for (int32_t i = 0; i < count; i++) {
    found |= keys[i] == key;
    if (keystream(keys[i], uid, nt0) != ks0 ||
        keystream(keys[i], uid, nt1) != ks1) {
      printf("key %012" PRIx64 ": answered %012" PRIx64 ", which does not fit\n",
             key, keys[i]);
      return 0;
    }
  }
  if (!found) {
    printf("key %012" PRIx64 ": not among the %" PRId32 " keys that fit\n", key,
           count);
    return 0;
  }
  return count;
}

int main(void) {
  const uint32_t uid = 0x2a234f80;
  const uint64_t key = 0xffffffffffffULL;
  int failed = 0;
  int several = 0;

  const uint32_t nonces[2][2] = {{0x91bbdbff, 0x0504a4a5},
                                 {0x51a63d96, 0xea49e280}};
  int32_t counts[2];
  for (int i = 0; i < 2; i++) {
    counts[i] = check(uid, key, nonces[i][0], nonces[i][1]);
    printf("case %d: %" PRId32 " keys fit\n", i, counts[i]);
    if (counts[i] < 2) {
      printf("case %d: expected more than one\n", i);
      failed++;
    }
  }

  uint64_t x = 0x9e3779b97f4a7c15ULL;
  for (int i = 0; i < MADE_UP; i++) {
    const uint64_t made_up = next(&x) >> 16;
    const uint32_t card = (uint32_t)next(&x);
    const uint32_t nt0 = prng_successor((uint32_t)(next(&x) >> 48) | 1, 32);
    const uint32_t nt1 = prng_successor((uint32_t)(next(&x) >> 48) | 1, 32);
    const int32_t count = check(card, made_up, nt0, nt1);
    failed += count == 0;
    several += count > 1;
  }

  // Too little room: the same count, and nothing written past the room.
  uint64_t one[2] = {0, 0x5a5a5a5a5a5a5a5aULL};
  const uint32_t nt0 = nonces[0][0], nt1 = nonces[0][1];
  if (qunleashed_nested_recover_keys(uid, nt0, keystream(key, uid, nt0), nt1,
                                     keystream(key, uid, nt1), one,
                                     1) != counts[0] ||
      one[1] != 0x5a5a5a5a5a5a5a5aULL) {
    printf("with room for one key: wrong count, or written past the room\n");
    failed++;
  }

  printf("%d of %d made-up keys had another key that fits\n", several,
         MADE_UP);
  if (failed) {
    printf("%d check(s) failed\n", failed);
    return 1;
  }
  printf("nested key recovery OK\n");
  return 0;
}
