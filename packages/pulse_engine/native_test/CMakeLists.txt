# Native build + tests for the Pulsebox engine (no Flutter needed).
#
#   cmake -S . -B build -DCMAKE_BUILD_TYPE=Release && cmake --build build -j && ctest --test-dir build
#   Sanitizers: -DPE_SANITIZE=address   (ASan + UBSan)
#               -DPE_SANITIZE=thread    (TSan)
cmake_minimum_required(VERSION 3.20)
project(pulse_engine_native LANGUAGES C CXX)
enable_testing()

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_CXX_EXTENSIONS OFF)
if(NOT CMAKE_BUILD_TYPE)
  set(CMAKE_BUILD_TYPE RelWithDebInfo)
endif()

set(PE_SANITIZE "" CACHE STRING "Sanitizer build: '', 'address' (ASan+UBSan) or 'thread' (TSan)")
option(PE_WERROR "Treat warnings as errors" ON)

set(PE_SRC ${CMAKE_CURRENT_SOURCE_DIR}/../src)
find_package(Threads REQUIRED)

set(PE_WARNINGS -Wall -Wextra)
if(PE_WERROR)
  list(APPEND PE_WARNINGS -Werror)
endif()

if(PE_SANITIZE STREQUAL "address")
  add_compile_options(-fsanitize=address,undefined -fno-sanitize-recover=undefined -fno-omit-frame-pointer)
  add_link_options(-fsanitize=address,undefined)
elseif(PE_SANITIZE STREQUAL "thread")
  add_compile_options(-fsanitize=thread -fno-omit-frame-pointer)
  add_link_options(-fsanitize=thread)
elseif(NOT PE_SANITIZE STREQUAL "")
  message(FATAL_ERROR "PE_SANITIZE must be '', 'address' or 'thread'")
endif()

function(pe_engine_target name kind)
  add_library(${name} ${kind} ${PE_SRC}/unity.cpp)
  target_include_directories(${name} PUBLIC ${PE_SRC}/include ${PE_SRC}/third_party/miniaudio ${PE_SRC})
  target_compile_options(${name} PRIVATE ${PE_WARNINGS})
  target_link_libraries(${name} PUBLIC Threads::Threads m ${CMAKE_DL_LIBS})
  set_target_properties(${name} PROPERTIES POSITION_INDEPENDENT_CODE ON)
endfunction()

# The shipped artefact: only the PE_API symbols are exported.
pe_engine_target(pulse_engine SHARED)
set_target_properties(pulse_engine PROPERTIES CXX_VISIBILITY_PRESET hidden VISIBILITY_INLINES_HIDDEN ON)

# Same TU as a static library so tests can reach internal hooks.
pe_engine_target(pulse_engine_static STATIC)

set(PE_OUT_DIR ${CMAKE_CURRENT_SOURCE_DIR}/out)

function(pe_test name)
  add_executable(${name} ${name}.cpp)
  target_link_libraries(${name} PRIVATE pulse_engine_static)
  target_compile_options(${name} PRIVATE ${PE_WARNINGS})
  target_compile_definitions(${name} PRIVATE PE_OUT_DIR="${PE_OUT_DIR}")
endfunction()

set(PE_TESTS test_spsc test_abi test_sequencer test_voices test_motion test_arp test_samples test_fuzz test_concurrency test_v3 test_wire test_fx_slots test_v31)
foreach(t ${PE_TESTS})
  pe_test(${t})
  add_test(NAME ${t} COMMAND ${t})
endforeach()
set_tests_properties(${PE_TESTS} PROPERTIES TIMEOUT 600)
if(PE_SANITIZE STREQUAL "address")
  set_tests_properties(${PE_TESTS} PROPERTIES
    ENVIRONMENT "LSAN_OPTIONS=suppressions=${CMAKE_CURRENT_SOURCE_DIR}/lsan.supp;UBSAN_OPTIONS=print_stacktrace=1:halt_on_error=1")
endif()

pe_test(bench_cpu)
add_test(NAME bench_cpu COMMAND bench_cpu)
set_tests_properties(bench_cpu PROPERTIES LABELS bench TIMEOUT 600)

add_executable(level_probe tools/level_probe.cpp)
target_link_libraries(level_probe PRIVATE pulse_engine_static)
target_compile_options(level_probe PRIVATE ${PE_WARNINGS})

add_executable(render_demo tools/render_demo.cpp)
target_link_libraries(render_demo PRIVATE pulse_engine_static)
target_compile_options(render_demo PRIVATE ${PE_WARNINGS})
target_compile_definitions(render_demo PRIVATE PE_OUT_DIR="${PE_OUT_DIR}")
target_include_directories(render_demo PRIVATE ${CMAKE_CURRENT_SOURCE_DIR})

# DSP library tests (owned by the DSP engineer; -DPE_DSP_SANITIZE=ON for ASan+UBSan).
add_subdirectory(dsp)

add_executable(render_showcase tools/render_showcase.cpp)
target_link_libraries(render_showcase PRIVATE pulse_engine_static)
target_compile_options(render_showcase PRIVATE ${PE_WARNINGS})
target_compile_definitions(render_showcase PRIVATE PE_OUT_DIR="${PE_OUT_DIR}")
target_include_directories(render_showcase PRIVATE ${CMAKE_CURRENT_SOURCE_DIR})

add_executable(render_demo_v3 tools/render_demo_v3.cpp)
target_link_libraries(render_demo_v3 PRIVATE pulse_engine_static)
target_compile_options(render_demo_v3 PRIVATE ${PE_WARNINGS})
target_compile_definitions(render_demo_v3 PRIVATE PE_OUT_DIR="${PE_OUT_DIR}")
target_include_directories(render_demo_v3 PRIVATE ${CMAKE_CURRENT_SOURCE_DIR})
