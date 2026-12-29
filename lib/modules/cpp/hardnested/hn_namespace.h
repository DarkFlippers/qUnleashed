//-----------------------------------------------------------------------------
// Namespace this lib's vendored crapto1/crypto1/bucketsort symbols with an `hn_`
// prefix. They are the same (Proxmark3-derived) symbols as the crapto1 in
// qunleashed_mfkey32 - whose lfsr_recovery32 has since been fixed to return
// NULL on every allocation failure, which nothing here calls.
//
// The two libraries are separate binaries on every platform, Apple's frameworks
// included, so nothing needs the prefix today. It is what keeps the 19 shared
// names (crypto1_word, lfsr_recovery32, ...) from being duplicate-symbol link
// errors the day both are linked into one.
//
// Force-included into every hardnested source (see CMakeLists.txt / the Apple
// podspec), so both the definitions and all internal callers are renamed
// consistently. The functions Dart looks up are not among them.
//-----------------------------------------------------------------------------
#ifndef QUNLEASHED_HN_NAMESPACE_H
#define QUNLEASHED_HN_NAMESPACE_H

#define crypto1_bit hn_crypto1_bit
#define crypto1_byte hn_crypto1_byte
#define crypto1_create hn_crypto1_create
#define crypto1_deinit hn_crypto1_deinit
#define crypto1_destroy hn_crypto1_destroy
#define crypto1_get_lfsr hn_crypto1_get_lfsr
#define crypto1_init hn_crypto1_init
#define crypto1_word hn_crypto1_word
#define lfsr_common_prefix hn_lfsr_common_prefix
#define lfsr_prefix_ks hn_lfsr_prefix_ks
#define lfsr_recovery32 hn_lfsr_recovery32
#define lfsr_recovery64 hn_lfsr_recovery64
#define lfsr_rollback_bit hn_lfsr_rollback_bit
#define lfsr_rollback_byte hn_lfsr_rollback_byte
#define lfsr_rollback_word hn_lfsr_rollback_word
#define prng_successor hn_prng_successor
#define bucket_sort_intersect hn_bucket_sort_intersect
#define nonce_distance hn_nonce_distance
#define validate_prng_nonce hn_validate_prng_nonce

#endif // QUNLEASHED_HN_NAMESPACE_H
