cmake_minimum_required(VERSION 3.24)
project(ZDaslangStockBenchmark LANGUAGES C CXX)
set(ZDAS_UPSTREAM_DIR "" CACHE PATH "Disposable exact upstream checkout")
set(ZDAS_GENERATED "" CACHE PATH "Generated standalone C++ AOT output directory")
if(NOT EXISTS "${ZDAS_UPSTREAM_DIR}/include/daScript/daScript.h")
    message(FATAL_ERROR "Provide ZDAS_UPSTREAM_DIR")
endif()
find_package(Git REQUIRED)
execute_process(COMMAND "${GIT_EXECUTABLE}" -C "${ZDAS_UPSTREAM_DIR}" rev-parse HEAD
    OUTPUT_VARIABLE pin OUTPUT_STRIP_TRAILING_WHITESPACE COMMAND_ERROR_IS_FATAL ANY)
execute_process(COMMAND "${GIT_EXECUTABLE}" -C "${ZDAS_UPSTREAM_DIR}" diff --quiet HEAD -- COMMAND_ERROR_IS_FATAL ANY)
if(NOT pin STREQUAL "354993026c249ba1c13dd4393b54e34681777951")
    message(FATAL_ERROR "Expected exact upstream pin, got ${pin}")
endif()
if(NOT CMAKE_BUILD_TYPE STREQUAL "Release")
    message(FATAL_ERROR "Release only: debug results are not a performance baseline")
endif()
# Installed system LLVM; never allow upstream's prebuilt download fallback.
find_package(LLVM 22.1.5 CONFIG REQUIRED)
if(NOT LLVM_PACKAGE_VERSION MATCHES "^22\\.1\\.")
    message(FATAL_ERROR "Expected LLVM 22.1.x")
endif()
set(FETCHCONTENT_FULLY_DISCONNECTED ON CACHE BOOL "No upstream downloads" FORCE)
foreach(feature FLEX_BISON CLANG_BIND CUDA SMT HV GLFW IMGUI VULKAN AUDIO STDDLG
        MESHOPTIMIZER STBIMAGE METAL ACCELERATE CLIPBOARD PUGIXML SQLITE CRYPTO
        TERMINAL AOT_EXAMPLES TUTORIAL TESTS)
    set(DAS_${feature}_DISABLED ON CACHE BOOL "Disable unrelated optional examples/SDKs" FORCE)
endforeach()
set(DAS_LLVM_DISABLED OFF CACHE BOOL "Enable pinned upstream LLVM path" FORCE)
set(DAS_TOOLS_DISABLED OFF CACHE BOOL "Enable stock CLI" FORCE)
# Pinned utils CMake references tree_sitter_daslang even when tests are disabled.
set(DAS_TREE_SITTER_DISABLED OFF CACHE BOOL "Required by upstream utils target graph" FORCE)
set(DAS_MAX_HW_JOBS 2 CACHE STRING "Bound worker pool" FORCE)
set(DAS_CPP_EXCEPTIONS OFF CACHE BOOL "Stock default no-RTTI runtime profile" FORCE)
set(DAS_BUILD_DOCUMENTATION OFF CACHE BOOL "No docs" FORCE)
add_subdirectory("${ZDAS_UPSTREAM_DIR}" "${CMAKE_CURRENT_BINARY_DIR}/upstream" EXCLUDE_FROM_ALL)
# Build stock CLI and runtime separately. AOT host becomes available after -ctx.
if(ZDAS_GENERATED)
    find_package(Threads REQUIRED)
    add_executable(zdas_benchmark_cpp_aot "${ZDAS_GENERATED}/cpp_aot_host.cpp" "${ZDAS_GENERATED}/scalar_branch.das.cpp")
    target_compile_features(zdas_benchmark_cpp_aot PRIVATE cxx_std_17)
    # Match upstream Release's CMakeCommon.txt and the chosen default runtime
    # (not RTTI-enabled/exception build); otherwise generated C++ refers to
    # typeinfo intentionally absent from the stock runtime.
    target_compile_definitions(zdas_benchmark_cpp_aot PRIVATE DAS_NO_ASSERTIONS DAS_MAX_HW_JOBS=2 DAS_FUSION=2)
    if(NOT MSVC)
        target_compile_options(zdas_benchmark_cpp_aot PRIVATE -fno-rtti -fwrapv -fomit-frame-pointer -fno-stack-protector)
    endif()
    target_include_directories(zdas_benchmark_cpp_aot PRIVATE "${ZDAS_GENERATED}"
        "${ZDAS_UPSTREAM_DIR}/include" "${ZDAS_UPSTREAM_DIR}/3rdparty/fmt/include")
    target_link_libraries(zdas_benchmark_cpp_aot PRIVATE libDaScript_runtime Threads::Threads)
endif()
