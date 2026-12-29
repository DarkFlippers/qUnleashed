// QUNLEASHED_EXPORT marks every function Dart looks up by name.
//
// One definition for all the native libraries, included by relative path. A
// quoted include is looked for beside the file that has it first, so the CMake
// targets and the Apple unity files find this with no search path of their own.
//
// `used` is not redundant with `visibility`: visibility says who may see a
// symbol, `used` says the compiler must emit it even though nothing in the
// translation unit uses it. On Mach-O clang lowers that to `.no_dead_strip`,
// which is what makes ld64 keep it. The _WIN32 branch never needs it - dllexport
// already implies it.
//
// Every library ships as a shared one today - on Apple as a framework, one per
// pod - and there an exported global is kept by the linker as it is, so `used`
// saves nothing. It saves an entry point that is linked into an executable.
// qunleashed_mfkey32 was, on macOS and iOS: ld64 roots an executable's
// dead-stripping at its entry point, only Dart calls these functions, and it
// does so through DynamicLibrary.process(), which the linker cannot see. Every
// MIFARE recovery path was dead on both platforms (#229).
//
// It does not save one in a static library. The linker takes a member of an
// archive only when something already refers to a symbol inside it, and nothing
// does - which is why both Podfiles say `use_frameworks!` and not static ones.
//
// Two guards hold it: test/ffi_export_test.dart on every PR, and
// .github/scripts/check_ffi_exports.sh against the linked bundle at release.
#ifndef QUNLEASHED_EXPORT_H
#define QUNLEASHED_EXPORT_H

#if defined(_WIN32)
#define QUNLEASHED_EXPORT __declspec(dllexport)
#else
#define QUNLEASHED_EXPORT __attribute__((visibility("default"), used))
#endif

#endif // QUNLEASHED_EXPORT_H
