#include <stdint.h>
#include <stdlib.h>

#include "../nfc-tools/mfkey32v2/crapto1/crapto1.h"

// `used` is load-bearing on Apple, where this file links into the Runner
// executable rather than a shared library and the linker would otherwise drop a
// global no Swift or Obj-C calls - see the note on the same macro in
// nested_bridge.c.
#if defined(_WIN32)
#define QUNLEASHED_EXPORT __declspec(dllexport)
#else
#define QUNLEASHED_EXPORT __attribute__((visibility("default"), used))
#endif

// Every state the reader's cipher could have been in, given one attempt, each
// rolled back to just after the card's nonce went in. NULL when the list
// could not be allocated.
//
// Rolled back no further, to the key, because that point serves every attempt
// made with the same key: feeding the nonce in is linear - no keystream bit
// goes back into the register - so two attempts' states there differ only by
// the state a zero register reaches when fed the XOR of their nonces. The UID
// cancels out.
static struct Crypto1State* candidates_after_nonce(
    uint32_t nt,
    uint32_t nr,
    uint32_t ar) {
  struct Crypto1State *s, *t;

  s = lfsr_recovery32(ar ^ prng_successor(nt, 64), 0);
  if (s == NULL) {
    return NULL;
  }
  for (t = s; t->odd | t->even; ++t) {
    lfsr_rollback_word(t, 0, 0);
    lfsr_rollback_word(t, nr, 1);
  }
  return s;
}

// Whether the cipher in `s` produces `ks` next. Gives up at the first bit that
// differs, nearly always one of the first few.
static int next_keystream_is(struct Crypto1State* s, uint32_t ks) {
  for (int i = 0; i < 32; i++) {
    if (crypto1_bit(s, 0, 0) != BEBIT(ks, i)) {
      return 0;
    }
  }
  return 1;
}

// Whether exactly one key among `candidates` - recovered from an attempt on
// tag nonce `nt0` - also made the attempt (nt, nr, ar), with that key in
// `*key` when it did.
//
// Two that both fit leave the key undecided, and taking the first would be a
// guess between them: like Proxmark3's mfkey32_moebius, that answers nothing.
// Rare - a wrong candidate passes a 32-bit check by chance - but a key a run
// reports is saved, and tried first on every run after. The same key twice in
// the list is one key, not two.
static int unique_key(
    const struct Crypto1State* candidates,
    uint32_t uid,
    uint32_t nt0,
    uint32_t nt,
    uint32_t nr,
    uint32_t ar,
    uint64_t* key) {
  struct Crypto1State shift = {0, 0};
  const uint32_t ks = ar ^ prng_successor(nt, 64);
  const struct Crypto1State* t;
  uint64_t first = 0;
  int matches = 0;

  crypto1_word(&shift, nt0 ^ nt, 0);
  for (t = candidates; t->odd | t->even; ++t) {
    struct Crypto1State s = {t->odd ^ shift.odd, t->even ^ shift.even};
    uint64_t found;
    crypto1_word(&s, nr, 1);
    if (!next_keystream_is(&s, ks)) {
      continue;
    }
    s = *t;
    lfsr_rollback_word(&s, uid ^ nt0, 0);
    crypto1_get_lfsr(&s, &found);
    if (matches > 0 && found == first) {
      continue;
    }
    if (++matches == 2) {
      return 0;
    }
    first = found;
  }
  if (matches == 0) {
    return 0;
  }
  *key = first;
  return 1;
}

// The key both halves of a line were made with, if they were made with one.
// `*found` is 1 when they were, 0 when not, and -1 when the candidate list
// could not be allocated - which must not read as "no key".
QUNLEASHED_EXPORT uint64_t qunleashed_mfkey32_recover_key(
    uint32_t uid,
    uint32_t nt0,
    uint32_t nr0,
    uint32_t ar0,
    uint32_t nt1,
    uint32_t nr1,
    uint32_t ar1,
    int32_t* found) {
  struct Crypto1State* s;
  uint64_t key = 0;

  s = candidates_after_nonce(nt0, nr0, ar0);
  if (s == NULL) {
    *found = -1;
    return 0;
  }
  *found = unique_key(s, uid, nt0, nt1, nr1, ar1, &key);
  free(s);
  return key;
}

// Pairs one reader attempt with each of `count` others, in order, and returns
// the index of the first made with the same key - with that key in `*key` - or
// -1 when none was. -2 means the candidate list could not be allocated.
//
// The same answer as qunleashed_mfkey32_recover_key over (attempt, partner i)
// for each i in turn, stopping at the first found, for a fraction of the
// cost: the candidates come from the attempt alone, so they are recovered and
// rolled back once rather than once per partner. `partners` holds `count`
// (nt, nr, ar) triples.
QUNLEASHED_EXPORT int32_t qunleashed_mfkey32_recover_paired(
    uint32_t uid,
    uint32_t nt,
    uint32_t nr,
    uint32_t ar,
    const uint32_t* partners,
    uint32_t count,
    uint64_t* key) {
  struct Crypto1State* s;

  if (count == 0) {
    return -1;
  }
  s = candidates_after_nonce(nt, nr, ar);
  if (s == NULL) {
    return -2;
  }
  for (uint32_t i = 0; i < count; i++) {
    const uint32_t* p = partners + 3 * i;
    if (unique_key(s, uid, nt, p[0], p[1], p[2], key)) {
      free(s);
      return (int32_t)i;
    }
  }
  free(s);
  return -1;
}

// Returns the index of the first key in `keys` that already opens this nonce,
// or -1.
//
// Cracking a key the user already has is the single largest waste in a run: the
// nonce logs are never cleared, so every run re-attacks every nonce ever
// collected. One crypto1 pass per candidate is a rounding error next to the
// 2^19-state lfsr_recovery32 it avoids, which is why the dictionary is tried
// first rather than afterwards.
QUNLEASHED_EXPORT int32_t qunleashed_mfkey32_known_key(
    uint32_t uid,
    uint32_t nt,
    uint32_t nr,
    uint32_t ar,
    const uint64_t* keys,
    uint32_t count) {
  const uint32_t p64 = prng_successor(nt, 64);
  // Stack state, not crypto1_create: that mallocs per candidate, and this runs
  // once per dictionary key per nonce. It also removes the allocation-failure
  // branch, which could only have reported "not known" and abandoned the rest
  // of the dictionary - the one outcome this must never produce quietly.
  for (uint32_t i = 0; i < count; i++) {
    struct Crypto1State s;
    crypto1_init(&s, keys[i]);
    crypto1_word(&s, uid ^ nt, 0);
    crypto1_word(&s, nr, 1);
    if ((crypto1_word(&s, 0, 0) ^ p64) == ar) {
      return (int32_t)i;
    }
  }
  return -1;
}
