#pragma once

#include <string>

namespace revoice {

std::string collapseRepeats(const std::string& text);
std::string removeForeignScript(const std::string& text, const std::string& language);
std::string normalizedForCompare(const std::string& text);
bool isKnownHallucination(const std::string& text);
bool isCreditLine(const std::string& text);
std::string languagePrompt(const std::string& language);

}
