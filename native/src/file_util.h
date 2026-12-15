#pragma once

#include <cstdio>
#include <string>

#if defined(_WIN32)
#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>
#endif

namespace revoice {

#if defined(_WIN32)
inline bool utf8ToWide(const std::string& utf8, std::wstring& out) {
  const int length = MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, utf8.c_str(), -1, nullptr, 0);
  if (length <= 0) {
    return false;
  }
  out.assign(static_cast<std::size_t>(length), L'\0');
  if (MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, utf8.c_str(), -1, out.data(), length) <= 0) {
    return false;
  }
  out.resize(static_cast<std::size_t>(length - 1));
  return true;
}
#endif

inline std::FILE* openFileUtf8(const std::string& utf8_path, bool write) {
#if defined(_WIN32)
  std::wstring wide;
  if (!utf8ToWide(utf8_path, wide)) {
    return nullptr;
  }
  return _wfopen(wide.c_str(), write ? L"wb" : L"rb");
#else
  return std::fopen(utf8_path.c_str(), write ? "wb" : "rb");
#endif
}

inline bool removeFileUtf8(const std::string& utf8_path) {
#if defined(_WIN32)
  std::wstring wide;
  return utf8ToWide(utf8_path, wide) && _wremove(wide.c_str()) == 0;
#else
  return std::remove(utf8_path.c_str()) == 0;
#endif
}

}
