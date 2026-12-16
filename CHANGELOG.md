# Changelog

Semua perubahan penting pada Revoice dicatat di sini. Format mengikuti [Keep a Changelog](https://keepachangelog.com/id-ID/1.1.0/) dan penomoran versi mengikuti [Semantic Versioning](https://semver.org/lang/id/).

## [0.3.0] - 2026-12-16

### Ditambahkan
- High-Pass Filter (Butterworth orde 4, 40..250 Hz, default 100 Hz) dengan switch ON/OFF untuk membuang dengung, rumble, dan suara angin.
- Noise Suppression berbasis RNNoise dengan kekuatan 0..100% dan switch ON/OFF, lebih efektif dari noise gate untuk bising konstan seperti kipas dan AC.
- Transkrip langsung saat merekam (whisper.cpp, berjalan di perangkat) dengan pilihan bahasa dan model (Tiny, Base, Small) yang diunduh sekali. Transkrip tersimpan bersama rekaman, bisa disalin dan diekspor ke `.txt` atau subtitle `.srt`, dan rekaman lama bisa ditranskrip dari menu rekaman.
- Editor pangkas (trim) dengan waveform, seleksi yang bisa digeser, putar seleksi, simpan sebagai baru atau timpa asli. Transkrip ikut dipangkas.
- Rekam langsung ke format hemat ruang: Opus (16 sampai 96 kbps, default 32 kbps sekitar 240 KB per menit) atau FLAC lossless. Pengaturan menampilkan perkiraan ukuran per menit.
- Pemutar dan daftar rekaman mendukung file FLAC dan Opus.
- Preset efek memakai High-Pass dan Noise Suppression (Ruang Bising, Vokal / Podcast).

### Diubah
- Urutan rantai sinyal menjadi `High-Pass -> Gain -> Noise Suppression -> Noise Gate -> Compressor`.
- Pengaturan format lama (`sampleFormat`) dimigrasikan otomatis.
- Android: izin `INTERNET` ditambahkan untuk mengunduh model transkrip.

### Teknis
- C ABI naik ke versi 3: format rekaman `RV_FORMAT_*`, `rv_trim_audio`, `rv_audio_get_info`, `rv_audio_get_peaks`, dan fungsi `rv_engine_transcriber_*`.
- Test baru: `test_transcriber`, test DSP High-Pass dan RNNoise, rekam FLAC/Opus, trim, serta transkrip end-to-end dengan model uji whisper.

## [0.2.0] - 2026-12-15

### Ditambahkan
- Pilihan format rekaman di Pengaturan: WAV 16-bit, 24-bit, atau 32-bit float.
- Ekspor dan bagikan dalam format WAV 16/24-bit/float, FLAC, atau Opus (64 sampai 192 kbps) dengan perkiraan ukuran file. Konversi dilakukan engine native (libFLAC, libopus, libogg) di isolate terpisah.
- Android: tombol Jeda/Lanjut dan Stop di notifikasi rekaman, beserta durasi berjalan.
- Android: widget layar utama untuk mulai, jeda, dan hentikan rekaman.
- Android: permintaan izin notifikasi (Android 13+).

### Diperbaiki
- Android: rekaman tidak lagi menjadi hening ketika aplikasi ditutup dengan tombol Kembali atau di-swipe dari daftar Terbaru. Flutter engine kini di-cache, foreground service tidak dihentikan saat Activity ditutup, dan partial wake lock dipegang selama merekam.
- Android: `startForeground` dengan tipe mikrofon hanya dipanggil di Android 11+, sesuai ketersediaan konstanta API.

### Teknis
- C ABI naik ke versi 2 dengan fungsi `rv_export_audio`.

## [0.1.0] - 2026-12-15

Rilis pertama.

### Ditambahkan
- Perekam suara untuk Android, Linux, dan Windows: Record, Pause/Resume, Stop dengan penghitung durasi.
- Output WAV 16-bit PCM (dither TPDF), 44.1 kHz atau 48 kHz, mono atau stereo, disimpan lokal.
- Signal chain real-time `Gain -> Noise Gate -> Compressor`, masing-masing dengan switch ON/OFF tanpa klik (crossfade 10 ms).
  - Gain -20..+24 dB.
  - Noise Gate dengan Threshold, Attack, Hold, Release, dan indikator status.
  - Compressor dengan Threshold, Ratio, Attack, Release, Makeup, dan meter Gain Reduction.
- Preset efek: Netral, Vokal / Podcast, Ruang Bising, Musik Akustik.
- VU/Peak meter dBFS dengan indikator clip dan waveform langsung.
- Daftar rekaman dengan putar, cari posisi, ganti nama, hapus, bagikan (Android, Windows), dan ekspor (desktop).
- Pemilihan perangkat input, permintaan izin mikrofon otomatis, dan foreground service mikrofon di Android.
- Logo dan ikon aplikasi untuk semua platform, serta dialog Tentang.
