#pragma once

#include <cstdint>
#include <string>

namespace revoice {

int32_t exportAudio(const std::string& source_utf8, const std::string& target_utf8, int32_t format, int32_t option);

}
