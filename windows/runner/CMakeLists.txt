cmake_minimum_required(VERSION 3.14)
project(runner LANGUAGES CXX)

add_subdirectory("../../lib/modules/cpp" "${CMAKE_CURRENT_BINARY_DIR}/cpp")

# Define the application target. To change its name, change BINARY_NAME in the
# top-level CMakeLists.txt, not the value here, or `flutter run` will no longer
# work.
#
# Any new source files that you add to the application should be added here.
add_executable(${BINARY_NAME} WIN32
  "flutter_window.cpp"
  "main.cpp"
  "utils.cpp"
  "win32_window.cpp"
  "window_placement.cpp"
  "${FLUTTER_MANAGED_DIR}/generated_plugin_registrant.cc"
  "Runner.rc"
  "runner.exe.manifest"
)

# Apply the standard set of build settings. This can be removed for applications
# that need different build settings.
apply_standard_settings(${BINARY_NAME})

# Add preprocessor definitions for the build version.
target_compile_definitions(${BINARY_NAME} PRIVATE "FLUTTER_VERSION=\"${FLUTTER_VERSION}\"")
target_compile_definitions(${BINARY_NAME} PRIVATE "FLUTTER_VERSION_MAJOR=${FLUTTER_VERSION_MAJOR}")
target_compile_definitions(${BINARY_NAME} PRIVATE "FLUTTER_VERSION_MINOR=${FLUTTER_VERSION_MINOR}")
target_compile_definitions(${BINARY_NAME} PRIVATE "FLUTTER_VERSION_PATCH=${FLUTTER_VERSION_PATCH}")
target_compile_definitions(${BINARY_NAME} PRIVATE "FLUTTER_VERSION_BUILD=${FLUTTER_VERSION_BUILD}")

# Disable Windows macros that collide with C++ standard library functions.
target_compile_definitions(${BINARY_NAME} PRIVATE "NOMINMAX")

# Add dependency libraries and include directories. Add any application-specific
# dependencies here.
target_link_libraries(${BINARY_NAME} PRIVATE flutter flutter_wrapper_app)
target_link_libraries(${BINARY_NAME} PRIVATE "dwmapi.lib")
target_include_directories(${BINARY_NAME} PRIVATE "${CMAKE_SOURCE_DIR}")

# There is deliberately no `PLUGIN_BUNDLED_LIBRARIES` append here. There used
# to be, and it never did anything: `flutter/generated_plugins.cmake` carries a
# bare `set(PLUGIN_BUNDLED_LIBRARIES)` before its own loops, which clears it,
# and the parent includes that file after this subdirectory. The POST_BUILD
# copy below is what has always put these DLLs in the bundle.
#
# It is called out rather than silently deleted because the same seven lines on
# Linux were *not* masked by anything, and shipped a release where MIFARE and
# SubGHz seed recovery could not load their libraries at all - #338. Anyone
# adding a fifth library here should copy the POST_BUILD command, not that
# variable.

# Run the Flutter tool portions of the build. This must not be removed.
add_dependencies(${BINARY_NAME} flutter_assemble)
add_dependencies(${BINARY_NAME} qunleashed_mfkey32)
add_dependencies(${BINARY_NAME} qunleashed_hardnested)
add_dependencies(${BINARY_NAME} qunleashed_faaccrack)
add_dependencies(${BINARY_NAME} qunleashed_ulcbrute)

add_custom_command(TARGET ${BINARY_NAME} POST_BUILD
  COMMAND ${CMAKE_COMMAND} -E copy_if_different
    $<TARGET_FILE:qunleashed_mfkey32>
    $<TARGET_FILE:qunleashed_hardnested>
    $<TARGET_FILE:qunleashed_faaccrack>
    $<TARGET_FILE:qunleashed_ulcbrute>
    $<TARGET_FILE_DIR:${BINARY_NAME}>
)
