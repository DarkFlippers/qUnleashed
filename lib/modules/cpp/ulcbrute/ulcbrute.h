// Ultralight-C counterfeit key recovery: the ABI between the search and
// everything that calls it.
//
// The attack. A genuine MF0ICU2 answers AUTHENTICATE with ek(RndB) over a
// random RndB, so its 2TDEA key costs 2^112 to find. The widespread
// counterfeits - USCUID-UL, Feiju FJ8010, Giantec GT23SC4489/ULCG - derive RndB
// from a 16-bit LFSR whose state is seeded from the key, and their key pages are
// writable without authenticating. Zeroing a key page therefore makes those four
// bytes *known*, and the nonce the card answers with afterwards is a function of
// one unknown segment only - which falls to a 2^28 search, because a candidate is
// right when the 2TDEA decryption of that nonce is a valid LFSR run. Erase the
// pages one at a time, keeping the nonce from each state, and each nonce in turn
// yields the one segment still intact when it was drawn. Four searches recover
// all 16 bytes. The pairing of nonce to segment is NOT the obvious one; see
// ULCBRUTE_SEGMENT_FOR_WIPED and the table above it, which is the authority.
//
// So this library does not talk to a card, and cannot. The Flipper collects the
// five nonces and writes them to its SD card; this searches; the Flipper writes
// the answer back. See `mf_ultralight_key_recovery.h` in the Unleashed firmware
// for the file formats on either side of that handover.
//
// Credit: the attack and the reference implementation are noproto's and
// doegox's, published with "BREAKMEIFYOUCAN!: Exploiting Keyspace Reduction and
// Relay Attacks in 3DES and AES-protected NFC Technologies" and shipped in
// Proxmark3 as `tools/mfulc_des_brute`. The LFSR predicates below are that
// tool's, rewritten to be endian-independent; the segment search is the same
// search with a different work split and one fewer DES application per
// candidate on half the segments. Nothing here is original cryptanalysis.
//
// What this file deliberately does not carry: the reader-nonce mode (`-r`) of
// the reference tool, which attacks a reader rather than a card and needs a
// capture this app has no way to collect.
//
// No Dart, Flutter or Flipper type, header or assumption appears below. The
// same header serves `test/ulcbrute_selftest.c`, which is a plain command-line
// build.
#ifndef QUNLEASHED_ULCBRUTE_H
#define QUNLEASHED_ULCBRUTE_H

#include <stddef.h>
#include <stdint.h>

// ---- sizes -----------------------------------------------------------------

// A 2TDEA key: K1 || K2, eight bytes each.
#define ULCBRUTE_KEY_SIZE 16

// One nonce, i.e. one ek(RndB) the card answered with. A DES block.
#define ULCBRUTE_NONCE_SIZE 8

// Four-byte segments in a key, which is also how many searches recover one and
// how many key pages the firmware erases.
#define ULCBRUTE_SEGMENTS 4

// Bytes of the key one search recovers.
#define ULCBRUTE_SEGMENT_SIZE (ULCBRUTE_KEY_SIZE / ULCBRUTE_SEGMENTS)

// Candidates one search walks: 2^28, not 2^32.
//
// Each of the four bytes carries seven unknown bits. DES discards the low bit of
// every key byte (PC-1 does not select it), so the card cannot distinguish a key
// from the same key with any low bit flipped, and a search over them would test
// each distinguishable key sixteen times. What comes out therefore has every low
// bit clear and is **not byte-for-byte the key the card was shipped with** - it
// authenticates, which is what a caller wants, but 2^16 keys share that
// property and this is the representative of the class.
#define ULCBRUTE_CANDIDATES (1u << 28)

// Workers one search will start. More is accepted and clamped.
#define ULCBRUTE_MAX_THREADS 256

// ---- the card's generator --------------------------------------------------

// Which LFSR a card's nonces come out of, as `qunleashed_ulc_detect_lfsr`
// reports it and `qunleashed_ulc_recover_segment` consumes it.
//
// Not the same taxonomy as the firmware's chip fingerprint, and the two must not
// be conflated: the fingerprint says which silicon answered a probe, this says
// which recurrence its nonces satisfy. USCUID-UL and the FJ8010 share this one
// while fingerprinting differently, and a chip nobody has catalogued would
// fingerprint as unknown and still be attackable if its nonces match one of
// these.
enum ulcbrute_lfsr {
    // Neither recurrence held. Either the card is genuine, or its nonce was
    // collected wrong, or it is a counterfeit built on a generator this does not
    // know. A caller must not read this as "genuine".
    ULCBRUTE_LFSR_NONE = 0,

    // Giantec GT23SC4489 and other ULCG parts.
    ULCBRUTE_LFSR_ULCG = 1,

    // USCUID-UL and the Feiju FJ8010, which use the MIFARE Classic recurrence.
    ULCBRUTE_LFSR_MFC = 2,
};

// ---- status ----------------------------------------------------------------

// Why a search ended. Zero is success; every negative is a different answer to
// "why not".
//
// The five conditions this shares with the other engines in this app keep their
// numbers - see `faaccrack.h`, whose comment makes the same promise - so the
// three Dart mappings cannot come to disagree about what -3 means.
enum ulcbrute_status {
    // A candidate decrypted the nonce to a valid LFSR run. `out_key` holds the
    // whole 16-byte key with this segment filled in.
    ULCBRUTE_OK = 0,

    // The caller passed something impossible: a null pointer, a `segment`
    // outside 0..ULCBRUTE_SEGMENTS-1, an `lfsr` outside the enum above,
    // ULCBRUTE_LFSR_NONE, or `threads` below 1.
    ULCBRUTE_BAD_ARGS = -2,

    // The caller set `abort`, either before the call or during the sweep.
    ULCBRUTE_STOPPED = -3,

    // Reserved, and never returned by this library: its searches keep no state
    // outside the call, so concurrent ones are correct. The number is kept
    // because these statuses share faaccrack's numbering, and a caller that
    // maps every status has one less special case for it.
    ULCBRUTE_BUSY = -4,

    // The whole 2^28 space was swept and no candidate matched.
    //
    // **Not a verdict on the card.** For a card whose generator really is the
    // one named, with the right nonce for the right segment and the preceding
    // segments correct, a key exists and this sweep finds it. So it means one
    // of: the wrong `lfsr`, the nonces paired with the wrong segments, a
    // `base_key` carrying an earlier segment that was itself wrong, or a nonce
    // read off a card mid-erase. A caller must not render it as
    // "unrecoverable", and the first thing worth re-checking is the segment
    // order, which is not the obvious one - see the entry point's note.
    ULCBRUTE_NOT_FOUND = -10,
};

// ---- the progress channel --------------------------------------------------

// A window into a running search, and the only way to stop one.
//
// Field for field `struct faaccrack_progress`, deliberately: the app's single
// hand-written mirror (`NativeProgress` in lib/services/native_progress.dart)
// then serves this engine with no new Dart declaration and no second layout
// test. The cost of that choice is that this struct cannot grow a field of its
// own without moving one of theirs, which is the right trade while nothing here
// needs one.
//
// `qunleashed_hn_progress.h` in the hardnested library is the canonical account
// of why this is polled shared memory rather than an FFI callback, and why the
// fields are `volatile` rather than `_Atomic`.
//
// Who clears what: the caller owns this memory and must zero it before each
// search. The search sets `permille`, `started` and `threads_started` once the
// arguments validate, and never clears `abort` - so a channel reused after a
// stop returns ULCBRUTE_STOPPED without sweeping anything. On BAD_ARGS and BUSY
// it does not write here at all.
struct ulcbrute_progress {
    // Search -> caller. Thousandths of the candidate space claimed, 0..1000.
    // Claimed rather than tested: slots are handed out in blocks and the threads
    // in flight finish at different times. Over four thousand slots that
    // difference does not show.
    volatile uint32_t permille;

    // Caller -> search. Set non-zero to stop; never cleared here. Read once per
    // claimed slot and once per 4096 candidates inside one, so a stop costs
    // microseconds rather than the rest of the sweep.
    volatile uint32_t abort;

    // Search -> caller. Set when the arguments have validated and the sweep is
    // about to begin. Latches, so it is not a liveness signal; it exists so a
    // caller can tell "nothing has begun" from "zero percent of something that
    // has".
    volatile uint32_t started;

    // Search -> caller. Workers that actually started, set alongside `started`
    // and published before the sweep is waited on.
    //
    // May be fewer than asked for, or 1 if none could be created and the calling
    // thread swept alone. A thread that will not start is survivable - slots are
    // claimed from a shared counter rather than split up front - but it is not
    // invisible, and a caller that showed an estimate from `threads` needs to
    // know.
    volatile uint32_t threads_started;
};

// The layout, pinned where the search, the bridge and the self-test all compile
// it for free. Nothing protects the Dart mirror: add a field and Dart reads
// wrong offsets with no compile error and no link error.
#define ULCBRUTE_LAYOUT_CHANGED "ulcbrute layout changed - update the Dart mirror"
_Static_assert(sizeof(struct ulcbrute_progress) == 16, ULCBRUTE_LAYOUT_CHANGED);
_Static_assert(offsetof(struct ulcbrute_progress, permille) == 0, ULCBRUTE_LAYOUT_CHANGED);
_Static_assert(offsetof(struct ulcbrute_progress, abort) == 4, ULCBRUTE_LAYOUT_CHANGED);
_Static_assert(offsetof(struct ulcbrute_progress, started) == 8, ULCBRUTE_LAYOUT_CHANGED);
_Static_assert(
    offsetof(struct ulcbrute_progress, threads_started) == 12,
    ULCBRUTE_LAYOUT_CHANGED);

// ---- the entry points ------------------------------------------------------

// The canonical note on this macro is in `mfkey32/nested_bridge.c`: `used` is
// what keeps an entry point in an Apple build, where this compiles into the app
// binary and is reached through `DynamicLibrary.process()` - a path the linker
// cannot see. Two guards hold it, `test/ffi_export_test.dart` on every PR and
// `.github/scripts/check_ffi_exports.sh` against the linked bundle at release,
// and both take their list of names from source, so a new export belongs in
// them as well as here.
#if defined(_WIN32)
#define QUNLEASHED_EXPORT __declspec(dllexport)
#else
#define QUNLEASHED_EXPORT __attribute__((visibility("default"), used))
#endif

// Which LFSR produced [nonce], from the nonce the card gave while its key was
// still intact.
//
// The test is the reference tool's: decrypt the nonce under a single DES pass
// with an all-zero key, then see which recurrence the result satisfies. That
// works because the counterfeits seed the generator from the key and the card's
// key is all zeros by the time the last nonce is taken - so the *first* nonce,
// taken before any page was erased, is the one that must not be passed here.
// Pass the nonce collected with four pages already zeroed.
//
// Returns a `ulcbrute_lfsr`. ULCBRUTE_LFSR_NONE on a null pointer as well as on
// a nonce that matches neither, because there is nothing a caller does
// differently between the two.
QUNLEASHED_EXPORT int qunleashed_ulc_detect_lfsr(const uint8_t* nonce);

// Searches the 2^28 candidates for the four key bytes [segment] covers.
//
// [nonce] is the ek(RndB) collected at one erase step, and **which segment that
// nonce can recover is not the obvious one**. A search needs exactly four
// unknown key bytes, so the order runs from the most-erased nonce backwards:
// with three of the four key pages zeroed, three segments are known to be zero
// and the one still intact is the only unknown. Each answer then unlocks the
// next nonce back.
//
// The firmware erases key pages from 0x2F down to 0x2C, and each 8-byte half of
// the key sits in its pages in reverse byte order (MF0ICU2 7.5.6), which is why
// the pairing comes out as it does:
//
//     pages erased   page still holding key   segment it recovers   file key
//     3              0x2C                     1                     Challenge 25
//     2              0x2D                     0                     Challenge 50
//     1              0x2E                     3                     Challenge 75
//     0              0x2F                     2                     Challenge 100
//
// So a caller walks the erase steps *downwards*, 3 to 0, taking the segment from
// ULCBRUTE_SEGMENT_FOR_WIPED and feeding each answer back in through [base_key].
// The fifth nonce, with all four pages erased, constrains nothing and is only
// good for `qunleashed_ulc_detect_lfsr`. Pairing nonces with segments in index
// order returns ULCBRUTE_NOT_FOUND four times over.
//
// [base_key] is the key as far as it is known: the segments already recovered in
// place, zeros everywhere else - which is also what the card itself holds there.
// A wrong byte in an earlier segment makes every later search fail, so
// ULCBRUTE_NOT_FOUND on the second or later segment indicts the first.
//
// [lfsr] must be a value from `ulcbrute_lfsr` other than ULCBRUTE_LFSR_NONE;
// take it from `qunleashed_ulc_detect_lfsr` once and pass the same value to all
// four searches.
//
// [threads] must be at least 1 and is clamped to ULCBRUTE_MAX_THREADS. This
// never asks the OS how many CPUs there are: that is a different call on every
// platform, and the caller already needs the figure to estimate the wait. Read
// `threads_started` for how many it got.
//
// [progress] may be null, in which case the search cannot be stopped at all.
// [out_key] may not be null; on ULCBRUTE_OK it holds [base_key] with this
// segment's four bytes replaced, and on every other status it is left alone.
// Both are the caller's to allocate and outlive the call.
//
// Re-entrant: all of a search's state lives in this call, so two at once are
// correct and only share cores. See ULCBRUTE_BUSY for why there is no gate.
QUNLEASHED_EXPORT int qunleashed_ulc_recover_segment(
    const uint8_t* nonce,
    const uint8_t* base_key,
    int segment,
    int lfsr,
    int threads,
    struct ulcbrute_progress* progress,
    uint8_t* out_key);

// Which segment the nonce collected at each erase step can recover, indexed by
// how many key pages were zeroed when it was taken - which is also the index the
// firmware's challenge file keys its nonces by.
//
// Data rather than prose so the Dart side, the self-test and the table in the
// note above spell it once. A caller walks the index *downwards*, 3 to 0; see
// that note for why the order is not 0 to 3 and why this permutation is not the
// identity.
#define ULCBRUTE_SEGMENT_FOR_WIPED \
    { 2, 3, 0, 1 }

// How many hardware threads this machine has, or 0 for "no answer".
//
// An export rather than something Dart works out, for the reasons
// `faaccrack_bridge.c` gives for its own copy: the ABI requires the caller to
// pass a thread count, so the figure has to come from somewhere, and Dart's
// `Platform.numberOfProcessors` reports what the VM sees, which on Android is
// not reliably the count an app may actually use. 0 must be read as "pick a
// default", never as "no CPUs".
//
// Its own copy rather than a call into that library, because a feature should
// not stop working because a different engine failed to load.
QUNLEASHED_EXPORT uint32_t qunleashed_ulc_cpu_count(void);

// The size of the progress channel, so the Dart mirror can assert it matches.
//
// This closes the one hole the build cannot. The _Static_asserts above pin the
// layout on the C side, but nothing protects a hand-written Dart `Struct`: add
// a field there and Dart reads wrong offsets with no compile error and no link
// error. Here that would mean a progress bar reading `abort` as `permille` and
// a Stop that writes into `started` - so the search could not be stopped at
// all, which on a four-minute job is the difference between a button and a
// locked-up page.
QUNLEASHED_EXPORT uint32_t qunleashed_ulc_progress_size(void);

// Runs the known-answer tests the library can check about itself: the DES
// vectors, both LFSR predicates against a generated run, and a one-segment
// recovery of a planted key.
//
// Exported because a packaging fault is indistinguishable from a wrong answer
// from the app's side, and because the Apple unity build compiles this
// differently from every other target. Cheap: milliseconds, no allocation, no
// threads.
//
// Returns 0 when every check passed, or a negative number identifying the first
// that did not. The numbers are not an ABI anyone switches on; they go in a log
// line.
QUNLEASHED_EXPORT int qunleashed_ulc_selftest(void);

#endif // QUNLEASHED_ULCBRUTE_H
