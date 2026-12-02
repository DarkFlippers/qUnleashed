//-----------------------------------------------------------------------------
// Apple (CocoaPods) unity build for qunleashed_ulcbrute.
//
// Podspecs cannot reference sources outside their own tree, and Xcode compiles
// each file once, so this forwarder #includes the library's sources one level up
// into a single translation unit - the same approach the hardnested and
// faaccrack pods take.
//
// The CMake platforms (Windows, Linux, Android) compile the files individually
// instead; this file is Apple-only and is not part of the CMake target.
//
// `ulcbrute_selftest.c` is included here as well as in the CMake target, and
// that is the point: this unity build is the one compilation of this library
// that no other platform's build exercises, so the self-test has to be inside
// it. See its header comment for what the sibling libraries shipped broken on
// Apple before that was true of them.
//-----------------------------------------------------------------------------
#include "../ulc_des.c"
#include "../ulcbrute.c"
#include "../ulcbrute_selftest.c"
