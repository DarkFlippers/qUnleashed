//-----------------------------------------------------------------------------
// Apple (CocoaPods) unity build for qunleashed_mfkey32.
//
// Podspecs cannot reference sources outside their own tree, and Xcode compiles
// each file once, so this forwarder #includes the library's sources into a
// single translation unit - the same approach the other pods here take.
//
// The CMake platforms (Windows, Linux, Android) compile the files individually
// instead; this file is Apple-only and is not part of the CMake target.
//
// crypto1.c comes before crapto1.c on purpose. crapto1.c defines a macro named
// `filter`, and crypto1.c defines a function of that name when the compiler
// optimizes for size - which is what Xcode does unless it is told otherwise.
//-----------------------------------------------------------------------------
#include "../../nfc-tools/mfkey32v2/crapto1/crypto1.c"
#include "../../nfc-tools/mfkey32v2/crapto1/crapto1.c"
#include "../../nfc-tools/mfkey32v2/crapto1/bucketsort.c"
#include "../mfkey32_bridge.c"
#include "../nested_bridge.c"
