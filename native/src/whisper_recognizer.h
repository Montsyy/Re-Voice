#pragma once

#include <memory>
#include <string>

#include "transcriber.h"

namespace revoice {

bool transcriptionCompiled();
bool transcriptionCpuSupported();
bool transcriptionLanguageSupported(const std::string& language);
std::shared_ptr<SpeechRecognizer> loadWhisperRecognizer(const std::string& model_path_utf8, int threads, int32_t& error);

}
