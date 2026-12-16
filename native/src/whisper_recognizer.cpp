#include "whisper_recognizer.h"

#include <algorithm>
#include <cstdio>
#include <cstring>
#include <memory>
#include <thread>

#include "audio_engine.h"
#include "file_util.h"

#if defined(REVOICE_HAVE_WHISPER)
#include <whisper.h>
#endif

#if defined(_MSC_VER) && (defined(_M_X64) || defined(_M_IX86))
#include <intrin.h>
#endif

namespace revoice {

#if defined(REVOICE_HAVE_WHISPER)

#if defined(REVOICE_HAVE_VAD_MODEL)
extern "C" const unsigned char revoice_silero_vad_model[];
extern "C" const std::size_t revoice_silero_vad_model_size;
#endif

namespace {

void quietLog(enum ggml_log_level, const char*, void*) {}

void ensureQuietLog() {
  static const bool once = [] {
    whisper_log_set(quietLog, nullptr);
    return true;
  }();
  (void)once;
}

bool isNoiseLabel(const std::string& text) {
  if (text.size() < 2) {
    return false;
  }
  const char first = text.front();
  const char last = text.back();
  return (first == '[' && last == ']') || (first == '(' && last == ')') || (first == '*' && last == '*') ||
         (first == '\xe2' && text.find("\xe2\x99\xaa") == 0);
}

class WhisperVoiceDetector final : public VoiceDetector {
 public:
  explicit WhisperVoiceDetector(whisper_vad_context* context) : context_(context) {}
  ~WhisperVoiceDetector() override { whisper_vad_free(context_); }

  std::size_t windowSamples() const override { return kWindow; }

  void reset() override { whisper_vad_reset_state(context_); }

  bool detect(const float* samples, std::size_t windows, float* probabilities) override {
    if (windows == 0) {
      return true;
    }
    if (!whisper_vad_detect_speech_no_reset(context_, samples, static_cast<int>(windows * kWindow))) {
      return false;
    }
    const int available = whisper_vad_n_probs(context_);
    const float* probs = whisper_vad_probs(context_);
    if (probs == nullptr || available < static_cast<int>(windows)) {
      return false;
    }
    std::memcpy(probabilities, probs, windows * sizeof(float));
    return true;
  }

  static constexpr std::size_t kWindow = 512;

 private:
  whisper_vad_context* context_;
};

std::unique_ptr<VoiceDetector> createVoiceDetector() {
#if defined(REVOICE_HAVE_VAD_MODEL)
  struct MemoryReader {
    const unsigned char* data;
    std::size_t size;
    std::size_t offset;
  };
  MemoryReader reader{revoice_silero_vad_model, revoice_silero_vad_model_size, 0};
  whisper_model_loader loader{};
  loader.context = &reader;
  loader.read = [](void* ctx, void* output, std::size_t size) {
    auto* r = static_cast<MemoryReader*>(ctx);
    const std::size_t n = std::min(size, r->size - r->offset);
    std::memcpy(output, r->data + r->offset, n);
    r->offset += n;
    return n;
  };
  loader.eof = [](void* ctx) {
    auto* r = static_cast<MemoryReader*>(ctx);
    return r->offset >= r->size;
  };
  loader.close = [](void*) {};
  whisper_vad_context_params params = whisper_vad_default_context_params();
  params.n_threads = 1;
  params.use_gpu = false;
  whisper_vad_context* context = whisper_vad_init_with_params(&loader, params);
  if (context == nullptr) {
    return nullptr;
  }
  return std::make_unique<WhisperVoiceDetector>(context);
#else
  return nullptr;
#endif
}

float segmentConfidence(whisper_context* context, int segment) {
  const int tokens = whisper_full_n_tokens(context, segment);
  const whisper_token eot = whisper_token_eot(context);
  double sum = 0.0;
  int count = 0;
  for (int t = 0; t < tokens; ++t) {
    const whisper_token_data data = whisper_full_get_token_data(context, segment, t);
    if (data.id >= eot) {
      continue;
    }
    sum += data.p;
    ++count;
  }
  return count > 0 ? static_cast<float>(sum / count) : 0.0f;
}

constexpr int kFullAudioContext = 1500;
constexpr std::size_t kSamplesPerAudioContext = 320;
constexpr int kAudioContextMargin = 64;

class WhisperRecognizer final : public SpeechRecognizer {
 public:
  WhisperRecognizer(whisper_context* context, int threads, std::unique_ptr<VoiceDetector> detector)
      : context_(context), threads_(threads), detector_(std::move(detector)) {}
  ~WhisperRecognizer() override {
    detector_.reset();
    whisper_free(context_);
  }

  VoiceDetector* voiceDetector() override { return detector_.get(); }

  bool recognize(const float* samples, std::size_t count, const RecognizeOptions& options,
                 const std::function<bool()>& aborted, std::vector<TranscriptSegment>& out) override {
    whisper_full_params params =
        whisper_full_default_params(options.live ? WHISPER_SAMPLING_GREEDY : WHISPER_SAMPLING_BEAM_SEARCH);
    params.n_threads = threads_;
    params.translate = false;
    params.no_context = true;
    params.no_timestamps = false;
    params.single_segment = false;
    params.print_special = false;
    params.print_progress = false;
    params.print_realtime = false;
    params.print_timestamps = false;
    params.suppress_blank = true;
    params.suppress_nst = true;
    params.temperature = 0.0f;
    params.temperature_inc = options.live ? 0.4f : 0.2f;
    params.no_speech_thold = 0.6f;
    params.greedy.best_of = options.live ? 1 : 3;
    params.beam_search.beam_size = 5;
    if (options.live) {
      params.audio_ctx = std::min(kFullAudioContext, static_cast<int>(count / kSamplesPerAudioContext) + kAudioContextMargin);
    }
    params.language = options.language.empty() ? "auto" : options.language.c_str();
    params.detect_language = false;
    params.initial_prompt = options.prompt.empty() ? nullptr : options.prompt.c_str();
    const std::function<bool()>* abort_ptr = &aborted;
    params.abort_callback = [](void* user) { return (*static_cast<const std::function<bool()>*>(user))(); };
    params.abort_callback_user_data = const_cast<std::function<bool()>*>(abort_ptr);
    if (whisper_full(context_, params, samples, static_cast<int>(count)) != 0) {
      return false;
    }
    const int n = whisper_full_n_segments(context_);
    for (int i = 0; i < n; ++i) {
      const char* text = whisper_full_get_segment_text(context_, i);
      if (text == nullptr) {
        continue;
      }
      std::string value(text);
      const auto begin = value.find_first_not_of(" \t\r\n");
      if (begin == std::string::npos) {
        continue;
      }
      value = value.substr(begin, value.find_last_not_of(" \t\r\n") - begin + 1);
      if (isNoiseLabel(value)) {
        continue;
      }
      const float no_speech = whisper_full_get_segment_no_speech_prob(context_, i);
      const float confidence = segmentConfidence(context_, i);
      if (no_speech > 0.6f && confidence < 0.6f) {
        continue;
      }
      TranscriptSegment segment;
      segment.start_ms = whisper_full_get_segment_t0(context_, i) * 10;
      segment.end_ms = whisper_full_get_segment_t1(context_, i) * 10;
      segment.text = std::move(value);
      segment.confidence = confidence;
      out.push_back(std::move(segment));
    }
    return true;
  }

 private:
  whisper_context* context_;
  int threads_;
  std::unique_ptr<VoiceDetector> detector_;
};

}

bool transcriptionCompiled() {
  return true;
}

bool transcriptionLanguageSupported(const std::string& language) {
  if (language == "auto") {
    return true;
  }
  ensureQuietLog();
  return language.size() <= 8 && whisper_lang_id(language.c_str()) >= 0;
}

bool transcriptionCpuSupported() {
#if defined(__x86_64__) || defined(__i386__)
#if defined(__GNUC__) || defined(__clang__)
#if defined(REVOICE_WHISPER_X86_AVX2)
  __builtin_cpu_init();
  return __builtin_cpu_supports("avx2") && __builtin_cpu_supports("fma") && __builtin_cpu_supports("f16c") &&
         __builtin_cpu_supports("bmi2");
#else
  return true;
#endif
#else
  return true;
#endif
#elif defined(_MSC_VER) && (defined(_M_X64) || defined(_M_IX86))
#if defined(REVOICE_WHISPER_X86_AVX2)
  int info[4] = {0, 0, 0, 0};
  __cpuid(info, 0);
  if (info[0] < 7) {
    return false;
  }
  __cpuid(info, 1);
  const bool fma = (info[2] & (1 << 12)) != 0;
  const bool f16c = (info[2] & (1 << 29)) != 0;
  const bool osxsave = (info[2] & (1 << 27)) != 0;
  const bool avx = (info[2] & (1 << 28)) != 0;
  if (!(fma && f16c && osxsave && avx)) {
    return false;
  }
  if ((_xgetbv(0) & 0x6) != 0x6) {
    return false;
  }
  __cpuidex(info, 7, 0);
  const bool avx2 = (info[1] & (1 << 5)) != 0;
  const bool bmi2 = (info[1] & (1 << 8)) != 0;
  return avx2 && bmi2;
#else
  return true;
#endif
#else
  return true;
#endif
}

std::shared_ptr<SpeechRecognizer> loadWhisperRecognizer(const std::string& model_path_utf8, int threads, int32_t& error) {
  error = RV_OK;
  if (!transcriptionCpuSupported()) {
    error = RV_ERROR_UNSUPPORTED;
    return nullptr;
  }
  std::FILE* file = openFileUtf8(model_path_utf8, false);
  if (file == nullptr) {
    error = RV_ERROR_FILE_OPEN;
    return nullptr;
  }
  ensureQuietLog();
  whisper_context_params cparams = whisper_context_default_params();
  cparams.use_gpu = false;
  cparams.flash_attn = false;
  whisper_model_loader loader{};
  loader.context = file;
  loader.read = [](void* ctx, void* output, std::size_t size) { return std::fread(output, 1, size, static_cast<std::FILE*>(ctx)); };
  loader.eof = [](void* ctx) { return std::feof(static_cast<std::FILE*>(ctx)) != 0; };
  loader.close = [](void* ctx) { std::fclose(static_cast<std::FILE*>(ctx)); };
  whisper_context* context = whisper_init_with_params(&loader, cparams);
  if (context == nullptr) {
    error = RV_ERROR_FILE_READ;
    return nullptr;
  }
  const unsigned hardware = std::max(1u, std::thread::hardware_concurrency());
  const int chosen = threads > 0 ? threads : static_cast<int>(std::min(4u, std::max(1u, hardware > 2 ? hardware - 1 : hardware)));
  return std::make_shared<WhisperRecognizer>(context, std::clamp(chosen, 1, 8), createVoiceDetector());
}

#else

bool transcriptionCompiled() {
  return false;
}

bool transcriptionLanguageSupported(const std::string& language) {
  return language == "auto" || (language.size() >= 2 && language.size() <= 8);
}

bool transcriptionCpuSupported() {
  return false;
}

std::shared_ptr<SpeechRecognizer> loadWhisperRecognizer(const std::string&, int, int32_t& error) {
  error = RV_ERROR_UNSUPPORTED;
  return nullptr;
}

#endif

}
