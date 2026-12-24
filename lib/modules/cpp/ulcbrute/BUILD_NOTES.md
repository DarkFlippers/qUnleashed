# qunleashed_ulcbrute — build notes

Ultralight-C counterfeit key recovery. `ulcbrute.h` carries the attack, the
credit and the ABI; this file is what the build does and why.

## What is in here

| file | what it is |
|---|---|
| `ulcbrute.h` | the ABI: statuses, the progress channel, the three entry points |
| `ulcbrute_i.h` | the two nonce generators, shared with the self-test |
| `ulcbrute.c` | the work pool, the threading, the per-candidate inner loop |
| `ulcbrute_selftest.c` | known-answer tests, exported |
| `ulc_des.c` | **generated** — see below |
| `ulc_des.h` | hand-written interface to the above |
| `tool/gen_ulc_des.py` | the generator |
| `test/ulcbrute_cli.c` | a desktop front end, built by hand, shipped nowhere |

## `ulc_des.c` is generated

It is cut out of Mbed TLS's `library/des.c` by `tool/gen_ulc_des.py`:

```sh
python3 tool/gen_ulc_des.py path/to/mbedtls/library/des.c
```

The output is committed, the build does not run the generator, and the generator
is only for re-deriving the file against a newer upstream.

Why a generator rather than a copy-paste: eight 64-entry S-box tables, two
16-entry PC-1 tables and three permutation macros are exactly the kind of thing
that ends up wrong in one entry and still passes most of the FIPS vectors. Every
region is cut between markers and checked for the count of constants it should
carry, so a transcription error cannot survive the script, and an upstream that
has moved the code around fails an assertion instead of writing a plausible
file.

Licence: Mbed TLS is `Apache-2.0 OR GPL-2.0-or-later`, so it travels into this
GPLv3 app under either arm. The attribution is in the generated file's header
and the generator reproduces it.

## The inner loop does not rebuild the key schedule

The obvious shape of this search is: make a candidate, build its DES key
schedule, apply the cipher two or three times, test the result. The schedule is
not a rounding error against the cipher — it measured at roughly 45% of a
three-application candidate and 57% of a two-application one — and it does not
need rebuilding.

The DES key schedule is PC-1, two rotations a round, and PC-2. Bit selections,
all of them, so it is **linear over GF(2) in the key bits**: `sk(k ^ d)` is
`sk(k) ^ sk(d)`, and `sk(0)` is zero. So the sweep walks each slot in Gray-code
order, where consecutive candidates differ in exactly one key bit, and carries
the schedule with one XOR of a precomputed word set per step instead of building
all 32 words again. One full schedule per slot — 65536 candidates — and 32 XORs
each after that.

Three things make that safe rather than clever:

- **Coverage is unchanged.** The Gray code is a bijection on 2^28 and slots still
  partition the space, so every candidate is still visited exactly once. Only the
  order inside a slot changes, and nothing depends on it — `permille` comes from
  the slot counter.
- **The identity is asserted, not assumed.** `ulcbrute_selftest.c` checks
  `sk(a ^ b) == sk(a) ^ sk(b)` and `sk(0) == 0` in both directions. Every other
  check in that file builds its schedules the slow way, so without this one a
  broken assumption here would show up only as "this card is not recoverable".
- **The answer is unchanged.** The committed card still recovers to the same
  sixteen bytes, which is what `.github/scripts/check_ulcbrute_engine.sh` runs.

The MIFARE Classic predicate got the same treatment for the same reason: its
first comparison is sixteen LFSR steps deep, and sixteen steps of a linear
recurrence is a linear map on sixteen bits, so it is two byte tables and an XOR
(`ulc_mfc_step16`). The reference loop stays in the file and the self-test holds
the two to the same answers, over every one of the 65536 states for the table and
over real and spoiled runs for the predicate.

## No SIMD variants

Unlike `hardnested` and `faaccrack`, which compile one object per instruction set
and pick at runtime, this library is built once.

What is left in the inner loop after the above is two or three DES block
applications: table lookups and 32-bit shifts, with a data dependency between
rounds. There is no bitslicing to widen and nothing for AVX2 to do that the
scalar code does not already do. Throughput comes from the thread count, and it
scales near-linearly to about eight threads and sublinearly past that — measured
with `test/ulcbrute_cli bench` on a 32-core desktop (gcc 14.2, `-O2`),
whole-space sweep of 2^28 candidates:

| threads | time | candidates/s | before the schedule reuse |
|---|---|---|---|
| 1 | 64.1 s | 4.2 M | 110.9 s, 2.4 M |
| 8 | 8.5 s | 31.6 M | 14.2 s, 18.9 M |
| 32 | 2.7 s | 100.4 M | 5.6 s, 48.4 M |

One measured thing is still on the table and not done: the initial and final
permutations are reapplied per block, so chaining the applications in registers
would drop one IP per application and all but one FP per candidate — about 19%
on top of the above. It needs a rounds-only entry point in `ulc_des.c`, which is
generated, so it is a change to `tool/gen_ulc_des.py` as well, and the generated
file's job is to be a faithful copy of upstream.

A full recovery is four sweeps, but two of the four segments take the
two-application branch rather than the three-application one, so the whole job
costs about 3.5 worst-case sweeps — and it stops at whichever index each answer
sits at, so the average is about half of that: roughly 1.75 sweeps.

Nobody has measured this on a phone yet. The figure a caller should reason from
is the single-thread rate above divided by however much slower one of its cores
is.

## Threads

`pthread_shim.h` belongs to the hardnested library and is shared rather than
copied, the same way faaccrack's build shares it. The include resolves to the
real `<pthread.h>` everywhere except clang-cl and MSVC, which ship none; the
include path comes from `CMakeLists.txt` and from the podspec's
`HEADER_SEARCH_PATHS`.

## Where the library has to be named

Adding a native library to this app is one `add_subdirectory` and five other
edits. All of them are done for this one, and the next library will need the
same five. `test/ffi_export_test.dart` fails if one of these files and
`native.dart` disagree. One more edit is not checked: the file that defines
`QUNLEASHED_EXPORT` goes into `_bridges` in that test.

- `lib/modules/cpp/CMakeLists.txt` — `add_subdirectory`. Android needs nothing
  else: its Gradle build points at that file and packages every shared library
  it produces.
- `windows/runner/CMakeLists.txt` — `add_dependencies` **and** the `POST_BUILD`
  copy, which is the only route into the Windows bundle.
- `linux/runner/CMakeLists.txt` — `add_dependencies` **and**
  `QUNLEASHED_FFI_LIBRARIES`, which is the only route into the Linux bundle.
- `ios/Podfile` and `macos/Podfile` — a development pod pointing at `apple/`.
- `lib/services/native.dart` — one opener, beside the per-platform rules rather
  than next to the feature, so there is one copy of those rules.

`test/ffi_export_test.dart` names `ulcbrute.h` rather than a bridge `.c`,
because this library has no separate bridge translation unit: its entry points
*are* the library, so `QUNLEASHED_EXPORT` is defined in the header and applied
to the definitions. `.github/scripts/check_ffi_exports.sh` needed no edit — it
derives the symbol list from every `QUNLEASHED_EXPORT` definition under
`lib/modules/cpp`.

## The desktop front end

```sh
cd test
cc -O2 -I.. -I../../hardnested ulcbrute_cli.c ../ulcbrute.c \
   ../ulcbrute_selftest.c ../ulc_des.c -lpthread -o ulcbrute_cli

./ulcbrute_cli selftest
./ulcbrute_cli recover /path/to/0415910A599612.nfc 8
./ulcbrute_cli bench 8
```

It parses the firmware's challenge file directly, so a file a Flipper wrote can
be cracked without a phone in the loop. That is how this library was first
checked against a real card: a USCUID-UL's five nonces, recovered here and
independently by Proxmark3's `tools/mfulc_des_brute`, which agreed on all
sixteen bytes.

That card's challenge file is committed as `test/0415910A599612.nfc` and
`.github/scripts/check_ulcbrute_engine.sh` recovers it on every CI run. It is a
real card rather than a generated fixture on purpose: a synthetic file would
have to be built from this code's own idea of the byte order and the
nonce-to-segment pairing, so it would be self-consistent and pass whether or not
that idea matches the silicon. The whole reason the engine is trustworthy is
that this file came off a card and two independent implementations agree about
what is in it.

**It is a real card's key material.** Anyone with the file can compute the key
to the card with that UID. The card it came from is a test card whose key has
been overwritten since, which is what makes publishing it reasonable; a fixture
taken from a card anybody relies on would not be.
