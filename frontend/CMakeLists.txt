cmake_minimum_required(VERSION 3.24)
project(ZDaslangFrontendProbe LANGUAGES C CXX)

set(ZDAS_UPSTREAM_DIR "" CACHE PATH "Exact GaijinEntertainment/daScript checkout")
set(ZDAS_UPSTREAM_PIN 354993026c249ba1c13dd4393b54e34681777951)
if(NOT EXISTS "${ZDAS_UPSTREAM_DIR}/include/daScript/daScript.h")
    message(FATAL_ERROR "Provide ZDAS_UPSTREAM_DIR with the pinned upstream checkout")
endif()
find_package(Git REQUIRED)
execute_process(COMMAND "${GIT_EXECUTABLE}" -C "${ZDAS_UPSTREAM_DIR}" rev-parse HEAD
    RESULT_VARIABLE pin_status OUTPUT_VARIABLE actual_pin OUTPUT_STRIP_TRAILING_WHITESPACE)
if(NOT pin_status EQUAL 0 OR NOT actual_pin STREQUAL ZDAS_UPSTREAM_PIN)
    message(FATAL_ERROR "Expected daScript ${ZDAS_UPSTREAM_PIN}, got ${actual_pin}")
endif()
execute_process(COMMAND "${GIT_EXECUTABLE}" -C "${ZDAS_UPSTREAM_DIR}" diff --quiet HEAD --
    RESULT_VARIABLE dirty_status)
if(NOT dirty_status EQUAL 0)
    message(FATAL_ERROR "Tracked upstream source modifications are not allowed in the pin probe")
endif()
# Dedicated interpreter/AST probe. No optional libraries, SDK installs, code
# regeneration or LLVM fetching. The exact upstream parser outputs are tracked.
foreach(feature FLEX_BISON CLANG_BIND LLVM CUDA SMT HV GLFW IMGUI VULKAN AUDIO STDDLG
        MESHOPTIMIZER STBIMAGE METAL ACCELERATE CLIPBOARD PUGIXML SQLITE CRYPTO TOOLS
        TREE_SITTER TERMINAL AOT_EXAMPLES TUTORIAL TESTS)
    set(DAS_${feature}_DISABLED ON CACHE BOOL "Disabled in isolated frontend probe" FORCE)
endforeach()
set(DAS_BUILD_DOCUMENTATION OFF CACHE BOOL "No docs build" FORCE)
set(DAS_MAX_HW_JOBS 2 CACHE STRING "Bound upstream worker pool" FORCE)
set(DAS_CPP_EXCEPTIONS OFF CACHE BOOL "Match stock default exception policy" FORCE)
add_subdirectory("${ZDAS_UPSTREAM_DIR}" "${CMAKE_CURRENT_BINARY_DIR}/upstream" EXCLUDE_FROM_ALL)

# The C ABI is isolated in a dynamic library so Zig does not link through the
# upstream C++ ABI or access any C++ data layouts itself.
add_library(zdaslang_frontend SHARED upstream_bridge.cpp)
target_compile_features(zdaslang_frontend PRIVATE cxx_std_17)
target_include_directories(zdaslang_frontend PRIVATE
    "${CMAKE_CURRENT_SOURCE_DIR}/../src"
    "${ZDAS_UPSTREAM_DIR}/include"
    "${ZDAS_UPSTREAM_DIR}/3rdparty/fmt/include")
target_compile_definitions(zdaslang_frontend PRIVATE DAS_MAX_HW_JOBS=2 ZDAS_ENABLE_CONTEXT_DISPATCH=1)
target_link_libraries(zdaslang_frontend PRIVATE libDaScript)
set_target_properties(zdaslang_frontend PROPERTIES
    LIBRARY_OUTPUT_DIRECTORY "${CMAKE_CURRENT_BINARY_DIR}/bridge-lib"
    RUNTIME_OUTPUT_DIRECTORY "${CMAKE_CURRENT_BINARY_DIR}/bridge-lib"
    CXX_VISIBILITY_PRESET hidden VISIBILITY_INLINES_HIDDEN YES)
