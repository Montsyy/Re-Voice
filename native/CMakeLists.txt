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
option(REVOICE_ENABLE_TRANSCRIPTION "Build live transcription with whisper.cpp" ON)

set(REVOICE_MINIAUDIO_REPOSITORY "https://github.com/mackron/miniaudio.git" CACHE STRING "miniaudio git repository")
set(REVOICE_MINIAUDIO_TAG "0.11.26" CACHE STRING "miniaudio git tag")
set(REVOICE_OGG_TAG "v1.3.6" CACHE STRING "libogg git tag")
set(REVOICE_OPUS_TAG "v1.5.2" CACHE STRING "libopus git tag")
set(REVOICE_FLAC_TAG "1.5.0" CACHE STRING "libFLAC git tag")
set(REVOICE_WHISPER_TAG "v1.9.6" CACHE STRING "whisper.cpp git tag")
set(REVOICE_RNNOISE_URL "https://github.com/xiph/rnnoise/releases/download/v0.2/rnnoise-0.2.tar.gz" CACHE STRING "RNNoise release archive")
set(REVOICE_RNNOISE_SHA256 "90fce4b00b9ff24c08dbfe31b82ffd43bae383d85c5535676d28b0a2b11c0d37" CACHE STRING "RNNoise archive SHA-256")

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

set(REVOICE_RNNOISE_EXTRA_ARGS)
if(CMAKE_VERSION VERSION_GREATER_EQUAL "3.24")
  list(APPEND REVOICE_RNNOISE_EXTRA_ARGS DOWNLOAD_EXTRACT_TIMESTAMP TRUE)
endif()
FetchContent_Declare(
  rnnoise
  URL "${REVOICE_RNNOISE_URL}"
  URL_HASH "SHA256=${REVOICE_RNNOISE_SHA256}"
  ${REVOICE_RNNOISE_EXTRA_ARGS}
)
FetchContent_GetProperties(rnnoise)
if(NOT rnnoise_POPULATED)
  FetchContent_Populate(rnnoise)
endif()

set(REVOICE_RNNOISE_SOURCES
  denoise.c rnn.c pitch.c kiss_fft.c celt_lpc.c nnet.c nnet_default.c
  parse_lpcnet_weights.c rnnoise_data.c rnnoise_tables.c
)
list(TRANSFORM REVOICE_RNNOISE_SOURCES PREPEND "${rnnoise_SOURCE_DIR}/src/")
add_library(revoice_rnnoise STATIC ${REVOICE_RNNOISE_SOURCES})
target_include_directories(revoice_rnnoise SYSTEM PUBLIC "${rnnoise_SOURCE_DIR}/include")
target_include_directories(revoice_rnnoise PRIVATE "${rnnoise_SOURCE_DIR}/src" "${CMAKE_CURRENT_SOURCE_DIR}/third_party/rnnoise_compat")
target_compile_definitions(revoice_rnnoise PRIVATE RNNOISE_BUILD DISABLE_DEBUG_FLOAT)
target_compile_definitions(revoice_rnnoise PUBLIC RNNOISE_EXPORT=)
if(MSVC)
  target_compile_options(revoice_rnnoise PRIVATE /W0)
else()
  target_compile_options(revoice_rnnoise PRIVATE -w)
endif()
if(UNIX)
  target_link_libraries(revoice_rnnoise PUBLIC m)
endif()

if(CMAKE_SYSTEM_PROCESSOR MATCHES "^(x86_64|AMD64|amd64|i686|i386|x86)$")
  target_sources(revoice_rnnoise PRIVATE
    "${rnnoise_SOURCE_DIR}/src/x86/x86_dnn_map.c"
    "${rnnoise_SOURCE_DIR}/src/x86/x86cpu.c"
    "${rnnoise_SOURCE_DIR}/src/x86/nnet_sse4_1.c"
    "${rnnoise_SOURCE_DIR}/src/x86/nnet_avx2.c"
  )
  target_compile_definitions(revoice_rnnoise PRIVATE RNN_ENABLE_X86_RTCD CPU_INFO_BY_C)
  if(MSVC)
    set_source_files_properties("${rnnoise_SOURCE_DIR}/src/x86/nnet_sse4_1.c" PROPERTIES COMPILE_DEFINITIONS "__SSE__;__SSE2__;__SSE4_1__")
    set_source_files_properties("${rnnoise_SOURCE_DIR}/src/x86/nnet_avx2.c" PROPERTIES COMPILE_OPTIONS "/arch:AVX2" COMPILE_DEFINITIONS "__FMA__")
  else()
    set_source_files_properties("${rnnoise_SOURCE_DIR}/src/x86/nnet_sse4_1.c" PROPERTIES COMPILE_OPTIONS "-msse4.1")
    set_source_files_properties("${rnnoise_SOURCE_DIR}/src/x86/nnet_avx2.c" PROPERTIES COMPILE_OPTIONS "-mavx;-mfma;-mavx2")
  endif()
endif()

find_package(Threads REQUIRED)

set(REVOICE_WHISPER_X86_AVX2 OFF)
if(REVOICE_ENABLE_TRANSCRIPTION)
  FetchContent_Declare(
    whisper
    GIT_REPOSITORY "https://github.com/ggml-org/whisper.cpp.git"
    GIT_TAG "${REVOICE_WHISPER_TAG}"
    GIT_SHALLOW TRUE
    GIT_PROGRESS FALSE
  )
  FetchContent_GetProperties(whisper)
  if(NOT whisper_POPULATED)
    FetchContent_Populate(whisper)
  endif()
  function(revoice_add_whisper)
    set(CMAKE_POLICY_DEFAULT_CMP0077 NEW)
    set(BUILD_SHARED_LIBS OFF)
    set(BUILD_TESTING OFF)
    set(WHISPER_BUILD_TESTS OFF)
    set(WHISPER_BUILD_EXAMPLES OFF)
    set(WHISPER_BUILD_SERVER OFF)
    set(WHISPER_ALL_WARNINGS OFF)
    set(WHISPER_USE_SYSTEM_GGML OFF)
    set(WHISPER_CURL OFF)
    set(WHISPER_SDL2 OFF)
    set(GGML_NATIVE OFF)
    set(GGML_OPENMP OFF)
    set(GGML_CCACHE OFF)
    set(GGML_BACKEND_DL OFF)
    set(GGML_CPU_ALL_VARIANTS OFF)
    set(GGML_BLAS OFF)
    set(GGML_METAL OFF)
    set(GGML_VULKAN OFF)
    set(GGML_CUDA OFF)
    set(GGML_LLAMAFILE OFF)
    set(GGML_CPU_KLEIDIAI OFF)
    set(GGML_ALL_WARNINGS OFF)
    set(GGML_BUILD_TESTS OFF)
    set(GGML_BUILD_EXAMPLES OFF)
    set(GGML_STATIC OFF)
    set(CMAKE_C_VISIBILITY_PRESET hidden)
    set(CMAKE_CXX_VISIBILITY_PRESET hidden)
    if(REVOICE_WHISPER_X86_AVX2_REQUEST)
      set(GGML_SSE42 ON)
      set(GGML_AVX ON)
      set(GGML_AVX2 ON)
      set(GGML_BMI2 ON)
      set(GGML_FMA ON)
      set(GGML_F16C ON)
    else()
      set(GGML_SSE42 OFF)
      set(GGML_AVX OFF)
      set(GGML_AVX2 OFF)
      set(GGML_BMI2 OFF)
      set(GGML_FMA OFF)
      set(GGML_F16C OFF)
    endif()
    add_subdirectory("${whisper_SOURCE_DIR}" "${whisper_BINARY_DIR}" EXCLUDE_FROM_ALL)
  endfunction()
  if(NOT ANDROID AND CMAKE_SYSTEM_PROCESSOR MATCHES "^(x86_64|AMD64|amd64)$")
    set(REVOICE_WHISPER_X86_AVX2_REQUEST ON)
    set(REVOICE_WHISPER_X86_AVX2 ON)
  else()
    set(REVOICE_WHISPER_X86_AVX2_REQUEST OFF)
  endif()
  revoice_add_whisper()
  foreach(revoice_whisper_target whisper ggml ggml-base ggml-cpu)
    if(TARGET ${revoice_whisper_target})
      get_target_property(revoice_whisper_dirs ${revoice_whisper_target} INTERFACE_INCLUDE_DIRECTORIES)
      if(revoice_whisper_dirs)
        set_target_properties(${revoice_whisper_target} PROPERTIES INTERFACE_SYSTEM_INCLUDE_DIRECTORIES "${revoice_whisper_dirs}")
      endif()
    endif()
  endforeach()
endif()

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
  src/equalizer.cpp
  src/gain.cpp
  src/high_pass.cpp
  src/monitor_buffer.cpp
  src/noise_gate.cpp
  src/noise_suppressor.cpp
  src/resampler.cpp
  src/transcriber.cpp
  src/transcript_filter.cpp
  src/wav_writer.cpp
)
target_include_directories(revoice_core PUBLIC include src)
target_link_libraries(revoice_core PUBLIC revoice_rnnoise)
target_compile_features(revoice_core PUBLIC cxx_std_17)
set_target_properties(revoice_core PROPERTIES CXX_EXTENSIONS OFF)
target_compile_options(revoice_core PRIVATE ${REVOICE_WARNING_FLAGS})
if(MSVC)
  target_compile_definitions(revoice_core PUBLIC _CRT_SECURE_NO_WARNINGS)
endif()

add_library(audio_engine SHARED
  src/audio_engine.cpp
  src/audio_player.cpp
  src/audio_export.cpp
  src/audio_sinks.cpp
  src/ogg_opus_decoder.cpp
  src/whisper_recognizer.cpp
)
target_link_libraries(audio_engine PRIVATE revoice_core revoice_miniaudio Ogg::ogg Opus::opus FLAC::FLAC)
if(REVOICE_ENABLE_TRANSCRIPTION)
  target_link_libraries(audio_engine PRIVATE whisper)
  target_compile_definitions(audio_engine PRIVATE REVOICE_HAVE_WHISPER)
  if(REVOICE_WHISPER_X86_AVX2)
    target_compile_definitions(audio_engine PRIVATE REVOICE_WHISPER_X86_AVX2)
  endif()
endif()
if(REVOICE_ENABLE_TRANSCRIPTION)
  set(REVOICE_VAD_MODEL "${whisper_SOURCE_DIR}/models/for-tests-silero-v6.2.0-ggml.bin" CACHE FILEPATH "Silero VAD ggml model embedded for speech segmentation")
  if(EXISTS "${REVOICE_VAD_MODEL}")
    set(REVOICE_VAD_SOURCE "${CMAKE_CURRENT_BINARY_DIR}/generated/silero_vad_model.cpp")
    add_custom_command(
      OUTPUT "${REVOICE_VAD_SOURCE}"
      COMMAND "${CMAKE_COMMAND}" -E make_directory "${CMAKE_CURRENT_BINARY_DIR}/generated"
      COMMAND "${CMAKE_COMMAND}" "-DINPUT=${REVOICE_VAD_MODEL}" "-DOUTPUT=${REVOICE_VAD_SOURCE}" -DSYMBOL=revoice_silero_vad_model
              -P "${CMAKE_CURRENT_SOURCE_DIR}/cmake/embed_binary.cmake"
      DEPENDS "${REVOICE_VAD_MODEL}" "${CMAKE_CURRENT_SOURCE_DIR}/cmake/embed_binary.cmake"
      VERBATIM
    )
    target_sources(audio_engine PRIVATE "${REVOICE_VAD_SOURCE}")
    target_compile_definitions(audio_engine PRIVATE REVOICE_HAVE_VAD_MODEL)
  else()
    message(WARNING "Silero VAD model not found at ${REVOICE_VAD_MODEL}; transcription falls back to energy segmentation")
  endif()
endif()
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

  add_executable(test_transcriber tests/test_transcriber.cpp)
  target_link_libraries(test_transcriber PRIVATE revoice_core Threads::Threads)
  target_compile_options(test_transcriber PRIVATE ${REVOICE_WARNING_FLAGS})
  add_test(NAME test_transcriber COMMAND test_transcriber)

  add_executable(test_engine tests/test_engine.cpp)
  target_link_libraries(test_engine PRIVATE audio_engine Ogg::ogg Opus::opus FLAC::FLAC Threads::Threads)
  target_include_directories(test_engine PRIVATE include)
  if(REVOICE_ENABLE_TRANSCRIPTION)
    target_compile_definitions(test_engine PRIVATE "REVOICE_WHISPER_TEST_MODEL=\"${whisper_SOURCE_DIR}/models/for-tests-ggml-tiny.bin\"")
  endif()
  target_compile_options(test_engine PRIVATE ${REVOICE_WARNING_FLAGS})
  if(WIN32)
    add_custom_command(TARGET test_engine POST_BUILD
      COMMAND "${CMAKE_COMMAND}" -E copy_if_different "$<TARGET_FILE:audio_engine>" "$<TARGET_FILE_DIR:test_engine>"
    )
  endif()
  add_test(NAME test_engine COMMAND test_engine)
endif()
