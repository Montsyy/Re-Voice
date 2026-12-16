#pragma once

#include <string>

#include "file_util.h"
#include "miniaudio.h"
#include "ogg_opus_decoder.h"

namespace revoice {

inline ma_result initDecoderUtf8(const std::string& utf8_path, const ma_decoder_config* config, ma_decoder* decoder) {
  static ma_decoding_backend_vtable* backends[] = {oggOpusDecodingBackend()};
  ma_decoder_config with_backends = *config;
  with_backends.ppCustomBackendVTables = backends;
  with_backends.customBackendCount = 1;
  with_backends.pCustomBackendUserData = nullptr;
#if defined(_WIN32)
  std::wstring wide;
  if (!utf8ToWide(utf8_path, wide)) {
    return MA_INVALID_ARGS;
  }
  return ma_decoder_init_file_w(wide.c_str(), &with_backends, decoder);
#else
  return ma_decoder_init_file(utf8_path.c_str(), &with_backends, decoder);
#endif
}

}
