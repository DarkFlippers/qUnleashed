"""Assemble `ulc_des.c` from Mbed TLS's `library/des.c`.

    python3 tool/gen_ulc_des.py <path to mbedtls/library/des.c>

Writes `ulc_des.c` beside the tool's parent directory. Run it only to re-derive
the file against a newer upstream; the output is committed, and the build does
not call this.

Why a generator and not a copy-paste: eight 64-entry S-box tables, two 16-entry
PC-1 tables and three permutation macros are exactly the kind of thing that ends
up wrong in one entry and still passes most of the FIPS vectors. Every region is
cut out between markers and checked for the count of constants it should carry,
so a transcription error cannot survive this script, and a future upstream that
has moved the code around fails the assertions instead of writing a plausible
file.

The known-answer tests in `test/ulc_des_selftest.c` are what prove the result;
this only keeps the input honest.
"""

import io
import os
import re
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
OUT = os.path.join(os.path.dirname(HERE), "ulc_des.c")

HEADER = '''// DES, cut down to what a 2TDEA brute force needs. GENERATED - see below.
//
// Derived from Mbed TLS `library/des.c` (Copyright The Mbed TLS Contributors,
// SPDX-License-Identifier: Apache-2.0 OR GPL-2.0-or-later) by
// `tool/gen_ulc_des.py`, which cuts the tables, the permutation macros, the key
// schedule and the block function out of upstream rather than retyping them.
// Edit that script, not this file.
//
// What this file changes from upstream, all of it to serve a brute force that
// builds a key schedule per candidate:
//
//  * No context struct, no init/free, no error returns. A schedule is a bare
//    `uint32_t[32]` the caller owns. A malloc per candidate key would cost more
//    than the cipher it is for.
//  * No parity check and no weak-key check. Every key searched here has its low
//    bits cleared - that is why the space is 2^28 and not 2^32 - so a parity
//    check would reject all of them. Upstream's key schedule ignores parity
//    too: PC-1 does not select those bits.
//  * No CBC, no 3DES wrapper, no odd-parity table. `ulcbrute.c` assembles the
//    three DES applications itself, because two of the three schedules are
//    fixed for a whole search and only the third moves.
//  * Byte order through `ulc_get_be32`/`ulc_put_be32` from the header, so this
//    is endian-independent on every target.
//
// Everything dropped was dropped because nothing here calls it.
#include "ulc_des.h"

#include <stdint.h>

'''

SETKEY_WRAPPERS = '''
void ulc_des_setkey_enc(uint32_t sk[ULC_DES_SUBKEYS], const uint8_t key[ULC_DES_KEY_SIZE]) {
    ulc_des_setkey(sk, key);
}

void ulc_des_setkey_dec(uint32_t sk[ULC_DES_SUBKEYS], const uint8_t key[ULC_DES_KEY_SIZE]) {
    ulc_des_setkey(sk, key);

    // Decryption is the same schedule in reverse round order, swapped as pairs:
    // round 0's two words trade with round 15's, and so on inwards.
    for (int i = 0; i < 16; i += 2) {
        uint32_t t = sk[i];
        sk[i] = sk[30 - i];
        sk[30 - i] = t;
        t = sk[i + 1];
        sk[i + 1] = sk[31 - i];
        sk[31 - i] = t;
    }
}
'''


def main(argv):
    if len(argv) != 2:
        sys.stderr.write(__doc__)
        return 2
    lines = io.open(argv[1], encoding="utf-8").read().split("\n")

    def line_of(needle, start=0):
        for i in range(start, len(lines)):
            if needle in lines[i]:
                return i
        raise AssertionError("not found in upstream: " + needle)

    def to_closing_brace(i):
        while lines[i].strip() != "};":
            i += 1
        return i

    first = line_of("static const uint32_t SB1[64] =")
    last = to_closing_brace(line_of("static const uint32_t SB8[64] =", first))
    sboxes = "\n".join(lines[first : last + 1])
    assert sboxes.count("static const uint32_t SB") == 8, "expected eight S-boxes"
    assert sboxes.count("0x") == 8 * 64, "expected 512 S-box entries, got %d" % sboxes.count("0x")

    first = line_of("static const uint32_t LHs[16] =")
    last = to_closing_brace(line_of("static const uint32_t RHs[16] =", first))
    pc1 = "\n".join(lines[first : last + 1])
    assert pc1.count("0x") == 32, "expected 32 PC-1 entries, got %d" % pc1.count("0x")

    # The three permutation macros, in upstream order, stopping before the SWAP
    # helper that follows them: the decryption schedule here open-codes that.
    first = line_of("#define DES_IP(X, Y)")
    macros = "\n".join(lines[first : line_of("#define SWAP(a, b)", first)]).rstrip()
    for name in ("DES_IP", "DES_FP", "DES_ROUND"):
        assert "#define %s" % name in macros, "missing macro " + name

    first = line_of("void mbedtls_des_setkey(uint32_t SK[32]")
    last = line_of("#endif /* !MBEDTLS_DES_SETKEY_ALT */", first)
    while lines[last].strip() != "}":
        last -= 1
    setkey_body = "\n".join(lines[first + 2 : last]).rstrip()
    assert "Permuted Choice 1" in setkey_body, "key schedule body not recognised"
    assert setkey_body.count("*SK++") == 2, "expected two subkey words per round"

    first = line_of("int mbedtls_des_crypt_ecb(mbedtls_des_context *ctx,")
    while "{" not in lines[first]:
        first += 1
    last = line_of("#endif /* !MBEDTLS_DES_CRYPT_ECB_ALT */", first)
    while lines[last].strip() != "}":
        last -= 1
    crypt_body = "\n".join(lines[first + 1 : last]).rstrip()
    assert "DES_IP(X, Y)" in crypt_body and "DES_FP(Y, X)" in crypt_body, "block body not recognised"

    text = "".join(
        [
            HEADER,
            "/*\n * Expanded DES S-boxes\n */\n",
            sboxes,
            "\n\n",
            pc1,
            "\n\n",
            macros,
            "\n\n",
            "// The key schedule, upstream's body unchanged. Writes 32 words, two per round,\n"
            "// which is what DES_ROUND consumes per call.\n"
            "static void ulc_des_setkey(uint32_t SK[ULC_DES_SUBKEYS],\n"
            "                           const uint8_t key[ULC_DES_KEY_SIZE]) {\n",
            setkey_body,
            "\n}\n",
            SETKEY_WRAPPERS,
            "\nvoid ulc_des_crypt_block(const uint32_t sk[ULC_DES_SUBKEYS],\n"
            "                         const uint8_t input[ULC_DES_BLOCK_SIZE],\n"
            "                         uint8_t output[ULC_DES_BLOCK_SIZE]) {\n",
            crypt_body,
            "\n}\n",
        ]
    )

    # Upstream's byte-order macros and `int` returns do not survive the trim, so
    # rewrite them here rather than leave a reader to wonder where they went.
    text = re.sub(r"MBEDTLS_GET_UINT32_BE\(([^,]+), (\d+)\)", r"ulc_get_be32(\1 + \2)", text)
    text = re.sub(
        r"MBEDTLS_PUT_UINT32_BE\(([^,]+), ([^,]+), (\d+)\)", r"ulc_put_be32(\1, \2 + \3)", text
    )
    text = text.replace(
        "    int i;\n    uint32_t X, Y, T, *SK;\n\n    SK = ctx->sk;",
        "    uint32_t X, Y, T;\n    const uint32_t *SK = sk;",
    )
    text = text.replace("    int i;\n    uint32_t X, Y, T;", "    uint32_t X, Y, T;")
    text = text.replace("for (i = 0; i <", "for (int i = 0; i <")
    text = text.replace("\n    return 0;\n", "\n")
    text = text.replace("ulc_get_be32(key + 0)", "ulc_get_be32(key)")
    text = text.replace("ulc_get_be32(input + 0)", "ulc_get_be32(input)")
    text = text.replace("ulc_put_be32(Y, output + 0)", "ulc_put_be32(Y, output)")

    stray = [l for l in text.split("\n") if "mbedtls" in l or "MBEDTLS" in l]
    assert not stray, "upstream names left in the output: %r" % stray

    io.open(OUT, "w", encoding="utf-8", newline="\n").write(text)
    sys.stdout.write("wrote %s, %d lines\n" % (OUT, text.count("\n")))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
