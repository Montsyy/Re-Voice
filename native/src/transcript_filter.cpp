#include "transcript_filter.h"

#include <algorithm>
#include <cctype>
#include <cstdint>
#include <vector>

namespace revoice {

namespace {

std::vector<std::string> splitWords(const std::string& text) {
  std::vector<std::string> words;
  std::string current;
  for (const char c : text) {
    if (c == ' ' || c == '\t' || c == '\n' || c == '\r') {
      if (!current.empty()) {
        words.push_back(current);
        current.clear();
      }
    } else {
      current.push_back(c);
    }
  }
  if (!current.empty()) {
    words.push_back(current);
  }
  return words;
}

std::string joinWords(const std::vector<std::string>& words) {
  std::string out;
  for (const std::string& w : words) {
    if (!out.empty()) {
      out.push_back(' ');
    }
    out += w;
  }
  return out;
}

std::string wordKey(const std::string& word) {
  std::string key;
  for (const char c : word) {
    const auto u = static_cast<unsigned char>(c);
    if (u >= 0x80u) {
      key.push_back(c);
    } else if (std::isalnum(u) != 0) {
      key.push_back(static_cast<char>(std::tolower(u)));
    }
  }
  return key.empty() ? word : key;
}

bool decodeUtf8(const std::string& text, std::size_t& index, uint32_t& cp) {
  const auto lead = static_cast<unsigned char>(text[index]);
  int extra = 0;
  if (lead < 0x80u) {
    cp = lead;
  } else if ((lead & 0xE0u) == 0xC0u) {
    cp = lead & 0x1Fu;
    extra = 1;
  } else if ((lead & 0xF0u) == 0xE0u) {
    cp = lead & 0x0Fu;
    extra = 2;
  } else if ((lead & 0xF8u) == 0xF0u) {
    cp = lead & 0x07u;
    extra = 3;
  } else {
    ++index;
    return false;
  }
  ++index;
  for (int i = 0; i < extra; ++i) {
    if (index >= text.size() || (static_cast<unsigned char>(text[index]) & 0xC0u) != 0x80u) {
      return false;
    }
    cp = (cp << 6) | (static_cast<unsigned char>(text[index]) & 0x3Fu);
    ++index;
  }
  return true;
}

bool isForeignCodepoint(uint32_t cp) {
  if (cp < 0x0370u) {
    return false;
  }
  if ((cp >= 0x1E00u && cp <= 0x1EFFu) || (cp >= 0x2000u && cp <= 0x206Fu) || (cp >= 0x20A0u && cp <= 0x20CFu) ||
      (cp >= 0x2100u && cp <= 0x214Fu) || cp == 0x266Au || cp == 0x266Bu) {
    return false;
  }
  return true;
}

bool usesLatinScript(const std::string& language) {
  static const char* const kLatin[] = {"id", "en", "ms", "jw", "su", "es", "fr", "de", "it", "pt", "nl", "tl", "vi"};
  return std::any_of(std::begin(kLatin), std::end(kLatin), [&](const char* code) { return language == code; });
}

}

std::string collapseRepeats(const std::string& text) {
  const std::vector<std::string> words = splitWords(text);
  const std::size_t n = words.size();
  std::vector<std::string> keys;
  keys.reserve(n);
  for (const std::string& w : words) {
    keys.push_back(wordKey(w));
  }
  std::vector<std::string> out;
  std::size_t i = 0;
  while (i < n) {
    std::size_t best_k = 0;
    std::size_t best_cover = 0;
    for (std::size_t k = 1; k <= 12 && i + 2 * k <= n; ++k) {
      std::size_t reps = 1;
      while (i + (reps + 1) * k <= n &&
             std::equal(keys.begin() + static_cast<std::ptrdiff_t>(i),
                        keys.begin() + static_cast<std::ptrdiff_t>(i + k),
                        keys.begin() + static_cast<std::ptrdiff_t>(i + reps * k))) {
        ++reps;
      }
      const std::size_t threshold = k <= 2 ? 3 : 2;
      if (reps >= threshold && reps * k > best_cover) {
        best_cover = reps * k;
        best_k = k;
      }
    }
    if (best_k > 0) {
      for (std::size_t j = 0; j < best_k; ++j) {
        out.push_back(words[i + j]);
      }
      i += best_cover;
    } else {
      out.push_back(words[i]);
      ++i;
    }
  }
  return joinWords(out);
}

std::string removeForeignScript(const std::string& text, const std::string& language) {
  if (!usesLatinScript(language)) {
    return text;
  }
  std::vector<std::string> kept;
  for (const std::string& word : splitWords(text)) {
    bool foreign = false;
    std::size_t index = 0;
    while (index < word.size()) {
      uint32_t cp = 0;
      if (decodeUtf8(word, index, cp) && isForeignCodepoint(cp)) {
        foreign = true;
        break;
      }
    }
    if (!foreign) {
      kept.push_back(word);
    }
  }
  return joinWords(kept);
}

std::string normalizedForCompare(const std::string& text) {
  std::string out;
  bool space = false;
  for (const char c : text) {
    const auto u = static_cast<unsigned char>(c);
    if (u >= 0x80u || std::isalnum(u) != 0) {
      if (space && !out.empty()) {
        out.push_back(' ');
      }
      space = false;
      out.push_back(u >= 0x80u ? c : static_cast<char>(std::tolower(u)));
    } else {
      space = true;
    }
  }
  return out;
}

bool isKnownHallucination(const std::string& text) {
  static const char* const kExact[] = {
      "terima kasih",
      "terima kasih banyak",
      "terima kasih telah menonton",
      "terima kasih sudah menonton",
      "terima kasih kerana menonton",
      "terima kasih karena menonton",
      "terima kasih atas perhatiannya",
      "sampai jumpa",
      "sampai jumpa lagi",
      "sampai jumpa di video berikutnya",
      "selamat menonton",
      "thank you",
      "thank you for watching",
      "thanks for watching",
      "bye",
      "you",
  };
  const std::string key = normalizedForCompare(text);
  if (key.empty()) {
    return true;
  }
  return std::any_of(std::begin(kExact), std::end(kExact), [&](const char* phrase) { return key == phrase; });
}

bool isCreditLine(const std::string& text) {
  static const char* const kPrefix[] = {
      "subtitle by",       "subtitle oleh",         "subtitles by",         "subtitled by",          "terjemahan oleh",      "diterjemahkan oleh",
      "disarikan oleh",    "amara org",             "jangan lupa like",     "jangan lupa subscribe",
      "like dan subscribe", "like and subscribe",   "please subscribe",
  };
  const std::string key = normalizedForCompare(text);
  return std::any_of(std::begin(kPrefix), std::end(kPrefix),
                     [&](const char* prefix) { return key.rfind(prefix, 0) == 0; });
}

std::string languagePrompt(const std::string& language) {
  if (language == "id") {
    return "Berikut transkrip percakapan dalam bahasa Indonesia.";
  }
  if (language == "ms") {
    return "Berikut ialah transkrip perbualan dalam bahasa Melayu.";
  }
  if (language == "jw") {
    return "Iki transkrip omongan nganggo basa Jawa.";
  }
  if (language == "su") {
    return "Ieu transkrip obrolan dina basa Sunda.";
  }
  return std::string();
}

}
