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
set(REVOICE_OGG_TAG "v1.3.6" CACHE STRING "libogg git tag")
set(REVOICE_OPUS_TAG "v1.5.2" CACHE STRING "libopus git tag")
set(REVOICE_FLAC_TAG "1.5.0" CACHE STRING "libFLAC git tag")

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

if(POLICY CMP0169)
  cmake_policy(SET CMP0169 OLD)
endif()

function(revoice_add_codec name repository tag)
  FetchContent_Declare(
    ${name}
    GIT_REPOSITORY "${repository}"
    GIT_TAG "${tag}"
    GIT_SHALLOW TRUE
    GIT_PROGRESS FALSE
  )
  FetchContent_GetProperties(${name})
  if(NOT ${name}_POPULATED)
    FetchContent_Populate(${name})
  endif()
  set(CMAKE_POLICY_DEFAULT_CMP0077 NEW)
  set(CMAKE_POLICY_VERSION_MINIMUM 3.5)
  set(BUILD_SHARED_LIBS OFF)
  set(BUILD_TESTING OFF)
  set(CMAKE_C_VISIBILITY_PRESET hidden)
  set(INSTALL_DOCS OFF)
  set(INSTALL_PKG_CONFIG_MODULE OFF)
  set(INSTALL_CMAKE_PACKAGE_MODULE OFF)
  set(OPUS_BUILD_PROGRAMS OFF)
  set(OPUS_BUILD_TESTING OFF)
  set(OPUS_BUILD_SHARED_LIBRARY OFF)
  set(OPUS_INSTALL_PKG_CONFIG_MODULE OFF)
  set(OPUS_INSTALL_CMAKE_CONFIG_MODULE OFF)
  set(OPUS_FORTIFY_SOURCE OFF)
  set(OPUS_STACK_PROTECTOR OFF)
  set(BUILD_CXXLIBS OFF)
  set(BUILD_PROGRAMS OFF)
  set(BUILD_EXAMPLES OFF)
  set(BUILD_DOCS OFF)
  set(BUILD_UTILS OFF)
  set(INSTALL_MANPAGES OFF)
  set(INSTALL_PKGCONFIG_MODULES OFF)
  set(INSTALL_CMAKE_CONFIG_MODULE OFF)
  set(WITH_OGG OFF)
  set(WITH_FORTIFY_SOURCE OFF)
  set(WITH_STACK_PROTECTOR OFF)
  set(ENABLE_MULTITHREADING OFF)
  add_subdirectory("${${name}_SOURCE_DIR}" "${${name}_BINARY_DIR}" EXCLUDE_FROM_ALL)
endfunction()

revoice_add_codec(ogg "https://github.com/xiph/ogg.git" "${REVOICE_OGG_TAG}")
revoice_add_codec(opus "https://github.com/xiph/opus.git" "${REVOICE_OPUS_TAG}")
revoice_add_codec(flac "https://github.com/xiph/flac.git" "${REVOICE_FLAC_TAG}")

if(ANDROID AND NOT HAVE_FSEEKO)
  target_compile_definitions(FLAC PRIVATE HAVE_FSEEKO=1)
endif()

find_package(Threads REQUIRED)

add_library(revoice_miniaudio STATIC "${miniaudio_SOURCE_DIR}/miniaudio.c")
target_include_directories(revoice_miniaudio SYSTEM PUBLIC "${miniaudio_SOURCE_DIR}")
target_compile_definitions(revoice_miniaudio
  PUBLIC
    MA_NO_ENCODING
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

add_library(audio_engine SHARED src/audio_engine.cpp src/audio_player.cpp src/audio_export.cpp)
target_link_libraries(audio_engine PRIVATE revoice_core revoice_miniaudio Ogg::ogg Opus::opus FLAC::FLAC)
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
  target_link_libraries(test_engine PRIVATE audio_engine Ogg::ogg Opus::opus FLAC::FLAC Threads::Threads)
  target_include_directories(test_engine PRIVATE include)
  target_compile_options(test_engine PRIVATE ${REVOICE_WARNING_FLAGS})
  if(WIN32)
    add_custom_command(TARGET test_engine POST_BUILD
      COMMAND "${CMAKE_COMMAND}" -E copy_if_different "$<TARGET_FILE:audio_engine>" "$<TARGET_FILE_DIR:test_engine>"
    )
  endif()
  add_test(NAME test_engine COMMAND test_engine)
endif()
