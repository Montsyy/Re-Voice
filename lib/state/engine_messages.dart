import '../ffi/audio_bindings.dart';

String describeEngineError(int code) => switch (code) {
      EngineResult.ok => 'Berhasil.',
      EngineResult.invalidArgument => 'Parameter tidak valid.',
      EngineResult.invalidState => 'Operasi tidak dapat dilakukan pada keadaan saat ini.',
      EngineResult.backend => 'Backend audio sistem tidak tersedia.',
      EngineResult.device =>
        'Perangkat input tidak dapat dibuka. Pastikan mikrofon terhubung dan akses mikrofon diizinkan di pengaturan privasi.',
      EngineResult.fileOpen => 'File rekaman tidak dapat dibuat. Periksa izin dan ruang kosong folder penyimpanan.',
      EngineResult.fileWrite => 'Gagal menulis ke penyimpanan (kemungkinan penyimpanan penuh).',
      EngineResult.fileLimit => 'Ukuran file WAV mencapai batas maksimum 4 GB.',
      EngineResult.outOfMemory => 'Memori tidak cukup.',
      EngineResult.fileRead => 'File audio tidak dapat dibaca atau formatnya tidak didukung.',
      _ => 'Terjadi kesalahan tak dikenal (kode $code).',
    };
