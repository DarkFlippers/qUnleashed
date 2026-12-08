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
// rolled back to just after the card's nonce went in, with their number in
// `*count`. NULL when lfsr_recovery32 could not allocate - which it reports as
// NULL or as an empty list.
//
// Empty, because crapto1 as vendored returns the state list it already has,
// with no states in it, when its last bucket allocation fails. A real 32-bit
// keystream leaves tens of thousands, so an empty list is memory running out,
// and taken as "no key" it would hide that. A failure at any earlier bucket, or
// before the buckets, frees pointers it never set, which no check here can
// catch - #578.
//
// Rolled back no further, to the key, because that point serves every attempt
// made with the same key: feeding the nonce in is linear - no keystream bit
// goes back into the register - so two attempts' states there differ only by
// the state a zero register reaches when fed the XOR of their nonces. The UID
// cancels out.
//
// Counted rather than read up to the list's zero terminator: a candidate
// rolled back this far can itself be zero - key 000000000000, on a nonce equal
// to the UID - and would end the list early.
static struct Crypto1State* candidates_after_nonce(
    uint32_t nt,
    uint32_t nr,
    uint32_t ar,
    uint32_t* count) {
  struct Crypto1State *s, *t;

  s = lfsr_recovery32(ar ^ prng_successor(nt, 64), 0);
  if (s == NULL) {
    return NULL;
  }
  for (t = s; t->odd | t->even; ++t) {
    lfsr_rollback_word(t, 0, 0);
    lfsr_rollback_word(t, nr, 1);
  }
  *count = (uint32_t)(t - s);
  if (*count == 0) {
    free(s);
    return NULL;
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

#define ONE_KEY 1
#define NO_KEY 0
#define TWO_KEYS 2

// Which keys among `candidates` - recovered from an attempt on tag nonce
// `nt0` - also made the attempt (nt, nr, ar): NO_KEY, ONE_KEY with it in
// `*key`, or TWO_KEYS when more than one did.
//
// Two that both fit leave the key undecided, and taking the first would be a
// guess between them - so, as Proxmark3's mfkey32_moebius does, that reports
// no key. Rare - a wrong candidate passes a 32-bit check by chance - but a key
// a run reports is saved, and tried first on every run after. The same key
// twice in the list is one key, not two.
static int unique_key(
    const struct Crypto1State* candidates,
    uint32_t count,
    uint32_t uid,
    uint32_t nt0,
    uint32_t nt,
    uint32_t nr,
    uint32_t ar,
    uint64_t* key) {
  struct Crypto1State shift = {0, 0};
  const uint32_t ks = ar ^ prng_successor(nt, 64);
  uint64_t first = 0;
  int have = 0;

  crypto1_word(&shift, nt0 ^ nt, 0);
  for (uint32_t i = 0; i < count; i++) {
    const struct Crypto1State* t = candidates + i;
    struct Crypto1State s = {t->odd ^ shift.odd, t->even ^ shift.even};
    uint64_t found;
    crypto1_word(&s, nr, 1);
    if (!next_keystream_is(&s, ks)) {
      continue;
    }
    s = *t;
    lfsr_rollback_word(&s, uid ^ nt0, 0);
    crypto1_get_lfsr(&s, &found);
    if (have && found != first) {
      return TWO_KEYS;
    }
    first = found;
    have = 1;
  }
  if (!have) {
    return NO_KEY;
  }
  *key = first;
  return ONE_KEY;
}

#define PAIRED_NONE -1
#define PAIRED_NO_CANDIDATES -2
#define PAIRED_AMBIGUOUS -3

// Pairs one reader attempt with each of `count` others, in order, and returns
// the index of the first that exactly one key fits along with it - that key in
// `*key`. Otherwise PAIRED_NONE when no pair had a key, PAIRED_AMBIGUOUS when
// some pair had more than one, and PAIRED_NO_CANDIDATES when the candidates
// could not be recovered. The Dart side reads these as numbers, in `pairWith`.
//
// The same answer as cracking (attempt, partner i) for each i in turn,
// stopping at the first found, for a fraction of the cost: the candidates come
// from the attempt alone, so they are recovered and rolled back once rather
// than once per partner. `partners` holds `count` (nt, nr, ar) triples. A line
// is the case of one partner: its own second half.
QUNLEASHED_EXPORT int32_t qunleashed_mfkey32_recover_paired(
    uint32_t uid,
    uint32_t nt,
    uint32_t nr,
    uint32_t ar,
    const uint32_t* partners,
    uint32_t count,
    uint64_t* key) {
  struct Crypto1State* s;
  uint32_t candidates;
  int32_t result = PAIRED_NONE;

  s = candidates_after_nonce(nt, nr, ar, &candidates);
  if (s == NULL) {
    return PAIRED_NO_CANDIDATES;
  }
  for (uint32_t i = 0; i < count; i++) {
    const uint32_t* p = partners + 3 * i;
    const int fit = unique_key(s, candidates, uid, nt, p[0], p[1], p[2], key);
    if (fit == ONE_KEY) {
      result = (int32_t)i;
      break;
    }
    if (fit == TWO_KEYS) {
      result = PAIRED_AMBIGUOUS;
    }
  }
  free(s);
  return result;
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
