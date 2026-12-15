cmake_minimum_required(VERSION 3.18)

project(revoice_native VERSION 0.1.0 LANGUAGES C CXX)

if(CMAKE_SOURCE_DIR STREQUAL CMAKE_CURRENT_SOURCE_DIR)
  set(REVOICE_IS_TOP_LEVEL ON)
else()
  set(REVOICE_IS_TOP_LEVEL OFF)
endif()

if(REVOICE_IS_TOP_LEVEL AND NOT ANDROID)
  set(REVOICE_TESTS_DEFAULT ON)
else()
  set(REVOICE_TESTS_DEFAULT OFF)
endif()

option(REVOICE_BUILD_TESTS "Build unit tests for the DSP and engine" ${REVOICE_TESTS_DEFAULT})
option(REVOICE_WARNINGS_AS_ERRORS "Treat compiler warnings as errors" OFF)

set(REVOICE_MINIAUDIO_REPOSITORY "https://github.com/mackron/miniaudio.git" CACHE STRING "miniaudio git repository")
set(REVOICE_MINIAUDIO_TAG "0.11.26" CACHE STRING "miniaudio git tag")

if(REVOICE_IS_TOP_LEVEL AND NOT CMAKE_BUILD_TYPE AND NOT CMAKE_CONFIGURATION_TYPES)
  set(CMAKE_BUILD_TYPE "Release" CACHE STRING "Build type" FORCE)
endif()

set(CMAKE_POSITION_INDEPENDENT_CODE ON)
set(CMAKE_C_VISIBILITY_PRESET hidden)
set(CMAKE_CXX_VISIBILITY_PRESET hidden)
set(CMAKE_VISIBILITY_INLINES_HIDDEN ON)

include(FetchContent)
FetchContent_Declare(
  miniaudio
  GIT_REPOSITORY "${REVOICE_MINIAUDIO_REPOSITORY}"
  GIT_TAG "${REVOICE_MINIAUDIO_TAG}"
  GIT_SHALLOW TRUE
  GIT_PROGRESS FALSE
  SOURCE_SUBDIR "revoice-header-only"
)
FetchContent_MakeAvailable(miniaudio)

find_package(Threads REQUIRED)

add_library(revoice_miniaudio STATIC "${miniaudio_SOURCE_DIR}/miniaudio.c")
target_include_directories(revoice_miniaudio SYSTEM PUBLIC "${miniaudio_SOURCE_DIR}")
target_compile_definitions(revoice_miniaudio
  PUBLIC
    MA_NO_ENCODING
    MA_NO_FLAC
    MA_NO_MP3
    MA_NO_GENERATION
    MA_NO_RESOURCE_MANAGER
    MA_NO_NODE_GRAPH
    MA_NO_ENGINE
)
target_link_libraries(revoice_miniaudio PUBLIC Threads::Threads ${CMAKE_DL_LIBS})
if(UNIX AND NOT APPLE)
  target_link_libraries(revoice_miniaudio PUBLIC m)
endif()

set(REVOICE_WARNING_FLAGS "")
if(MSVC)
  list(APPEND REVOICE_WARNING_FLAGS /W4 /utf-8)
  if(REVOICE_WARNINGS_AS_ERRORS)
    list(APPEND REVOICE_WARNING_FLAGS /WX)
  endif()
else()
  list(APPEND REVOICE_WARNING_FLAGS -Wall -Wextra -Wpedantic -Wshadow)
  if(REVOICE_WARNINGS_AS_ERRORS)
    list(APPEND REVOICE_WARNING_FLAGS -Werror)
  endif()
endif()

add_library(revoice_core STATIC
  src/compressor.cpp
  src/dsp_chain.cpp
  src/gain.cpp
  src/noise_gate.cpp
  src/wav_writer.cpp
)
target_include_directories(revoice_core PUBLIC include src)
target_compile_features(revoice_core PUBLIC cxx_std_17)
set_target_properties(revoice_core PROPERTIES CXX_EXTENSIONS OFF)
target_compile_options(revoice_core PRIVATE ${REVOICE_WARNING_FLAGS})
if(MSVC)
  target_compile_definitions(revoice_core PUBLIC _CRT_SECURE_NO_WARNINGS)
endif()

add_library(audio_engine SHARED src/audio_engine.cpp src/audio_player.cpp)
target_link_libraries(audio_engine PRIVATE revoice_core revoice_miniaudio)
target_compile_definitions(audio_engine PRIVATE REVOICE_ENGINE_EXPORTS)
target_compile_options(audio_engine PRIVATE ${REVOICE_WARNING_FLAGS})
set_target_properties(audio_engine PROPERTIES CXX_EXTENSIONS OFF)

if(ANDROID)
  target_link_options(audio_engine PRIVATE "-Wl,-z,max-page-size=16384")
endif()

if(CMAKE_SYSTEM_NAME STREQUAL "Linux" OR ANDROID)
  target_link_options(audio_engine PRIVATE "-Wl,--exclude-libs,ALL" "-Wl,--no-undefined")
endif()

if(REVOICE_BUILD_TESTS)
  enable_testing()

  add_executable(test_dsp tests/test_dsp.cpp)
  target_link_libraries(test_dsp PRIVATE revoice_core Threads::Threads)
  target_compile_options(test_dsp PRIVATE ${REVOICE_WARNING_FLAGS})
  add_test(NAME test_dsp COMMAND test_dsp)

  add_executable(test_engine tests/test_engine.cpp)
  target_link_libraries(test_engine PRIVATE audio_engine Threads::Threads)
  target_include_directories(test_engine PRIVATE include)
  target_compile_options(test_engine PRIVATE ${REVOICE_WARNING_FLAGS})
  if(WIN32)
    add_custom_command(TARGET test_engine POST_BUILD
      COMMAND "${CMAKE_COMMAND}" -E copy_if_different "$<TARGET_FILE:audio_engine>" "$<TARGET_FILE_DIR:test_engine>"
    )
  endif()
  add_test(NAME test_engine COMMAND test_engine)
endif()
