enum TranscriptionModel {
  tiny('tiny', 'Tiny', 'ggml-tiny-q5_1.bin', 31 << 20, 'Paling ringan dan cepat, akurasi dasar. Kurang cocok untuk Bahasa Indonesia.'),
  base('base', 'Base', 'ggml-base-q5_1.bin', 57 << 20, 'Seimbang antara kecepatan dan akurasi. Cocok untuk HP.'),
  small('small', 'Small', 'ggml-small-q5_1.bin', 181 << 20, 'Jauh lebih akurat untuk Bahasa Indonesia, butuh CPU lebih kuat.'),
  turbo(
    'turbo',
    'Large v3 Turbo',
    'ggml-large-v3-turbo-q5_0.bin',
    547 << 20,
    'Paling akurat. Disarankan untuk komputer atau transkrip file, terlalu berat untuk transkrip langsung di HP.',
  );

  const TranscriptionModel(this.id, this.label, this.fileName, this.approximateBytes, this.description);

  static const String repositoryUrl = 'https://huggingface.co/ggerganov/whisper.cpp/resolve/main';

  final String id;
  final String label;
  final String fileName;
  final int approximateBytes;
  final String description;

  Uri get downloadUri => Uri.parse('$repositoryUrl/$fileName');

  static TranscriptionModel? fromId(Object? id) {
    for (final model in values) {
      if (model.id == id) {
        return model;
      }
    }
    return null;
  }
}

class TranscriptionLanguage {
  const TranscriptionLanguage(this.code, this.label);

  final String code;
  final String label;
}

const List<TranscriptionLanguage> kTranscriptionLanguages = [
  TranscriptionLanguage('id', 'Bahasa Indonesia'),
  TranscriptionLanguage('en', 'English'),
  TranscriptionLanguage('auto', 'Deteksi otomatis'),
  TranscriptionLanguage('ms', 'Bahasa Melayu'),
  TranscriptionLanguage('jw', 'Basa Jawa'),
  TranscriptionLanguage('su', 'Basa Sunda'),
  TranscriptionLanguage('ar', 'العربية'),
  TranscriptionLanguage('ja', '日本語'),
  TranscriptionLanguage('ko', '한국어'),
  TranscriptionLanguage('zh', '中文'),
  TranscriptionLanguage('es', 'Español'),
  TranscriptionLanguage('fr', 'Français'),
  TranscriptionLanguage('de', 'Deutsch'),
];

String transcriptionLanguageLabel(String code) {
  for (final language in kTranscriptionLanguages) {
    if (language.code == code) {
      return language.label;
    }
  }
  return code;
}

class TranscriptionSettings {
  const TranscriptionSettings({this.liveEnabled = false, this.language = 'id', this.model = TranscriptionModel.base});

  final bool liveEnabled;
  final String language;
  final TranscriptionModel model;

  static TranscriptionSettings? fromJson(Object? json) {
    if (json is! Map) {
      return null;
    }
    final live = json['liveEnabled'];
    final language = json['language'];
    return TranscriptionSettings(
      liveEnabled: live is bool && live,
      language: language is String && kTranscriptionLanguages.any((item) => item.code == language) ? language : 'id',
      model: TranscriptionModel.fromId(json['model']) ?? TranscriptionModel.base,
    );
  }

  Map<String, Object> toJson() => {'liveEnabled': liveEnabled, 'language': language, 'model': model.id};

  TranscriptionSettings copyWith({bool? liveEnabled, String? language, TranscriptionModel? model}) =>
      TranscriptionSettings(
        liveEnabled: liveEnabled ?? this.liveEnabled,
        language: language ?? this.language,
        model: model ?? this.model,
      );

  @override
  bool operator ==(Object other) =>
      other is TranscriptionSettings &&
      other.liveEnabled == liveEnabled &&
      other.language == language &&
      other.model == model;

  @override
  int get hashCode => Object.hash(liveEnabled, language, model);
}
