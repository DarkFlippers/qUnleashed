cmake_minimum_required(VERSION 3.13)
project(qunleashed_ulcbrute LANGUAGES C)

# Ultralight-C counterfeit key recovery: four 2^28 searches over 2TDEA keys.
# `ulcbrute.h` carries the attack and the credit.
#
# No per-instruction-set variants, unlike the two SIMD engines beside it. The
# inner loop is a DES key schedule and two or three DES block applications,
# which is table lookups and 32-bit shifts - there is no bitslicing here to
# widen, and nothing for AVX2 to do that the scalar code does not already do.
# Throughput comes from the thread count instead, and that scales: measured on a
# 32-core desktop (gcc 14, -O2) with `test/ulcbrute_cli bench`, a whole-space
# sweep ran at 2.4M candidates/s on one thread, 18.9M on eight and 48.4M on
# thirty-two.
#
# pthread_shim.h lives with the hardnested library and is shared rather than
# copied, the same way faaccrack shares it. Only the clang-cl/MSVC branch of
# `ulcbrute.c` includes it; everywhere else that include resolves to the real
# <pthread.h>.
set(ULCBRUTE_SHIM_DIR "${CMAKE_CURRENT_SOURCE_DIR}/../hardnested")

add_library(qunleashed_ulcbrute SHARED
  ulcbrute.c
  ulcbrute_selftest.c
  ulc_des.c
)

target_include_directories(qunleashed_ulcbrute PRIVATE
  "${CMAKE_CURRENT_SOURCE_DIR}"
  "${ULCBRUTE_SHIM_DIR}"
)

set_target_properties(qunleashed_ulcbrute PROPERTIES
  C_STANDARD 11
  # Required, not preferred, for the reason hardnested's build gives: ulcbrute.h
  # asserts its own progress-struct layout with _Static_assert, so a toolchain
  # that silently decayed to C99 would turn a layout guard into a compile error
  # with a misleading message.
  C_STANDARD_REQUIRED ON
  POSITION_INDEPENDENT_CODE ON
)

# Perf: -O3 on GCC/Clang, as both sibling engines pin and as this library's own
# Apple podspec already does. Pinned rather than inherited because a build that
# takes whatever CMAKE_BUILD_TYPE offers measures 2.16x slower at -O0 - 27.8M
# candidates/s against 60.0M - which turns a 16-second recovery into 34. Release
# builds get it from the ambient config either way; this is about the Debug and
# Profile builds a maintainer measures in. MSVC uses its own default.
if(NOT MSVC)
  target_compile_options(qunleashed_ulcbrute PRIVATE -O3)
endif()

# Threads: real pthreads on Linux/Android/macOS/iOS and MinGW (winpthreads);
# clang-cl/MSVC use the shim, which needs no extra library.
if(NOT (WIN32 AND NOT MINGW))
  find_package(Threads REQUIRED)
  target_link_libraries(qunleashed_ulcbrute PRIVATE Threads::Threads)
endif()

if(WIN32)
  target_compile_definitions(qunleashed_ulcbrute PRIVATE _CRT_SECURE_NO_WARNINGS)
endif()

# `test/ulcbrute_cli.c` is deliberately not a target here. It is a desktop
# front end for checking this library against a real challenge file, built by
# hand from the command line in its own header comment, and nothing shipped
# links it.
